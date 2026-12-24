import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/engine/session.dart';
import 'package:bao_agent/src/mcp/jsonrpc.dart';
import 'package:bao_agent/src/mcp/transports.dart';
import 'package:bao_agent/src/tools/tool.dart';
import 'package:bao_agent/src/tools/web_tools.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  const sampleRequest = ModelRequest({
    'model': 'claude-sonnet-4-5',
    'max_tokens': 64,
    'messages': [
      {'role': 'user', 'content': 'ping test'},
    ],
  });

  List<String> okSse(String text) => [
    'event: message_start',
    'data: ${jsonEncode({
      'type': 'message_start',
      'message': {
        'id': 'msg_ok',
        'type': 'message',
        'role': 'assistant',
        'model': 'claude-sonnet-4-5',
        'content': <Object?>[],
        'stop_reason': null,
        'usage': {'input_tokens': 5, 'output_tokens': 0},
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
      'delta': {'type': 'text_delta', 'text': text},
    })}',
    '',
    'event: content_block_stop',
    'data: ${jsonEncode({'type': 'content_block_stop', 'index': 0})}',
    '',
    'event: message_delta',
    'data: ${jsonEncode({
      'type': 'message_delta',
      'delta': {'stop_reason': 'end_turn'},
      'usage': {'output_tokens': 2},
    })}',
    '',
    'event: message_stop',
    'data: ${jsonEncode({'type': 'message_stop'})}',
    '',
  ];

  group('AnthropicClient network stall resilience E2E', () {
    test(
      'header (TTFB) stall times out, retries, and caps timeout retries',
      () async {
        // Real raw TCP server that accepts connections and reads requests,
        // never sending response headers (true half-open/blackhole TTFB stall).
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final sockets = <Socket>[];
        var connections = 0;
        server.listen((socket) {
          connections++;
          sockets.add(socket);
          socket.listen((_) {}, onError: (_) {});
        });
        addTearDown(() async {
          for (final s in sockets) {
            s.destroy();
          }
          await server.close();
        });

        final client = AnthropicClient(
          ApiConfig(
            baseUrl: 'http://127.0.0.1:${server.port}',
            apiKey: 'sk-test',
            maxRetries: 10,
            maxTimeoutRetries: 1,
            headerTimeout: const Duration(milliseconds: 180),
            idleTimeout: const Duration(milliseconds: 180),
          ),
        );

        final retries = <RetryInfo>[];
        final watch = Stopwatch()..start();
        Object? caught;
        try {
          await client
              .stream(sampleRequest, onRetry: retries.add)
              .drain<void>();
        } on Object catch (error) {
          caught = error;
        }
        watch.stop();

        expect(caught, isA<ApiError>());
        final apiError = caught! as ApiError;
        expect(apiError.type, 'timeout_error');
        // 1 initial attempt + 1 timeout retry = 2 total (NOT 11 from maxRetries: 10).
        expect(retries, hasLength(1));
        expect(connections, 2);
        expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
      },
    );

    test(
      'continuous SSE ping keep-alives cannot keep a stalled stream alive forever',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final timers = <Timer>[];
        final openResponses = <HttpResponse>[];
        var attempts = 0;
        server.listen((request) async {
          await request.drain<void>();
          attempts++;
          final response = request.response;
          response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (attempts == 1) {
            // Keep sending SSE ping frames every 40ms (faster than 220ms
            // idleTimeout) without ever sending a meaningful event.
            openResponses.add(response);
            response.write('event: ping\ndata: {"type":"ping"}\n\n');
            await response.flush().catchError((_) {});
            timers.add(
              Timer.periodic(const Duration(milliseconds: 40), (timer) {
                try {
                  response.write('event: ping\ndata: {"type":"ping"}\n\n');
                  unawaited(response.flush().catchError((_) {}));
                } on Object {
                  timer.cancel();
                }
              }),
            );
            return;
          }
          for (final line in okSse('survived ping stall')) {
            response.write('$line\n');
          }
          await response.close();
        });
        addTearDown(() async {
          for (final timer in timers) {
            timer.cancel();
          }
          for (final response in openResponses) {
            try {
              await response.close();
            } on Object {
              // Already closed or bound by in-flight flush.
            }
          }
          await server.close(force: true);
        });

        final client = AnthropicClient(
          ApiConfig(
            baseUrl: 'http://127.0.0.1:${server.port}',
            apiKey: 'sk-test',
            maxRetries: 2,
            maxTimeoutRetries: 2,
            idleTimeout: const Duration(milliseconds: 220),
          ),
        );

        final watch = Stopwatch()..start();
        final retries = <RetryInfo>[];
        final events = await client
            .stream(sampleRequest, onRetry: retries.add)
            .toList();
        watch.stop();

        expect(attempts, 2);
        expect(retries, hasLength(1));
        expect(events.last['type'], 'message_stop');
        final text = events
            .where((e) => e['type'] == 'content_block_delta')
            .map((e) => (e['delta'] as Map)['text'])
            .join();
        expect(text, 'survived ping stall');
        expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
      },
    );

    test(
      'header stall is immediately aborted when CancelToken cancels',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final sockets = <Socket>[];
        server.listen((socket) {
          sockets.add(socket);
          socket.listen((_) {}, onError: (_) {});
        });
        addTearDown(() async {
          for (final s in sockets) {
            s.destroy();
          }
          await server.close();
        });

        final client = AnthropicClient(
          ApiConfig(
            baseUrl: 'http://127.0.0.1:${server.port}',
            apiKey: 'sk-test',
            headerTimeout: const Duration(seconds: 30),
            idleTimeout: const Duration(seconds: 30),
          ),
        );

        final cancel = CancelToken();
        Timer(const Duration(milliseconds: 120), () => cancel.cancel('stop'));
        final watch = Stopwatch()..start();
        await expectLater(
          client.stream(sampleRequest, cancel: cancel).drain<void>(),
          throwsA(isA<Cancelled>()),
        );
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'apiKeyHelper command stall times out asynchronously without freezing',
      () async {
        final dir = Directory.systemTemp.createTempSync('bao-helper-timeout-');
        addTearDown(() => dir.deleteSync(recursive: true));

        final session = AgentSession(
          options: EngineOptions(
            cwd: dir.path,
            configDir: dir.path,
            persist: false,
            flagSettings: {
              'apiKeyHelper': Platform.isWindows
                  ? 'ping -n 30 127.0.0.1 >nul'
                  : 'sleep 30',
            },
            environment: {
              ...Platform.environment,
              'CLAUDE_CODE_API_KEY_HELPER_TIMEOUT_MS': '200',
            },
          ),
          emit: (_) {},
          hostRequest: (_, _, {cancel}) async => const {},
        );

        expect(session.hasCredentials, isTrue);
        final watch = Stopwatch()..start();
        Object? caught;
        try {
          await session.client.stream(sampleRequest).drain<void>();
        } on Object catch (error) {
          caught = error;
        }
        watch.stop();

        expect(caught, isA<ApiError>());
        expect((caught! as ApiError).status, 401);
        expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      },
    );

    test(
      'empty text_delta keep-alive frames cannot defeat AnthropicClient idleTimeout',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final timers = <Timer>[];
        final open = <HttpResponse>[];
        var attempts = 0;
        server.listen((request) async {
          await request.drain<void>();
          attempts++;
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (attempts == 1) {
            open.add(res);
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":5,"output_tokens":0}}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}\n\n',
            );
            await res.flush();
            timers.add(
              Timer.periodic(const Duration(milliseconds: 40), (timer) {
                try {
                  res.write(
                    'event: content_block_delta\n'
                    'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":""}}\n\n',
                  );
                  unawaited(res.flush().catchError((_) {}));
                } on Object {
                  timer.cancel();
                }
              }),
            );
            return;
          }
          for (final line in okSse('survived empty delta')) {
            res.write('$line\n');
          }
          await res.close();
        });
        addTearDown(() async {
          for (final t in timers) {
            t.cancel();
          }
          for (final r in open) {
            try {
              await r.close();
            } on Object {
              // Already closed or bound by in-flight flush.
            }
          }
          await server.close(force: true);
        });

        final client = AnthropicClient(
          ApiConfig(
            baseUrl: 'http://127.0.0.1:${server.port}',
            apiKey: 'sk-test',
            maxRetries: 2,
            maxTimeoutRetries: 2,
            idleTimeout: const Duration(milliseconds: 220),
          ),
        );
        final events = await client.stream(sampleRequest).toList();
        expect(attempts, 2);
        expect(events.last['type'], 'message_stop');
      },
    );

    test(
      'AgentEngine stream_restart and final failure tombstone aborted tool_use without writing orphan JSONL branches',
      () async {
        final dir = Directory.systemTemp.createTempSync('bao-tombstone-e2e-');
        addTearDown(() => dir.deleteSync(recursive: true));

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var attempt = 0;
        server.listen((request) async {
          final raw = await utf8.decodeStream(request);
          final body = jsonDecode(raw) as Map<String, Object?>;
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (body['tools'] == null) {
            for (final line in okSse('Title')) {
              res.write('$line\n');
            }
            await res.close();
            return;
          }
          attempt++;
          if (attempt == 1) {
            // Emit ListAgents tool_use block stop, then drop stream before message_stop.
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"msg_drop_1","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":5,"output_tokens":0}}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_drop_1","name":"ListAgents","input":{}}}\n\n'
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n',
            );
            await res.flush();
            await res.close();
            return;
          }
          if (attempt == 2) {
            // Retry succeeds with a fresh ListAgents call + message_stop.
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"msg_ok_2","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":5,"output_tokens":0}}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_ok_2","name":"ListAgents","input":{}}}\n\n'
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n'
              'event: message_delta\n'
              'data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":5}}\n\n'
              'event: message_stop\n'
              'data: {"type":"message_stop"}\n\n',
            );
            await res.close();
            return;
          }
          for (final line in okSse('Clean recovery')) {
            res.write('$line\n');
          }
          await res.close();
        });
        addTearDown(() => server.close(force: true));

        final emitted = <Map<String, Object?>>[];
        final idle = Completer<void>();
        final engine = AgentEngine(
          EngineOptions(
            cwd: dir.path,
            configDir: dir.path,
            persist: true,
            environment: {
              'ANTHROPIC_BASE_URL': 'http://127.0.0.1:${server.port}',
              'ANTHROPIC_API_KEY': 'sk-test',
              'API_TIMEOUT_MS': '5000',
            },
          ),
          send: (msg) {
            emitted.add(msg);
            if (msg['type'] == 'system' &&
                msg['subtype'] == 'session_state_changed' &&
                msg['state'] == 'idle' &&
                !idle.isCompleted) {
              idle.complete();
            }
          },
        );
        addTearDown(engine.close);

        engine.receive({
          'type': 'user',
          'uuid': 'u-1',
          'message': {'role': 'user', 'content': 'list agents'},
        });
        await idle.future.timeout(const Duration(seconds: 10));

        expect(attempt, 3);
        // Tombstone MUST be emitted for aborted tool_use before retry.
        final tombstones = emitted.where((m) => m['type'] == 'tombstone').toList();
        expect(tombstones, hasLength(1));
        expect(jsonEncode(tombstones.single), contains('toolu_drop_1'));
        // Persisted JSONL MUST contain ONLY toolu_ok_2 and its tool_result, never toolu_drop_1.
        final sessionFile = File(engine.session.store.file!);
        final text = sessionFile.readAsStringSync();
        expect(text, isNot(contains('toolu_drop_1')));
        expect(text, contains('toolu_ok_2'));
        expect(text, contains('tool_result'));
      },
    );
  });

  group('WebFetchTool network stall and cancel E2E', () {
    late Directory tempDir;
    late AgentSession session;
    late ToolContext Function(CancelToken) makeContext;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('bao-webfetch-e2e-');
      session = AgentSession(
        options: EngineOptions(
          cwd: tempDir.path,
          configDir: tempDir.path,
          persist: false,
          environment: const {'ANTHROPIC_API_KEY': 'sk-test'},
        ),
        emit: (_) {},
        hostRequest: (_, _, {cancel}) async => const {},
      );
      makeContext = (cancel) => ToolContext(
        session: session,
        run: session.mainRun,
        toolUseId: 'tu_1',
        cancel: cancel,
      );
    });

    tearDown(() => tempDir.deleteSync(recursive: true));

    test('stalled response body times out promptly instead of hanging', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final open = <HttpResponse>[];
      server.listen((request) async {
        final response = request.response
          ..statusCode = 200
          ..bufferOutput = false
          ..headers.contentType = ContentType.text;
        open.add(response);
        response.write('partial body...');
        await response.flush();
        // Stall forever without closing body.
      });
      addTearDown(() async {
        for (final r in open) {
          await r.close().catchError((_) {});
        }
        await server.close(force: true);
      });

      final tool = WebFetchTool(
        fetchTimeout: const Duration(seconds: 5),
        bodyIdleTimeout: const Duration(milliseconds: 200),
      );
      final watch = Stopwatch()..start();
      await expectLater(
        tool.call({
          'url': 'http://127.0.0.1:${server.port}/stall',
          'prompt': 'summarize',
        }, makeContext(CancelToken())),
        throwsA(
          isA<ToolFailure>().having((e) => e.message, 'message', contains('timed out')),
        ),
      );
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('CancelToken interrupts stalled response body immediately', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final open = <HttpResponse>[];
      server.listen((request) async {
        final response = request.response
          ..statusCode = 200
          ..bufferOutput = false
          ..headers.contentType = ContentType.text;
        open.add(response);
        response.write('first chunk');
        await response.flush();
      });
      addTearDown(() async {
        for (final r in open) {
          await r.close().catchError((_) {});
        }
        await server.close(force: true);
      });

      final tool = WebFetchTool(
        fetchTimeout: const Duration(seconds: 30),
        bodyIdleTimeout: const Duration(seconds: 30),
      );
      final cancel = CancelToken();
      Timer(const Duration(milliseconds: 120), () => cancel.cancel('user'));
      final watch = Stopwatch()..start();
      await expectLater(
        tool.call({
          'url': 'http://127.0.0.1:${server.port}/stall-cancel',
          'prompt': 'summarize',
        }, makeContext(cancel)),
        throwsA(isA<Cancelled>()),
      );
      watch.stop();
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });

  group('MCP HTTP and SSE transport stall E2E', () {
    test(
      'StreamableHttpTransport fails pending JsonRpcPeer call when SSE stalls or closes early',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        server.listen((request) async {
          final raw = await utf8.decodeStream(request);
          final message = jsonDecode(raw) as Map;
          final method = message['method'];
          final response = request.response;
          if (method == 'stall_header') {
            open.add(response);
            return;
          }
          if (method == 'stall_sse') {
            response
              ..statusCode = 200
              ..bufferOutput = false
              ..headers.contentType = ContentType('text', 'event-stream');
            open.add(response);
            response.write(': keepalive\n\n');
            await response.flush();
            return;
          }
          if (method == 'eof_sse') {
            response
              ..statusCode = 200
              ..bufferOutput = false
              ..headers.contentType = ContentType('text', 'event-stream');
            response.write(': nothing\n\n');
            await response.flush();
            await response.close();
            return;
          }
          response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'jsonrpc': '2.0', 'id': message['id'], 'result': {'ok': true}}));
          await response.close();
        });
        addTearDown(() async {
          for (final r in open) {
            try {
              await r.close();
            } on Object {
              // Already closed or bound by in-flight flush.
            }
          }
          await server.close(force: true);
        });

        final transport = StreamableHttpTransport(
          Uri.parse('http://127.0.0.1:${server.port}/mcp'),
          requestTimeout: const Duration(milliseconds: 200),
          streamIdleTimeout: const Duration(milliseconds: 200),
        );
        final peer = JsonRpcPeer(transport.send);
        final sub = transport.messages.listen(peer.receive);
        addTearDown(() async {
          await sub.cancel();
          await transport.close();
        });

        // 1. Header stall times out within requestTimeout.
        await expectLater(
          peer.request('stall_header', const {}, const Duration(seconds: 30)),
          throwsA(isA<JsonRpcError>()),
        );

        // 2. SSE stall unlocks peer immediately via synthetic JSON-RPC error.
        final watch = Stopwatch()..start();
        await expectLater(
          peer.request('stall_sse', const {}, const Duration(seconds: 30)),
          throwsA(
            isA<JsonRpcError>().having(
              (e) => e.message,
              'message',
              contains('stalled'),
            ),
          ),
        );
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));

        // 3. Premature SSE EOF without response unlocks peer immediately.
        await expectLater(
          peer.request('eof_sse', const {}, const Duration(seconds: 30)),
          throwsA(
            isA<JsonRpcError>().having(
              (e) => e.message,
              'message',
              contains('closed before response'),
            ),
          ),
        );

        // 4. Subsequent normal call still succeeds.
        final ok = await peer.request('ping', const {}, const Duration(seconds: 5));
        expect(ok['ok'], isTrue);
      },
    );

    test(
      'SseTransport fails start on header stall and unlocks pending calls on stream drop',
      () async {
        // Part A: header stall on GET /sse.
        final stalledServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final openStalled = <HttpResponse>[];
        stalledServer.listen((request) {
          openStalled.add(request.response);
        });
        addTearDown(() async {
          for (final r in openStalled) {
            await r.close().catchError((_) {});
          }
          await stalledServer.close(force: true);
        });

        final stalledTransport = SseTransport(
          Uri.parse('http://127.0.0.1:${stalledServer.port}/sse'),
          requestTimeout: const Duration(milliseconds: 200),
        );
        addTearDown(stalledTransport.close);
        await expectLater(
          stalledTransport.start(),
          throwsA(isA<JsonRpcError>()),
        );

        // Part B: live SSE connection drops mid-call -> peer fails immediately.
        final liveServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        HttpResponse? sseStream;
        liveServer.listen((request) async {
          if (request.uri.path == '/sse') {
            final r = request.response
              ..statusCode = 200
              ..bufferOutput = false
              ..headers.contentType = ContentType('text', 'event-stream');
            r.write('event: endpoint\ndata: /messages\n\n');
            await r.flush();
            sseStream = r;
            return;
          }
          await request.drain<void>();
          request.response.statusCode = 202;
          await request.response.close();
          // Simulate abrupt SSE disconnect while tool call is pending.
          Timer(const Duration(milliseconds: 80), () {
            unawaited(sseStream?.close().catchError((_) {}));
          });
        });
        addTearDown(() async {
          await sseStream?.close().catchError((_) {});
          await liveServer.close(force: true);
        });

        final liveTransport = SseTransport(
          Uri.parse('http://127.0.0.1:${liveServer.port}/sse'),
          requestTimeout: const Duration(seconds: 2),
        );
        await liveTransport.start();
        final peer = JsonRpcPeer(liveTransport.send);
        final sub = liveTransport.messages.listen(
          peer.receive,
          onDone: () => peer.close('SSE closed'),
        );
        addTearDown(() async {
          await sub.cancel();
          await liveTransport.close();
        });

        final watch = Stopwatch()..start();
        await expectLater(
          peer.request('tools/call', const {}, const Duration(seconds: 30)),
          throwsA(isA<JsonRpcError>()),
        );
        watch.stop();
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );
  });
}
