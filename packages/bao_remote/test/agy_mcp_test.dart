import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Minimal Streamable HTTP MCP test server (JSON-RPC over POST).
class _HttpMcpServer {
  _HttpMcpServer._(this._server);

  final HttpServer _server;
  int connectCount = 0;

  static Future<_HttpMcpServer> start({
    required String name,
    String? instructions,
    required List<Map<String, Object?>> tools,
    List<Map<String, Object?>> resources = const [],
    List<Map<String, Object?>> prompts = const [],
    Map<String, Object?> Function(String tool, Map<String, Object?> args)?
    onCall,
    Map<String, Object?> Function(String uri)? onReadResource,
    Map<String, Object?> Function(String name, Map<String, Object?> args)?
    onGetPrompt,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final wrapper = _HttpMcpServer._(server);
    server.listen((request) async {
      final response = request.response;
      try {
        if (request.method == 'DELETE') {
          response.statusCode = HttpStatus.ok;
          return;
        }
        if (request.method != 'POST') {
          response.statusCode = HttpStatus.methodNotAllowed;
          return;
        }
        final raw = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(raw) as Map<String, Object?>;
        final id = decoded['id'];
        final method = decoded['method'] as String?;
        final params =
            (decoded['params'] as Map?)?.cast<String, Object?>() ?? const {};
        if (id == null) {
          response.statusCode = HttpStatus.accepted;
          return;
        }
        final Map<String, Object?> result;
        switch (method) {
          case 'initialize':
            wrapper.connectCount++;
            result = {
              'protocolVersion': '2025-06-18',
              'capabilities': {
                'tools': <String, Object?>{},
                if (resources.isNotEmpty) 'resources': <String, Object?>{},
                if (prompts.isNotEmpty) 'prompts': <String, Object?>{},
              },
              'serverInfo': {'name': name, 'version': '2.1.0'},
              'instructions': ?instructions,
            };
          case 'tools/list':
            result = {'tools': tools};
          case 'tools/call':
            final tool = '${params['name'] ?? ''}';
            final args =
                (params['arguments'] as Map?)?.cast<String, Object?>() ??
                const {};
            result =
                onCall?.call(tool, args) ??
                {
                  'content': [
                    {
                      'type': 'text',
                      'text': 'called:$tool:${jsonEncode(args)}',
                    },
                  ],
                };
          case 'resources/list':
            result = {'resources': resources};
          case 'resources/read':
            final uri = '${params['uri'] ?? ''}';
            result =
                onReadResource?.call(uri) ??
                {
                  'contents': [
                    {'uri': uri, 'text': 'resource:$uri'},
                  ],
                };
          case 'prompts/list':
            result = {'prompts': prompts};
          case 'prompts/get':
            final prompt = '${params['name'] ?? ''}';
            final args =
                (params['arguments'] as Map?)?.cast<String, Object?>() ??
                const {};
            result =
                onGetPrompt?.call(prompt, args) ??
                {
                  'messages': [
                    {
                      'role': 'user',
                      'content': {
                        'type': 'text',
                        'text': 'prompt:$prompt:${jsonEncode(args)}',
                      },
                    },
                  ],
                };
          default:
            result = const {};
        }
        final bytes = utf8.encode(
          jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
        );
        response.headers
          ..contentType = ContentType.json
          ..contentLength = bytes.length;
        response.add(bytes);
      } finally {
        await response.close();
      }
    });
    return wrapper;
  }

  String get url => 'http://127.0.0.1:${_server.port}/mcp';

  Future<void> close() => _server.close(force: true);
}

/// Minimal legacy HTTP+SSE MCP server (unsupported natively by `agy`, bridged
/// cleanly behind BaoCode's local Streamable HTTP proxy).
class _SseMcpServer {
  _SseMcpServer._(this._server);

  final HttpServer _server;
  HttpResponse? _sse;

  static Future<_SseMcpServer> start({
    required String name,
    required List<Map<String, Object?>> tools,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final wrapper = _SseMcpServer._(server);
    server.listen((request) async {
      if (request.method == 'GET' && request.uri.path == '/sse') {
        final response = request.response;
        response.headers
          ..set(HttpHeaders.contentTypeHeader, 'text/event-stream')
          ..set(HttpHeaders.cacheControlHeader, 'no-cache');
        response.bufferOutput = false;
        wrapper._sse = response;
        response.write('event: endpoint\ndata: /messages\n\n');
        await response.flush();
        return;
      }
      final response = request.response;
      if (request.method == 'POST' && request.uri.path == '/messages') {
        final raw = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(raw) as Map<String, Object?>;
        final id = decoded['id'];
        final method = decoded['method'] as String?;
        final params =
            (decoded['params'] as Map?)?.cast<String, Object?>() ?? const {};
        response.statusCode = HttpStatus.accepted;
        await response.close();
        if (id == null) return;
        final Map<String, Object?> result;
        switch (method) {
          case 'initialize':
            result = {
              'protocolVersion': '2024-11-05',
              'capabilities': {'tools': <String, Object?>{}},
              'serverInfo': {'name': name, 'version': '1.0.0'},
            };
          case 'tools/list':
            result = {'tools': tools};
          case 'tools/call':
            result = {
              'content': [
                {'type': 'text', 'text': 'sse-result:${params['name']}'},
              ],
            };
          default:
            result = const {};
        }
        final sse = wrapper._sse;
        if (sse != null) {
          sse.write(
            'event: message\ndata: '
            '${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})}\n\n',
          );
          await sse.flush();
        }
        return;
      }
      response.statusCode = HttpStatus.notFound;
      await response.close();
    });
    return wrapper;
  }

  String get url => 'http://127.0.0.1:${_server.port}/sse';

  Future<void> close() async {
    try {
      await _sse?.close();
    } on Object {
      // Already closed.
    }
    await _server.close(force: true);
  }
}

Future<Map<String, Object?>> _postJsonRpc(
  Map<Object?, Object?> server,
  Map<String, Object?> body,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(Uri.parse(server['url']! as String));
    for (final header in server['headers'] as List? ?? const []) {
      if (header is Map) {
        request.headers.set('${header['name']}', '${header['value']}');
      }
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    return (jsonDecode(text) as Map).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

class _FakeAgent implements AcpTransport {
  _FakeAgent(this.onRequest);

  final Future<Object?> Function(_FakeAgent agent, String method, Map params)
  onRequest;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exit = Completer<AcpExit>();
  final Map<int, Completer<Object?>> _asked = {};
  int _next = 1000;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<AcpExit> get exited => _exit.future;

  @override
  void write(Map<String, Object?> message) {
    if (message['method'] case final String method) {
      final params = message['params'] as Map? ?? const {};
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
      return;
    }
    if (message['id'] case final int id) {
      _asked.remove(id)?.complete(message['result']);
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

  Future<Object?> ask(String method, Map<String, Object?> params) {
    final id = ++_next;
    final done = _asked[id] = Completer();
    _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return done.future;
  }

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

  @override
  Future<String?> version() async => '1.5.24';

  @override
  Future<AcpTransport> start(String cwd) async => agent();

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  void warm() {}

  @override
  Future<String> latestVersion() async => '1.5.24';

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

void main() {
  late Directory home;
  late String cwd;

  setUp(() {
    AgyTransportCore.resetCachedBriefs();
    AgyTransportCore.resetCachedCommands();
    home = Directory.systemTemp.createTempSync('agy-mcp-');
    cwd = p.join(home.path, 'project');
    Directory(cwd).createSync();
  });

  tearDown(() {
    home.deleteSync(recursive: true);
  });

  void writeJson(String path, Map<String, Object?> data) {
    final file = File(path)..parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(data));
  }

  test('bridges user HTTP + project SSE MCP servers over loopback HTTP, exposes status/toggle/reconnect/prompts, captures tool results, and enforces permissions.deny', () async {
    final userHttp = await _HttpMcpServer.start(
      name: 'my-server',
      instructions: 'Use echo for echoing.',
      tools: const [
        {
          'name': 'echo',
          'description': 'Echo input',
          'inputSchema': {'type': 'object'},
        },
        {
          'name': 'secret',
          'description': 'Restricted tool',
          'inputSchema': {'type': 'object'},
        },
      ],
      resources: const [
        {'uri': 'mem://doc', 'name': 'doc'},
      ],
      prompts: const [
        {
          'name': 'summarize',
          'description': 'Summarize a topic',
          'arguments': [
            {'name': 'topic'},
          ],
        },
      ],
    );
    addTearDown(userHttp.close);

    final projectSse = await _SseMcpServer.start(
      name: 'legacy-sse',
      tools: const [
        {
          'name': 'ping',
          'description': 'Ping SSE',
          'inputSchema': {'type': 'object'},
        },
      ],
    );
    addTearDown(projectSse.close);

    final blockedHttp = await _HttpMcpServer.start(
      name: 'blocked',
      tools: const [
        {
          'name': 'nope',
          'description': 'Never offered',
          'inputSchema': {'type': 'object'},
        },
      ],
    );
    addTearDown(blockedHttp.close);

    // User config in ~/.claude.json (Streamable HTTP + blocked server).
    writeJson(p.join(home.path, '.claude.json'), {
      'mcpServers': {
        'my-server': {'type': 'http', 'url': userHttp.url},
        'blocked': {'type': 'http', 'url': blockedHttp.url},
      },
    });
    // Project config in <cwd>/.mcp.json (legacy SSE server).
    writeJson(p.join(cwd, '.mcp.json'), {
      'mcpServers': {
        'legacy-sse': {'type': 'sse', 'url': projectSse.url},
      },
    });

    final sessionMcpSnapshots = <List<Map<String, Object?>>>[];
    final receivedPrompts = <List<Map<String, Object?>>>[];
    var sessionCount = 0;

    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new' || 'session/resume':
            sessionCount++;
            final servers = [
              for (final raw in params['mcpServers'] as List? ?? const [])
                (raw as Map).cast<String, Object?>(),
            ];
            sessionMcpSnapshots.add(servers);
            return {'sessionId': 'agy-mcp-sess'};
          case 'session/set_config_option':
            return {};
          case 'session/prompt':
            final session = params['sessionId'] as String;
            final prompt = [
              for (final block in params['prompt'] as List)
                (block as Map).cast<String, Object?>(),
            ];
            receivedPrompts.add(prompt);
            final text = '${prompt.last['text'] ?? ''}';

            if (text == 'call tools') {
              final servers = sessionMcpSnapshots.last;
              final myServer = servers.firstWhere(
                (s) => s['name'] == 'my-server',
              );
              final sseServer = servers.firstWhere(
                (s) => s['name'] == 'legacy-sse',
              );

              // 1. Handshake & filtered tools/list (secret is denied).
              final init = await _postJsonRpc(myServer, {
                'jsonrpc': '2.0',
                'id': 1,
                'method': 'initialize',
                'params': {'protocolVersion': '2025-06-18'},
              });
              expect(
                (init['result'] as Map)['instructions'],
                'Use echo for echoing.',
              );
              final list = await _postJsonRpc(myServer, {
                'jsonrpc': '2.0',
                'id': 2,
                'method': 'tools/list',
                'params': const {},
              });
              final toolNames = [
                for (final t in (list['result'] as Map)['tools'] as List)
                  (t as Map)['name'],
              ];
              expect(toolNames, ['echo']);

              // 2. Calling denied tool is rejected by proxy AND by _allows.
              final deniedCall = await _postJsonRpc(myServer, {
                'jsonrpc': '2.0',
                'id': 3,
                'method': 'tools/call',
                'params': {'name': 'secret', 'arguments': const {}},
              });
              expect((deniedCall['result'] as Map)['isError'], isTrue);

              // 3. Allowed tool call via proxy captures result for UI.
              agent.say(session, {
                'sessionUpdate': 'tool_call',
                'toolCallId': 'call_echo',
                'name': 'mcp_my_server_echo',
                'kind': 'other',
                'status': 'in_progress',
                'rawInput': {'msg': 'hello'},
              });
              final echoRes = await _postJsonRpc(myServer, {
                'jsonrpc': '2.0',
                'id': 4,
                'method': 'tools/call',
                'params': {
                  '_meta': {'antigravity.google/conversation_id': session},
                  'name': 'echo',
                  'arguments': {'msg': 'hello'},
                },
              });
              expect(
                (((echoRes['result'] as Map)['content'] as List).single
                    as Map)['text'],
                contains('called:echo'),
              );
              agent.say(session, {
                'sessionUpdate': 'tool_call_update',
                'toolCallId': 'call_echo',
                'status': 'completed',
              });

              // 4. Legacy SSE server works transparently through HTTP proxy.
              final sseCall = await _postJsonRpc(sseServer, {
                'jsonrpc': '2.0',
                'id': 5,
                'method': 'tools/call',
                'params': {'name': 'ping', 'arguments': const {}},
              });
              expect(
                (((sseCall['result'] as Map)['content'] as List).single
                    as Map)['text'],
                'sse-result:ping',
              );

              // 5. Resource read through proxy works.
              final resRead = await _postJsonRpc(myServer, {
                'jsonrpc': '2.0',
                'id': 6,
                'method': 'resources/read',
                'params': {'uri': 'mem://doc'},
              });
              expect(
                (((resRead['result'] as Map)['contents'] as List).single
                    as Map)['text'],
                'resource:mem://doc',
              );
            }

            agent.say(session, {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'ok'},
            });
            return {'stopReason': 'end_turn'};
        }
        return {};
      }),
    );

    final transport = await AgyTransportCore.start(
      AgyLaunchOptions(
        cwd: cwd,
        model: 'gemini-4-neon',
        flagSettings: const {
          'permissions': {
            'deny': ['mcp__blocked', 'mcp__my-server__secret'],
          },
        },
        baseEnvironment: {
          'HOME': home.path,
          'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
        },
      ),
      runtime: runtime,
    );

    final seen = <Map<String, Object?>>[];
    var resultCount = 0;
    transport.messages.listen((m) {
      seen.add(m);
      if (m['type'] == 'result') resultCount++;
    });

    Future<Map<String, Object?>> control(
      String id,
      Map<String, Object?> request,
    ) async {
      transport.write({
        'type': 'control_request',
        'request_id': id,
        'request': request,
      });
      while (!seen.any(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == id,
      )) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return seen.lastWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == id,
      );
    }

    Future<void> sendText(String text, {required String uuid}) async {
      final target = resultCount + 1;
      transport.write({
        'type': 'user',
        'uuid': uuid,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      });
      while (resultCount < target) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await control('init-mcp', {'subtype': 'initialize'});

    // 1. mcp_status returns real status: my-server & legacy-sse connected,
    //    blocked server stays disabled (never connected).
    final statusResp = await control('status-1', {'subtype': 'mcp_status'});
    final statusServers =
        (((statusResp['response'] as Map)['response'] as Map)['mcpServers']
                as List)
            .cast<Map>();
    final byName = {for (final s in statusServers) s['name']: s};
    expect(byName['my-server']!['status'], 'connected');
    expect(byName['my-server']!['scope'], 'user');
    expect(byName['legacy-sse']!['status'], 'connected');
    expect(byName['legacy-sse']!['scope'], 'project');
    expect(byName['blocked']!['status'], 'disabled');
    expect(blockedHttp.connectCount, 0);

    // 2. MCP prompt appears in commands_changed once connected.
    final cmdEvents = seen
        .where(
          (m) => m['type'] == 'system' && m['subtype'] == 'commands_changed',
        )
        .toList();
    expect(cmdEvents, isNotEmpty);
    final latestCmds = (cmdEvents.last['commands'] as List).cast<Map>();
    final promptCmd = latestCmds.firstWhere(
      (c) => c['name'] == 'mcp__my-server__summarize',
    );
    expect(promptCmd['argumentHint'], '<topic>');

    // 3. First turn exposes my-server and legacy-sse (not blocked), exercises
    //    tools/list filtering, tools/call result capture, SSE bridge, and deny.
    await sendText('call tools', uuid: 'u-1');
    expect(
      sessionMcpSnapshots.single.map((s) => s['name']),
      unorderedEquals(['my-server', 'legacy-sse']),
    );

    // Captured MCP tool result appears in emitted tool_result message with
    // normalized Claude tool name `mcp__my-server__echo`.
    final echoToolUse = seen.firstWhere(
      (m) =>
          m['type'] == 'assistant' &&
          jsonEncode(m['message']).contains('mcp__my-server__echo'),
    );
    expect(echoToolUse, isNotNull);
    final echoToolResult = seen.firstWhere(
      (m) =>
          m['type'] == 'user' &&
          jsonEncode(m['message']).contains('called:echo'),
    );
    expect(echoToolResult, isNotNull);

    // 4. Slash command `/mcp__my-server__summarize acp` expands via prompts/get.
    await sendText('/mcp__my-server__summarize acp', uuid: 'u-prompt');
    final expandedPrompt = receivedPrompts.last.single['text']! as String;
    expect(
      expandedPrompt,
      contains('<command-name>/mcp__my-server__summarize</command-name>'),
    );
    expect(expandedPrompt, contains('prompt:summarize:{"topic":"acp"}'));

    // 5. mcp_toggle disables legacy-sse and refreshes session/resume mcpServers.
    await control('toggle-off', {
      'subtype': 'mcp_toggle',
      'serverName': 'legacy-sse',
      'enabled': false,
    });
    await sendText('after toggle off', uuid: 'u-2');
    expect(sessionCount, 2);
    expect(sessionMcpSnapshots.last.map((s) => s['name']), ['my-server']);

    // 6. apply_flag_settings un-denies `blocked` -> connects it and next turn
    //    resumes with `blocked` included!
    await control('enable-blocked', {
      'subtype': 'apply_flag_settings',
      'settings': {
        'permissions': {'deny': const <String>[]},
      },
    });
    expect(blockedHttp.connectCount, 1);
    await sendText('after enable blocked', uuid: 'u-3');
    expect(sessionCount, 3);
    expect(
      sessionMcpSnapshots.last.map((s) => s['name']),
      unorderedEquals(['my-server', 'blocked']),
    );

    // 7. mcp_reconnect reconnects my-server cleanly.
    final beforeReconnect = userHttp.connectCount;
    await control('reconnect-1', {
      'subtype': 'mcp_reconnect',
      'serverName': 'my-server',
    });
    expect(userHttp.connectCount, greaterThan(beforeReconnect));

    transport.close();
  });

  test(
    'strictMcpConfig / ownPrompt skips user and project MCP servers',
    () async {
      final userHttp = await _HttpMcpServer.start(
        name: 'user-srv',
        tools: const [
          {
            'name': 'ping',
            'description': 'Ping',
            'inputSchema': {'type': 'object'},
          },
        ],
      );
      addTearDown(userHttp.close);

      writeJson(p.join(home.path, '.claude.json'), {
        'mcpServers': {
          'user-srv': {'type': 'http', 'url': userHttp.url},
        },
      });

      final snapshots = <List>[];
      final runtime = _FakeRuntime(
        () => _FakeAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              snapshots.add(params['mcpServers'] as List? ?? const []);
              return {'sessionId': 'agy-bot-sess'};
            case 'session/set_config_option':
              return {};
            case 'session/prompt':
              agent.say(params['sessionId'] as String, {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': 'hi'},
              });
              return {'stopReason': 'end_turn'};
          }
          return {};
        }),
      );

      final transport = await AgyTransportCore.start(
        AgyLaunchOptions(
          cwd: cwd,
          model: 'gemini-4-neon',
          ownPrompt: true,
          strictMcpConfig: true,
          baseEnvironment: {
            'HOME': home.path,
            'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
          },
        ),
        runtime: runtime,
      );

      var done = false;
      transport.messages.listen((m) {
        if (m['type'] == 'result') done = true;
      });
      transport.write({
        'type': 'user',
        'uuid': 'u-bot',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      });
      while (!done) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(snapshots.single, isEmpty);
      expect(userHttp.connectCount, 0);
      transport.close();
    },
  );
}
