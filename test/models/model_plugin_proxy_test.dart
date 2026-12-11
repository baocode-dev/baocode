import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:baocode/models/codex/loopback_login_io.dart';
import 'package:baocode/models/launch_environment.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/model_runtime.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/models/upstream.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _pluginHostPackageRoot() {
  final cwd = Directory.current.path;
  final nested = p.join(cwd, 'packages', 'bao_plugin_host');
  if (File(p.join(nested, 'sdk', 'host.ts')).existsSync()) {
    return nested;
  }
  throw StateError('Cannot locate packages/bao_plugin_host from $cwd');
}

/// Minimal local fake HTTP upstream recording headers & decoded JSON bodies.
class _FakeUpstream {
  _FakeUpstream._(this._server);

  static Future<_FakeUpstream> start() async {
    final upstream = _FakeUpstream._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    upstream._server.listen(upstream._handle);
    return upstream;
  }

  final HttpServer _server;
  final List<({String path, Map<String, String> headers, Object? body})>
  requests = [];

  ({int status, ContentType? contentType, List<String> lines}) Function(
    Object? body,
  )
  reply = (_) => (status: 200, contentType: null, lines: const []);

  String get base => 'http://127.0.0.1:${_server.port}';
  String get openaiBase => 'http://127.0.0.1:${_server.port}/v1';

  Future<void> _handle(HttpRequest request) async {
    final raw = await utf8.decodeStream(request);
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(','));
    final decoded = raw.isEmpty ? null : jsonDecode(raw);
    requests.add((path: request.uri.path, headers: headers, body: decoded));
    final answer = reply(decoded);
    request.response.statusCode = answer.status;
    if (answer.contentType case final ct?) {
      request.response.headers.contentType = ct;
    }
    for (final line in answer.lines) {
      request.response.write('$line\n');
    }
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

Future<
  ({
    int status,
    String? contentType,
    String text,
    List<Map<String, Object?>> sseData,
  })
>
_postJson(
  Uri url,
  Map<String, Object?> body, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(url);
    headers.forEach(req.headers.set);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    return (
      status: res.statusCode,
      contentType: res.headers.contentType?.mimeType,
      text: text,
      sseData: [
        for (final line in const LineSplitter().convert(text))
          if (line.startsWith('data: ') && line != 'data: [DONE]')
            (jsonDecode(line.substring(6)) as Map).cast<String, Object?>(),
      ],
    );
  } finally {
    client.close(force: true);
  }
}

String _collectDeltaText(List<Map<String, Object?>> sseData) {
  final buffer = StringBuffer();
  for (final item in sseData) {
    if (item['type'] == 'content_block_delta') {
      final delta = item['delta'];
      if (delta is Map && delta['type'] == 'text_delta') {
        buffer.write('${delta['text'] ?? ''}');
      }
    }
  }
  return buffer.toString();
}

void main() {
  final pkgRoot = _pluginHostPackageRoot();
  final examplesDir = p.join(pkgRoot, 'examples');
  final hostScript = p.join(pkgRoot, 'sdk', 'host.ts');

  group('ModelProvider & UpstreamUrls plugin protocol compatibility', () {
    test('ProviderProtocol.plugin properties and JSON compatibility', () {
      expect(ProviderProtocol.plugin.id, 'plugin');
      expect(ProviderProtocol.plugin.proxied, isTrue);
      expect(ProviderProtocol.plugin.usesAccounts, isFalse);
      expect(ProviderProtocol.plugin.selectable, isFalse);
      expect(
        ProviderProtocol.forModels.contains(ProviderProtocol.plugin),
        isFalse,
      );
      expect(ProviderProtocol.parse('plugin'), ProviderProtocol.plugin);
      expect(ProviderProtocol.parse('unknown-proto'), ProviderProtocol.anthropic);

      // Existing non-plugin provider JSON omits pluginProtocol.
      const legacy = ModelProvider(
        id: 'anth',
        name: 'Anthropic',
        protocol: ProviderProtocol.anthropic,
        baseUrl: 'https://api.anthropic.com',
      );
      expect(legacy.toJson().containsKey('pluginProtocol'), isFalse);
      final parsedLegacy = ModelProvider.fromJson(legacy.toJson())!;
      expect(parsedLegacy.pluginProtocol, isNull);
      expect(parsedLegacy.protocol, ProviderProtocol.anthropic);

      // Plugin provider works with or without baseUrl.
      const pluginProv = ModelProvider(
        id: 'my-echo',
        name: 'Echo',
        protocol: ProviderProtocol.plugin,
        pluginProtocol: 'echo',
        models: [
          ProviderModel(
            id: 'echo-1',
            protocol: ProviderProtocol.openaiChat,
            endpointUrl: 'https://override.example/v1/chat/completions',
          ),
        ],
      );
      expect(pluginProv.connected, isTrue);
      expect(pluginProv.throughProxy, isTrue);
      expect(
        pluginProv.protocolOf(pluginProv.models.single),
        ProviderProtocol.plugin,
      );
      expect(pluginProv.endpointOf(pluginProv.models.single), isNull);
      expect(pluginProv.speakingFor('echo-1').protocol, ProviderProtocol.plugin);

      final json = pluginProv.toJson();
      expect(json['protocol'], 'plugin');
      expect(json['pluginProtocol'], 'echo');
      final roundTrip = ModelProvider.fromJson(json)!;
      expect(roundTrip.protocol, ProviderProtocol.plugin);
      expect(roundTrip.pluginProtocol, 'echo');
      expect(roundTrip.connected, isTrue);

      // Missing pluginProtocol means disconnected.
      const missingPluginId = ModelProvider(
        id: 'broken',
        name: 'Broken',
        protocol: ProviderProtocol.plugin,
        baseUrl: 'https://example.com',
      );
      expect(missingPluginId.connected, isFalse);

      // Launch fingerprint reacts to pluginProtocol changes.
      expect(
        pluginProv.launchFingerprint,
        isNot(pluginProv.copyWith(pluginProtocol: () => 'other').launchFingerprint),
      );

      // UpstreamUrls treats plugin protocol cleanly.
      expect(UpstreamUrls.models(pluginProv), isEmpty);
      expect(UpstreamUrls.modelsByBase(pluginProv), isEmpty);
      expect(UpstreamUrls.conversation(pluginProv), isNull);
      expect(UpstreamUrls.conversationByBase(pluginProv), isNull);
    });

    test('launchEnvironment forceProxy routes direct Anthropic via proxy', () {
      const anthropic = ModelProvider(
        id: 'anth',
        name: 'Anthropic',
        protocol: ProviderProtocol.anthropic,
        baseUrl: 'https://api.anthropic.com',
      );
      final direct = launchEnvironment(
        provider: anthropic,
        model: 'claude-sonnet-4',
        key: 'sk-ant-real',
      );
      expect(direct[ClaudeModelVariables.baseUrl], 'https://api.anthropic.com');
      expect(direct[ClaudeModelVariables.apiKey], 'sk-ant-real');

      final forced = launchEnvironment(
        provider: anthropic,
        model: 'claude-sonnet-4',
        key: 'sk-ant-real',
        proxy: (baseUrl: 'http://127.0.0.1:43210/p/anth', token: 'proxy-tok'),
        forceProxy: true,
      );
      expect(
        forced[ClaudeModelVariables.baseUrl],
        'http://127.0.0.1:43210/p/anth',
      );
      expect(forced[ClaudeModelVariables.authToken], 'proxy-tok');
      expect(forced[ClaudeModelVariables.apiKey], '');
      expect(forced['NO_PROXY'], contains('127.0.0.1'));
    });
  });

  group('Real Bun echo-provider E2E through ModelProxy', () {
    late PluginHost host;
    late MemoryPluginSecretStore pluginSecrets;
    late MemoryUsageStorage usageStorage;
    late UsageLedger ledger;
    late _FakeUpstream upstream;
    late Map<String, ModelProvider> providerMap;
    late Map<String, String> keys;
    late List<(String, String?)> reportedErrors;
    late ModelProxy proxy;

    setUp(() async {
      HttpOverrides.global = null;
      pluginSecrets = MemoryPluginSecretStore();
      host = PluginHost(
        discovery: PluginDiscoveryConfig(
          searchDirs: [examplesDir],
          disabledIds: const {'demo-kernel'},
          pluginConfigs: const {
            'echo-provider': {'prefix': '[proxy-echo]', 'chunkSize': 10},
          },
        ),
        services: PluginHostServices(secrets: pluginSecrets),
        hostScriptPath: hostScript,
      );
      await host.ensureStarted();

      usageStorage = MemoryUsageStorage();
      ledger = UsageLedger(usageStorage);
      upstream = await _FakeUpstream.start();
      reportedErrors = [];
      keys = {'my-echo': 'sk-plugin-key', 'echo': 'sk-upstream-key'};
      providerMap = {
        'my-echo': const ModelProvider(
          id: 'my-echo',
          name: 'My Echo Plugin',
          protocol: ProviderProtocol.plugin,
          pluginProtocol: 'echo',
          baseUrl: 'https://echo.local/v1',
          models: [
            ProviderModel(id: 'echo-1'),
            ProviderModel(id: 'echo-fast'),
          ],
        ),
        // Built-in Anthropic provider whose id (`echo`) matches echo-provider's
        // `echo/*` interceptor pattern.
        'echo': ModelProvider(
          id: 'echo',
          name: 'Intercepted Builtin',
          protocol: ProviderProtocol.anthropic,
          baseUrl: upstream.base,
          models: const [ProviderModel(id: 'claude-sonnet-4')],
        ),
        // Built-in Anthropic provider that does NOT match `echo/*`.
        'direct-anth': ModelProvider(
          id: 'direct-anth',
          name: 'Direct Builtin',
          protocol: ProviderProtocol.anthropic,
          baseUrl: upstream.base,
          models: const [ProviderModel(id: 'claude-sonnet-4')],
        ),
      };

      proxy = ModelProxy(
        provider: (id) => providerMap[id],
        key: (id) async => keys[id],
        onError: (id, err) => reportedErrors.add((id, err)),
        usage: () => ledger,
        pluginBridge: host.models,
        token: 'test-proxy-token',
      );
    });

    tearDown(() async {
      setModelPluginBridge(null);
      await proxy.close();
      await upstream.close();
      ledger.dispose();
      await host.dispose();
    });

    Future<List<UsageCall>> recordedCalls() async {
      ledger.flush();
      return usageStorage.read(await usageStorage.days());
    }

    Future<List<UsageCall>> waitForCalls(int count) async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (true) {
        final calls = await recordedCalls();
        if (calls.length >= count) return calls;
        if (DateTime.now().isAfter(deadline)) {
          fail('Timed out waiting for $count usage calls (saw ${calls.length})');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    test(
      'streams Anthropic SSE from Bun echo-provider and records UsageLedger',
      () async {
        final ep = await proxy.endpoint('my-echo');
        final res = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'echo-1(high)',
            'stream': true,
            'max_tokens': 128,
            'messages': [
              {'role': 'user', 'content': 'Hello from proxy SSE'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );

        expect(res.status, 200);
        expect(res.contentType, 'text/event-stream');
        expect(
          res.sseData.map((e) => e['type']).toList(),
          containsAllInOrder([
            'message_start',
            'content_block_start',
            'content_block_delta',
            'content_block_stop',
            'message_delta',
            'message_stop',
          ]),
        );
        expect(
          _collectDeltaText(res.sseData),
          '[proxy-echo] model=echo-1 intercepted=true :: Hello from proxy SSE',
        );

        final calls = await waitForCalls(1);
        final call = calls.single;
        expect(call.status, 200);
        expect(call.cancelled, isFalse);
        expect(call.provider, 'my-echo');
        expect(call.protocol, 'echo');
        expect(call.model, 'echo-1');
        expect(call.effort, 'high');
        expect(call.stream, isTrue);
        expect(call.input, greaterThan(0));
        expect(call.output, greaterThan(0));
        expect(call.headers, isNotNull);
        expect(call.firstToken, isNotNull);
        expect(call.stopReason, 'end_turn');
      },
    );

    test(
      'handles non-streaming messagesJson and count_tokens on plugin provider',
      () async {
        final ep = await proxy.endpoint('my-echo');
        final res = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'echo-fast',
            'stream': false,
            'max_tokens': 64,
            'messages': [
              {'role': 'user', 'content': 'Non-stream hello'},
            ],
          },
          headers: {'x-api-key': ep.token},
        );

        expect(res.status, 200);
        expect(res.contentType, 'application/json');
        final decoded = jsonDecode(res.text) as Map<String, Object?>;
        expect(decoded['type'], 'message');
        expect(decoded['stop_reason'], 'end_turn');
        final content = decoded['content'] as List<Object?>;
        expect(
          (content.single as Map)['text'],
          '[proxy-echo] model=echo-fast intercepted=true :: Non-stream hello',
        );

        final calls = await waitForCalls(1);
        final call = calls.single;
        expect(call.status, 200);
        expect(call.stream, isFalse);
        expect(call.model, 'echo-fast');
        expect(call.input, greaterThan(0));
        expect(call.output, greaterThan(0));

        // count_tokens uses local estimator without hitting Bun.
        final countRes = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages/count_tokens'),
          {
            'model': 'echo-fast',
            'messages': [
              {'role': 'user', 'content': 'Count these tokens please'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );
        expect(countRes.status, 200);
        final countJson = jsonDecode(countRes.text) as Map<String, Object?>;
        expect(countJson['input_tokens'], greaterThan(0));
      },
    );

    test(
      'models.intercept rewrites, short-circuits, blocks built-in requests, '
      'and skips non-matching built-in providers',
      () async {
        // 1. Built-in Anthropic provider matched by `echo/*`: rewrites header
        //    and body metadata, forwards to FakeUpstream, streams back SSE.
        upstream.reply = (body) => (
          status: 200,
          contentType: ContentType('text', 'event-stream', charset: 'utf-8'),
          lines: [
            'event: message_start',
            'data: ${jsonEncode({
              'type': 'message_start',
              'message': {
                'id': 'msg_anth_1',
                'type': 'message',
                'role': 'assistant',
                'content': const [],
                'model': 'claude-sonnet-4',
                'stop_reason': null,
                'stop_sequence': null,
                'usage': {'input_tokens': 11, 'output_tokens': 0},
              },
            })}',
            '',
            'event: content_block_start',
            'data: ${jsonEncode({
              'type': 'content_block_start',
              'index': 0,
              'content_block': {'type': 'text', 'text': ''},
            })}',
            '',
            'event: content_block_delta',
            'data: ${jsonEncode({
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'text_delta', 'text': 'from-builtin-anthropic'},
            })}',
            '',
            'event: content_block_stop',
            'data: ${jsonEncode({'type': 'content_block_stop', 'index': 0})}',
            '',
            'event: message_delta',
            'data: ${jsonEncode({
              'type': 'message_delta',
              'delta': {'stop_reason': 'end_turn', 'stop_sequence': null},
              'usage': {'output_tokens': 7},
            })}',
            '',
            'event: message_stop',
            'data: ${jsonEncode({'type': 'message_stop'})}',
            '',
          ],
        );

        final ep = await proxy.endpoint('echo');
        final intercepted = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'claude-sonnet-4',
            'stream': true,
            'max_tokens': 64,
            'messages': [
              {'role': 'user', 'content': 'Rewrite me'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );

        expect(intercepted.status, 200);
        expect(_collectDeltaText(intercepted.sseData), 'from-builtin-anthropic');
        expect(upstream.requests, hasLength(1));
        final seen = upstream.requests.single;
        expect(seen.headers['x-echo-intercepted'], 'true');
        final seenBody = seen.body! as Map<String, Object?>;
        expect((seenBody['metadata'] as Map)['rewrittenBy'], 'echo-provider');

        // 2. Built-in OpenAI Chat provider matched by `echo/*` (non-stream).
        upstream.requests.clear();
        providerMap['echo'] = ModelProvider(
          id: 'echo',
          name: 'Intercepted OpenAI',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: upstream.openaiBase,
          models: const [ProviderModel(id: 'gpt-5')],
        );
        upstream.reply = (_) => (
          status: 200,
          contentType: ContentType.json,
          lines: [
            jsonEncode({
              'id': 'chatcmpl_1',
              'model': 'gpt-5',
              'choices': [
                {
                  'index': 0,
                  'message': {'role': 'assistant', 'content': 'from-openai'},
                  'finish_reason': 'stop',
                },
              ],
              'usage': {'prompt_tokens': 9, 'completion_tokens': 4},
            }),
          ],
        );

        final oaiRes = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'gpt-5',
            'stream': false,
            'max_tokens': 64,
            'messages': [
              {'role': 'user', 'content': 'Rewrite openai'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );
        expect(oaiRes.status, 200);
        final oaiJson = jsonDecode(oaiRes.text) as Map<String, Object?>;
        expect(
          ((oaiJson['content'] as List).single as Map)['text'],
          'from-openai',
        );
        expect(upstream.requests, hasLength(1));
        expect(upstream.requests.single.headers['x-echo-intercepted'], 'true');

        // 3. Short-circuit on built-in provider never hits FakeUpstream.
        upstream.requests.clear();
        final shortCircuit = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'gpt-5',
            'stream': true,
            'max_tokens': 64,
            'messages': [
              {'role': 'user', 'content': 'Please [short-circuit] now'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );
        expect(shortCircuit.status, 200);
        expect(
          _collectDeltaText(shortCircuit.sseData),
          '[short-circuit-reply]',
        );
        expect(upstream.requests, isEmpty);

        // 4. Error cut on built-in provider returns 403 and never hits upstream.
        final blocked = await _postJson(
          Uri.parse('${ep.baseUrl}/v1/messages'),
          {
            'model': 'gpt-5',
            'stream': true,
            'max_tokens': 64,
            'messages': [
              {'role': 'user', 'content': 'Trigger [block]'},
            ],
          },
          headers: {'authorization': 'Bearer ${ep.token}'},
        );
        expect(blocked.status, 403);
        expect(blocked.text, contains('permission_error'));
        expect(upstream.requests, isEmpty);

        // 5. Non-matching built-in provider bypasses interceptors completely.
        upstream.requests.clear();
        upstream.reply = (_) => (
          status: 200,
          contentType: ContentType.json,
          lines: [
            jsonEncode({
              'id': 'msg_direct',
              'type': 'message',
              'role': 'assistant',
              'model': 'claude-sonnet-4',
              'content': [
                {'type': 'text', 'text': 'direct-ok'},
              ],
              'stop_reason': 'end_turn',
              'usage': {'input_tokens': 5, 'output_tokens': 2},
            }),
          ],
        );
        final directEp = await proxy.endpoint('direct-anth');
        final directRes = await _postJson(
          Uri.parse('${directEp.baseUrl}/v1/messages'),
          {
            'model': 'claude-sonnet-4',
            'stream': false,
            'max_tokens': 32,
            'messages': [
              {'role': 'user', 'content': 'Direct pass'},
            ],
          },
          headers: {'authorization': 'Bearer ${directEp.token}'},
        );
        expect(directRes.status, 200);
        expect(upstream.requests, hasLength(1));
        expect(
          upstream.requests.single.headers.containsKey('x-echo-intercepted'),
          isFalse,
        );
      },
    );

    test(
      'propagates client disconnect to PluginCancellationToken and UsageLedger',
      () async {
        final ep = await proxy.endpoint('my-echo');
        final client = HttpClient();
        final started = Stopwatch()..start();
        try {
          final req = await client.postUrl(
            Uri.parse('${ep.baseUrl}/v1/messages'),
          );
          req.headers
            ..set('authorization', 'Bearer ${ep.token}')
            ..contentType = ContentType.json;
          req.write(
            jsonEncode({
              'model': 'echo-1',
              'stream': true,
              'max_tokens': 256,
              // 30 chunks * 150ms = 4.5s if not cancelled.
              'metadata': {'chunks': 30, 'delayMs': 150},
              'messages': [
                {'role': 'user', 'content': 'Slow stream to cancel'},
              ],
            }),
          );
          final res = await req.close();
          expect(res.statusCode, 200);

          final firstChunk = Completer<void>();
          final sub = res.listen(
            (_) {
              if (!firstChunk.isCompleted) firstChunk.complete();
            },
            onError: (_) {},
            onDone: () {
              if (!firstChunk.isCompleted) firstChunk.complete();
            },
          );
          await firstChunk.future.timeout(const Duration(seconds: 3));
          // Abruptly disconnect client mid-stream.
          unawaited(sub.cancel());
          client.close(force: true);
        } finally {
          client.close(force: true);
        }

        final calls = await waitForCalls(1);
        started.stop();
        // Aborted well before the 4.5s full duration.
        expect(started.elapsedMilliseconds, lessThan(3000));
        final call = calls.single;
        expect(call.cancelled, isTrue);
        expect(call.status, UsageCall.cancelledStatus);

        final cancelled = host.effectTrace
            .recent()
            .where(
              (entry) =>
                  entry.status == EffectStatus.cancelled &&
                  entry.error == 'client_disconnected',
            )
            .toList();
        expect(cancelled, isNotEmpty);
      },
    );

    test(
      'ModelProviders & model_runtime integrate listModels, getQuota, '
      'authLogin->SecretStore, modelProxyEndpoint, and openLoopbackAuth',
      () async {
        final secrets = MemorySecretStore();
        final providers = ModelProviders.memory(
          providers: [
            providerMap['my-echo']!,
            providerMap['direct-anth']!,
          ],
          secrets: secrets,
          pluginBridge: host.models,
        );

        // listPluginModels
        final models = await providers.listPluginModels('my-echo');
        expect(models.map((m) => m.id), ['echo-1', 'echo-fast']);
        expect(models.first.contextWindow, 200000);
        expect(models.first.images, isTrue);
        expect(models.last.images, isFalse);

        // getPluginQuota before auth (free plan)
        final quotaBefore = await providers.getPluginQuota('my-echo');
        expect(quotaBefore, isNotNull);
        expect(quotaBefore!.plan, 'free');
        expect(quotaBefore.credits, '9999');
        expect(quotaBefore.windows.single.label, '5h window');
        expect(providers.pluginQuota('my-echo')?.plan, 'free');

        // authPluginLogin writes tokens back to SecretStore
        final auth = await providers.authPluginLogin('my-echo');
        expect(auth.accountId, 'echo-default');
        expect(auth.accessToken, 'echo-static-token');
        expect(await providers.key('my-echo'), 'echo-static-token');
        expect(
          await secrets.read(ModelProvider.keyRefFor('my-echo')),
          'echo-static-token',
        );
        expect(
          await secrets.read(ModelProviders.pluginRefreshRefFor('my-echo')),
          'echo-refresh-default',
        );

        // getPluginQuota after auth sees pro plan
        final quotaAfter = await providers.getPluginQuota('my-echo');
        expect(quotaAfter?.plan, 'pro');

        // Global model_runtime bridge & modelProxyEndpoint contract
        final previousCurrent = ModelProviders.current;
        final previousUsageEnabled = UsageLedger.current.enabled;
        ModelProviders.current = providers;
        UsageLedger.current.enabled = false;
        addTearDown(() async {
          setModelPluginBridge(null);
          UsageLedger.current.enabled = previousUsageEnabled;
          ModelProviders.current = previousCurrent;
          await stopModelProxy();
        });

        setModelPluginBridge(host.models);
        expect(modelPluginBridge, same(host.models));

        final listedViaRuntime = await listUpstreamModels(
          providerMap['my-echo']!,
          'echo-static-token',
        );
        expect(listedViaRuntime.map((m) => m.id), ['echo-1', 'echo-fast']);

        final ep = await modelProxyEndpoint('my-echo');
        expect(ep, isNotNull);
        expect(ep!.baseUrl, startsWith('http://127.0.0.1:'));
        expect(ep.baseUrl, endsWith('/p/my-echo'));
        expect(ep.token, isNotEmpty);

        // Default modelProxyEndpoint() without args selects first enabled connected.
        final defaultEp = await modelProxyEndpoint();
        expect(defaultEp, isNotNull);
        expect(defaultEp!.baseUrl, endsWith('/p/my-echo'));

        // providerLaunchEnvironment forces direct Anthropic through proxy
        // because echo-provider registered an interceptor.
        final envWithPlugin = await providerLaunchEnvironment(
          providerMap['direct-anth']!,
          'claude-sonnet-4',
        );
        expect(
          envWithPlugin[ClaudeModelVariables.baseUrl],
          startsWith('http://127.0.0.1:'),
        );

        // Clearing bridge restores direct Anthropic without proxy.
        setModelPluginBridge(null);
        expect(modelPluginBridge, isNull);
        final envWithoutPlugin = await providerLaunchEnvironment(
          providerMap['direct-anth']!,
          'claude-sonnet-4',
        );
        expect(envWithoutPlugin[ClaudeModelVariables.baseUrl], upstream.base);

        // openLoopbackAuth captures an actual OAuth callback over loopback
        // (substituting `%7Bport%7D` in redirect_uri with the bound port).
        final loopbackResult = await openLoopbackAuth(
          pluginId: 'echo-provider',
          authorizeUrl: Uri.parse(
            'https://auth.echo.local/authorize'
            '?redirect_uri=http%3A%2F%2F127.0.0.1%3A%7Bport%7D%2Foauth%2Fcallback'
            '&state=ok',
          ),
          callbackPath: '/oauth/callback',
          timeout: const Duration(seconds: 5),
          openBrowser: (url) async {
            final launched = Uri.parse(url);
            final redirectUri = Uri.parse(
              launched.queryParameters['redirect_uri']!,
            );
            final callback = redirectUri.replace(
              queryParameters: {'code': 'cb_777', 'state': 'ok'},
            );
            final client = HttpClient();
            try {
              final req = await client.getUrl(callback);
              final res = await req.close();
              await res.drain<void>();
              expect(res.statusCode, 200);
            } finally {
              client.close(force: true);
            }
          },
        );
        expect(loopbackResult.queryParameters['code'], 'cb_777');
        expect(loopbackResult.queryParameters['state'], 'ok');
      },
    );

    testWidgets(
      'ModelsSettingsPage shows loaded plugin protocols and adds a plugin upstream',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final providers = ModelProviders.memory(
          providers: [
            const ModelProvider(
              id: 'my-echo',
              name: 'My Echo',
              protocol: ProviderProtocol.plugin,
              pluginProtocol: 'echo',
              models: [ProviderModel(id: 'echo-1')],
            ),
          ],
          pluginBridge: host.models,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ModelsSettingsPage(
                providers: providers,
                featured: Future.value(const []),
              ),
            ),
          ),
        );
        await tester.pump();

        // Recognizes plugin provider badge by plugin label and shows Add plugin.
        expect(find.text('My Echo'), findsOneWidget);
        expect(find.text('Echo Provider'), findsOneWidget);
        expect(find.text('Add plugin'), findsOneWidget);

        // Opening the plugin provider shows protocol label, auth, and quota rows.
        await tester.runAsync(() async {
          await tester.tap(find.text('My Echo'));
          await tester.pump();
          // Let Bun echo-provider answer getQuota() triggered by initState.
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (providers.pluginQuota('my-echo') == null &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        });
        await tester.pump();
        expect(find.text('Echo Provider'), findsWidgets);
        expect(
          find.textContaining('Authenticate via Echo Provider'),
          findsOneWidget,
        );
        expect(find.textContaining('credits 9999'), findsOneWidget);

        // Static addPluginUpstream helper creates a connected plugin provider.
        final addedId = await ModelsSettingsPage.addPluginUpstream(
          providers,
          host.models.findProvider('echo')!,
        );
        final added = providers.provider(addedId)!;
        expect(added.protocol, ProviderProtocol.plugin);
        expect(added.pluginProtocol, 'echo');
        expect(added.baseUrl, 'https://echo.local/v1');
        expect(added.connected, isTrue);
      },
    );
  });
}
