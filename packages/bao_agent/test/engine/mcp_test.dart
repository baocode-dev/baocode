import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/mcp/jsonrpc.dart';
import 'package:bao_agent/src/mcp/mcp_manager.dart';
import 'package:bao_agent/src/mcp/transports.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

/// An MCP server over HTTP that wants its users signed in (OAuth with
/// PKCE), asks them things while it works, and changes its tools; and one
/// over the older HTTP+SSE transport.
class _Servers {
  _Servers._(this._http);

  static Future<_Servers> start() async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final servers = _Servers._(http);
    http.listen(servers._handle);
    return servers;
  }

  final HttpServer _http;
  String get base => 'http://127.0.0.1:${_http.port}';

  /// The tokens it takes, as it gave them.
  final Set<String> tokens = {};

  /// Each token a request to `/mcp` came with.
  final List<String?> seen = [];
  String? challenge;
  bool added = false;
  final Map<String, Completer<Map<String, Object?>>> _answers = {};
  HttpResponse? _sse;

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
          'scopes_supported': ['mcp'],
        });
      case ('GET', '/.well-known/oauth-authorization-server'):
        return json({
          'issuer': base,
          'authorization_endpoint': '$base/authorize',
          'token_endpoint': '$base/token',
          'registration_endpoint': '$base/register',
        });
      case ('POST', '/register'):
        final body = jsonDecode(await utf8.decodeStream(request)) as Map;
        expect(body['redirect_uris'], isNotEmpty);
        return json({'client_id': 'client-1'});
      case ('POST', '/token'):
        final form = Uri.splitQueryString(await utf8.decodeStream(request));
        if (form['grant_type'] == 'authorization_code') {
          final digest = base64Url
              .encode(
                sha256.convert(ascii.encode(form['code_verifier']!)).bytes,
              )
              .replaceAll('=', '');
          if (form['code'] != 'good-code' || digest != challenge) {
            return json({'error': 'invalid_grant'}, status: 400);
          }
          tokens.add('at1');
          return json({
            'access_token': 'at1',
            'refresh_token': 'rt1',
            'expires_in': 1,
          });
        }
        if (form['refresh_token'] == 'rt1') {
          tokens.add('at2');
          return json({'access_token': 'at2', 'expires_in': 3600});
        }
        return json({'error': 'invalid_grant'}, status: 400);
      case ('POST', '/gateway'):
        final body = await utf8.decodeStream(request);
        final message = jsonDecode(body) as Map;
        final method = message['method'];
        if (method == 'notifications/initialized') {
          response.statusCode = 202;
          return response.close();
        }
        // The gateway answers initialize locally, but cannot forward a
        // chunked POST to its backend. Lengths must count UTF-8 bytes.
        if (method != 'initialize' &&
            request.contentLength != utf8.encode(body).length) {
          return json('cannot forward chunked request', status: 500);
        }
        final id = message['id'];
        if (method == 'tools/list' && request.uri.query == 'auth') {
          return json('sign in', status: HttpStatus.unauthorized);
        }
        if (method == 'tools/list' && request.uri.query == 'fail') {
          return json({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32603, 'message': 'private server details'},
          });
        }
        final result = switch (method) {
          'initialize' => {
            'capabilities': {'tools': {}},
          },
          'tools/list' => {
            'tools': [
              if (request.uri.query != 'empty')
                {
                  'name': 'echo',
                  'inputSchema': {'type': 'object'},
                },
            ],
          },
          'tools/call' => {
            'content': [
              {'type': 'text', 'text': message['params']['arguments']['say']},
            ],
          },
          _ => throw StateError('$method'),
        };
        return json({'jsonrpc': '2.0', 'id': id, 'result': result});
      case ('POST', '/mcp'):
        return _mcp(request);
      case ('DELETE', '/mcp'):
        response.statusCode = 200;
        return response.close();
      case ('GET', '/sse'):
        response.headers.contentType = ContentType('text', 'event-stream');
        response.bufferOutput = false;
        response.write('event: endpoint\ndata: /messages?session=1\n\n');
        await response.flush();
        _sse = response;
        return;
      case ('POST', '/messages'):
        final message = jsonDecode(await utf8.decodeStream(request)) as Map;
        response.statusCode = 202;
        await response.close();
        final id = message['id'];
        if (id == null || message['method'] == null) return;
        final result = switch (message['method']) {
          'initialize' => {
            'protocolVersion': '2024-11-05',
            'capabilities': {'tools': {}},
            'serverInfo': {'name': 'old', 'version': '1'},
          },
          'tools/list' => {
            'tools': [
              {
                'name': 'echo',
                'description': 'Echoes',
                'inputSchema': {'type': 'object'},
              },
            ],
          },
          'tools/call' => {
            'content': [
              {
                'type': 'text',
                'text':
                    'echo ${jsonEncode((message['params'] as Map)['arguments'])}',
              },
            ],
          },
          _ => <String, Object?>{},
        };
        _sse?.write(
          'event: message\ndata: ${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})}\n\n',
        );
        await _sse?.flush();
        return;
    }
    response.statusCode = 404;
    await response.close();
  }

  Future<void> _mcp(HttpRequest request) async {
    final response = request.response;
    final auth = request.headers.value('authorization');
    final token = auth?.replaceFirst('Bearer ', '');
    seen.add(token);
    if (token == null || !tokens.contains(token)) {
      await utf8.decodeStream(request);
      response.statusCode = 401;
      response.headers.set(
        'www-authenticate',
        'Bearer resource_metadata="$base/.well-known/oauth-protected-resource/mcp"',
      );
      return response.close();
    }
    final message = (jsonDecode(await utf8.decodeStream(request)) as Map)
        .cast<String, Object?>();
    final id = message['id'];
    final method = message['method'];
    if (method == null) {
      // An answer to one of its own requests.
      _answers
          .remove('$id')
          ?.complete((message['result'] as Map? ?? {}).cast());
      response.statusCode = 202;
      return response.close();
    }
    if (id == null) {
      response.statusCode = 202;
      return response.close();
    }
    response.headers.set('mcp-session-id', 'session-1');
    Future<void> json(Object result) async {
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
      );
      await response.close();
    }

    switch (method) {
      case 'initialize':
        return json({
          'protocolVersion': '2025-06-18',
          'capabilities': {
            'tools': {'listChanged': true},
          },
          'serverInfo': {'name': 'secure', 'version': '1'},
        });
      case 'tools/list':
        return json({
          'tools': [
            {
              'name': 'ask',
              'description': 'Asks the user',
              'inputSchema': {'type': 'object'},
            },
            if (added)
              {
                'name': 'added',
                'description': 'New',
                'inputSchema': {'type': 'object'},
              },
          ],
        });
      case 'tools/call':
        // Its answer as an event stream, the server's own requests first.
        response.headers.contentType = ContentType('text', 'event-stream');
        response.bufferOutput = false;
        Future<Map<String, Object?>> ask(
          String key,
          String method,
          Map<String, Object?> params,
        ) async {
          final answer = _answers[key] = Completer();
          response.write(
            'data: ${jsonEncode({'jsonrpc': '2.0', 'id': key, 'method': method, 'params': params})}\n\n',
          );
          await response.flush();
          return answer.future;
        }

        final roots = await ask('s1', 'roots/list', {});
        final name = await ask('s2', 'elicitation/create', {
          'message': 'Your name?',
          'requestedSchema': {
            'type': 'object',
            'properties': {
              'name': {'type': 'string'},
            },
          },
        });
        added = true;
        response.write(
          'data: ${jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/tools/list_changed'})}\n\n',
        );
        response.write(
          'data: ${jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'content': [
                {'type': 'text', 'text': 'Hello ${(name['content'] as Map)['name']}; ${(roots['roots'] as List).length} root'},
              ],
            },
          })}\n\n',
        );
        return response.close();
    }
    return json({});
  }
}

void main() {
  late Harness h;
  late _Servers servers;

  setUp(() async => servers = await _Servers.start());
  tearDown(() async {
    await h.dispose();
    await servers.close();
  });

  Future<Map<String, Object?>> statusOf(String name) async {
    final status = await h.request('mcp_status');
    return (status['mcpServers'] as List)
        .cast<Map>()
        .firstWhere((s) => s['name'] == name)
        .cast();
  }

  test('signed in with OAuth, then a call that asks the user', () async {
    h = await Harness.start(
      flagSettings: {
        'mcpServers': {
          'secure': {'type': 'http', 'url': '${servers.base}/mcp'},
        },
      },
    );
    expect((await statusOf('secure'))['status'], 'needs-auth');
    final auth = await h.request('mcp_authenticate', {'serverName': 'secure'});
    final url = Uri.parse('${auth['authUrl']}');
    expect(url.path, '/authorize');
    expect(url.queryParameters, containsPair('client_id', 'client-1'));
    expect(url.queryParameters, containsPair('code_challenge_method', 'S256'));
    expect(url.queryParameters, containsPair('scope', 'mcp'));
    servers.challenge = url.queryParameters['code_challenge'];
    // The browser comes back with the code.
    final callback = Uri.parse(url.queryParameters['redirect_uri']!).replace(
      queryParameters: {
        'code': 'good-code',
        'state': url.queryParameters['state'],
      },
    );
    final client = HttpClient();
    final page = await (await client.getUrl(callback)).close();
    expect(await utf8.decodeStream(page), contains('Signed in to secure'));
    client.close();
    for (
      var i = 0;
      i < 100 && (await statusOf('secure'))['status'] != 'connected';
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect((await statusOf('secure'))['status'], 'connected');
    // Its first token had expired: refreshed before it was used.
    expect(servers.seen.whereType<String>(), everyElement('at2'));

    final elicited = <Map<String, Object?>>[];
    h.onRequest = (request) async {
      if (request['subtype'] != 'elicitation') return const {};
      elicited.add(request);
      return {
        'action': 'accept',
        'content': {'name': 'Ada'},
      };
    };
    h.model.script.addAll([
      Reply.tool('mcp__secure__ask', {}),
      Reply.text('ok'),
    ]);
    await h.turn('ask');
    expect(
      jsonEncode(h.toolResults.single['content']),
      contains('Hello Ada; 1 root'),
    );
    expect(
      elicited.single,
      allOf(
        containsPair('mcp_server_name', 'secure'),
        containsPair('message', 'Your name?'),
      ),
    );
    // It said its tools changed: the next turn has the new one.
    for (var i = 0; i < 50 && !servers.added; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    h.model.script.add(Reply.text('ok'));
    await h.turn('again');
    final tools = [
      for (final t in h.model.turns.last.body['tools'] as List)
        (t as Map)['name'],
    ];
    expect(tools, contains('mcp__secure__added'));
  });

  test('a gateway can forward discovery and UTF-8 tool calls', () async {
    h = await Harness.start(
      flagSettings: {
        'mcpServers': {
          'gateway': {'type': 'http', 'url': '${servers.base}/gateway'},
        },
      },
    );
    final status = await statusOf('gateway');
    expect(status['tools'], [containsPair('name', 'echo')]);
    h.model.script.addAll([
      Reply.tool('mcp__gateway__echo', {'say': '你好'}),
      Reply.text('ok'),
    ]);
    await h.turn('echo');
    expect(
      h.model.turns.first.body['tools'],
      contains(containsPair('name', 'mcp__gateway__echo')),
    );
    expect(jsonEncode(h.toolResults.single['content']), contains('你好'));
    await h.turn('/mcp reconnect gateway');
    expect(h.lastResult['result'], 'gateway: connected (1 tool)');
  });

  test(
    'tools/list errors are not reported as a successful empty list',
    () async {
      h = await Harness.start(
        flagSettings: {
          'mcpServers': {
            for (final mode in ['fail', 'auth', 'empty'])
              mode: {'type': 'http', 'url': '${servers.base}/gateway?$mode'},
          },
        },
      );
      expect((await statusOf('auth'))['status'], 'needs-auth');
      final failed = await statusOf('fail');
      expect(failed['status'], 'connected');
      expect(failed['error'], contains('tools/list'));
      expect(failed['error'], contains('-32603'));
      expect(failed['error'], isNot(contains('private server details')));
      final empty = await statusOf('empty');
      expect(empty['status'], 'connected');
      expect(empty['tools'], isEmpty);
      expect(empty['error'], isNull);
      await h.turn('/mcp');
      final report = h.lastResult['result'];
      expect(
        report,
        contains('fail: connected, tools/list failed (code -32603)'),
      );
      expect(report, contains('empty: connected (0 tools)'));
      expect(report, isNot(contains('private server details')));
    },
  );

  test('the older HTTP+SSE transport', () async {
    h = await Harness.start(
      flagSettings: {
        'mcpServers': {
          'old': {'type': 'sse', 'url': '${servers.base}/sse'},
        },
      },
    );
    h.model.script.addAll([
      Reply.tool('mcp__old__echo', {'say': 'hi'}),
      Reply.text('ok'),
    ]);
    await h.turn('echo');
    expect(
      jsonEncode(h.toolResults.single['content']),
      contains('echo {\\"say\\":\\"hi\\"}'),
    );
  });

  test('a server that cannot start is failed, with why', () async {
    h = await Harness.start(
      flagSettings: {
        'mcpServers': {
          'broken': {'command': '/no/such/program'},
          'nothing': {'type': 'http', 'url': 'http://127.0.0.1:1/mcp'},
        },
      },
    );
    final broken = await statusOf('broken');
    expect(broken['status'], 'failed');
    expect((await statusOf('nothing'))['status'], 'failed');
    expect(
      () => h.request('mcp_toggle', {'serverName': 'none', 'enabled': false}),
      throwsStateError,
    );
  });

  group('JsonRpcPeer', () {
    test(
      'requests answered, failed, timed out, cancelled; requests answered',
      () async {
        h = await Harness.start();
        late JsonRpcPeer other;
        final peer = JsonRpcPeer(
          (m) async => scheduleMicrotask(() => other.receive(m)),
        );
        final notes = <String>[];
        other = JsonRpcPeer(
          (m) async => scheduleMicrotask(() => peer.receive(m)),
          onRequest: (method, params) async {
            switch (method) {
              case 'add':
                return {'sum': (params['a'] as int) + (params['b'] as int)};
              case 'fail':
                throw const JsonRpcError('no', code: 7);
              case 'slow':
                await Future<void>.delayed(const Duration(seconds: 5));
                return {};
            }
            throw StateError('boom');
          },
          onNotification: (method, _) => notes.add(method),
        );
        expect(await peer.request('add', {'a': 2, 'b': 3}), {'sum': 5});
        await expectLater(
          peer.request('fail'),
          throwsA(isA<JsonRpcError>().having((e) => e.code, 'code', 7)),
        );
        await expectLater(peer.request('other'), throwsA(isA<JsonRpcError>()));
        await expectLater(
          peer.request('slow', null, const Duration(milliseconds: 50)),
          throwsA(
            isA<JsonRpcTimeout>().having(
              (e) => e.message,
              'message',
              contains('timed out'),
            ),
          ),
        );
        final cancel = CancelToken();
        final pending = peer.request('slow', null, null, cancel);
        cancel.cancel('stop');
        await expectLater(pending, throwsA(isA<Cancelled>()));
        await Future<void>.delayed(Duration.zero);
        expect(notes, contains('notifications/cancelled'));
        peer.close('done');
        await expectLater(peer.request('add'), throwsA(isA<JsonRpcError>()));
        expect(peer.closed, isTrue);
        expect('${const JsonRpcError('x', code: 401)}', 'x (code 401)');
        expect(const JsonRpcError('x', code: 401).unauthorized, isTrue);
      },
    );
  });

  group('MCP shutdown race hardening', () {
    test('McpManager.close() rejects new starts and immediately kills a '
        'StdioTransport whose Process.start resolves after close', () async {
      h = await Harness.start();
      final spawnGate = Completer<Process>();
      var terminatedHandle = 0;
      var closedHandle = 0;
      late StdioTransport createdTransport;

      final manager = McpManager(
        h.engine.session,
        transportFactory: (server) {
          createdTransport = StdioTransport(
            command: 'fake-mcp',
            startProcess: (
              _,
              _, {
              String? workingDirectory,
              Map<String, String>? environment,
              bool includeParentEnvironment = true,
              bool runInShell = false,
            }) => spawnGate.future,
            attachChildJob: (childPid) => WindowsChildJob.forTest(
              rootPid: childPid,
              handle: 77,
              terminateHandle: (handle) {
                terminatedHandle = handle;
                return true;
              },
              closeHandle: (handle) {
                closedHandle = handle;
              },
            ),
          );
          return createdTransport;
        },
      );

      final server = McpServer(
        name: 'slow-stdio',
        scope: 'user',
        config: const {'command': 'fake-mcp'},
      );
      manager.servers[server.name] = server;

      final connectFuture = manager.connect(server);
      await Future<void>.delayed(Duration.zero);

      // Close manager BEFORE Process.start resolves.
      final closeFuture = manager.close();
      expect(manager.isClosed, isTrue);

      // Start a real short-lived process only after close was called so
      // StdioTransport.start() exercises its post-await `_closed` reap path.
      final process = Platform.isWindows
          ? await Process.start('cmd', ['/c', 'ping -n 30 127.0.0.1 >nul'])
          : await Process.start('sleep', ['30']);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      spawnGate.complete(process);

      await Future.wait([connectFuture, closeFuture]);

      expect(terminatedHandle, 77);
      expect(closedHandle, 77);
      expect(
        await process.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
      expect(server.transport, isNull);
      expect(server.connected, isFalse);

      // Subsequent connect/start calls on a closed manager must be no-ops.
      var factoryCallsAfterClose = 0;
      final closedManager = McpManager(
        h.engine.session,
        transportFactory: (_) {
          factoryCallsAfterClose++;
          return createdTransport;
        },
      );
      await closedManager.close();
      await closedManager.start();
      await closedManager.connect(
        McpServer(name: 'late', scope: 'user', config: const {'command': 'x'}),
      );
      expect(factoryCallsAfterClose, 0);
    });

    test('AgentEngine.close() starts session.mcp.close() immediately without '
        'waiting for a slow sessionEnd hook', () async {
      final slowHookCmd = Platform.isWindows
          ? 'ping -n 10 127.0.0.1 >nul'
          : 'sleep 10';
      h = await Harness.start(
        settings: {
          'hooks': {
            'SessionEnd': [
              {
                'hooks': [
                  {'type': 'command', 'command': slowHookCmd, 'timeout': 2},
                ],
              },
            ],
          },
        },
      );
      // Let engine startup settle so SessionEnd hook is registered.
      await h.turn('hi');

      final closeFuture = h.engine.close();
      // MCP manager must be marked closed synchronously/immediately before
      // the slow SessionEnd hook finishes.
      expect(h.engine.session.mcp.isClosed, isTrue);
      await closeFuture;
    });
  });
}
