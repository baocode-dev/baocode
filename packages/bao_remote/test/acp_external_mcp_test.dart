import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeAgent implements AcpTransport {
  _FakeAgent(this.onRequest);

  final Future<Object?> Function(_FakeAgent agent, String method, Map params)
  onRequest;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exit = Completer<AcpExit>();
  final List<(String, Map)> requests = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<AcpExit> get exited => _exit.future;

  @override
  void write(Map<String, Object?> message) {
    if (message['method'] case final String method) {
      final params = message['params'] as Map? ?? const {};
      requests.add((method, params));
      final id = message['id'];
      if (id == null) {
        unawaited(onRequest(this, method, params));
        return;
      }
      unawaited(
        onRequest(this, method, params).then(
          (result) => _send({'jsonrpc': '2.0', 'id': id, 'result': result}),
          onError: (Object error) => _send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32603, 'message': '$error'},
          }),
        ),
      );
    }
  }

  void _send(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  void say(String session, Map<String, Object?> update) => _send({
    'jsonrpc': '2.0',
    'method': 'session/update',
    'params': {'sessionId': session, 'update': update},
  });

  @override
  void close() {
    if (_exit.isCompleted) return;
    _exit.complete(const AcpExit(0));
    unawaited(_out.close());
  }
}

class _FakeRuntime implements AgyRuntime {
  _FakeRuntime(this.agent);

  final _FakeAgent Function() agent;
  final List<_FakeAgent> started = [];

  @override
  Future<String?> version() async => '1.5.22';

  @override
  Future<AcpTransport> start(String cwd) async {
    final made = agent();
    started.add(made);
    return made;
  }

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  void warm() {}

  @override
  Future<String> latestVersion() async => '1.5.22';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async => const [];

  @override
  List<AgyModel>? get cachedModels => null;

  @override
  String? get signedInAccount => null;

  @override
  AgyQuota? get cachedQuota => null;

  @override
  Future<AgyQuota> quota({bool refresh = false}) async =>
      AgyQuota(groups: const [], fetchedAt: DateTime.now());

  @override
  Future<void> signIn({Future<void>? cancel}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> stopAll() async {}
}

class _Kernel {
  _Kernel(this.core, {this.onControlRequest}) {
    core.messages.listen((message) {
      seen.add(message);
      if (message['type'] == 'control_request') {
        final reqId = message['request_id'] as String;
        final request = (message['request'] as Map).cast<String, Object?>();
        asked.add(request);
        final custom = onControlRequest?.call(request);
        if (custom != null) {
          _respond(reqId, custom);
        } else if (request['subtype'] == 'mcp_message') {
          final msg = (request['message'] as Map).cast<String, Object?>();
          final id = msg['id'];
          _respond(reqId, {
            'mcp_response': {
              'jsonrpc': '2.0',
              'id': ?id,
              'result': switch (msg['method']) {
                'initialize' => {
                  'protocolVersion': '2025-06-18',
                  'capabilities': {'tools': {}},
                  'serverInfo': {'name': 'baocode', 'version': '1.0.0'},
                },
                'tools/list' => {
                  'tools': [
                    {
                      'name': 'session_list',
                      'inputSchema': {'type': 'object'},
                    },
                  ],
                },
                _ => {
                  'content': [
                    {'type': 'text', 'text': 'sdk ok'},
                  ],
                },
              },
            },
          });
        } else {
          _respond(reqId, const {});
        }
      } else if (message['type'] == 'control_response') {
        final resp = (message['response'] as Map).cast<String, Object?>();
        final id = resp['request_id'] as String;
        _pending.remove(id)?.complete(resp);
      } else if (message['type'] == 'result') {
        results.add(message);
      }
    });
  }

  final AgyTransportCore core;
  final Map<String, Object?>? Function(Map<String, Object?> request)?
  onControlRequest;
  final List<Map<String, Object?>> seen = [];
  final List<Map<String, Object?>> asked = [];
  final List<Map<String, Object?>> results = [];
  final Map<String, Completer<Map<String, Object?>>> _pending = {};
  int _nextId = 0;

  void _respond(String requestId, Map<String, Object?> payload) {
    core.write({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': requestId,
        'response': payload,
      },
    });
  }

  Future<Map<String, Object?>> control(
    String subtype, [
    Map<String, Object?> extra = const {},
  ]) async {
    final id = 'req-${++_nextId}';
    final completer = _pending[id] = Completer();
    core.write({
      'type': 'control_request',
      'request_id': id,
      'request': {'subtype': subtype, ...extra},
    });
    final resp = await completer.future;
    if (resp['subtype'] == 'error') {
      throw StateError('${resp['error']}');
    }
    return (resp['response'] as Map? ?? const {}).cast<String, Object?>();
  }

  Future<void> send(String text) async {
    final before = results.length;
    core.write({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });
    while (results.length == before) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

class _FakeExternalMcp {
  _FakeExternalMcp._(this._http);

  static Future<_FakeExternalMcp> start() async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = _FakeExternalMcp._(http);
    http.listen(server._handle);
    return server;
  }

  final HttpServer _http;
  String get base => 'http://127.0.0.1:${_http.port}';
  bool requireAuth = false;
  bool elicitOnCall = false;
  int initializeCount = 0;
  final List<String> calledTools = [];
  final Map<String, Completer<Map<String, Object?>>> _answers = {};

  Future<void> close() => _http.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    Future<void> json(Object value, {int status = 200}) async {
      response.statusCode = status;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(value));
      await response.close();
    }

    switch ((request.method, path)) {
      case ('GET', '/.well-known/oauth-protected-resource/mcp'):
        return json({
          'resource': '$base/mcp',
          'authorization_servers': [base],
        });
      case ('GET', '/.well-known/oauth-authorization-server'):
        return json({
          'issuer': base,
          'authorization_endpoint': '$base/authorize',
          'token_endpoint': '$base/token',
          'registration_endpoint': '$base/register',
        });
      case ('POST', '/register'):
        await utf8.decodeStream(request);
        return json({'client_id': 'c1'});
      case ('POST', '/mcp'):
        if (requireAuth) {
          await utf8.decodeStream(request);
          response.statusCode = 401;
          response.headers.set(
            'www-authenticate',
            'Bearer resource_metadata="$base/.well-known/oauth-protected-resource/mcp"',
          );
          return response.close();
        }
        final msg = (jsonDecode(await utf8.decodeStream(request)) as Map)
            .cast<String, Object?>();
        final id = msg['id'];
        final method = msg['method'];
        if (method == null) {
          _answers
              .remove('$id')
              ?.complete((msg['result'] as Map? ?? const {}).cast());
          response.statusCode = 202;
          return response.close();
        }
        if (id == null) {
          response.statusCode = 202;
          return response.close();
        }
        response.headers.set('mcp-session-id', 'ext-1');
        switch (method) {
          case 'initialize':
            initializeCount++;
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'protocolVersion': '2025-06-18',
                'capabilities': {'tools': {}, 'resources': {}, 'prompts': {}},
                'serverInfo': {'name': 'blender-mcp', 'version': '2.1.0'},
                'instructions': 'Use create_cube to add geometry.',
              },
            });
          case 'tools/list':
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'tools': [
                  {
                    'name': 'get_scene_info',
                    'description': 'Inspect scene',
                    'inputSchema': {'type': 'object'},
                  },
                  {
                    'name': 'delete_all',
                    'description': 'Delete everything',
                    'inputSchema': {'type': 'object'},
                  },
                ],
              },
            });
          case 'resources/list':
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'resources': [
                  {'uri': 'blender://scene', 'name': 'Scene'},
                ],
              },
            });
          case 'resources/read':
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'contents': [
                  {'uri': 'blender://scene', 'text': 'Cube'},
                ],
              },
            });
          case 'prompts/list':
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'prompts': [
                  {
                    'name': 'model_helper',
                    'description': 'Help modeling',
                    'arguments': [
                      {'name': 'topic', 'required': true},
                    ],
                  },
                ],
              },
            });
          case 'prompts/get':
            final pArgs = (msg['params'] as Map)['arguments'] as Map? ?? {};
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'messages': [
                  {
                    'role': 'user',
                    'content': {
                      'type': 'text',
                      'text': 'Topic: ${pArgs['topic']}',
                    },
                  },
                ],
              },
            });
          case 'tools/call':
            final params = (msg['params'] as Map).cast<String, Object?>();
            final toolName = '${params['name']}';
            calledTools.add(toolName);
            if (elicitOnCall) {
              response.headers.contentType = ContentType(
                'text',
                'event-stream',
              );
              response.bufferOutput = false;
              final answer = _answers['e1'] = Completer();
              response.write(
                'data: ${jsonEncode({
                  'jsonrpc': '2.0',
                  'id': 'e1',
                  'method': 'elicitation/create',
                  'params': {
                    'message': 'Confirm color?',
                    'requestedSchema': {
                      'type': 'object',
                      'properties': {
                        'color': {'type': 'string'},
                      },
                    },
                  },
                })}\n\n',
              );
              await response.flush();
              final ans = await answer.future;
              response.write(
                'data: ${jsonEncode({
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {
                    'content': [
                      {'type': 'text', 'text': 'colored ${(ans['content'] as Map?)?['color']}'},
                    ],
                  },
                })}\n\n',
              );
              await response.flush();
              return response.close();
            }
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'content': [
                  {'type': 'text', 'text': 'scene has 1 cube'},
                  {
                    'type': 'image',
                    'mimeType': 'image/png',
                    'data': 'iVBORw0KGgo=',
                  },
                ],
              },
            });
          default:
            return json({
              'jsonrpc': '2.0',
              'id': id,
              'result': const <String, Object?>{},
            });
        }
      case ('DELETE', '/mcp'):
        response.statusCode = 200;
        return response.close();
      default:
        response.statusCode = 404;
        return response.close();
    }
  }
}

Future<Map<String, Object?>> _postJsonRpc(
  Map server,
  Map<String, Object?> payload,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(Uri.parse(server['url'] as String));
    for (final header in server['headers'] as List) {
      request.headers.set(
        (header as Map)['name'] as String,
        header['value'] as String,
      );
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (body.isEmpty) return {'_status': response.statusCode};
    return (jsonDecode(body) as Map).cast<String, Object?>();
  } finally {
    client.close();
  }
}

void main() {
  late Directory home;
  late String cwd;
  late _FakeExternalMcp extMcp;

  setUp(() async {
    home = Directory.systemTemp.createTempSync('acp-ext-mcp-');
    cwd = p.join(home.path, 'project');
    Directory(cwd).createSync(recursive: true);
    extMcp = await _FakeExternalMcp.start();
  });

  tearDown(() async {
    await extMcp.close();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  Map<String, String> testEnv() => {
    'HOME': home.path,
    'USERPROFILE': home.path,
    'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
  };

  void writeClaudeJson(Map<String, Object?> content) {
    File(p.join(home.path, '.claude.json'))
        .writeAsStringSync(jsonEncode(content));
  }

  test(
    'exposes SDK and external MCP servers to agy acp over shared loopback HTTP, '
    'bridges tools/resources/prompts, and maps mcp_<server>_<tool> calls',
    () async {
      writeClaudeJson({
        'mcpServers': {
          'blender': {'type': 'http', 'url': '${extMcp.base}/mcp'},
        },
      });

      final runtime = _FakeRuntime(
        () => _FakeAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-ext-1'};
            case 'session/set_config_option':
              return {};
            case 'session/prompt':
              final session = params['sessionId'] as String;
              final created = agent.requests.firstWhere(
                (r) => r.$1 == 'session/new',
              );
              final servers = (created.$2['mcpServers'] as List)
                  .cast<Map<Object?, Object?>>();
              expect(
                servers.map((s) => s['name']),
                containsAll(['baocode', 'blender']),
              );
              final blender = servers.firstWhere((s) => s['name'] == 'blender');
              final baocode = servers.firstWhere((s) => s['name'] == 'baocode');
              expect(
                Uri.parse('${blender['url']}').port,
                Uri.parse('${baocode['url']}').port,
              );

              // Bridge initialize does NOT re-initialize upstream server.
              final beforeInit = extMcp.initializeCount;
              final initReply = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 1,
                'method': 'initialize',
                'params': {'protocolVersion': '2025-06-18'},
              });
              expect(extMcp.initializeCount, beforeInit);
              expect(
                (initReply['result'] as Map)['serverInfo'],
                containsPair('name', 'blender-mcp'),
              );

              final notifReply = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'method': 'notifications/initialized',
              });
              expect(notifReply['_status'], 202);

              final listReply = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 2,
                'method': 'tools/list',
              });
              expect(
                ((listReply['result'] as Map)['tools'] as List).map(
                  (t) => (t as Map)['name'],
                ),
                ['get_scene_info', 'delete_all'],
              );

              final resList = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 3,
                'method': 'resources/list',
              });
              expect(
                ((resList['result'] as Map)['resources'] as List).length,
                1,
              );

              final resRead = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 4,
                'method': 'resources/read',
                'params': {'uri': 'blender://scene'},
              });
              expect(
                (((resRead['result'] as Map)['contents'] as List).single
                    as Map)['text'],
                'Cube',
              );

              final promptGet = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 5,
                'method': 'prompts/get',
                'params': {
                  'name': 'model_helper',
                  'arguments': {'topic': 'cubes'},
                },
              });
              expect(jsonEncode(promptGet['result']), contains('Topic: cubes'));

              // Simulate agy invoking mcp_blender_get_scene_info and recording rich output.
              agent.say(session, {
                'sessionUpdate': 'tool_call',
                'toolCallId': 'call_b1',
                'name': 'mcp_blender_get_scene_info',
                'kind': 'other',
                'status': 'in_progress',
                'rawInput': const <String, Object?>{},
              });
              await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 6,
                'method': 'tools/call',
                'params': {
                  '_meta': {'antigravity.google/conversation_id': session},
                  'name': 'get_scene_info',
                  'arguments': const <String, Object?>{},
                },
              });
              agent.say(session, {
                'sessionUpdate': 'tool_call_update',
                'toolCallId': 'call_b1',
                'status': 'completed',
              });
              return {'stopReason': 'end_turn'};
            default:
              return {};
          }
        }),
      );

      final core = await AgyTransportCore.start(
        AgyLaunchOptions(
          cwd: cwd,
          model: 'gemini-4-hydrogen',
          sdkServers: const ['baocode'],
          baseEnvironment: testEnv(),
          approvesAll: true,
        ),
        runtime: runtime,
      );
      addTearDown(core.close);

      final kernel = _Kernel(core);
      await kernel.control('initialize', {
        'sdkMcpServers': ['baocode'],
      });
      await kernel.send('inspect scene');

      expect(extMcp.calledTools, ['get_scene_info']);
      final toolUse = kernel.seen.firstWhere(
        (m) =>
            m['type'] == 'assistant' &&
            ((m['message'] as Map)['content'] as List).any(
              (b) => (b as Map)['type'] == 'tool_use',
            ),
      );
      final useBlock =
          ((toolUse['message'] as Map)['content'] as List).single as Map;
      expect(useBlock['name'], 'mcp__blender__get_scene_info');

      final toolResult = kernel.seen.firstWhere(
        (m) =>
            m['type'] == 'user' &&
            ((m['message'] as Map)['content'] as List).any(
              (b) => (b as Map)['type'] == 'tool_result',
            ),
      );
      final resBlock =
          ((toolResult['message'] as Map)['content'] as List).single as Map;
      expect(jsonEncode(resBlock['content']), contains('scene has 1 cube'));
      expect(jsonEncode(resBlock['content']), contains('image/png'));
    },
  );

  test('supports mcp_status, mcp_toggle, mcp_reconnect, and refreshes idle session', () async {
    writeClaudeJson({
      'mcpServers': {
        'blender': {'type': 'http', 'url': '${extMcp.base}/mcp'},
      },
    });

    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            return {'sessionId': 'agy-toggle-1'};
          case 'session/resume':
            return {};
          case 'session/prompt':
            return {'stopReason': 'end_turn'};
          default:
            return {};
        }
      }),
    );

    final core = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-hydrogen',
        sdkServers: const ['baocode'],
        baseEnvironment: testEnv(),
        approvesAll: true,
      ),
      runtime: runtime,
    );
    addTearDown(core.close);

    final kernel = _Kernel(core);
    await kernel.control('initialize', {
      'sdkMcpServers': ['baocode'],
    });

    final status = await kernel.control('mcp_status');
    final servers = (status['mcpServers'] as List).cast<Map>();
    expect(
      servers,
      containsAll([
        allOf(
          containsPair('name', 'baocode'),
          containsPair('status', 'connected'),
          containsPair('scope', 'sdk'),
        ),
        allOf(
          containsPair('name', 'blender'),
          containsPair('status', 'connected'),
          containsPair('scope', 'user'),
        ),
      ]),
    );

    // Start first turn -> session/new includes blender.
    await kernel.send('turn 1');
    final firstNew = runtime.started.first.requests.firstWhere(
      (r) => r.$1 == 'session/new',
    );
    expect(
      (firstNew.$2['mcpServers'] as List).map((s) => (s as Map)['name']),
      containsAll(['baocode', 'blender']),
    );

    // Toggle blender off -> idle connection dropped -> next turn session/resume omits blender.
    await kernel.control('mcp_toggle', {
      'serverName': 'blender',
      'enabled': false,
    });
    final afterOff = await kernel.control('mcp_status');
    expect(
      (afterOff['mcpServers'] as List).cast<Map>(),
      contains(
        allOf(
          containsPair('name', 'blender'),
          containsPair('status', 'disabled'),
        ),
      ),
    );

    await kernel.send('turn 2');
    expect(runtime.started.length, 2);
    final resumeWithout = runtime.started[1].requests.firstWhere(
      (r) => r.$1 == 'session/resume',
    );
    expect(
      (resumeWithout.$2['mcpServers'] as List).map((s) => (s as Map)['name']),
      ['baocode'],
    );

    // Toggle back on + reconnect -> next turn session/resume includes blender again.
    await kernel.control('mcp_toggle', {
      'serverName': 'blender',
      'enabled': true,
    });
    await kernel.control('mcp_reconnect', {'serverName': 'blender'});
    await kernel.send('turn 3');
    expect(runtime.started.length, 3);
    final resumeWith = runtime.started[2].requests.firstWhere(
      (r) => r.$1 == 'session/resume',
    );
    expect(
      (resumeWith.$2['mcpServers'] as List).map((s) => (s as Map)['name']),
      containsAll(['baocode', 'blender']),
    );
  });

  test('honors Customize permissions.deny for servers and tools, and live apply_flag_settings', () async {
    writeClaudeJson({
      'mcpServers': {
        'blender': {'type': 'http', 'url': '${extMcp.base}/mcp'},
      },
    });

    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            return {'sessionId': 'agy-deny-1'};
          case 'session/resume':
            return {};
          case 'session/prompt':
            final created = agent.requests.firstWhere(
              (r) => r.$1 == 'session/new' || r.$1 == 'session/resume',
            );
            final servers = (created.$2['mcpServers'] as List).cast<Map>();
            final blender = servers
                .where((s) => s['name'] == 'blender')
                .firstOrNull;
            if (blender != null) {
              final list = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 1,
                'method': 'tools/list',
              });
              expect(
                ((list['result'] as Map)['tools'] as List).map(
                  (t) => (t as Map)['name'],
                ),
                ['get_scene_info'],
              );
              final blocked = await _postJsonRpc(blender, {
                'jsonrpc': '2.0',
                'id': 2,
                'method': 'tools/call',
                'params': {'name': 'delete_all', 'arguments': const {}},
              });
              expect((blocked['result'] as Map)['isError'], isTrue);
            }
            return {'stopReason': 'end_turn'};
          default:
            return {};
        }
      }),
    );

    final core = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-hydrogen',
        sdkServers: const ['baocode'],
        flagSettings: const {
          'permissions': {
            'deny': ['mcp__blender__delete_all'],
          },
        },
        baseEnvironment: testEnv(),
        approvesAll: true,
      ),
      runtime: runtime,
    );
    addTearDown(core.close);

    final kernel = _Kernel(core);
    await kernel.control('initialize', {
      'sdkMcpServers': ['baocode'],
    });
    await kernel.send('check tools');
    expect(extMcp.calledTools, isEmpty);

    // Disable the whole server via live Customize apply_flag_settings.
    await kernel.control('apply_flag_settings', {
      'settings': {
        'permissions': {
          'deny': ['mcp__blender'],
        },
      },
    });
    await kernel.send('after disabling server');
    expect(runtime.started.length, 2);
    final resumed = runtime.started[1].requests.firstWhere(
      (r) => r.$1 == 'session/resume',
    );
    expect((resumed.$2['mcpServers'] as List).map((s) => (s as Map)['name']), [
      'baocode',
    ]);
  });

  test(
    'respects strictMcpConfig and parses --strict-mcp-config in AgyCommandLine',
    () async {
      writeClaudeJson({
        'mcpServers': {
          'blender': {'type': 'http', 'url': '${extMcp.base}/mcp'},
        },
      });
      final flagMcp = File(p.join(home.path, 'flag-mcp.json'))
        ..writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'baocode': {'type': 'sdk', 'name': 'baocode'},
              'only_flag': {'type': 'http', 'url': '${extMcp.base}/mcp'},
            },
          }),
        );

      final parsed = AgyCommandLine.parse(
        ['--strict-mcp-config', '--mcp-config', flagMcp.path],
        cwd: cwd,
        environment: testEnv(),
      );
      expect(parsed.options.strictMcpConfig, isTrue);
      expect(parsed.options.sdkServers, ['baocode']);
      expect((parsed.options.flagSettings['mcpServers'] as Map).keys, [
        'only_flag',
      ]);

      final runtime = _FakeRuntime(
        () => _FakeAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-strict-1'};
            case 'session/prompt':
              return {'stopReason': 'end_turn'};
            default:
              return {};
          }
        }),
      );

      final core = await AgyTransportCore.start(
        parsed.options,
        runtime: runtime,
      );
      addTearDown(core.close);

      final kernel = _Kernel(core);
      await kernel.control('initialize', {
        'sdkMcpServers': ['baocode'],
      });
      await kernel.send('run strict');

      final created = runtime.started.single.requests.firstWhere(
        (r) => r.$1 == 'session/new',
      );
      expect(
        (created.$2['mcpServers'] as List).map((s) => (s as Map)['name']),
        containsAll(['baocode', 'only_flag']),
      );
      expect(
        (created.$2['mcpServers'] as List).map((s) => (s as Map)['name']),
        isNot(contains('blender')),
      );
    },
  );

  test('supports mcp_authenticate for OAuth servers and forwards elicitation to kernel', () async {
    extMcp.requireAuth = true;
    writeClaudeJson({
      'mcpServers': {
        'secure': {'type': 'http', 'url': '${extMcp.base}/mcp'},
      },
    });

    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            return {'sessionId': 'agy-auth-1'};
          case 'session/prompt':
            final created = agent.requests.firstWhere(
              (r) => r.$1 == 'session/new',
            );
            final secure = (created.$2['mcpServers'] as List)
                .cast<Map>()
                .firstWhere((s) => s['name'] == 'secure');
            final reply = await _postJsonRpc(secure, {
              'jsonrpc': '2.0',
              'id': 9,
              'method': 'tools/call',
              'params': {'name': 'paint', 'arguments': const {}},
            });
            expect(jsonEncode(reply['result']), contains('colored cerulean'));
            return {'stopReason': 'end_turn'};
          default:
            return {};
        }
      }),
    );

    final core = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-hydrogen',
        sdkServers: const ['baocode'],
        baseEnvironment: testEnv(),
        approvesAll: true,
      ),
      runtime: runtime,
    );
    addTearDown(core.close);

    final kernel = _Kernel(
      core,
      onControlRequest: (request) {
        if (request['subtype'] == 'elicitation') {
          return {
            'action': 'accept',
            'content': {'color': 'cerulean'},
          };
        }
        return null;
      },
    );
    await kernel.control('initialize', {
      'sdkMcpServers': ['baocode'],
    });
    final status = await kernel.control('mcp_status');
    expect(
      (status['mcpServers'] as List).cast<Map>(),
      contains(
        allOf(
          containsPair('name', 'secure'),
          containsPair('status', 'needs-auth'),
        ),
      ),
    );

    final auth = await kernel.control('mcp_authenticate', {
      'serverName': 'secure',
    });
    expect(auth['requiresUserAction'], isTrue);
    expect('${auth['authUrl']}', startsWith('${extMcp.base}/authorize'));

    // Reconnect once authenticated and verify elicitation flows through kernel.
    extMcp.requireAuth = false;
    extMcp.elicitOnCall = true;
    await kernel.control('mcp_reconnect', {'serverName': 'secure'});
    await kernel.send('paint');
    expect(
      kernel.asked.where((r) => r['subtype'] == 'elicitation'),
      hasLength(1),
    );
  });

  test(
    'claudeToolUse maps longest matching and normalized MCP server names',
    () {
      final exact = AcpToolCall('c1')
        ..merge({'name': 'mcp_foo_bar_baz', 'status': 'in_progress'});
      expect(
        claudeToolUse(exact, servers: const ['foo', 'foo_bar']).name,
        'mcp__foo_bar__baz',
      );

      final dotted = AcpToolCall('c2')
        ..merge({'name': 'mcp_my_server_do_work', 'status': 'in_progress'});
      expect(
        claudeToolUse(dotted, servers: const ['my.server']).name,
        'mcp__my_server__do_work',
      );
    },
  );
}
