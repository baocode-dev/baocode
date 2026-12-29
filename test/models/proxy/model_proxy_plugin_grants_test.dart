import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryLedger extends UsageLedger {
  _MemoryLedger() : super(MemoryUsageStorage());

  final List<UsageCall> calls = [];

  @override
  bool get enabled => true;

  @override
  bool get detailed => true;

  @override
  void record(UsageCall call, {dynamic trace}) {
    calls.add(call);
  }
}

void main() {
  late HttpServer upstream;
  late ModelProxy proxy;
  late _MemoryLedger ledger;
  late Map<String, String> lastHeaders;
  late Uri lastUri;
  late Map<String, Object?> lastBody;
  late List<ModelProvider> providers;
  Completer<void>? holdStream;
  Completer<void>? holdAnthStream;

  setUp(() async {
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousOverrides);
    lastHeaders = {};
    lastUri = Uri();
    lastBody = {};
    holdStream = null;
    holdAnthStream = null;
    ledger = _MemoryLedger();

    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      lastUri = request.uri;
      lastHeaders = {};
      request.headers.forEach((name, values) {
        lastHeaders[name.toLowerCase()] = values.join(', ');
      });
      final text = await utf8.decodeStream(request);
      final decoded = text.isEmpty ? <String, Object?>{} : jsonDecode(text);
      if (decoded is Map<String, Object?>) lastBody = decoded;

      final response = request.response;
      response.statusCode = 200;
      response.bufferOutput = false;
      response.headers.contentType = ContentType.parse('text/event-stream');
      if (request.uri.path.contains('chat/completions')) {
        response.write(
          'data: {"id":"c1","choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":null}]}\n\n',
        );
        await response.flush();
        if (holdStream != null) {
          try {
            await holdStream!.future;
          } on Object {
            await response.close().catchError((_) {});
            return;
          }
        }
        response.write(
          'data: {"id":"c1","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":2}}\n\n'
          'data: [DONE]\n\n',
        );
      } else {
        response.write(
          'event: message_start\n'
          'data: {"type":"message_start","message":{"id":"m1","model":"claude-test","usage":{"input_tokens":5,"output_tokens":0}}}\n\n'
          'event: content_block_start\n'
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}\n\n'
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}\n\n',
        );
        await response.flush();
        if (holdAnthStream != null) {
          try {
            await holdAnthStream!.future;
          } on Object {
            await response.close().catchError((_) {});
            return;
          }
        }
        response.write(
          'event: message_delta\n'
          'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}\n\n'
          'event: message_stop\n'
          'data: {"type":"message_stop"}\n\n',
        );
      }
      await response.close();
    });

    final base = 'http://127.0.0.1:${upstream.port}';
    providers = [
      ModelProvider(
        id: 'anth',
        name: 'Anth Relay',
        protocol: ProviderProtocol.anthropic,
        baseUrl: base,
        headers: const {'x-trace-session': '{{CLAUDE_SESSION_ID}}'},
        models: const [ProviderModel(id: 'claude-test')],
      ),
      ModelProvider(
        id: 'oai',
        name: 'OpenAI Compat',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: '$base/v1',
        models: const [
          ProviderModel(id: 'r1', efforts: ['none', 'low', 'medium', 'high']),
        ],
      ),
      ModelProvider(
        id: 'secret',
        name: 'Secret Provider',
        protocol: ProviderProtocol.anthropic,
        baseUrl: base,
        models: const [ProviderModel(id: 's1')],
      ),
      ModelProvider(
        id: 'disabled',
        name: 'Disabled Provider',
        protocol: ProviderProtocol.anthropic,
        baseUrl: base,
        enabled: false,
        models: const [ProviderModel(id: 'd1')],
      ),
    ];

    proxy = ModelProxy(
      token: 'main-host-token',
      provider: (id) => providers.where((p) => p.id == id).firstOrNull,
      key: (_) async => 'upstream-secret-key',
      usage: () => ledger,
    );
  });

  tearDown(() async {
    await proxy.close();
    await upstream.close(force: true);
  });

  Future<HttpClientResponse> post(
    String path, {
    required String token,
    required Map<String, Object?> body,
    Map<String, String> headers = const {},
  }) async {
    final port = await proxy.ensureServer();
    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
    req.headers.contentType = ContentType.json;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    headers.forEach(req.headers.set);
    req.write(jsonEncode(body));
    return req.close();
  }

  test('multi-plugin tokens share upstream independently and revoke returns '
      '401 without affecting other plugins', () async {
    final a = (await proxy.issuePluginToken(
      'alpha',
      pluginLabel: 'Alpha Plugin',
      allowedProviders: const {'anth'},
    ))!;
    final b = (await proxy.issuePluginToken(
      'beta',
      pluginLabel: 'Beta Plugin',
      allowedProviders: const {'anth'},
    ))!;
    expect(a.token, startsWith('bcplg_'));
    expect(b.token, startsWith('bcplg_'));
    expect(a.token, isNot(b.token));

    final r1 = await post(
      '/p/anth/v1/messages',
      token: a.token,
      body: {
        'model': 'claude-test',
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
    );
    expect(r1.statusCode, 200);
    await r1.drain<void>();

    proxy.revokePluginToken('alpha');

    final rA = await post(
      '/p/anth/v1/messages',
      token: a.token,
      body: {
        'model': 'claude-test',
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
    );
    expect(rA.statusCode, 401);
    await rA.drain<void>();

    final rB = await post(
      '/p/anth/v1/messages',
      token: b.token,
      body: {
        'model': 'claude-test',
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
    );
    expect(rB.statusCode, 200);
    await rB.drain<void>();
  });

  test(
    'plugin caller gets uniform 403 on unauthorized, @other/model, '
    'nonexistent, disabled, and web-search requests while app gets 404',
    () async {
      final grant = (await proxy.issuePluginToken(
        'opencode',
        pluginLabel: 'OpenCode',
        allowedProviders: const {'anth', 'disabled'},
      ))!;

      // Cross-provider model ref bypass.
      final rCross = await post(
        '/p/anth/v1/messages',
        token: grant.token,
        body: {'model': '@secret/s1', 'messages': []},
      );
      expect(rCross.statusCode, 403);
      await rCross.drain<void>();

      // Nonexistent provider: plugin gets 403 (no enumeration), app gets 404.
      final rPluginMissing = await post(
        '/p/no-such-provider/v1/messages',
        token: grant.token,
        body: {'model': 'x', 'messages': []},
      );
      expect(rPluginMissing.statusCode, 403);
      await rPluginMissing.drain<void>();

      final rAppMissing = await post(
        '/p/no-such-provider/v1/messages',
        token: 'main-host-token',
        body: {'model': 'x', 'messages': []},
      );
      expect(rAppMissing.statusCode, 404);
      await rAppMissing.drain<void>();

      // Disabled provider.
      final rDisabled = await post(
        '/p/disabled/v1/messages',
        token: grant.token,
        body: {'model': 'd1', 'messages': []},
      );
      expect(rDisabled.statusCode, 403);
      await rDisabled.drain<void>();

      // WebSearch-only request denied before probing.
      final rSearch = await post(
        '/p/anth/v1/messages',
        token: grant.token,
        body: {
          'model': 'claude-test',
          'tools': [
            {'type': 'web_search_20250305', 'name': 'web_search'},
          ],
          'messages': [
            {'role': 'user', 'content': 'search news'},
          ],
        },
      );
      expect(rSearch.statusCode, 403);
      await rSearch.drain<void>();
    },
  );

  test('plugin caller narrows headers/query, forces plugin:<id> billing, '
      'and honors suffix-less thinking.budget_tokens', () async {
    final grant = (await proxy.issuePluginToken(
      'opencode',
      pluginLabel: 'OpenCode',
      allowedProviders: const {'anth', 'oai'},
    ))!;

    final rAnth = await post(
      '/p/anth/v1/messages?beta=true&evil=1',
      token: grant.token,
      headers: {
        'anthropic-version': '2023-06-01',
        'anthropic-beta': 'interleaved-thinking-2025-05-14',
        'user-agent': 'evil-spoof',
        UsageHeaders.session: 'victim-session-id',
        UsageHeaders.parentSession: 'victim-parent-id',
        UsageHeaders.usageScope: 'parent=victim;worker=w1;name=fake',
        'x-claude-code-agent-id': 'spoof-agent',
      },
      body: {
        'model': 'claude-test',
        'stream': true,
        'metadata': {'user_id': '{"session_id":"spoof-metadata-session"}'},
        'messages': [
          {'role': 'user', 'content': 'hello'},
        ],
      },
    );
    expect(rAnth.statusCode, 200);
    await rAnth.drain<void>();

    expect(lastUri.queryParameters, {'beta': 'true'});
    expect(lastHeaders['anthropic-version'], '2023-06-01');
    expect(lastHeaders['anthropic-beta'], 'interleaved-thinking-2025-05-14');
    expect(lastHeaders['user-agent'], isNot('evil-spoof'));
    expect(lastHeaders['x-baocode-session'], isNull);
    expect(lastHeaders['x-claude-code-agent-id'], isNull);
    expect(lastHeaders['x-trace-session'], 'plugin:opencode');

    expect(ledger.calls, hasLength(1));
    final call = ledger.calls.single;
    expect(call.session, 'plugin:opencode');
    expect(call.sessionTitle, 'OpenCode');
    expect(call.parentSessionId, isNull);
    expect(call.workerId, isNull);
    expect(call.workerName, isNull);
    expect(call.agentId, isNull);

    // Suffix-less thinking.budget_tokens turns into reasoning_effort on OpenAI Chat.
    final rOai = await post(
      '/p/oai/v1/messages',
      token: grant.token,
      body: {
        'model': 'r1',
        'stream': true,
        'thinking': {'type': 'enabled', 'budget_tokens': 16000},
        'messages': [
          {'role': 'user', 'content': 'think'},
        ],
      },
    );
    expect(rOai.statusCode, 200);
    await rOai.drain<void>();
    expect(lastBody['reasoning_effort'], 'high');
  });

  test('revoking plugin token aborts an in-flight streaming request', () async {
    holdStream = Completer<void>();
    final grant = (await proxy.issuePluginToken(
      'streaming',
      pluginLabel: 'Streamer',
      allowedProviders: const {'oai'},
    ))!;

    final port = await proxy.ensureServer();
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/p/oai/v1/messages'),
    );
    req.headers.contentType = ContentType.json;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${grant.token}');
    req.write(
      jsonEncode({
        'model': 'r1',
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'stream'},
        ],
      }),
    );
    final resp = await req.close();
    expect(resp.statusCode, 200);

    final chunkCompleter = Completer<void>();
    final doneCompleter = Completer<void>();
    final received = StringBuffer();
    final sub = resp.listen(
      (bytes) {
        received.write(utf8.decode(bytes, allowMalformed: true));
        if (!chunkCompleter.isCompleted) chunkCompleter.complete();
      },
      onError: (_) {
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      },
      onDone: () {
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      },
    );
    await chunkCompleter.future.timeout(const Duration(seconds: 5));
    proxy.revokePluginToken('streaming');
    await doneCompleter.future.timeout(const Duration(seconds: 5));
    await sub.cancel();
    expect(holdStream!.isCompleted, isFalse);
    expect(received.toString(), isNot(contains('message_stop')));
    expect(proxy.pluginGrantOf('streaming'), isNull);
    holdStream?.complete();
  });

  test('updatePluginProviders aborts only in-flight streams for removed '
      'providers while keeping allowed streams open', () async {
    holdStream = Completer<void>();
    holdAnthStream = Completer<void>();
    final grant = (await proxy.issuePluginToken(
      'shrink',
      pluginLabel: 'Shrinker',
      allowedProviders: const {'oai', 'anth'},
    ))!;
    final port = await proxy.ensureServer();
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    Future<HttpClientResponse> startStream(String path, String model) async {
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${grant.token}');
      req.write(
        jsonEncode({
          'model': model,
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'stream'},
          ],
        }),
      );
      return req.close();
    }

    final oaiResp = await startStream('/p/oai/v1/messages', 'r1');
    final anthResp = await startStream('/p/anth/v1/messages', 'claude-test');
    expect(oaiResp.statusCode, 200);
    expect(anthResp.statusCode, 200);

    final oaiFirst = Completer<void>();
    final oaiDone = Completer<void>();
    final anthFirst = Completer<void>();
    final anthDone = Completer<void>();
    final anthReceived = StringBuffer();

    final oaiSub = oaiResp.listen(
      (_) {
        if (!oaiFirst.isCompleted) oaiFirst.complete();
      },
      onError: (_) {
        if (!oaiDone.isCompleted) oaiDone.complete();
      },
      onDone: () {
        if (!oaiDone.isCompleted) oaiDone.complete();
      },
    );
    final anthSub = anthResp.listen(
      (bytes) {
        anthReceived.write(utf8.decode(bytes, allowMalformed: true));
        if (!anthFirst.isCompleted) anthFirst.complete();
      },
      onError: (_) {
        if (!anthDone.isCompleted) anthDone.complete();
      },
      onDone: () {
        if (!anthDone.isCompleted) anthDone.complete();
      },
    );

    await Future.wait([
      oaiFirst.future.timeout(const Duration(seconds: 5)),
      anthFirst.future.timeout(const Duration(seconds: 5)),
    ]);

    // Remove only 'oai'; 'anth' stays allowed.
    proxy.updatePluginProviders('shrink', const {'anth'});
    await oaiDone.future.timeout(const Duration(seconds: 5));
    expect(holdStream!.isCompleted, isFalse);
    expect(anthDone.isCompleted, isFalse);

    // Release 'anth' and confirm it completes normally.
    holdAnthStream!.complete();
    await anthDone.future.timeout(const Duration(seconds: 5));
    expect(anthReceived.toString(), contains('message_stop'));

    await oaiSub.cancel();
    await anthSub.cancel();
    holdStream?.complete();
  });
}
