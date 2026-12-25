import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/dart_core_transport_io.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/models/antigravity/antigravity_accounts_io.dart';
import 'package:baocode/models/antigravity/antigravity_api.dart';
import 'package:baocode/models/codex/codex_accounts_io.dart';
import 'package:baocode/models/codex/codex_api.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Posts a JSON body to [url] and reads the entire response status + body.
Future<({int status, String body})> _postRaw(
  Uri url,
  Map<String, Object?> payload, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(url);
    req.headers.contentType = ContentType.json;
    headers.forEach(req.headers.set);
    req.write(jsonEncode(payload));
    final res = await req.close();
    final body = await utf8.decodeStream(res);
    return (status: res.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

/// Transport stub for verifying ClaudeCodeKernel's stuck-interrupt watchdog.
class _StuckTransport implements ClaudeCodeTransport {
  _StuckTransport({
    required this.ackInterrupt,
    required this.replyText,
    this.stayWorkingOnInterrupt = false,
  });

  final bool ackInterrupt;
  final bool stayWorkingOnInterrupt;
  final String replyText;

  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();
  final List<Map<String, Object?>> written = [];
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] == 'control_request') {
      final id = message['request_id'] as String;
      final req = message['request'] as Map;
      final subtype = req['subtype'] as String;
      if (subtype == 'initialize') {
        _out.add({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': {
              'commands': const <Object?>[],
              'models': const <Object?>[],
              'current_permission_mode': 'default',
            },
          },
        });
        return;
      }
      if (subtype == 'interrupt') {
        if (ackInterrupt) {
          _out.add({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': id,
              'response': const <String, Object?>{},
            },
          });
        }
        return;
      }
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': const <String, Object?>{},
        },
      });
      return;
    }
    if (message['type'] == 'user') {
      _out.add({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'running',
      });
      if (!ackInterrupt || stayWorkingOnInterrupt) {
        // Simulate a wedged process that never finishes the turn.
        return;
      }
      final uuid = message['uuid'] as String? ?? 'u';
      _out.add({
        'type': 'assistant',
        'uuid': 'a-$uuid',
        'message': {
          'id': 'msg-$uuid',
          'type': 'message',
          'role': 'assistant',
          'model': 'claude-sonnet-4-5',
          'content': [
            {'type': 'text', 'text': replyText},
          ],
          'stop_reason': 'end_turn',
          'usage': {'input_tokens': 1, 'output_tokens': 1},
        },
      });
      _out.add({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'result': replyText,
      });
      _out.add({
        'type': 'system',
        'subtype': 'session_state_changed',
        'state': 'idle',
      });
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    if (!_out.isClosed) _out.close();
  }
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  group('ModelProxy timeout, stream error & pool reset E2E', () {
    test(
      'returns 504 on upstream header (TTFB) stall across Anthropic, OpenAI Chat, Responses, and Gemini',
      () async {
        final rawServer = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final sockets = <Socket>[];
        rawServer.listen((socket) {
          sockets.add(socket);
          socket.listen((_) {}, onError: (_) {});
        });
        addTearDown(() async {
          for (final s in sockets) {
            s.destroy();
          }
          await rawServer.close();
        });

        final base = 'http://127.0.0.1:${rawServer.port}/v1';
        final providers = {
          'anth': ModelProvider(
            id: 'anth',
            name: 'AnthropicStall',
            protocol: ProviderProtocol.anthropic,
            baseUrl: base,
            models: const [ProviderModel(id: 'claude-sonnet-4-5')],
          ),
          'oai': ModelProvider(
            id: 'oai',
            name: 'OpenAIStall',
            protocol: ProviderProtocol.openaiChat,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-5')],
          ),
          'resp': ModelProvider(
            id: 'resp',
            name: 'ResponsesStall',
            protocol: ProviderProtocol.openaiResponses,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-5')],
          ),
          'gem': ModelProvider(
            id: 'gem',
            name: 'GeminiStall',
            protocol: ProviderProtocol.gemini,
            baseUrl: 'http://127.0.0.1:${rawServer.port}',
            models: const [ProviderModel(id: 'gemini-2.5-pro')],
          ),
        };
        final proxy = ModelProxy(
          provider: (id) => providers[id],
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          requestTimeout: const Duration(milliseconds: 220),
          streamIdleTimeout: const Duration(milliseconds: 220),
          errorBodyTimeout: const Duration(milliseconds: 200),
          token: 'tok',
        );
        addTearDown(proxy.close);

        for (final entry in providers.entries) {
          final endpoint = await proxy.endpoint(entry.key);
          final watch = Stopwatch()..start();
          final res = await _postRaw(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
            {
              'model': entry.value.models.first.id,
              'stream': true,
              'messages': [
                {'role': 'user', 'content': 'hello'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          watch.stop();
          expect(
            res.status,
            504,
            reason: '${entry.key} should return 504 on header stall',
          );
          expect(
            watch.elapsed,
            lessThan(const Duration(seconds: 2)),
            reason: '${entry.key} must not hang',
          );
        }
      },
    );

    test(
      'emits retryable SSE timeout_error (never synthetic message_stop) on mid-stream stall',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        upstream.listen((request) async {
          await request.drain<void>();
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          open.add(res);
          if (request.uri.path.contains('chat/completions')) {
            res.write(
              'data: {"id":"c1","model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Half"},"finish_reason":null}]}\n\n',
            );
          } else if (request.uri.path.contains('responses')) {
            res.write(
              'data: {"type":"response.created","response":{"id":"r1","model":"gpt-5"}}\n\n'
              'data: {"type":"response.output_text.delta","delta":"Half","output_index":0}\n\n',
            );
          } else if (request.uri.path.contains('streamGenerateContent')) {
            res.write(
              'data: ${jsonEncode({'candidates': [{'content': {'role': 'model', 'parts': [{'text': 'Half'}]}}]})}\n\n',
            );
          } else {
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"m1","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":1,"output_tokens":0}}}\n\n',
            );
          }
          await res.flush();
          // Stall mid-stream without closing.
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await upstream.close(force: true);
        });

        final base = 'http://127.0.0.1:${upstream.port}/v1';
        final providers = {
          'anth': ModelProvider(
            id: 'anth',
            name: 'AnthropicMid',
            protocol: ProviderProtocol.anthropic,
            baseUrl: base,
            models: const [ProviderModel(id: 'claude-sonnet-4-5')],
          ),
          'oai': ModelProvider(
            id: 'oai',
            name: 'OpenAIMid',
            protocol: ProviderProtocol.openaiChat,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-5')],
          ),
          'resp': ModelProvider(
            id: 'resp',
            name: 'ResponsesMid',
            protocol: ProviderProtocol.openaiResponses,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-5')],
          ),
          'gem': ModelProvider(
            id: 'gem',
            name: 'GeminiMid',
            protocol: ProviderProtocol.gemini,
            baseUrl: 'http://127.0.0.1:${upstream.port}',
            models: const [ProviderModel(id: 'gemini-2.5-pro')],
          ),
        };
        final proxy = ModelProxy(
          provider: (id) => providers[id],
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          requestTimeout: const Duration(seconds: 2),
          streamIdleTimeout: const Duration(milliseconds: 220),
          token: 'tok',
        );
        addTearDown(proxy.close);

        for (final entry in providers.entries) {
          final endpoint = await proxy.endpoint(entry.key);
          final watch = Stopwatch()..start();
          final res = await _postRaw(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
            {
              'model': entry.value.models.first.id,
              'stream': true,
              'messages': [
                {'role': 'user', 'content': 'hello'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          watch.stop();
          expect(res.status, 200);
          expect(
            res.body,
            contains('event: error'),
            reason: '${entry.key} must emit SSE error event on mid-stream stall',
          );
          expect(
            res.body,
            contains('"timeout_error"'),
            reason: '${entry.key} error type should be retryable timeout_error',
          );
          expect(
            res.body,
            isNot(contains('event: message_stop')),
            reason: '${entry.key} must NOT forge message_stop on stalled stream',
          );
          expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        }
      },
    );

    test(
      'returns upstream error status promptly even when error body stalls',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        upstream.listen((request) async {
          await request.drain<void>();
          final res = request.response
            ..statusCode = 503
            ..bufferOutput = false;
          open.add(res);
          res.write('{"error":{"message":"partial');
          await res.flush();
          // Never close the 503 error body.
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await upstream.close(force: true);
        });

        final provider = ModelProvider(
          id: 'gw',
          name: 'Gateway',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-5')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'gw' ? provider : null,
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          errorBodyTimeout: const Duration(milliseconds: 200),
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('gw');
        final watch = Stopwatch()..start();
        final res = await _postRaw(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': 'gpt-5',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        watch.stop();
        expect(res.status, 503);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'resetConnections forces fresh TCP sockets after proxy route change',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final clientPorts = <int>[];
        upstream.listen((request) async {
          clientPorts.add(request.connectionInfo!.remotePort);
          await request.drain<void>();
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'id': 'c1',
                'model': 'gpt-5',
                'choices': [
                  {
                    'index': 0,
                    'message': {'role': 'assistant', 'content': 'ok'},
                    'finish_reason': 'stop',
                  },
                ],
              }),
            );
          await request.response.close();
        });
        addTearDown(() => upstream.close(force: true));

        final provider = ModelProvider(
          id: 'gw',
          name: 'Gateway',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-5')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'gw' ? provider : null,
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('gw');
        Future<void> callOnce() async {
          final res = await _postRaw(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
            {
              'model': 'gpt-5',
              'stream': false,
              'messages': [
                {'role': 'user', 'content': 'hi'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          expect(res.status, 200);
        }

        await callOnce();
        await callOnce();
        expect(clientPorts[0], clientPorts[1]);

        proxy.resetConnections();
        await callOnce();
        expect(clientPorts[2], isNot(clientPorts[1]));
      },
    );

    test(
      'Codex first-frame probe stall returns 504 instead of hanging forever',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        server.listen((request) async {
          await request.drain<void>();
          final res = request.response;
          if (request.uri.path == '/oauth/token') {
            res
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'access_token': 'codex-tok',
                  'expires_in': 3600,
                }),
              );
            await res.close();
            return;
          }
          // /backend-api/codex/responses: send 200 SSE headers, never send a data line.
          res
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          open.add(res);
          res.write(': keepalive\n');
          await res.flush();
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await server.close(force: true);
        });

        const account = ProviderAccount(
          id: 'c1',
          email: 'c@test.com',
          accountId: 'ws-1',
        );
        const provider = ModelProvider(
          id: 'cx',
          name: 'ChatGPT',
          protocol: ProviderProtocol.codex,
          accounts: [account],
          models: [ProviderModel(id: 'gpt-5')],
        );
        final providers = ModelProviders.memory(
          secrets: MemorySecretStore({
            ModelProvider.accountRefFor('cx', 'c1'): 'refresh-c1',
          }),
          providers: [provider],
        );
        final codex = CodexAccounts(
          providers: () => providers,
          endpoints: CodexEndpoints(
            auth: 'http://127.0.0.1:${server.port}',
            backend: 'http://127.0.0.1:${server.port}/backend-api',
          ),
          requestTimeout: const Duration(seconds: 2),
        );
        addTearDown(codex.close);

        final proxy = ModelProxy(
          provider: (id) => providers.provider(id),
          key: (_) async => null,
          findProxy: (_) => 'DIRECT',
          codex: codex,
          requestTimeout: const Duration(seconds: 2),
          streamIdleTimeout: const Duration(milliseconds: 220),
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('cx');
        final watch = Stopwatch()..start();
        final res = await _postRaw(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': 'gpt-5',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'hello'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        watch.stop();
        expect(res.status, 504);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'Antigravity stream stall emits SSE timeout_error without forging message_stop',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        server.listen((request) async {
          await request.drain<void>();
          final res = request.response;
          if (request.uri.path == '/token') {
            res
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({'access_token': 'ag-tok', 'expires_in': 3600}),
              );
            await res.close();
            return;
          }
          if (request.uri.path == '/feed') {
            res
              ..statusCode = 200
              ..write('version: 2.10.0\n');
            await res.close();
            return;
          }
          if (request.uri.path.contains('fetchAvailableModels')) {
            res
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'models': {
                    'gemini-4-neon-high': {'displayName': 'Gemini 4 Neon (High)'},
                  },
                }),
              );
            await res.close();
            return;
          }
          if (request.uri.path.contains('streamGenerateContent')) {
            res
              ..statusCode = 200
              ..bufferOutput = false
              ..headers.contentType = ContentType('text', 'event-stream');
            open.add(res);
            res.write(
              'data: ${jsonEncode({'response': {'responseId': 'ag1', 'candidates': [{'content': {'role': 'model', 'parts': [{'text': 'Partial'}]}}]} })}\n\n',
            );
            await res.flush();
            return;
          }
          res
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{}');
          await res.close();
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await server.close(force: true);
        });

        const account = ProviderAccount(
          id: 'u@g',
          email: 'u@g',
          accountId: 'proj-ag',
        );
        const provider = ModelProvider(
          id: 'ag',
          name: 'Antigravity',
          protocol: ProviderProtocol.antigravity,
          accounts: [account],
          models: [ProviderModel(id: 'gemini-4-neon')],
        );
        final providers = ModelProviders.memory(
          secrets: MemorySecretStore({
            ModelProvider.accountRefFor('ag', 'u@g'): 'refresh-ag',
          }),
          providers: [provider],
        );
        final ag = AntigravityAccounts(
          providers: () => providers,
          endpoints: AntigravityEndpoints(
            token: 'http://127.0.0.1:${server.port}/token',
            userInfo: 'http://127.0.0.1:${server.port}/userinfo',
            base: 'http://127.0.0.1:${server.port}',
            loadBase: 'http://127.0.0.1:${server.port}',
            versionFeed: 'http://127.0.0.1:${server.port}/feed',
          ),
          requestTimeout: const Duration(seconds: 2),
        );
        addTearDown(ag.close);

        final proxy = ModelProxy(
          provider: (id) => providers.provider(id),
          key: (_) async => null,
          findProxy: (_) => 'DIRECT',
          antigravity: ag,
          requestTimeout: const Duration(seconds: 2),
          streamIdleTimeout: const Duration(milliseconds: 220),
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('ag');
        final watch = Stopwatch()..start();
        final res = await _postRaw(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': 'gemini-4-neon',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        watch.stop();
        expect(res.status, 200);
        expect(res.body, contains('event: error'));
        expect(res.body, contains('"timeout_error"'));
        expect(res.body, isNot(contains('event: message_stop')));
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'client disconnect during pre-upstream key lookup aborts before hitting upstream',
      () async {
        var upstreamHits = 0;
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        upstream.listen((request) async {
          upstreamHits++;
          await request.drain<void>();
          request.response.statusCode = 200;
          await request.response.close();
        });
        addTearDown(() => upstream.close(force: true));

        final slowKey = Completer<String?>();
        final provider = ModelProvider(
          id: 'gw',
          name: 'Gateway',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-5')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'gw' ? provider : null,
          key: (_) => slowKey.future,
          findProxy: (_) => 'DIRECT',
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('gw');
        final client = HttpClient();
        final req = await client.postUrl(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
        );
        req.headers
          ..contentType = ContentType.json
          ..set('authorization', 'Bearer tok');
        req.write(
          jsonEncode({
            'model': 'gpt-5',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'abort me'},
            ],
          }),
        );
        final responseFuture = req.close();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        // Client aborts while proxy is still blocked on key().
        req.abort();
        client.close(force: true);
        await responseFuture.catchError((_) => throw StateError('ignored')).then<void>((_) {}, onError: (_) {});

        await Future<void>.delayed(const Duration(milliseconds: 60));
        slowKey.complete('sk-late');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(upstreamHits, 0);
      },
    );
  });

  group('Full-stack DartCoreTransport + ModelProxy stall recovery E2E', () {
    test(
      'built-in core through ModelProxy recovers from header stall AND mid-stream stall',
      () async {
        final root = Directory.systemTemp
            .createTempSync('baocode-stall-e2e-')
            .resolveSymbolicLinksSync();
        final cwd = p.join(root, 'project');
        final config = p.join(root, 'config');
        Directory(cwd).createSync();
        Directory(config).createSync();
        addTearDown(() => Directory(root).deleteSync(recursive: true));

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        var mainAttempts = 0;
        upstream.listen((request) async {
          final raw = await utf8.decodeStream(request);
          final res = request.response;
          // Auto-title background request from AgentEngine carries no tools:
          // answer quickly so only the main turn exercises the stall sequence.
          final decoded = jsonDecode(raw) as Map<String, Object?>;
          if (decoded['tools'] == null) {
            res
              ..statusCode = 200
              ..headers.contentType = ContentType('text', 'event-stream')
              ..write(
                'data: {"id":"t1","model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Greeting"},"finish_reason":"stop"}]}\n\n'
                'data: [DONE]\n\n',
              );
            await res.close();
            return;
          }
          mainAttempts++;
          if (mainAttempts == 1) {
            // Attempt 1: true TTFB header stall.
            open.add(res);
            return;
          }
          res
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (mainAttempts == 2) {
            // Attempt 2: mid-stream stall after sending partial text.
            open.add(res);
            res.write(
              'data: {"id":"c2","model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Broken half "},"finish_reason":null}]}\n\n',
            );
            await res.flush();
            return;
          }
          // Attempt 3: healthy complete stream.
          res.write(
            'data: {"id":"c3","model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Recovered cleanly!"},"finish_reason":"stop"}]}\n\n'
            'data: [DONE]\n\n',
          );
          await res.close();
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await upstream.close(force: true);
        });

        final provider = ModelProvider(
          id: 'gw',
          name: 'Gateway',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-5')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'gw' ? provider : null,
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          requestTimeout: const Duration(milliseconds: 250),
          streamIdleTimeout: const Duration(milliseconds: 250),
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('gw');
        ClaudeEnvironment.use({
          'HOME': root,
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          ClaudeEnvironment.dataPathVariable: config,
        });
        addTearDown(() => ClaudeEnvironment.use(null));
        NetworkProxy.instance.follow(
          ValueNotifier(0),
          (key) => key == ProxyMode.settingKey ? ProxyMode.off.value : null,
        );

        final providers = ModelProviders.memory(providers: [provider]);
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          KernelContext(
            cwd: cwd,
            settings: {'model': modelRef('gw', 'gpt-5')},
          ),
          start: DartCoreTransport.start,
          providers: providers,
          providerEnvironment: (_, _) async => {
            'ANTHROPIC_BASE_URL': endpoint.baseUrl,
            'ANTHROPIC_AUTH_TOKEN': endpoint.token,
            'ANTHROPIC_API_KEY': '',
            'ANTHROPIC_MODEL': 'gpt-5',
            'API_TIMEOUT_MS': '5000',
            'NO_PROXY': '127.0.0.1,localhost',
            'no_proxy': '127.0.0.1,localhost',
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        final watch = Stopwatch()..start();
        kernel.send(
          const KernelTurn(
            id: '22222222-2222-4222-8222-222222222222',
            text: 'Say hello',
          ),
        );
        for (var i = 0; i < 200 && transcript.lastTurnEndSeq == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        watch.stop();

        expect(transcript.lastTurnEndSeq, greaterThan(0));
        expect(mainAttempts, 3);
        final replies = transcript.liveItems
            .map((e) => e.$2)
            .whereType<AssistantTextItem>()
            .toList();
        expect(replies, isNotEmpty);
        expect(replies.last.text, 'Recovered cleanly!');
        expect(replies.last.finalReply, isTrue);
        expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      },
    );
  });

  group('OAuth / Account body-stall Singleflight recovery E2E', () {
    test(
      'CodexAccounts releases singleflight token lock when OAuth body stalls, and succeeds next call',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        var tokenCalls = 0;
        server.listen((request) async {
          await request.drain<void>();
          tokenCalls++;
          final res = request.response;
          if (tokenCalls == 1) {
            // Return 200 header, send half of JSON, then stall body forever.
            res
              ..statusCode = 200
              ..bufferOutput = false
              ..headers.contentType = ContentType.json;
            open.add(res);
            res.write('{"access_token":"half');
            await res.flush();
            return;
          }
          res
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'access_token': 'fresh-codex-token',
                'expires_in': 3600,
              }),
            );
          await res.close();
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await server.close(force: true);
        });

        const account = ProviderAccount(id: 'acc-1', email: 'a@test.com');
        final provider = const ModelProvider(
          id: 'cx',
          name: 'ChatGPT',
          protocol: ProviderProtocol.codex,
          accounts: [account],
        );
        final providers = ModelProviders.memory(
          secrets: MemorySecretStore({
            ModelProvider.accountRefFor('cx', 'acc-1'): 'refresh-1',
          }),
          providers: [provider],
        );
        final codex = CodexAccounts(
          providers: () => providers,
          endpoints: CodexEndpoints(
            auth: 'http://127.0.0.1:${server.port}',
            backend: 'http://127.0.0.1:${server.port}/backend-api',
          ),
          requestTimeout: const Duration(milliseconds: 220),
        );
        addTearDown(codex.close);

        // Two concurrent callers share the same singleflight Future; both must
        // fail cleanly on timeout rather than deadlocking forever.
        final watch = Stopwatch()..start();
        final both = await Future.wait([
          codex.accessToken(provider, account).then<Object?>((v) => v, onError: (Object e) => e),
          codex.accessToken(provider, account).then<Object?>((v) => v, onError: (Object e) => e),
        ]);
        watch.stop();
        expect(tokenCalls, 1);
        expect(both, everyElement(isA<CodexException>()));
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));

        // Singleflight lock must be cleared so the next attempt succeeds.
        final token = await codex.accessToken(provider, account);
        expect(token, 'fresh-codex-token');
        expect(tokenCalls, 2);
      },
    );

    test(
      'AntigravityAccounts releases singleflight lock when OAuth/loadCodeAssist body stalls',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        var tokenCalls = 0;
        server.listen((request) async {
          await request.drain<void>();
          final res = request.response;
          if (request.uri.path == '/token') {
            tokenCalls++;
            if (tokenCalls == 1) {
              res
                ..statusCode = 200
                ..bufferOutput = false
                ..headers.contentType = ContentType.json;
              open.add(res);
              res.write('{"access_token":"partial');
              await res.flush();
              return;
            }
            res
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'access_token': 'fresh-ag-token',
                  'expires_in': 3600,
                }),
              );
            await res.close();
            return;
          }
          res.statusCode = 404;
          await res.close();
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await server.close(force: true);
        });

        const account = ProviderAccount(
          id: 'a@g',
          email: 'a@g',
          accountId: 'proj-1',
        );
        final provider = const ModelProvider(
          id: 'ag',
          name: 'Antigravity',
          protocol: ProviderProtocol.antigravity,
          accounts: [account],
        );
        final providers = ModelProviders.memory(
          secrets: MemorySecretStore({
            ModelProvider.accountRefFor('ag', 'a@g'): 'refresh-ag',
          }),
          providers: [provider],
        );
        final ag = AntigravityAccounts(
          providers: () => providers,
          endpoints: AntigravityEndpoints(
            token: 'http://127.0.0.1:${server.port}/token',
            userInfo: 'http://127.0.0.1:${server.port}/userinfo',
            base: 'http://127.0.0.1:${server.port}',
            loadBase: 'http://127.0.0.1:${server.port}',
            versionFeed: 'http://127.0.0.1:${server.port}/feed',
          ),
          requestTimeout: const Duration(milliseconds: 220),
        );
        addTearDown(ag.close);

        final results = await Future.wait([
          ag.accessToken(provider, account).then<Object?>((v) => v, onError: (Object e) => e),
          ag.accessToken(provider, account).then<Object?>((v) => v, onError: (Object e) => e),
        ]);
        expect(tokenCalls, 1);
        expect(results, everyElement(isA<CodexException>()));

        final token = await ag.accessToken(provider, account);
        expect(token, 'fresh-ag-token');
        expect(tokenCalls, 2);
      },
    );
  });

  group('ClaudeCodeKernel cancel watchdog recovery E2E', () {
    test(
      'tears down wedged process that ignores interrupt and replays follow-up turn on fresh transport',
      () async {
        final transports = <_StuckTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          interruptTimeout: const Duration(milliseconds: 150),
          start: (_) async {
            final index = transports.length;
            final t = _StuckTransport(
              ackInterrupt: index > 0,
              replyText: 'Answer from fresh process',
            );
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(const KernelTurn(id: 'turn-1', text: 'will hang'));
        await pumpEventQueue();
        expect(transports, hasLength(1));

        // User hits stop while process is wedged, then immediately sends a new prompt.
        kernel.cancel();
        final afterCancelEndSeq = transcript.lastTurnEndSeq;
        kernel.send(const KernelTurn(id: 'turn-2', text: 'follow up'));

        for (var i = 0;
            i < 100 && transcript.lastTurnEndSeq <= afterCancelEndSeq;
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }

        expect(transports[0].closed, isTrue);
        expect(transports, hasLength(2));
        final replies = transcript.liveItems
            .map((e) => e.$2)
            .whereType<AssistantTextItem>()
            .map((t) => t.text)
            .toList();
        expect(replies, contains('Answer from fresh process'));
      },
    );

    test(
      'tears down process that acks interrupt but stays stuck in running state',
      () async {
        final transports = <_StuckTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          interruptTimeout: const Duration(milliseconds: 150),
          start: (_) async {
            final index = transports.length;
            final t = _StuckTransport(
              ackInterrupt: true,
              stayWorkingOnInterrupt: index == 0,
              replyText: 'Recovered after stuck running',
            );
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(const KernelTurn(id: 'turn-1', text: 'stuck running'));
        await pumpEventQueue();
        expect(transports, hasLength(1));

        kernel.cancel();
        final afterCancelEndSeq = transcript.lastTurnEndSeq;
        // Wait for ack + watchdog recovery to tear down the wedged transport.
        for (var i = 0; i < 60 && !transports[0].closed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(transports[0].closed, isTrue);
        expect(kernel.health.status, KernelHealthStatus.idle);

        // Next turn cleanly starts a fresh transport and succeeds.
        kernel.send(const KernelTurn(id: 'turn-2', text: 'next prompt'));
        for (var i = 0;
            i < 100 && transcript.lastTurnEndSeq <= afterCancelEndSeq;
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(transports, hasLength(2));
        final replies = transcript.liveItems
            .map((e) => e.$2)
            .whereType<AssistantTextItem>()
            .map((t) => t.text)
            .toList();
        expect(replies, contains('Recovered after stuck running'));
      },
    );
  });

  group('ModelProxy premature EOF, keep-alive immunity & firstTokenTimeout E2E', () {
    test(
      'Responses and Anthropic passthrough emit SSE error (not silent 200 EOF) when stream ends before completion',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        upstream.listen((request) async {
          await request.drain<void>();
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (request.uri.path.contains('responses')) {
            // Reproduces exact bug report: ListAgents output_item.done followed
            // by clean EOF with no response.completed.
            res.write(
              'data: {"type":"response.created","response":{"id":"resp_trunc","model":"gpt-6.3-astra"}}\n\n'
              'data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","call_id":"call_1","name":"ListAgents","arguments":""}}\n\n'
              'data: {"type":"response.function_call_arguments.delta","output_index":0,"delta":"{}"}\n\n'
              'data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"call_1","name":"ListAgents","arguments":"{}"}}\n\n',
            );
          } else {
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"msg_trunc","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":1,"output_tokens":0}}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"ListAgents","input":{}}}\n\n'
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n',
            );
          }
          await res.flush();
          await res.close();
        });
        addTearDown(() => upstream.close(force: true));

        final base = 'http://127.0.0.1:${upstream.port}/v1';
        final providers = {
          'resp': ModelProvider(
            id: 'resp',
            name: 'ResponsesTrunc',
            protocol: ProviderProtocol.openaiResponses,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-6.3-astra')],
          ),
          'anth': ModelProvider(
            id: 'anth',
            name: 'AnthropicTrunc',
            protocol: ProviderProtocol.anthropic,
            baseUrl: base,
            models: const [ProviderModel(id: 'claude-sonnet-4-5')],
          ),
        };
        final proxy = ModelProxy(
          provider: (id) => providers[id],
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          token: 'tok',
        );
        addTearDown(proxy.close);

        for (final entry in providers.entries) {
          final endpoint = await proxy.endpoint(entry.key);
          final res = await _postRaw(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
            {
              'model': entry.value.models.first.id,
              'stream': true,
              'messages': [
                {'role': 'user', 'content': 'check agents'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          expect(res.status, 200);
          expect(
            res.body,
            contains('event: error'),
            reason: '${entry.key} must emit SSE error on truncated stream',
          );
          expect(
            res.body,
            isNot(contains('event: message_stop')),
            reason: '${entry.key} must not emit message_stop on truncated stream',
          );
        }
      },
    );

    test(
      'SSE keep-alive comments, pings, and empty deltas cannot defeat ModelProxy progress timeout',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final timers = <Timer>[];
        final open = <HttpResponse>[];
        upstream.listen((request) async {
          await request.drain<void>();
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          open.add(res);
          if (request.uri.path.contains('responses')) {
            res.write(
              'data: {"type":"response.created","response":{"id":"resp_ka","model":"gpt-6.3-astra"}}\n\n'
              'data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"call_ka","name":"ListAgents","arguments":"{}"}}\n\n',
            );
            await res.flush();
            timers.add(
              Timer.periodic(const Duration(milliseconds: 40), (timer) {
                try {
                  res.write(
                    ': keep-alive\n\n'
                    'data: {"type":"response.output_text.delta","delta":""}\n\n',
                  );
                  unawaited(res.flush().catchError((_) {}));
                } on Object {
                  timer.cancel();
                }
              }),
            );
          } else {
            res.write(
              'event: message_start\n'
              'data: {"type":"message_start","message":{"id":"msg_ka","type":"message","role":"assistant","model":"claude-sonnet-4-5","content":[],"usage":{"input_tokens":1,"output_tokens":0}}}\n\n',
            );
            await res.flush();
            timers.add(
              Timer.periodic(const Duration(milliseconds: 40), (timer) {
                try {
                  res.write('event: ping\ndata: {"type":"ping"}\n\n');
                  unawaited(res.flush().catchError((_) {}));
                } on Object {
                  timer.cancel();
                }
              }),
            );
          }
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
          await upstream.close(force: true);
        });

        final base = 'http://127.0.0.1:${upstream.port}/v1';
        final providers = {
          'resp': ModelProvider(
            id: 'resp',
            name: 'ResponsesKA',
            protocol: ProviderProtocol.openaiResponses,
            baseUrl: base,
            models: const [ProviderModel(id: 'gpt-6.3-astra')],
          ),
          'anth': ModelProvider(
            id: 'anth',
            name: 'AnthropicKA',
            protocol: ProviderProtocol.anthropic,
            baseUrl: base,
            models: const [ProviderModel(id: 'claude-sonnet-4-5')],
          ),
        };
        final proxy = ModelProxy(
          provider: (id) => providers[id],
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          requestTimeout: const Duration(seconds: 2),
          streamIdleTimeout: const Duration(milliseconds: 220),
          token: 'tok',
        );
        addTearDown(proxy.close);

        for (final entry in providers.entries) {
          final endpoint = await proxy.endpoint(entry.key);
          final watch = Stopwatch()..start();
          final res = await _postRaw(
            Uri.parse('${endpoint.baseUrl}/v1/messages'),
            {
              'model': entry.value.models.first.id,
              'stream': true,
              'messages': [
                {'role': 'user', 'content': 'hi'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          watch.stop();
          expect(res.status, 200);
          expect(res.body, contains('"timeout_error"'));
          expect(res.body, isNot(contains('event: message_stop')));
          expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        }
      },
    );

    test(
      'firstTokenTimeout allows slow reasoning TTFT while streamIdleTimeout still catches post-content stalls',
      () async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final open = <HttpResponse>[];
        var call = 0;
        upstream.listen((request) async {
          await request.drain<void>();
          call++;
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          res.write(
            'data: {"type":"response.created","response":{"id":"r_$call","model":"gpt-6.3-astra"}}\n\n',
          );
          await res.flush();
          if (call == 1) {
            // Slow TTFT (320ms > streamIdleTimeout 160ms, < firstTokenTimeout 700ms).
            await Future<void>.delayed(const Duration(milliseconds: 320));
            res.write(
              'data: {"type":"response.output_text.delta","delta":"Slow reasoning reply","output_index":0}\n\n'
              'data: {"type":"response.completed","response":{"id":"r_1","status":"completed","usage":{"input_tokens":10,"output_tokens":5}}}\n\n',
            );
            await res.close();
          } else {
            // Fast first token, then post-content stall (> streamIdleTimeout 160ms).
            open.add(res);
            res.write(
              'data: {"type":"response.output_text.delta","delta":"Half","output_index":0}\n\n',
            );
            await res.flush();
          }
        });
        addTearDown(() async {
          for (final r in open) {
            await r.close().catchError((_) {});
          }
          await upstream.close(force: true);
        });

        final provider = ModelProvider(
          id: 'resp',
          name: 'SlowReasoning',
          protocol: ProviderProtocol.openaiResponses,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-6.3-astra')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'resp' ? provider : null,
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          requestTimeout: const Duration(seconds: 2),
          firstTokenTimeout: const Duration(milliseconds: 700),
          streamIdleTimeout: const Duration(milliseconds: 160),
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('resp');
        final okRes = await _postRaw(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': 'gpt-6.3-astra',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'think slowly'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        expect(okRes.status, 200);
        expect(okRes.body, contains('Slow reasoning reply'));
        expect(okRes.body, contains('event: message_stop'));

        final watch = Stopwatch()..start();
        final stalledRes = await _postRaw(
          Uri.parse('${endpoint.baseUrl}/v1/messages'),
          {
            'model': 'gpt-6.3-astra',
            'stream': true,
            'messages': [
              {'role': 'user', 'content': 'stall mid-stream'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        watch.stop();
        expect(stalledRes.status, 200);
        expect(stalledRes.body, contains('"timeout_error"'));
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 600)));
      },
    );

    test(
      'full-stack Responses truncation after ListAgents tool_use retries cleanly with zero duplicate JSONL branches or orphan UI cards',
      () async {
        final root = Directory.systemTemp
            .createTempSync('baocode-listagents-e2e-')
            .resolveSymbolicLinksSync();
        final cwd = p.join(root, 'project');
        final config = p.join(root, 'config');
        Directory(cwd).createSync();
        Directory(config).createSync();
        addTearDown(() => Directory(root).deleteSync(recursive: true));

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var mainCalls = 0;
        upstream.listen((request) async {
          final raw = await utf8.decodeStream(request);
          final decoded = jsonDecode(raw) as Map<String, Object?>;
          final res = request.response
            ..statusCode = 200
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream');
          if (decoded['tools'] == null) {
            res.write(
              'data: {"type":"response.created","response":{"id":"r_title","model":"gpt-6.3-astra"}}\n\n'
              'data: {"type":"response.output_text.delta","delta":"Agents","output_index":0}\n\n'
              'data: {"type":"response.completed","response":{"id":"r_title","status":"completed","usage":{"input_tokens":5,"output_tokens":1}}}\n\n',
            );
            await res.close();
            return;
          }
          mainCalls++;
          if (mainCalls == 1) {
            // Exact bug report failure: ListAgents finishes content_block_stop,
            // then upstream disconnects before response.completed.
            res.write(
              'data: {"type":"response.created","response":{"id":"resp_aborted","model":"gpt-6.3-astra"}}\n\n'
              'data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","call_id":"call_aborted","name":"ListAgents","arguments":""}}\n\n'
              'data: {"type":"response.function_call_arguments.delta","output_index":0,"delta":"{}"}\n\n'
              'data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"call_aborted","name":"ListAgents","arguments":"{}"}}\n\n',
            );
            await res.flush();
            await res.close();
            return;
          }
          if (mainCalls == 2) {
            // Retry succeeds with a fresh ListAgents call + response.completed.
            res.write(
              'data: {"type":"response.created","response":{"id":"resp_good","model":"gpt-6.3-astra"}}\n\n'
              'data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","call_id":"call_good","name":"ListAgents","arguments":""}}\n\n'
              'data: {"type":"response.function_call_arguments.delta","output_index":0,"delta":"{}"}\n\n'
              'data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"call_good","name":"ListAgents","arguments":"{}"}}\n\n'
              'data: {"type":"response.completed","response":{"id":"resp_good","status":"completed","usage":{"input_tokens":10,"output_tokens":5}}}\n\n',
            );
            await res.close();
            return;
          }
          res.write(
            'data: {"type":"response.created","response":{"id":"resp_final","model":"gpt-6.3-astra"}}\n\n'
            'data: {"type":"response.output_text.delta","delta":"All agents checked.","output_index":0}\n\n'
            'data: {"type":"response.completed","response":{"id":"resp_final","status":"completed","usage":{"input_tokens":12,"output_tokens":4}}}\n\n',
          );
          await res.close();
        });
        addTearDown(() => upstream.close(force: true));

        final provider = ModelProvider(
          id: 'resp',
          name: 'ThirdPartyAstra',
          protocol: ProviderProtocol.openaiResponses,
          baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
          models: const [ProviderModel(id: 'gpt-6.3-astra')],
        );
        final proxy = ModelProxy(
          provider: (id) => id == 'resp' ? provider : null,
          key: (_) async => 'sk-test',
          findProxy: (_) => 'DIRECT',
          token: 'tok',
        );
        addTearDown(proxy.close);

        final endpoint = await proxy.endpoint('resp');
        ClaudeEnvironment.use({
          'HOME': root,
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          ClaudeEnvironment.dataPathVariable: config,
        });
        addTearDown(() => ClaudeEnvironment.use(null));
        NetworkProxy.instance.follow(
          ValueNotifier(0),
          (key) => key == ProxyMode.settingKey ? ProxyMode.off.value : null,
        );

        final providers = ModelProviders.memory(providers: [provider]);
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          KernelContext(
            cwd: cwd,
            settings: {'model': modelRef('resp', 'gpt-6.3-astra')},
          ),
          start: DartCoreTransport.start,
          providers: providers,
          providerEnvironment: (_, _) async => {
            'ANTHROPIC_BASE_URL': endpoint.baseUrl,
            'ANTHROPIC_AUTH_TOKEN': endpoint.token,
            'ANTHROPIC_API_KEY': '',
            'ANTHROPIC_MODEL': 'gpt-6.3-astra',
            'API_TIMEOUT_MS': '5000',
            'NO_PROXY': '127.0.0.1,localhost',
            'no_proxy': '127.0.0.1,localhost',
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(
          const KernelTurn(
            id: '33333333-3333-4333-8333-333333333333',
            text: 'List running agents',
          ),
        );
        for (var i = 0; i < 200 && transcript.lastTurnEndSeq == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        expect(transcript.lastTurnEndSeq, greaterThan(0));
        expect(mainCalls, 3);
        // Orphan aborted tool_use must have been removed via tombstone.
        final toolCalls = transcript.liveItems
            .map((e) => e.$2)
            .whereType<ToolCallItem>()
            .toList();
        expect(toolCalls, hasLength(1));
        expect(toolCalls.single.status, ToolStatus.succeeded);
        expect(
          transcript.liveItems
              .map((e) => e.$2)
              .whereType<AssistantTextItem>()
              .last
              .text,
          'All agents checked.',
        );
        // JSONL on disk must have ONLY the committed ListAgents call (no orphan branch).
        final jsonlFiles = Directory(config)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .toList();
        expect(jsonlFiles, hasLength(1));
        final jsonl = jsonlFiles.single.readAsStringSync();
        expect(jsonl, isNot(contains('call_aborted')));
        expect(jsonl, contains('call_good'));
        expect(jsonl, contains('tool_result'));
      },
    );
  });

  group('ClaudeCodeKernel turn stall watchdog E2E', () {
    test(
      'warns on silent stall, clears warning when progress arrives, and auto-recovers past hard deadline',
      () async {
        final transports = <_ControllableTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          stallWarnAfter: const Duration(milliseconds: 120),
          toolStallWarnAfter: const Duration(seconds: 5),
          stallAfter: const Duration(milliseconds: 350),
          toolStallAfter: const Duration(seconds: 10),
          stallCheckEvery: const Duration(milliseconds: 25),
          start: (_) async {
            final t = _ControllableTransport();
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        // Turn 1: goes silent -> Stage 1 gentle activity (no inline warning banner) -> late progress clears it -> completes.
        kernel.send(const KernelTurn(id: 'turn-warn-recover', text: 'slow'));
        for (var i = 0; i < 40 && transcript.activity?.kind != KernelActivityKind.stalled; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(transcript.activity?.kind, KernelActivityKind.stalled);
        expect(
          transcript.liveItems.any((e) => e.$1 == 'stall-warn:turn-warn-recover'),
          isFalse,
        );

        // Meaningful delta arrives before Stage 2: warning clears and turn completes.
        transports.single.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'text', 'text': ''},
          },
        });
        transports.single.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'text_delta', 'text': 'Finally answered'},
          },
        });
        transports.single.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {'type': 'message_stop'},
        });
        transports.single.push({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'result': 'Finally answered',
        });
        await pumpEventQueue();
        expect(
          transcript.liveItems.any((e) => e.$1 == 'stall-warn:turn-warn-recover'),
          isFalse,
        );
        expect(transcript.activeTurn, isNull);
        expect(transcript.lastTurnInterrupted, isFalse);

        // Turn 2: stays silent past Stage 2 -> auto-recovery tears down transport.
        kernel.send(const KernelTurn(id: 'turn-hard-stall', text: 'hang'));
        for (var i = 0; i < 80 && transcript.activeTurn != null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(transcript.activeTurn, isNull);
        expect(transcript.lastTurnInterrupted, isTrue);
        expect(transports[0].closed, isTrue);
        expect(
          transcript.liveItems.any(
            (e) =>
                e.$1 == 'stall:turn-hard-stall' &&
                e.$2 is NoticeItem &&
                (e.$2 as NoticeItem).kind == NoticeKind.error &&
                (e.$2 as NoticeItem).text ==
                    'Timed out waiting for a response. Session was reset — please retry.',
          ),
          isTrue,
        );
      },
    );

    test(
      'streaming open tool_use and api_retry spam do NOT silence stall watchdog',
      () async {
        final transports = <_ControllableTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          stallWarnAfter: const Duration(milliseconds: 100),
          toolStallWarnAfter: const Duration(seconds: 5),
          stallAfter: const Duration(milliseconds: 260),
          toolStallAfter: const Duration(seconds: 10),
          stallCheckEvery: const Duration(milliseconds: 20),
          start: (_) async {
            final t = _ControllableTransport();
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(const KernelTurn(id: 'turn-stream-hang', text: 'parallel'));
        for (var i = 0; i < 30 && transports.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final t = transports.single;
        // Open streamed ListAgents without message_stop must NOT count as an
        // actively executing foreground tool (toolStallAfter), and api_retry
        // spam must NOT reset the stall clock.
        t.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'message_start',
            'message': {'id': 'm1', 'model': 'gpt-6.3-astra', 'usage': {}},
          },
        });
        t.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {
              'type': 'tool_use',
              'id': 'tu_list',
              'name': 'ListAgents',
              'input': <String, Object?>{},
            },
          },
        });
        t.push({
          'type': 'stream_event',
          'parent_tool_use_id': null,
          'event': {'type': 'content_block_stop', 'index': 0},
        });
        // Spam api_retry every 30ms.
        var attempt = 0;
        final noise = Timer.periodic(const Duration(milliseconds: 30), (_) {
          if (t.closed) return;
          attempt++;
          t.push({
            'type': 'system',
            'subtype': 'api_retry',
            'attempt': attempt,
            'max_retries': 10,
            'retry_delay_ms': 1000,
            'error': 'SocketException 10054',
          });
        });
        addTearDown(noise.cancel);

        final watch = Stopwatch()..start();
        for (var i = 0; i < 80 && transcript.activeTurn != null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        watch.stop();
        noise.cancel();

        // Must have used stallAfter (260ms), NOT toolStallAfter (10s), and NOT
        // been kept alive by api_retry spam.
        expect(transcript.activeTurn, isNull);
        expect(transcript.lastTurnInterrupted, isTrue);
        expect(t.closed, isTrue);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      },
    );

    test(
      'running background task suspends stall watchdog until it finishes',
      () async {
        final transports = <_ControllableTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          stallWarnAfter: const Duration(milliseconds: 90),
          toolStallWarnAfter: const Duration(seconds: 5),
          stallAfter: const Duration(milliseconds: 220),
          toolStallAfter: const Duration(seconds: 10),
          stallCheckEvery: const Duration(milliseconds: 20),
          start: (_) async {
            final t = _ControllableTransport();
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(const KernelTurn(id: 'turn-bg-wait', text: 'watch build'));
        for (var i = 0; i < 30 && transports.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final t = transports.single;
        t.push({
          'type': 'system',
          'subtype': 'task_started',
          'task_id': 'task-445',
          'task_type': 'local_bash',
          'description': 'Watch Release build run 51732399234',
          'is_backgrounded': true,
        });
        await pumpEventQueue();

        // Silent past both stallWarnAfter (90ms) and stallAfter (220ms):
        // must NOT warn or kill while a background task is running.
        await Future<void>.delayed(const Duration(milliseconds: 340));
        expect(transcript.activeTurn, 'turn-bg-wait');
        expect(t.closed, isFalse);
        expect(transcript.activity?.kind, isNot(KernelActivityKind.stalled));
        expect(
          transcript.liveItems.any((e) => e.$1 == 'stall-warn:turn-bg-wait'),
          isFalse,
        );

        // Once the background task completes, stall detection resumes cleanly.
        t.push({
          'type': 'system',
          'subtype': 'task_notification',
          'task_id': 'task-445',
          'status': 'completed',
          'summary': 'Build passed',
        });
        for (var i = 0; i < 60 && transcript.activeTurn != null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(transcript.activeTurn, isNull);
        expect(transcript.lastTurnInterrupted, isTrue);
        expect(t.closed, isTrue);
      },
    );

    test(
      'pending user permission suspends stall watchdog until answered',
      () async {
        final transports = <_ControllableTransport>[];
        final kernel = ClaudeCodeKernel(
          KernelRegistry.claudeCode,
          const KernelContext(cwd: '/tmp'),
          stallWarnAfter: const Duration(milliseconds: 80),
          stallAfter: const Duration(milliseconds: 160),
          stallCheckEvery: const Duration(milliseconds: 20),
          start: (_) async {
            final t = _ControllableTransport();
            transports.add(t);
            return t;
          },
        );
        addTearDown(kernel.dispose);

        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        kernel.send(const KernelTurn(id: 'turn-perm', text: 'run cmd'));
        for (var i = 0; i < 30 && transports.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        transports.single.push({
          'type': 'control_request',
          'request_id': 'perm-1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'input': {'command': 'echo hi'},
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 300));
        // Still alive waiting for user approval, never stalled or closed.
        expect(transcript.activeTurn, 'turn-perm');
        expect(transports.single.closed, isFalse);
        expect(transcript.pendingInteraction?.id, 'perm-1');

        // Cleanly finish after approval.
        kernel.answer(
          'perm-1',
          const ApprovalAnswer(ApprovalDecision.allowOnce),
        );
        transports.single.push({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'result': 'done',
        });
        await pumpEventQueue();
        expect(transcript.activeTurn, isNull);
      },
    );
  });
}

/// Minimal programmable transport for testing ClaudeCodeKernel turn stall
/// watchdog behaviors deterministically.
class _ControllableTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();
  bool closed = false;

  void push(Map<String, Object?> message) {
    if (!closed && !_out.isClosed) _out.add(message);
  }

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      final id = message['request_id'] as String;
      final req = message['request'] as Map;
      final subtype = req['subtype'] as String;
      push({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': subtype == 'initialize'
              ? {
                  'commands': const <Object?>[],
                  'models': const <Object?>[],
                  'current_permission_mode': 'default',
                }
              : const <String, Object?>{},
        },
      });
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    if (!_out.isClosed) _out.close();
  }
}
