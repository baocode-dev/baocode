import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/claude_code/claude_code_kernel.dart'
    show withUsageScopeHeaders;
import 'package:baocode/models/launch_environment.dart'
    show ClaudeModelVariables;
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/proxy/watched_socket.dart';
import 'package:baocode/usage/usage_capture.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';

/// An upstream on this machine (never a real API): answers with [reply],
/// and keeps the headers it was asked with.
class _Upstream {
  _Upstream._(this._sockets) : _server = HttpServer.listenOn(_sockets);

  static Future<_Upstream> start() async {
    final upstream = _Upstream._(
      await WatchedServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    upstream._server.listen(upstream._handle);
    return upstream;
  }

  final WatchedServerSocket _sockets;
  final HttpServer _server;
  final List<Map<String, String>> headers = [];

  /// When each request's connection was closed by the proxy.
  final List<Future<void>?> ended = [];

  /// Nothing of the reply, not even its headers, till this.
  Completer<void>? before;
  (int, List<String>) Function() reply = () => (200, const []);

  /// Where a reply's line is [holdLine], what is before it is sent and
  /// the rest waits for this.
  Completer<void>? held;
  static const holdLine = '<hold>';

  String get base => 'http://127.0.0.1:${_server.port}/v1';

  Future<void> _handle(HttpRequest request) async {
    await utf8.decodeStream(request);
    final seen = <String, String>{};
    request.headers.forEach((name, values) => seen[name] = values.join(','));
    headers.add(seen);
    ended.add(_sockets.endOf(request));
    await before?.future;
    final (status, lines) = reply();
    // Each line sent as it is flushed, not held till the end.
    request.response
      ..statusCode = status
      ..bufferOutput = false;
    for (final line in lines) {
      if (line == holdLine) {
        await request.response.flush();
        await held?.future;
        continue;
      }
      request.response.write('$line\n');
    }
    await request.response.close();
  }

  Future<void> close() async {
    await _server.close(force: true);
    await _sockets.close();
  }
}

Future<int> _post(Uri url, Object body, Map<String, String> headers) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  late _Upstream upstream;
  late ModelProxy proxy;
  late UsageLedger ledger;
  late MemoryUsageStorage storage;
  late Map<String, ModelProvider> providers;

  const session = '11111111-2222-3333-4444-555555555555';

  Map<String, Object?> request({String model = 'gpt-5(high)'}) => {
    'model': model,
    'stream': true,
    'metadata': {
      'user_id': jsonEncode({'session_id': session}),
    },
    'system': 'You are an agent for Claude Code.',
    'tools': [
      {
        'name': 'Read',
        'input_schema': {'type': 'object'},
      },
    ],
    'messages': [
      {'role': 'user', 'content': 'Find where the proxy keeps usage'},
      {
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': 'tu1',
            'name': 'Read',
            'input': {'file_path': 'a.dart'},
          },
        ],
      },
      {
        'role': 'user',
        'content': [
          {'type': 'tool_result', 'tool_use_id': 'tu1', 'content': 'x' * 4000},
        ],
      },
    ],
  };

  setUp(() async {
    HttpOverrides.global = null;
    upstream = await _Upstream.start();
    storage = MemoryUsageStorage();
    ledger = UsageLedger(storage);
    providers = {
      'gw': ModelProvider(
        id: 'gw',
        name: 'Gateway',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: upstream.base,
        models: const [ProviderModel(id: 'gpt-5')],
      ),
      'relay': ModelProvider(
        id: 'relay',
        name: 'Relay',
        protocol: ProviderProtocol.anthropic,
        baseUrl: upstream.base.replaceFirst('/v1', ''),
        models: const [ProviderModel(id: 'claude-x')],
      ),
    };
    proxy = ModelProxy(
      provider: (id) => providers[id],
      key: (_) async => 'sk-test',
      findProxy: (_) => 'DIRECT',
      usage: () => ledger,
      token: 'tok',
    );
  });

  tearDown(() async {
    await proxy.close();
    await upstream.close();
    ledger.dispose();
  });

  Future<Uri> url(String provider, [String path = '']) async {
    final endpoint = await proxy.endpoint(provider);
    return Uri.parse('${endpoint.baseUrl}/v1/messages$path');
  }

  test('keeps a translated call: its tokens, the cache, reasoning, who '
      'asked and the tools', () async {
    upstream.reply = () => (
      200,
      [
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5-2026","choices":[{"index":0,"delta":{"role":"assistant","content":"Found it."},"finish_reason":null}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5-2026","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5-2026","choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":80,"prompt_tokens_details":{"cached_tokens":1000},"completion_tokens_details":{"reasoning_tokens":30}}}',
        '',
        'data: [DONE]',
      ],
    );
    final status = await _post(await url('gw'), request(), {
      'authorization': 'Bearer tok',
      'x-claude-code-request-class': 'subagent',
      'x-claude-code-agent-id': 'agent-7',
      'x-claude-code-agent-type': 'Explore',
      'x-claude-code-prompt-id': 'p-1',
      'x-claude-code-prev-tool-durations': 'Read=120;Bash%20X=3400',
    });
    expect(status, 200);
    ledger.flush();
    final calls = await ledger.ofSession(session);
    expect(calls, hasLength(1));
    final call = calls.single;
    expect(call.provider, 'gw');
    expect(call.providerName, 'Gateway');
    expect(call.model, 'gpt-5');
    expect(call.effort, 'high');
    expect(call.upstreamModel, 'gpt-5-2026');
    expect(call.session, session);
    expect(call.requestClass, UsageClass.subagent);
    expect(call.agentId, 'agent-7');
    expect(call.agentType, 'Explore');
    expect(call.promptId, 'p-1');
    expect(call.cacheRead, 1000);
    expect(call.input, 200);
    expect(call.output, 80);
    expect(call.reasoning, 30);
    expect(call.stopReason, 'end_turn');
    expect(call.status, 200);
    expect(call.failed, isFalse);
    expect(call.firstToken, isNotNull);
    expect(call.toolTimes, {'Read': 120, 'Bash X': 3400});
    expect(call.toolResults['Read'], greaterThan(900));
    expect(call.context!.toolResult, greaterThan(900));
    expect(call.task, 'Find where the proxy keeps usage');
    expect(call.messages, 3);
    expect(call.toolCount, 1);
  });

  test('keeps a call passed through to an Anthropic upstream, its hints '
      'not passed on', () async {
    upstream.reply = () => (
      200,
      [
        'event: message_start',
        'data: {"type":"message_start","message":{"model":"claude-x","usage":{"input_tokens":12,"cache_read_input_tokens":3000,"cache_creation_input_tokens":500,"output_tokens":1}}}',
        '',
        'event: content_block_start',
        'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"Bash","input":{}}}',
        '',
        'event: content_block_delta',
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{}"}}',
        '',
        'event: message_delta',
        'data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":42}}',
        '',
        'event: message_stop',
        'data: {"type":"message_stop"}',
      ],
    );
    final status = await _post(await url('relay'), request(model: 'claude-x'), {
      'x-api-key': 'tok',
      'x-claude-code-request-class': 'main',
      'x-claude-code-prev-tool-durations': 'Read=5',
    });
    expect(status, 200);
    final seen = upstream.headers.single;
    expect(seen.containsKey('x-claude-code-request-class'), isFalse);
    expect(seen.containsKey('x-claude-code-prev-tool-durations'), isFalse);
    ledger.flush();
    final call = (await ledger.ofSession(session)).single;
    expect(call.protocol, 'anthropic');
    expect(call.requestClass, UsageClass.main);
    expect(call.input, 12);
    expect(call.cacheRead, 3000);
    expect(call.cacheWrite, 500);
    expect(call.output, 42);
    expect(call.prompt, 3512);
    expect(call.toolCalls, {'Bash': 1});
    expect(call.stopReason, 'tool_use');
    expect(call.upstreamModel, isNull);
    expect(call.responseBytes, greaterThan(0));
  });

  test('shows a call while it is under way; its first token the first of '
      'its answer itself, not an empty block, a signature or a ping', () async {
    upstream
      ..held = Completer<void>()
      ..reply = () => (
        200,
        [
          'event: message_start',
          'data: {"type":"message_start","message":{"model":"claude-x","usage":{"input_tokens":12,"output_tokens":1}}}',
          '',
          'event: ping',
          'data: {"type":"ping"}',
          '',
          'event: content_block_start',
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}',
          '',
          'event: content_block_delta',
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}',
          '',
          'event: content_block_delta',
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}',
          '',
          _Upstream.holdLine,
          'event: content_block_delta',
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}',
          '',
          'event: message_delta',
          'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":6}}',
          '',
          'event: message_stop',
          'data: {"type":"message_stop"}',
        ],
      );
    var told = 0;
    ledger.addListener(() => told++);
    final posted = _post(await url('relay'), request(model: 'claude-x'), {
      'x-api-key': 'tok',
    });
    // Its answer so far through the proxy, the rest held.
    UsageCall? progress;
    for (var i = 0; i < 200; i++) {
      progress = ledger.underway(session).firstOrNull;
      if (progress != null && progress.responseBytes > 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(progress, isNotNull);
    expect(progress!.status, 0);
    expect(progress.model, 'claude-x');
    expect(progress.firstToken, isNull);
    expect(ledger.underway('another'), isEmpty);
    expect(await ledger.ofSession(session), isEmpty);
    // Told of it: once the burst settles, not at once.
    for (var i = 0; i < 100 && told == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(told, greaterThan(0));
    upstream.held!.complete();
    expect(await posted, 200);
    expect(ledger.underway(session), isEmpty);
    ledger.flush();
    final call = (await ledger.ofSession(session)).single;
    // The same call: kept to the millisecond.
    expect(call.at.millisecondsSinceEpoch, progress.at.millisecondsSinceEpoch);
    expect(call.firstToken, isNotNull);
    // After its answer so far, kept to the millisecond too.
    expect(
      call.firstToken!.inMilliseconds,
      greaterThanOrEqualTo(progress.duration.inMilliseconds),
    );
  });

  test('keeps one of the app\'s own calls under the conversation it is '
      'for, an auxiliary one, the header not passed on', () async {
    upstream.reply = () => (
      200,
      [
        'event: message_start',
        'data: {"type":"message_start","message":{"model":"claude-x","usage":{"input_tokens":40,"output_tokens":1}}}',
        '',
        'event: message_delta',
        'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":6}}',
        '',
        'event: message_stop',
        'data: {"type":"message_stop"}',
      ],
    );
    final status = await _post(await url('relay'), request(model: 'claude-x'), {
      'x-api-key': 'tok',
      UsageHeaders.session: 'conversation-1',
    });
    expect(status, 200);
    expect(upstream.headers.single.containsKey(UsageHeaders.session), isFalse);
    ledger.flush();
    expect(await ledger.ofSession(session), isEmpty);
    final call = (await ledger.ofSession('conversation-1')).single;
    expect(call.requestClass, UsageClass.auxiliary);
    expect(call.output, 6);
  });

  test('keeps a failed call with what the upstream said', () async {
    upstream.reply = () =>
        (429, ['{"error":{"message":"Rate limited, slow down"}}']);
    await _post(await url('gw'), request(), {'authorization': 'Bearer tok'});
    ledger.flush();
    final call = (await ledger.ofSession(session)).single;
    expect(call.status, 429);
    expect(call.failed, isTrue);
    expect(call.error, contains('Rate limited'));
    expect(call.output, 0);
  });

  test('debugging, keeps each request whole: as asked, sent, answered and '
      'answered back, the keys cut down', () async {
    ledger.trace = true;
    upstream.reply = () => (
      200,
      [
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Hi"},"finish_reason":"stop"}]}',
        '',
        'data: [DONE]',
      ],
    );
    await _post(await url('gw'), request(), {'authorization': 'Bearer tok'});
    ledger.flush();
    final call = (await ledger.ofSession(session)).single;
    final trace = (await ledger.traceOf(call))!;
    expect(trace.request!.body, contains('Find where the proxy keeps usage'));
    expect(trace.request!.headers['authorization'], 'Bearer ••••');
    final sent = trace.sent.single;
    expect(sent.url, '${upstream.base}/chat/completions');
    expect(sent.headers['authorization'], 'Bearer ••••');
    expect(jsonDecode(sent.body), containsPair('model', 'gpt-5'));
    expect(trace.received.single.status, 200);
    expect(trace.received.single.body, contains('"content":"Hi"'));
    expect(trace.answer!.status, 200);
    expect(trace.answer!.body, contains('content_block_delta'));
    expect(trace.passedOn, isFalse);

    // Passed through: the answer is the upstream's own.
    upstream.reply = () => (
      200,
      [
        'event: message_start',
        'data: {"type":"message_start","message":{"usage":{"input_tokens":3}}}',
      ],
    );
    await _post(await url('relay'), request(model: 'claude-x'), {
      'x-api-key': 'tok',
    });
    ledger.flush();
    final passed = (await ledger.ofSession(session)).last;
    final through = (await ledger.traceOf(passed))!;
    expect(through.passedOn, isTrue);
    expect(through.received.single.body, contains('message_start'));
    // The upstream's key, however it goes, only by its ends.
    expect(
      through.sent.single.headers.values.where((v) => v.contains('sk-test')),
      isEmpty,
    );
    expect(through.sent.single.headers.values.join(), contains('••••'));
  });

  test('keeps a call Claude Code gave up on as cancelled, given up on '
      'upstream too: before its answer, and while it comes', () async {
    for (final answering in [false, true]) {
      upstream
        ..headers.clear()
        ..ended.clear()
        ..before = answering ? null : Completer<void>()
        ..held = Completer<void>()
        ..reply = () => (
          200,
          [
            'event: message_start',
            'data: {"type":"message_start","message":{"model":"claude-x","usage":{"input_tokens":12,"output_tokens":1}}}',
            '',
            'event: content_block_start',
            'data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}',
            '',
            'event: content_block_delta',
            'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}',
            '',
            _Upstream.holdLine,
            'event: message_stop',
            'data: {"type":"message_stop"}',
          ],
        );
      final client = HttpClient();
      final asked = await client.postUrl(await url('relay'));
      asked.headers
        ..set('x-api-key', 'tok')
        ..contentType = ContentType.json;
      asked.write(jsonEncode(request(model: 'claude-x')));
      if (answering) {
        // Its answer begun, the rest held upstream.
        final answer = await asked.close();
        await answer.first;
      } else {
        unawaited(asked.close().then((_) {}, onError: (_) {}));
        while (upstream.ended.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
      expect(ledger.underway(session), hasLength(1));
      // Claude Code gives up: its connection closed.
      client.close(force: true);
      await upstream.ended.single!.timeout(const Duration(seconds: 5));
      for (var i = 0; i < 200 && ledger.underway(session).isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ledger.underway(session), isEmpty);
      ledger.flush();
      final call = (await ledger.ofSession(session)).last;
      expect(call.cancelled, isTrue);
      expect(call.failed, isFalse);
      expect(call.status, UsageCall.cancelledStatus);
      expect(call.error, isNull);
      expect(call.firstToken == null, !answering);
      expect(call.input, answering ? 12 : 0);
      upstream.before?.complete();
      upstream.held!.complete();
    }
    expect(await ledger.ofSession(session), hasLength(2));
  });

  test('keeps no count of tokens, and nothing while turned off', () async {
    await _post(await url('gw', '/count_tokens'), request(), {
      'authorization': 'Bearer tok',
    });
    ledger.enabled = false;
    upstream.reply = () => (200, const ['data: [DONE]']);
    await _post(await url('gw'), request(), {'authorization': 'Bearer tok'});
    ledger.flush();
    expect(storage.lines, isEmpty);
  });

  test(
    'carries non-ASCII UsageScope through ModelProxy without leaking '
    'internal headers upstream, and skips injection for direct upstreams',
    () async {
      upstream.reply = () => (
        200,
        [
          'event: message_start',
          'data: {"type":"message_start","message":{"model":"claude-x","usage":{"input_tokens":15,"output_tokens":1}}}',
          '',
          'event: message_delta',
          'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}',
          '',
          'event: message_stop',
          'data: {"type":"message_stop"}',
        ],
      );
      final proxyUrl = await url('relay');
      final proxyBase = proxyUrl.toString().replaceFirst('/v1/messages', '');
      final proxiedEnv = withUsageScopeHeaders(
        {
          ClaudeModelVariables.baseUrl: proxyBase,
          ClaudeModelVariables.customHeadersVariable: 'X-Team: core',
        },
        providerId: 'relay',
        parentSessionId: 'coord-zh\r\nX-Bad: 1',
        sessionId: session,
        workerName: '调研员-GPT-M2',
      );
      final injectedHeaders = <String, String>{};
      for (final line
          in proxiedEnv[ClaudeModelVariables.customHeadersVariable]!.split(
            '\n',
          )) {
        final colon = line.indexOf(':');
        injectedHeaders[line.substring(0, colon).trim()] = line
            .substring(colon + 1)
            .trim();
      }
      expect(injectedHeaders[UsageHeaders.parentSession], 'coord-zhX-Bad: 1');
      expect(
        RegExp(r'^[\x20-\x7E]+$')
            .hasMatch(injectedHeaders[UsageHeaders.usageScope]!),
        isTrue,
      );

      final status = await _post(proxyUrl, request(model: 'claude-x'), {
        'x-api-key': 'tok',
        ...injectedHeaders,
      });
      expect(status, 200);
      final seen = upstream.headers.single;
      expect(seen.containsKey(UsageHeaders.usageScope), isFalse);
      expect(seen.containsKey(UsageHeaders.parentSession), isFalse);

      ledger.flush();
      final call = (await ledger.ofSession(session)).single;
      expect(call.parentSessionId, 'coord-zhX-Bad: 1');
      expect(call.workerId, session);
      expect(call.workerName, '调研员-GPT-M2');

      // Direct non-proxy upstream never receives internal attribution headers.
      final directEnv = {
        ClaudeModelVariables.baseUrl: 'https://api.example.com',
        ClaudeModelVariables.customHeadersVariable: 'X-Team: core',
      };
      final afterDirect = withUsageScopeHeaders(
        directEnv,
        providerId: 'relay',
        parentSessionId: 'coord-zh',
        sessionId: session,
        workerName: '调研员-GPT-M2',
      );
      expect(
        afterDirect[ClaudeModelVariables.customHeadersVariable],
        'X-Team: core',
      );
      expect(
        afterDirect[ClaudeModelVariables.customHeadersVariable],
        isNot(contains(UsageHeaders.parentSession)),
      );
      expect(
        afterDirect[ClaudeModelVariables.customHeadersVariable],
        isNot(contains(UsageHeaders.usageScope)),
      );
    },
  );

  test('streams large (>256 KB) requests with tool-name mapping after '
      'releasing request body, both with trace off and trace capped', () async {
    final longTool = 'mcp__very_long_namespace_${'segment_' * 8}action';
    Map<String, Object?> largeRequest(int padBytes) => {
      'model': 'gpt-5(high)',
      'stream': true,
      'metadata': {
        'user_id': jsonEncode({'session_id': session}),
      },
      'tools': [
        {
          'name': longTool,
          'input_schema': {'type': 'object'},
        },
      ],
      'messages': [
        {'role': 'user', 'content': 'p' * padBytes},
      ],
    };

    // 1) Trace OFF + >256 KB (off-thread isolate decode & JsonUtf8Encoder path)
    //    verifies OpenAI Chat streaming still maps tool names back cleanly.
    ledger.trace = false;
    upstream.reply = () => (
      200,
      [
        'data: {"id":"c1","model":"gpt-5","choices":[{"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"${longTool.toUpperCase()}","arguments":"{\\"k\\":1}"}}]}}]}',
        'data: {"id":"c1","model":"gpt-5","choices":[{"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":100,"completion_tokens":5}}',
        'data: [DONE]',
      ],
    );
    final offStatus = await _post(await url('gw'), largeRequest(300 * 1024), {
      'authorization': 'Bearer tok',
    });
    expect(offStatus, 200);
    ledger.flush();
    final offCall = (await ledger.ofSession(session)).last;
    expect(offCall.toolCalls, {longTool: 1});
    expect(offCall.traceId, isNull);

    // 2) Trace ON + >2 MiB request verifies trace caps request/sent while
    //    preserving response legs and original length.
    ledger.trace = true;
    upstream.reply = () => (
      200,
      [
        'data: {"id":"c2","model":"gpt-5","choices":[{"delta":{"role":"assistant","content":"ok"}}]}',
        'data: {"id":"c2","model":"gpt-5","choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":200,"completion_tokens":2}}',
        'data: [DONE]',
      ],
    );
    final bigPayload = largeRequest(UsageTraceMessage.maxBody + 64 * 1024);
    final onStatus = await _post(await url('gw'), bigPayload, {
      'authorization': 'Bearer tok',
    });
    expect(onStatus, 200);
    ledger.flush();
    final tracedCall = (await ledger.ofSession(session)).last;
    expect(tracedCall.traceId, isNotNull);
    final trace = await ledger.traceOf(tracedCall);
    expect(trace, isNotNull);
    expect(trace!.request!.truncated, isTrue);
    expect(trace.request!.length, greaterThan(UsageTraceMessage.maxBody));
    expect(trace.request!.body, endsWith(UsageTraceMessage.truncationMarker));
    expect(trace.sent.single.truncated, isTrue);
    expect(
      trace.sent.single.body,
      endsWith(UsageTraceMessage.truncationMarker),
    );
    // Response leg must NOT be starved by oversized request/sent legs.
    expect(trace.received.single.truncated, isFalse);
    expect(trace.received.single.body, contains('"content":"ok"'));
    expect(trace.answer!.truncated, isFalse);
    expect(trace.answer!.body, contains('"text":"ok"'));
  });
}
