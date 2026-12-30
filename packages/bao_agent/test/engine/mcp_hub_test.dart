import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/mcp/transports.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

class _FakeMcpTransport extends McpTransport {
  _FakeMcpTransport(this.onMessage, {this.onClose});

  final FutureOr<Map<String, Object?>?> Function(
    _FakeMcpTransport self,
    Map<String, Object?> message,
  )
  onMessage;
  final void Function(_FakeMcpTransport self)? onClose;

  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  bool started = false;
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void push(Map<String, Object?> msg) {
    if (!_messages.isClosed) _messages.add(msg);
  }

  void crash() {
    closed = true;
    if (!_messages.isClosed) unawaited(_messages.close());
  }

  @override
  Future<void> start() async {
    started = true;
  }

  @override
  Future<void> send(Map<String, Object?> message) async {
    if (closed) throw StateError('transport closed');
    final reply = await onMessage(this, message);
    if (reply != null && !_messages.isClosed) {
      scheduleMicrotask(() {
        if (!_messages.isClosed) _messages.add(reply);
      });
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    onClose?.call(this);
    if (!_messages.isClosed) await _messages.close();
  }
}

void main() {
  group('McpSchemaCache', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('mcp_schema_cache_');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('persists across reloads, honors TTL with injected clock, recovers '
        'from corrupt JSON, and never writes secrets', () {
      var now = DateTime.utc(2026, 12, 30, 12, 0);
      final cacheFile = p.join(temp.path, 'cache', 'mcp-schema-cache.json');
      final cache = McpSchemaCache(
        filePath: cacheFile,
        ttl: const Duration(hours: 1),
        now: () => now,
      );
      cache.put(
        McpCachedSchema(
          fingerprint: 'fp-1',
          cachedAt: now,
          initResult: const {
            'protocolVersion': mcpProtocolVersion,
            'serverInfo': {'name': 'demo', 'version': '1.0'},
            'capabilities': {'tools': {}},
          },
          tools: const [
            {
              'name': 'ping',
              'description': 'Ping tool',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
      );
      expect(File(cacheFile).existsSync(), isTrue);
      final rawDisk = File(cacheFile).readAsStringSync();
      expect(rawDisk, contains('fp-1'));
      expect(rawDisk, isNot(contains('Authorization')));

      // Reload from disk within TTL.
      final reloaded = McpSchemaCache(
        filePath: cacheFile,
        ttl: const Duration(hours: 1),
        now: () => now.add(const Duration(minutes: 30)),
      );
      final hit = reloaded.get('fp-1');
      expect(hit, isNotNull);
      expect(hit!.tools.single['name'], 'ping');

      // Advance clock past TTL -> cache miss and evicted.
      now = now.add(const Duration(hours: 2));
      expect(cache.get('fp-1'), isNull);
      expect(cache.length, 0);

      // Corrupt JSON recovers cleanly without throwing.
      File(cacheFile).writeAsStringSync('{not valid json!!!');
      final recovered = McpSchemaCache(filePath: cacheFile, now: () => now);
      expect(recovered.length, 0);
    });
  });

  group('McpPool classification & lifecycle', () {
    test('classifies global, project/relative, and isolated servers and '
        'ignores volatile session env vars in fingerprint', () {
      final userSrv = McpServer(
        name: 'vibe',
        scope: 'user',
        config: const {
          'command': 'npx',
          'args': ['-y', '@mastergo/vibe-mcp'],
          'env': {'API_TOKEN': r'${USER_TOKEN}'},
        },
      );
      final k1 = McpPool.classifyKey(
        userSrv,
        environment: const {'USER_TOKEN': 'tok-1'},
        commandEnvironment: const {
          'PATH': '/usr/bin',
          'BAOCODE_SESSION_ID': 'sess-a',
        },
        cwd: '/repo-a',
        sessionKey: 's1',
      );
      final k2 = McpPool.classifyKey(
        userSrv,
        environment: const {'USER_TOKEN': 'tok-1'},
        commandEnvironment: const {
          'PATH': '/usr/bin',
          'BAOCODE_SESSION_ID': 'sess-b',
        },
        cwd: '/repo-b',
        sessionKey: 's2',
      );
      expect(k1.scope, McpPoolScope.global);
      expect(k1, k2);

      // Changing env token or args changes fingerprint.
      final kChanged = McpPool.classifyKey(
        userSrv,
        environment: const {'USER_TOKEN': 'tok-2'},
        commandEnvironment: const {'PATH': '/usr/bin'},
        cwd: '/repo-a',
        sessionKey: 's1',
      );
      expect(kChanged.fingerprint, isNot(k1.fingerprint));

      // Project scope isolates by normalized cwd.
      final projSrv = McpServer(
        name: 'local-db',
        scope: 'project',
        config: const {
          'command': 'node',
          'args': ['server.js'],
        },
      );
      final pA1 = McpPool.classifyKey(
        projSrv,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-a',
        sessionKey: 's1',
      );
      final pA2 = McpPool.classifyKey(
        projSrv,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-a/sub/..',
        sessionKey: 's2',
      );
      final pB = McpPool.classifyKey(
        projSrv,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-b',
        sessionKey: 's3',
      );
      expect(pA1.scope, McpPoolScope.project);
      expect(pA1, pA2);
      expect(pA1, isNot(pB));

      // User server with `${workspaceFolder}` or `./` relative path is project-scoped.
      final relSrv = McpServer(
        name: 'rel',
        scope: 'user',
        config: const {
          'command': 'node',
          'args': ['./tools/mcp.js'],
        },
      );
      final wsSrv = McpServer(
        name: 'ws',
        scope: 'user',
        config: const {
          'command': 'mcp-fs',
          'args': [r'${workspaceFolder}'],
        },
      );
      expect(McpPool.classifyScope(relSrv), McpPoolScope.project);
      expect(McpPool.classifyScope(wsSrv), McpPoolScope.project);

      // Explicit isolated/non-shared server isolates per session.
      final isoSrv = McpServer(
        name: 'stateful',
        scope: 'user',
        config: const {'command': 'mcp-stateful', 'isolated': true},
      );
      final iso1 = McpPool.classifyKey(
        isoSrv,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-a',
        sessionKey: 's1',
      );
      final iso2 = McpPool.classifyKey(
        isoSrv,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-a',
        sessionKey: 's2',
      );
      expect(iso1.scope, McpPoolScope.isolated);
      expect(iso1, isNot(iso2));
    });

    test('warm schema cache spawns 0 processes across 8 sessions, lazy-starts '
        '1 shared process on first tools/call, enforces per-session filters, '
        'tears down after idle timeout, and recovers after crash', () async {
      final now = DateTime.utc(2026, 12, 30, 12, 0);
      final cache = McpSchemaCache(now: () => now);
      final serverDef = McpServer(
        name: 'vibe',
        scope: 'user',
        config: const {
          'command': 'npx',
          'args': ['-y', '@mastergo/vibe-mcp'],
        },
      );
      final key = McpPool.classifyKey(
        serverDef,
        environment: const {},
        commandEnvironment: const {},
        cwd: '/repo-1',
        sessionKey: 's1',
      );
      // Pre-populate persistent schema cache.
      cache.put(
        McpCachedSchema(
          fingerprint: key.fingerprint,
          cachedAt: now,
          initResult: const {
            'protocolVersion': mcpProtocolVersion,
            'serverInfo': {'name': 'vibe', 'version': '2.0'},
            'capabilities': {'tools': {}},
          },
          tools: const [
            {
              'name': 'allowed_tool',
              'inputSchema': {'type': 'object'},
            },
            {
              'name': 'blocked_tool',
              'inputSchema': {'type': 'object'},
            },
          ],
        ),
      );

      var spawns = 0;
      var closes = 0;
      final created = <_FakeMcpTransport>[];
      Completer<void>? slowCallGate;

      final pool = McpPool(
        schemaCache: cache,
        idleTimeout: const Duration(milliseconds: 90),
        now: () => now,
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              final instance = ++spawns;
              final t = _FakeMcpTransport((self, msg) async {
                final id = msg['id'];
                if (id == null) return null;
                switch (msg['method']) {
                  case 'initialize':
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': mcpProtocolVersion,
                        'serverInfo': {
                          'name': 'vibe',
                          'version': '2.$instance',
                        },
                        'capabilities': {'tools': {}},
                      },
                    };
                  case 'tools/list':
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'tools': [
                          {
                            'name': 'allowed_tool',
                            'inputSchema': {'type': 'object'},
                          },
                          {
                            'name': 'blocked_tool',
                            'inputSchema': {'type': 'object'},
                          },
                        ],
                      },
                    };
                  case 'tools/call':
                    if (slowCallGate != null) {
                      await slowCallGate.future;
                    }
                    final name =
                        (msg['params'] as Map)['name'] as String? ?? '';
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'content': [
                          {'type': 'text', 'text': 'inst#$instance:$name'},
                        ],
                      },
                    };
                }
                return {'jsonrpc': '2.0', 'id': id, 'result': const {}};
              }, onClose: (_) => closes++);
              created.add(t);
              return t;
            },
      );
      addTearDown(pool.close);

      // Register 8 concurrent sessions across different worktrees; session 2
      // blocks `blocked_tool`.
      for (var i = 1; i <= 8; i++) {
        pool.registerSession(
          McpSessionRegistration(
            sessionKey: 's$i',
            cwd: '/repo-$i',
            servers: {'vibe': serverDef},
            disabledTools: i == 2
                ? const {
                    'vibe': {'blocked_tool'},
                  }
                : const {},
          ),
        );
      }

      // All 8 sessions run initialize + notifications/initialized + tools/list:
      // ZERO processes spawned!
      for (var i = 1; i <= 8; i++) {
        final init = await pool.handleMessage('s$i', 'vibe', {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {'protocolVersion': mcpProtocolVersion},
        });
        expect((init!['result'] as Map)['serverInfo'], {
          'name': 'vibe',
          'version': '2.0',
        });
        expect(
          await pool.handleMessage('s$i', 'vibe', {
            'jsonrpc': '2.0',
            'method': 'notifications/initialized',
          }),
          isNull,
        );
        final list = await pool.handleMessage('s$i', 'vibe', {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        });
        final toolNames = [
          for (final t in (list!['result'] as Map)['tools'] as List)
            (t as Map)['name'],
        ];
        if (i == 2) {
          expect(toolNames, ['allowed_tool']);
        } else {
          expect(toolNames, ['allowed_tool', 'blocked_tool']);
        }
      }
      expect(spawns, 0, reason: 'schema cache hit must spawn 0 processes');
      expect(pool.stats().liveUpstreamCount, 0);

      // Session 2 calling its disabled tool is rejected WITHOUT spawning.
      final denied = await pool.handleMessage('s2', 'vibe', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'blocked_tool', 'arguments': const {}},
      });
      expect(denied!['error'], isNotNull);
      expect(spawns, 0);

      // All 8 sessions call `allowed_tool` concurrently -> coalesced to 1 spawn!
      final replies = await Future.wait([
        for (var i = 1; i <= 8; i++)
          pool.handleMessage('s$i', 'vibe', {
            'jsonrpc': '2.0',
            'id': 10 + i,
            'method': 'tools/call',
            'params': {'name': 'allowed_tool', 'arguments': const {}},
          }),
      ]);
      expect(spawns, 1, reason: '8 concurrent calls must share 1 upstream');
      expect(pool.stats().liveUpstreamCount, 1);
      for (final reply in replies) {
        final text =
            (((reply!['result'] as Map)['content'] as List).single
                as Map)['text'];
        expect(text, 'inst#1:allowed_tool');
      }

      // In-flight call suppresses idle teardown until it finishes.
      slowCallGate = Completer<void>();
      final inFlight = pool.handleMessage('s1', 'vibe', {
        'jsonrpc': '2.0',
        'id': 99,
        'method': 'tools/call',
        'params': {'name': 'allowed_tool', 'arguments': const {}},
      });
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(closes, 0, reason: 'in-flight call must hold off idle teardown');
      slowCallGate.complete();
      slowCallGate = null;
      await inFlight;

      // Once idle past idleTimeout (90ms), upstream automatically tears down!
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(closes, 1);
      expect(pool.stats().liveUpstreamCount, 0);

      // Schema cache stays warm -> next initialize spawns 0 processes.
      await pool.handleMessage('s3', 'vibe', {
        'jsonrpc': '2.0',
        'id': 100,
        'method': 'initialize',
      });
      expect(spawns, 1);

      // Next tools/call transparently restarts a fresh upstream (inst#2).
      final afterIdle = await pool.handleMessage('s3', 'vibe', {
        'jsonrpc': '2.0',
        'id': 101,
        'method': 'tools/call',
        'params': {'name': 'allowed_tool', 'arguments': const {}},
      });
      expect(spawns, 2);
      expect(
        (((afterIdle!['result'] as Map)['content'] as List).single
            as Map)['text'],
        'inst#2:allowed_tool',
      );

      // Crash recovery: simulate unexpected upstream exit -> next call restarts.
      created.last.crash();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pool.stats().liveUpstreamCount, 0);
      final afterCrash = await pool.handleMessage('s4', 'vibe', {
        'jsonrpc': '2.0',
        'id': 102,
        'method': 'tools/call',
        'params': {'name': 'allowed_tool', 'arguments': const {}},
      });
      expect(spawns, 3);
      expect(
        (((afterCrash!['result'] as Map)['content'] as List).single
            as Map)['text'],
        'inst#3:allowed_tool',
      );
    });

    test('isolated server tears down immediately on unregisterSession while '
        'project-scoped servers isolate across cwds', () async {
      final spawnedCwds = <String>[];
      var isolatedClosed = false;
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawnedCwds.add('${server.name}@$cwd');
              return _FakeMcpTransport(
                (self, msg) {
                  final id = msg['id'];
                  if (id == null) return null;
                  if (msg['method'] == 'initialize') {
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': mcpProtocolVersion,
                        'capabilities': {'tools': {}},
                      },
                    };
                  }
                  if (msg['method'] == 'tools/list') {
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'tools': [
                          {
                            'name': 'run',
                            'inputSchema': const {'type': 'object'},
                          },
                        ],
                      },
                    };
                  }
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'content': [
                        {'type': 'text', 'text': 'cwd:$cwd'},
                      ],
                    },
                  };
                },
                onClose: (_) {
                  if (server.name == 'iso') isolatedClosed = true;
                },
              );
            },
      );
      addTearDown(pool.close);

      final projSrv = McpServer(
        name: 'proj',
        scope: 'project',
        config: const {'command': 'proj-mcp'},
      );
      final isoSrv = McpServer(
        name: 'iso',
        scope: 'user',
        config: const {'command': 'iso-mcp', 'isolated': true},
      );

      pool
        ..registerSession(
          McpSessionRegistration(
            sessionKey: 'sa',
            cwd: '/proj-a',
            servers: {'proj': projSrv, 'iso': isoSrv},
          ),
        )
        ..registerSession(
          McpSessionRegistration(
            sessionKey: 'sb',
            cwd: '/proj-b',
            servers: {'proj': projSrv},
          ),
        );

      final resA = await pool.handleMessage('sa', 'proj', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'run', 'arguments': const {}},
      });
      final resB = await pool.handleMessage('sb', 'proj', {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'run', 'arguments': const {}},
      });
      expect(
        (((resA!['result'] as Map)['content'] as List).single as Map)['text'],
        'cwd:/proj-a',
      );
      expect(
        (((resB!['result'] as Map)['content'] as List).single as Map)['text'],
        'cwd:/proj-b',
      );
      expect(spawnedCwds, ['proj@/proj-a', 'proj@/proj-b']);

      // Trigger isolated upstream and verify unregister tears it down at once.
      await pool.handleMessage('sa', 'iso', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'run', 'arguments': const {}},
      });
      expect(isolatedClosed, isFalse);
      await pool.unregisterSession('sa');
      expect(isolatedClosed, isTrue);
    });
  });

  group('HostMcpHubServer HTTP auth, revocation & reconnect', () {
    test('enforces Bearer + path token, rejects revoked/spoofed routes with '
        '404, and honors X-BaoCode-Mcp-Reconnect header', () async {
      var toolVersion = 1;
      var spawns = 0;
      final server = await HostMcpHubServer.open(
        transportFactory:
            (
              srv, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawns++;
              final v = toolVersion;
              return _FakeMcpTransport((self, msg) {
                final id = msg['id'];
                if (id == null) return null;
                return switch (msg['method']) {
                  'initialize' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'protocolVersion': mcpProtocolVersion,
                      'capabilities': {'tools': {}},
                    },
                  },
                  'tools/list' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'tools': [
                        {
                          'name': 'tool_v$v',
                          'inputSchema': {'type': 'object'},
                        },
                      ],
                    },
                  },
                  _ => {'jsonrpc': '2.0', 'id': id, 'result': const {}},
                };
              });
            },
      );
      addTearDown(server.close);

      server.pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'sess-auth',
          cwd: '/app',
          servers: {
            'srv': McpServer(
              name: 'srv',
              scope: 'user',
              config: const {'command': 'fake'},
            ),
          },
        ),
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      Future<({int status, String body})> post(
        Uri uri, {
        String? auth,
        Map<String, String> extraHeaders = const {},
        required Map<String, Object?> payload,
      }) async {
        final req = await client.postUrl(uri);
        req.headers.contentType = ContentType.json;
        if (auth != null) req.headers.set('Authorization', auth);
        for (final MapEntry(:key, :value) in extraHeaders.entries) {
          req.headers.set(key, value);
        }
        req.write(jsonEncode(payload));
        final res = await req.close();
        final text = await utf8.decoder.bind(res).join();
        return (status: res.statusCode, body: text);
      }

      final validUrl = server.endpointUrl('sess-auth', 'srv');
      final initMsg = {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': mcpProtocolVersion},
      };

      // Missing auth -> 404.
      expect((await post(validUrl, payload: initMsg)).status, 404);
      // Wrong Bearer token -> 404.
      expect(
        (await post(validUrl, auth: 'Bearer wrong', payload: initMsg)).status,
        404,
      );
      // Wrong path token -> 404.
      final badPathUrl = Uri.parse(
        'http://127.0.0.1:${server.port}/mcp/wrong/sess-auth/srv',
      );
      expect(
        (await post(
          badPathUrl,
          auth: 'Bearer ${server.token}',
          payload: initMsg,
        )).status,
        404,
      );
      // Cross-session spoofed server name -> 404.
      final spoofedUrl = server.endpointUrl('sess-auth', 'other-server');
      expect(
        (await post(
          spoofedUrl,
          auth: 'Bearer ${server.token}',
          payload: initMsg,
        )).status,
        404,
      );

      // Valid request succeeds and populates schema cache (spawns == 1).
      final ok = await post(
        validUrl,
        auth: 'Bearer ${server.token}',
        payload: initMsg,
      );
      expect(ok.status, 200);
      expect(spawns, 1);

      final list1 = await post(
        validUrl,
        auth: 'Bearer ${server.token}',
        payload: const {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'},
      );
      expect(list1.body, contains('tool_v1'));

      // Reconnect header invalidates schema cache and re-probes fresh tool_v2.
      toolVersion = 2;
      final reconnected = await post(
        validUrl,
        auth: 'Bearer ${server.token}',
        extraHeaders: const {hubMcpReconnectHeader: '1'},
        payload: initMsg,
      );
      expect(reconnected.status, 200);
      expect(spawns, 2);
      final list2 = await post(
        validUrl,
        auth: 'Bearer ${server.token}',
        payload: const {'jsonrpc': '2.0', 'id': 3, 'method': 'tools/list'},
      );
      expect(list2.body, contains('tool_v2'));

      // Revoking sessionKey immediately rejects further calls with 404.
      await server.pool.unregisterSession('sess-auth');
      expect(
        (await post(
          validUrl,
          auth: 'Bearer ${server.token}',
          payload: initMsg,
        )).status,
        404,
      );
    });
  });

  group('HostMcpHub background isolate + AgentEngine E2E', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('host_mcp_hub_e2e_');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test(
      '8 AgentEngine sessions share 1 background HostMcpHub isolate: 0 spawns '
      'on warm disk schema cache, 1 shared stdio process on tools/call, '
      'redacted status, and clean teardown',
      () async {
        final spawnLog = File(p.join(temp.path, 'spawns.log'));
        final script = File(p.join(temp.path, 'mock_mcp.sh'))
          ..writeAsStringSync('''#!/bin/sh
echo "\$\$" >> "${spawnLog.path}"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"serverInfo\\":{\\"name\\":\\"mock-stdio\\",\\"version\\":\\"1.0\\"},\\"capabilities\\":{\\"tools\\":{}}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"whoami\\",\\"description\\":\\"returns pid\\",\\"inputSchema\\":{\\"type\\":\\"object\\",\\"properties\\":{}}}]}}"
      ;;
    *'"method":"tools/call"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"pid=\$\$\\"}]}}"
      ;;
  esac
done
''');
        await Process.run('chmod', ['+x', script.path]);

        final cacheFile = p.join(temp.path, 'mcp-schema-cache.json');
        final mcpConfig = {
          'mock-stdio': McpServer(
            name: 'mock-stdio',
            scope: 'user',
            config: {
              'command': '/bin/sh',
              'args': [script.path],
            },
          ),
        };
        final env = {
          'HOME': temp.path,
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        };

        // Phase 1: Cold hub probes once and persists schema cache to disk.
        final coldHub = HostMcpHub(schemaCacheFile: cacheFile);
        final coldLease = await coldHub.registerSession(
          cwd: temp.path,
          servers: mcpConfig,
          environment: env,
          commandEnvironment: env,
        );
        final warmH = await Harness.start(
          flagSettings: const {},
          environment: env,
          hubMcpServers: coldLease.hubServerConfigs,
        );
        final coldStatus = await warmH.request('mcp_status');
        final coldServer = (coldStatus['mcpServers'] as List).single as Map;
        expect(coldServer['status'], 'connected');
        // Status MUST redact loopback hub URL/token and report stdio type.
        expect(coldServer['config'], {'type': 'stdio'});
        await warmH.dispose();
        await coldLease.dispose();
        await coldHub.close();
        expect(File(cacheFile).existsSync(), isTrue);
        expect(spawnLog.readAsLinesSync(), hasLength(1));

        // Reset spawn counter and start a brand-new HostMcpHub (simulating app
        // restart) backed by the persisted disk schema cache.
        spawnLog.writeAsStringSync('');
        final hub = HostMcpHub(
          schemaCacheFile: cacheFile,
          idleTimeout: const Duration(seconds: 30),
        );
        addTearDown(hub.close);

        // Phase 2: 8 concurrent AgentEngine sessions start on the warm cache.
        final leases = <HostMcpSessionLease>[];
        final harnesses = <Harness>[];
        addTearDown(() async {
          for (final h in harnesses) {
            await h.dispose();
          }
          for (final l in leases) {
            await l.dispose();
          }
        });

        for (var i = 0; i < 8; i++) {
          final lease = await hub.registerSession(
            cwd: temp.path,
            servers: mcpConfig,
            environment: env,
            commandEnvironment: env,
          );
          leases.add(lease);
          harnesses.add(
            await Harness.start(
              environment: env,
              hubMcpServers: lease.hubServerConfigs,
            ),
          );
        }

        // All 8 sessions connect and see the cached tool with ZERO spawns!
        final statuses = await Future.wait([
          for (final h in harnesses) h.request('mcp_status'),
        ]);
        for (final st in statuses) {
          final srv = (st['mcpServers'] as List).single as Map;
          expect(srv['status'], 'connected');
          expect(((srv['tools'] as List).single as Map)['name'], 'whoami');
          expect(srv['config'], {'type': 'stdio'});
        }
        expect(
          spawnLog.readAsStringSync().trim(),
          isEmpty,
          reason: '8 sessions with warm disk schema cache must spawn 0 procs',
        );
        expect((await hub.stats()).liveUpstreamCount, 0);

        // Phase 3: Two distinct sessions invoke `mcp__mock-stdio__whoami` ->
        // lazily spawns ONE shared process and both see the exact same PID!
        harnesses[0].model.script.addAll([
          Reply.tool('mcp__mock-stdio__whoami', const {}),
          Reply.text('done-0'),
        ]);
        harnesses[1].model.script.addAll([
          Reply.tool('mcp__mock-stdio__whoami', const {}),
          Reply.text('done-1'),
        ]);
        await Future.wait([
          harnesses[0].turn('run 0'),
          harnesses[1].turn('run 1'),
        ]);

        final pid0 = jsonEncode(harnesses[0].toolResults.single['content']);
        final pid1 = jsonEncode(harnesses[1].toolResults.single['content']);
        expect(pid0, contains('pid='));
        expect(
          pid1,
          pid0,
          reason: 'both sessions must hit the same upstream PID',
        );
        expect(
          spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
          hasLength(1),
        );
        expect((await hub.stats()).liveUpstreamCount, 1);

        // Phase 4: Reconnect from session 0 tears down and spawns a fresh PID.
        await harnesses[0].request('mcp_reconnect', {
          'serverName': 'mock-stdio',
        });
        expect(
          spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
          hasLength(2),
        );
      },
      skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null,
    );
  });
}
