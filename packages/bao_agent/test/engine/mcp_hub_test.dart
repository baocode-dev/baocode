import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/config/settings.dart';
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

  group('McpPool security, isolation, races, and capability parity', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('mcp_pool_regressions_');
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('isolates projects with distinct settings.env credentials while '
        'stripping volatile per-session env from global upstreams', () async {
      final spawnedEnvs = <Map<String, String>>[];
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawnedEnvs.add(Map<String, String>.of(commandEnvironment));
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
                      'serverInfo': {'name': 'gh', 'version': '1.0'},
                    },
                  },
                  'tools/list' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'tools': [
                        {
                          'name': 'who',
                          'inputSchema': {'type': 'object'},
                        },
                      ],
                    },
                  },
                  'tools/call' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'content': [
                        {
                          'type': 'text',
                          'text': commandEnvironment['GITHUB_TOKEN'] ?? 'none',
                        },
                      ],
                    },
                  },
                  _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                };
              });
            },
      );
      addTearDown(pool.close);

      final userServer = McpServer(
        name: 'gh',
        scope: 'user',
        config: const {
          'command': 'npx',
          'args': ['-y', '@modelcontextprotocol/server-github'],
        },
      );

      // Project A sessions 1 & 2 differ only in volatile per-session/model vars
      // -> MUST share ONE neutral upstream without BAOCODE_SESSION_ID/SCHEDULE.
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'projA-1',
          cwd: '/proj-a',
          servers: {'gh': userServer},
          environment: const {
            'GITHUB_TOKEN': 'tok-proj-a',
            'BAOCODE_SESSION_ID': 'sess-1',
            'BAOCODE_SCHEDULE_TOKEN': 'sched-1',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:40001/p/a',
            'ANTHROPIC_MODEL': 'claude-sonnet',
          },
          commandEnvironment: const {
            'GITHUB_TOKEN': 'tok-proj-a',
            'BAOCODE_SESSION_ID': 'sess-1',
            'BAOCODE_SCHEDULE_TOKEN': 'sched-1',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:40001/p/a',
            'ANTHROPIC_MODEL': 'claude-sonnet',
          },
        ),
      );
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'projA-2',
          cwd: '/proj-a',
          servers: {'gh': userServer},
          environment: const {
            'GITHUB_TOKEN': 'tok-proj-a',
            'BAOCODE_SESSION_ID': 'sess-2',
            'BAOCODE_SCHEDULE_TOKEN': 'sched-2',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:49999/p/b',
            'ANTHROPIC_MODEL': 'deepseek-chat',
          },
          commandEnvironment: const {
            'GITHUB_TOKEN': 'tok-proj-a',
            'BAOCODE_SESSION_ID': 'sess-2',
            'BAOCODE_SCHEDULE_TOKEN': 'sched-2',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:49999/p/b',
            'ANTHROPIC_MODEL': 'deepseek-chat',
          },
        ),
      );
      // Project B has a different GITHUB_TOKEN -> MUST NOT reuse Project A's!
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'projB-1',
          cwd: '/proj-b',
          servers: {'gh': userServer},
          environment: const {
            'GITHUB_TOKEN': 'tok-proj-b',
            'BAOCODE_SESSION_ID': 'sess-3',
          },
          commandEnvironment: const {
            'GITHUB_TOKEN': 'tok-proj-b',
            'BAOCODE_SESSION_ID': 'sess-3',
          },
        ),
      );

      final rA1 = await pool.handleMessage('projA-1', 'gh', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'who', 'arguments': {}},
      });
      final rA2 = await pool.handleMessage('projA-2', 'gh', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'who', 'arguments': {}},
      });
      final rB1 = await pool.handleMessage('projB-1', 'gh', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'who', 'arguments': {}},
      });

      expect(
        (((rA1!['result']! as Map)['content']! as List).single as Map)['text'],
        'tok-proj-a',
      );
      expect(
        (((rA2!['result']! as Map)['content']! as List).single as Map)['text'],
        'tok-proj-a',
      );
      expect(
        (((rB1!['result']! as Map)['content']! as List).single as Map)['text'],
        'tok-proj-b',
      );
      expect(spawnedEnvs, hasLength(2));
      for (final env in spawnedEnvs) {
        expect(env.containsKey('BAOCODE_SESSION_ID'), isFalse);
        expect(env.containsKey('BAOCODE_SCHEDULE_TOKEN'), isFalse);
        expect(env.containsKey('ANTHROPIC_BASE_URL'), isFalse);
      }
    });

    test('classifies bare relative script paths as project-scoped while '
        'keeping scoped npm packages and PATH binaries global', () {
      McpPoolScope scopeOf(Map<String, Object?> cfg) => McpPool.classifyScope(
        McpServer(name: 'srv', scope: 'user', config: cfg),
      );

      // Bare relative paths -> project scope (isolated per cwd).
      expect(
        scopeOf(const {
          'command': 'node',
          'args': ['server.js'],
        }),
        McpPoolScope.project,
      );
      expect(
        scopeOf(const {
          'command': 'python',
          'args': ['tools/mcp.py'],
        }),
        McpPoolScope.project,
      );
      expect(
        scopeOf(const {'command': 'scripts/mcp.sh'}),
        McpPoolScope.project,
      );
      expect(
        scopeOf(const {
          'command': 'node',
          'args': ['--config=local/cfg.json'],
        }),
        McpPoolScope.project,
      );
      expect(
        scopeOf(const {
          'command': 'node',
          'args': ['--db', 'data.sqlite'],
        }),
        McpPoolScope.project,
      );

      // Global packages / URLs / absolute paths / PATH binaries -> global.
      expect(
        scopeOf(const {
          'command': 'npx',
          'args': ['-y', '@mastergo/vibe-mcp'],
        }),
        McpPoolScope.global,
      );
      expect(
        scopeOf(const {
          'command': 'npx.cmd',
          'args': ['-y', '@mastergo/magic-mcp@latest'],
        }),
        McpPoolScope.global,
      );
      expect(
        scopeOf(const {
          'command': 'node',
          'args': ['/abs/path/server.js'],
        }),
        McpPoolScope.global,
      );
      expect(
        scopeOf(const {
          'command': 'npx',
          'args': ['-y', 'mcp-remote', 'https://mcp.example.com/v1/sse'],
        }),
        McpPoolScope.global,
      );
      // Session env reference -> isolated.
      expect(
        scopeOf(const {
          'command': 'npx',
          'args': ['-y', '@scope/pkg'],
          'env': {'SID': r'${BAOCODE_SESSION_ID}'},
        }),
        McpPoolScope.isolated,
      );
    });

    test('concurrent multi-session tools/call using identical JSON-RPC id: 1 '
        'never cross-talks responses', () async {
      final delayed = <String, Completer<void>>{
        's1': Completer<void>(),
        's2': Completer<void>(),
        's3': Completer<void>(),
      };
      var spawns = 0;
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawns++;
              return _FakeMcpTransport((self, msg) async {
                final id = msg['id'];
                if (id == null) return null;
                switch (msg['method']) {
                  case 'initialize':
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': mcpProtocolVersion,
                        'capabilities': {'tools': {}},
                        'serverInfo': {'name': 'mux', 'version': '1.0'},
                      },
                    };
                  case 'tools/call':
                    final params = (msg['params']! as Map)
                        .cast<String, Object?>();
                    final args = (params['arguments']! as Map)
                        .cast<String, Object?>();
                    final who = args['who']! as String;
                    await delayed[who]!.future;
                    return {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'content': [
                          {'type': 'text', 'text': 'reply-for-$who'},
                        ],
                      },
                    };
                  default:
                    return {'jsonrpc': '2.0', 'id': id, 'result': {}};
                }
              });
            },
      );
      addTearDown(pool.close);

      final srv = McpServer(
        name: 'mux',
        scope: 'user',
        config: const {
          'command': 'npx',
          'args': ['-y', '@scope/mux'],
        },
      );
      for (final s in ['s1', 's2', 's3']) {
        pool.registerSession(
          McpSessionRegistration(
            sessionKey: s,
            cwd: '/repo',
            servers: {'mux': srv},
          ),
        );
      }

      // All 3 sessions send the exact same JSON-RPC `id: 1` concurrently.
      final f1 = pool.handleMessage('s1', 'mux', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'echo',
          'arguments': {'who': 's1'},
        },
      });
      final f2 = pool.handleMessage('s2', 'mux', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'echo',
          'arguments': {'who': 's2'},
        },
      });
      final f3 = pool.handleMessage('s3', 'mux', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'echo',
          'arguments': {'who': 's3'},
        },
      });

      // Complete out of order: s3 -> s1 -> s2.
      delayed['s3']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      delayed['s1']!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      delayed['s2']!.complete();

      final results = await Future.wait([f1, f2, f3]);
      expect(spawns, 1);
      for (var i = 0; i < 3; i++) {
        final expected = 'reply-for-s${i + 1}';
        expect(results[i]!['id'], 1);
        final text =
            (((results[i]!['result']! as Map)['content']! as List).single
                as Map)['text'];
        expect(text, expected);
      }
    });

    test('idle teardown boundary race, reconnect colliding with cold start, '
        'and failed connect cleanup after last session leaves', () async {
      // Part 1: Idle teardown boundary race with slow close & concurrent call.
      var spawnCount = 0;
      final closeGate = Completer<void>();
      var closeStarted = false;
      final idlePool = McpPool(
        idleTimeout: const Duration(milliseconds: 40),
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              final gen = ++spawnCount;
              return _SlowCloseFakeTransport(
                onMessage: (self, msg) {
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
                    'tools/call' => {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'content': [
                          {'type': 'text', 'text': 'gen=$gen'},
                        ],
                      },
                    },
                    _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                  };
                },
                onCloseAsync: () async {
                  if (gen == 1) {
                    closeStarted = true;
                    await closeGate.future;
                  }
                },
              );
            },
      );
      addTearDown(idlePool.close);

      final srv = McpServer(
        name: 'race',
        scope: 'user',
        config: const {
          'command': 'npx',
          'args': ['-y', '@scope/race'],
        },
      );
      idlePool.registerSession(
        McpSessionRegistration(
          sessionKey: 's1',
          cwd: '/repo',
          servers: {'race': srv},
        ),
      );
      final first = await idlePool.handleMessage('s1', 'race', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'ping', 'arguments': {}},
      });
      expect(first!['error'], isNull);

      // Wait until idle timer starts closing gen 1.
      for (var i = 0; i < 40 && !closeStarted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(closeStarted, isTrue);

      // Fire a new tools/call right while gen 1 is mid-teardown.
      final racingCall = idlePool.handleMessage('s1', 'race', const {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'ping', 'arguments': {}},
      });
      await Future<void>.delayed(const Duration(milliseconds: 15));
      closeGate.complete();

      final raced = await racingCall;
      expect(raced!['error'], isNull);
      expect(
        (((raced['result']! as Map)['content']! as List).single as Map)['text'],
        'gen=2',
      );

      // Part 2: reconnect() colliding with an in-flight slow cold start.
      final coldStartGate = Completer<void>();
      var coldSpawns = 0;
      final reconnectPool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              final gen = ++coldSpawns;
              return _SlowStartFakeTransport(
                startDelay: gen == 1 ? coldStartGate.future : null,
                onMessage: (self, msg) {
                  final id = msg['id'];
                  if (id == null) return null;
                  return switch (msg['method']) {
                    'initialize' => {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'protocolVersion': mcpProtocolVersion,
                        'capabilities': {'tools': {}},
                        'serverInfo': {'name': 'gen-$gen', 'version': '1.0'},
                      },
                    },
                    'tools/list' => {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'tools': [
                          {'name': 'tool_gen_$gen'},
                        ],
                      },
                    },
                    _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                  };
                },
              );
            },
      );
      addTearDown(reconnectPool.close);

      reconnectPool.registerSession(
        McpSessionRegistration(
          sessionKey: 's1',
          cwd: '/repo',
          servers: {'race': srv},
        ),
      );
      // Kick off slow cold start (gen 1), then collide with reconnect().
      final slowInit = reconnectPool.handleMessage('s1', 'race', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final recon = reconnectPool.reconnect('s1', 'race');
      // Now release gen 1's blocked start -> must not clobber gen 2.
      coldStartGate.complete();
      await recon;
      await slowInit;
      expect(coldSpawns, 2);
      final afterTools = await reconnectPool.handleMessage('s1', 'race', const {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      expect(
        (((afterTools!['result']! as Map)['tools']! as List).single
            as Map)['name'],
        'tool_gen_2',
      );

      // Part 3: Failed connect after last session unregisters prunes _entries.
      final failGate = Completer<void>();
      final failPool = McpPool(
        transportFactory: (
          server, {
          required environment,
          required commandEnvironment,
          required cwd,
          oauth,
        }) => _FailingStartFakeTransport(failGate.future),
      );
      addTearDown(failPool.close);
      failPool.registerSession(
        McpSessionRegistration(
          sessionKey: 'only',
          cwd: '/repo',
          servers: {'race': srv},
        ),
      );
      final doomed = failPool.handleMessage('only', 'race', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'ping', 'arguments': {}},
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await failPool.unregisterSession('only');
      failGate.completeError(StateError('boom'));
      await doomed;
      expect(failPool.stats().poolEntryCount, 0);
    });

    test('percent-encoded server names (e.g. my%20server) work over '
        'HostMcpHubServer HTTP without double-decoding 404', () async {
      final pool = McpPool(
        schemaCache: McpSchemaCache(),
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) => _FakeMcpTransport((self, msg) {
              final id = msg['id'];
              if (id == null) return null;
              return switch (msg['method']) {
                'initialize' => {
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {
                    'protocolVersion': mcpProtocolVersion,
                    'capabilities': {'tools': {}},
                    'serverInfo': {'name': server.name, 'version': '1.0'},
                  },
                },
                'tools/list' => {
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {'tools': const []},
                },
                _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
              };
            }),
      );
      final hubServer = await HostMcpHubServer.open(pool: pool);
      addTearDown(hubServer.close);

      const weirdName = 'my%20server%2Fname';
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 's-pct',
          cwd: temp.path,
          servers: {
            weirdName: McpServer(
              name: weirdName,
              scope: 'user',
              config: const {
                'command': 'npx',
                'args': ['-y', '@scope/pct'],
              },
            ),
          },
        ),
      );
      final url = hubServer.endpointUrl('s-pct', weirdName);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.postUrl(url);
      req.headers.contentType = ContentType.json;
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${hubServer.token}',
      );
      req.write(
        jsonEncode(const {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'}),
      );
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      expect(res.statusCode, HttpStatus.ok);
      final decoded = jsonDecode(body) as Map;
      expect(
        ((decoded['result']! as Map)['serverInfo']! as Map)['name'],
        weirdName,
      );
    });

    test('omits roots & elicitation capabilities on global upstreams and '
        'isolates roots on project/isolated upstreams', () async {
      final initCapsByServer = <String, Map<String, Object?>>{};
      final rootsReplyByServer = <String, Map<String, Object?>>{};
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              late final _FakeMcpTransport transport;
              transport = _FakeMcpTransport((self, msg) {
                if (msg['method'] == null && msg['id'] == 'roots-check') {
                  rootsReplyByServer[server.name] = msg;
                  return null;
                }
                final id = msg['id'];
                if (id == null) return null;
                if (msg['method'] == 'initialize') {
                  final params = (msg['params']! as Map)
                      .cast<String, Object?>();
                  initCapsByServer[server.name] =
                      (params['capabilities']! as Map).cast<String, Object?>();
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'protocolVersion': mcpProtocolVersion,
                      'capabilities': {'tools': {}},
                    },
                  };
                }
                if (msg['method'] == 'tools/call') {
                  // Probe upstream->client `roots/list`.
                  self.push(const {
                    'jsonrpc': '2.0',
                    'id': 'roots-check',
                    'method': 'roots/list',
                    'params': {},
                  });
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {'content': const []},
                  };
                }
                return {'jsonrpc': '2.0', 'id': id, 'result': {}};
              });
              return transport;
            },
      );
      addTearDown(pool.close);

      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'sA',
          cwd: '/proj-a',
          roots: const ['/proj-a', '/secret-extra-a'],
          servers: {
            'global-srv': McpServer(
              name: 'global-srv',
              scope: 'user',
              config: const {
                'command': 'npx',
                'args': ['-y', '@scope/g'],
              },
            ),
            'project-srv': McpServer(
              name: 'project-srv',
              scope: 'project',
              config: const {
                'command': 'node',
                'args': ['local.js'],
              },
            ),
            'isolated-srv': McpServer(
              name: 'isolated-srv',
              scope: 'user',
              config: const {
                'command': 'npx',
                'args': ['-y', '@scope/iso'],
                'isolated': true,
              },
            ),
          },
        ),
      );

      for (final name in ['global-srv', 'project-srv', 'isolated-srv']) {
        await pool.handleMessage('sA', name, const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': 'check', 'arguments': {}},
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Global: neither roots nor elicitation advertised; roots/list refused.
      expect(initCapsByServer['global-srv']!.containsKey('roots'), isFalse);
      expect(
        initCapsByServer['global-srv']!.containsKey('elicitation'),
        isFalse,
      );
      expect(
        (rootsReplyByServer['global-srv']!['error']! as Map)['code'],
        -32601,
      );

      // Project: roots advertised, only shared project cwd returned (not extra).
      expect(initCapsByServer['project-srv']!.containsKey('roots'), isTrue);
      expect(
        initCapsByServer['project-srv']!.containsKey('elicitation'),
        isFalse,
      );
      final projRoots =
          ((rootsReplyByServer['project-srv']!['result']! as Map)['roots']!
                  as List)
              .cast<Map<Object?, Object?>>();
      expect(projRoots.map((r) => r['name']), ['proj-a']);

      // Isolated: session's exact roots returned.
      final isoRoots =
          ((rootsReplyByServer['isolated-srv']!['result']! as Map)['roots']!
                  as List)
              .cast<Map<Object?, Object?>>();
      expect(isoRoots.map((r) => r['name']), ['proj-a', 'secret-extra-a']);
    });

    test('redacts hub loopback URL and token from McpServer.toStatus, '
        'McpManager errors, and McpUnauthorized.toString', () async {
      const secretToken = '0123456789abcdef0123456789abcdef0123456789abcdef';
      const hubUrl = 'http://127.0.0.1:43210/mcp/$secretToken/sess-1/vibe';

      // 1. McpUnauthorized.toString() must redact /mcp/<token>/...
      final unauth = McpUnauthorized(Uri.parse(hubUrl));
      expect('$unauth', isNot(contains(secretToken)));
      expect('$unauth', contains('/mcp/[REDACTED]'));

      // 2. McpServer.toStatus() must redact raw HttpException hub URL & token.
      final srv =
          McpServer(
              name: 'vibe',
              scope: 'user',
              config: const {
                'type': 'http',
                'url': hubUrl,
                'baocodeHub': true,
                'originalType': 'stdio',
              },
            )
            ..status = 'failed'
            ..error =
                'HttpException: Connection closed before full header was received, '
                'uri = $hubUrl (token $secretToken)';
      final st = srv.toStatus();
      expect(st['config'], {'type': 'stdio'});
      expect(st['error'], isNot(contains(secretToken)));
      expect(st['error'], isNot(contains('/mcp/')));

      // 3. End-to-end McpManager connection error against a closed hub port.
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = probe.port;
      await probe.close();
      final deadUrl = 'http://127.0.0.1:$deadPort/mcp/$secretToken/s1/vibe';
      final h = await Harness.start(
        environment: {'HOME': temp.path},
        hubMcpServers: {
          'vibe': {
            'type': 'http',
            'url': deadUrl,
            'headers': {'Authorization': 'Bearer $secretToken'},
            'scope': 'user',
            'originalType': 'stdio',
            'baocodeHub': true,
          },
        },
      );
      addTearDown(h.dispose);
      final status = await h.request('mcp_status');
      final entry = (status['mcpServers']! as List).single as Map;
      expect(entry['status'], 'failed');
      expect(entry['config'], {'type': 'stdio'});
      expect('${entry['error'] ?? ''}', isNot(contains(secretToken)));
      expect('${entry['error'] ?? ''}', isNot(contains('/mcp/')));
    });

    test('discovers valid managed-mcp.json and detects unsupported managed '
        'policy files', () {
      final managed = Directory(p.join(temp.path, 'managed'))..createSync();
      final paths = AgentPaths(
        home: temp.path,
        configDir: p.join(temp.path, '.claude'),
      );
      final settings = AgentSettings(paths: paths, cwd: temp.path);

      expect(McpManager.hasUnsupportedManagedMcp(managed.path), isFalse);

      // Valid managed-mcp.json -> discovered with scope 'managed'.
      File(p.join(managed.path, 'managed-mcp.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'corp-mcp': {
              'command': 'npx',
              'args': ['-y', '@corp/mcp'],
            },
          },
        }),
      );
      expect(McpManager.hasUnsupportedManagedMcp(managed.path), isFalse);
      final found = McpManager.discoverConfigured(
        paths: paths,
        cwd: temp.path,
        settings: settings,
        plugins: const [],
        managedDir: managed.path,
      );
      expect(found['corp-mcp']?.scope, 'managed');

      // Policy-only / extra-key managed-mcp.json -> flagged unsupported.
      File(p.join(managed.path, 'managed-mcp.json')).writeAsStringSync(
        jsonEncode({
          'mcpServers': const <String, Object?>{},
          'allowedMcpServers': const ['corp-only'],
        }),
      );
      expect(McpManager.hasUnsupportedManagedMcp(managed.path), isTrue);
    });

    test('project-scoped shared upstream strips volatile per-session/scheduler '
        'env vars and isolates default-syntax session/schedule refs', () async {
      final spawnedEnvs = <Map<String, String>>[];
      final spawnedCmdEnvs = <Map<String, String>>[];
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawnedEnvs.add(Map<String, String>.of(environment));
              spawnedCmdEnvs.add(Map<String, String>.of(commandEnvironment));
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
                  'tools/call' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'content': [
                        {
                          'type': 'text',
                          'text': commandEnvironment['DATABASE_URL'] ?? 'none',
                        },
                      ],
                    },
                  },
                  _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                };
              });
            },
      );
      addTearDown(pool.close);

      // Default-syntax session/schedule env references must classify isolated.
      expect(
        McpPool.classifyScope(
          McpServer(
            name: 's1',
            scope: 'project',
            config: const {
              'command': 'node',
              'args': ['srv.js'],
              'env': {'SID': r'${BAOCODE_SESSION_ID:-none}'},
            },
          ),
        ),
        McpPoolScope.isolated,
      );
      expect(
        McpPool.classifyScope(
          McpServer(
            name: 's2',
            scope: 'project',
            config: const {
              'command': 'node',
              'args': ['srv.js'],
              'env': {'TOK': r'${BAOCODE_SCHEDULE_TOKEN}'},
            },
          ),
        ),
        McpPoolScope.isolated,
      );

      final projServer = McpServer(
        name: 'proj-db',
        scope: 'project',
        config: const {
          'command': 'node',
          'args': ['tools/db_mcp.js'],
        },
      );
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'w1',
          cwd: '/repo',
          servers: {'proj-db': projServer},
          environment: const {
            'DATABASE_URL': 'pg://shared-proj',
            'BAOCODE_SESSION_ID': 'worker-1-secret',
            'BAOCODE_SCHEDULE_TOKEN': 'live-bearer-token-w1',
            'BAOCODE_SCHEDULE_URL': 'http://127.0.0.1:41000',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:42000/p/a',
          },
          commandEnvironment: const {
            'DATABASE_URL': 'pg://shared-proj',
            'BAOCODE_SESSION_ID': 'worker-1-secret',
            'BAOCODE_SCHEDULE_TOKEN': 'live-bearer-token-w1',
            'BAOCODE_SCHEDULE_URL': 'http://127.0.0.1:41000',
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:42000/p/a',
          },
        ),
      );
      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'w2',
          cwd: '/repo',
          servers: {'proj-db': projServer},
          environment: const {
            'DATABASE_URL': 'pg://shared-proj',
            'BAOCODE_SESSION_ID': 'worker-2-secret',
            'BAOCODE_SCHEDULE_TOKEN': 'live-bearer-token-w2',
          },
          commandEnvironment: const {
            'DATABASE_URL': 'pg://shared-proj',
            'BAOCODE_SESSION_ID': 'worker-2-secret',
            'BAOCODE_SCHEDULE_TOKEN': 'live-bearer-token-w2',
          },
        ),
      );

      final r1 = await pool.handleMessage('w1', 'proj-db', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'query', 'arguments': {}},
      });
      final r2 = await pool.handleMessage('w2', 'proj-db', const {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {'name': 'query', 'arguments': {}},
      });
      expect(r1!['error'], isNull);
      expect(r2!['error'], isNull);
      expect(spawnedCmdEnvs, hasLength(1));
      expect(spawnedCmdEnvs.single['DATABASE_URL'], 'pg://shared-proj');
      for (final env in [spawnedEnvs.single, spawnedCmdEnvs.single]) {
        expect(env.containsKey('BAOCODE_SESSION_ID'), isFalse);
        expect(env.containsKey('BAOCODE_SCHEDULE_TOKEN'), isFalse);
        expect(env.containsKey('BAOCODE_SCHEDULE_URL'), isFalse);
        expect(env.containsKey('ANTHROPIC_BASE_URL'), isFalse);
      }
    });

    test('~/.claude.json initial disable re-enables cleanly via mcp_toggle '
        'and /mcp enable through HostMcpHub without -32000', () async {
      var spawns = 0;
      final pool = McpPool(
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawns++;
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
                      'serverInfo': {'name': 'proj-off', 'version': '1.0'},
                    },
                  },
                  'tools/list' => {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'tools': [
                        {
                          'name': 'ping',
                          'inputSchema': {'type': 'object'},
                        },
                      ],
                    },
                  },
                  _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                };
              });
            },
      );
      final hubServer = await HostMcpHubServer.open(pool: pool);
      addTearDown(hubServer.close);

      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 'sess-toggle',
          cwd: temp.path,
          servers: {
            'proj-off': McpServer(
              name: 'proj-off',
              scope: 'user',
              config: const {
                'command': 'npx',
                'args': ['-y', '@scope/proj-off'],
              },
            ),
          },
          projectDisabledServers: const {'proj-off'},
        ),
      );
      final hubCfg = hubServer.serverConfigFor(
        'sess-toggle',
        'proj-off',
        scope: 'user',
        originalType: 'stdio',
      );
      final h = await Harness.start(
        projectDisabledMcpServers: const ['proj-off'],
        hubMcpServers: {'proj-off': hubCfg},
      );
      addTearDown(h.dispose);

      // 1. Startup: disabled in ~/.claude.json -> status is disabled, 0 spawns.
      var status = await h.request('mcp_status');
      var entry = (status['mcpServers']! as List).single as Map;
      expect(entry['status'], 'disabled');
      expect(spawns, 0);

      // 2. Toggle ON via mcp_toggle (even without out-of-band lease RPC,
      //    McpManager syncs Hub via hubMcpProjectToggleHeader).
      await h.request('mcp_toggle', {
        'serverName': 'proj-off',
        'enabled': true,
      });
      status = await h.request('mcp_status');
      entry = (status['mcpServers']! as List).single as Map;
      expect(entry['status'], 'connected');
      expect(((entry['tools']! as List).single as Map)['name'], 'ping');
      expect(pool.enabledServerNames('sess-toggle'), contains('proj-off'));

      // 3. Toggle OFF via mcp_toggle -> disconnects and disables on Hub.
      await h.request('mcp_toggle', {
        'serverName': 'proj-off',
        'enabled': false,
      });
      status = await h.request('mcp_status');
      entry = (status['mcpServers']! as List).single as Map;
      expect(entry['status'], 'disabled');
      expect(
        pool.enabledServerNames('sess-toggle'),
        isNot(contains('proj-off')),
      );

      // 4. Re-enable directly via McpManager.toggle (same path as `/mcp enable`).
      await h.engine.session.mcp.toggle('proj-off', true);
      status = await h.request('mcp_status');
      entry = (status['mcpServers']! as List).single as Map;
      expect(entry['status'], 'connected');
      expect(((entry['tools']! as List).single as Map)['name'], 'ping');
      expect(pool.enabledServerNames('sess-toggle'), contains('proj-off'));
    });

    test(
      'Customize permissions.deny initial disable marks Hub server disabled '
      'at start and apply_flag_settings restores tools on re-enable',
      () async {
        var spawns = 0;
        final pool = McpPool(
          transportFactory:
              (
                server, {
                required environment,
                required commandEnvironment,
                required cwd,
                oauth,
              }) {
                spawns++;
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
                        'serverInfo': {'name': 'cust-srv', 'version': '1.0'},
                      },
                    },
                    'tools/list' => {
                      'jsonrpc': '2.0',
                      'id': id,
                      'result': {
                        'tools': [
                          {
                            'name': 'inspect',
                            'inputSchema': {'type': 'object'},
                          },
                        ],
                      },
                    },
                    _ => {'jsonrpc': '2.0', 'id': id, 'result': {}},
                  };
                });
              },
        );
        final hubServer = await HostMcpHubServer.open(pool: pool);
        addTearDown(hubServer.close);

        pool.registerSession(
          McpSessionRegistration(
            sessionKey: 'sess-cust',
            cwd: temp.path,
            servers: {
              'cust-srv': McpServer(
                name: 'cust-srv',
                scope: 'user',
                config: const {
                  'command': 'npx',
                  'args': ['-y', '@scope/cust-srv'],
                },
              ),
            },
            deniedRules: const {'mcp__cust-srv'},
          ),
        );
        final hubCfg = hubServer.serverConfigFor(
          'sess-cust',
          'cust-srv',
          scope: 'user',
          originalType: 'stdio',
        );
        final h = await Harness.start(
          environment: {'HOME': temp.path},
          flagSettings: const {
            'permissions': {
              'deny': ['mcp__cust-srv'],
            },
          },
          hubMcpServers: {'cust-srv': hubCfg},
        );
        addTearDown(h.dispose);

        // 1. Startup: Customize-denied Hub server is cleanly `disabled` (NOT
        //    red `failed`) with 0 spawns.
        var status = await h.request('mcp_status');
        var entry = (status['mcpServers']! as List).single as Map;
        expect(entry['status'], 'disabled');
        expect(entry['error'], isNull);
        expect(spawns, 0);

        // 2. Customize re-enables mid-session: Hub filters update first (as
        //    DartCoreTransport does), then apply_flag_settings triggers
        //    McpManager.syncFlagDisabled() -> connects and restores tools!
        pool.updateSessionFilters('sess-cust', deniedRules: const {});
        await h.request('apply_flag_settings', const {
          'settings': {
            'permissions': {'deny': <String>[]},
          },
        });
        status = await h.request('mcp_status');
        entry = (status['mcpServers']! as List).single as Map;
        expect(entry['status'], 'connected');
        expect(((entry['tools']! as List).single as Map)['name'], 'inspect');

        // 3. Customize disables again -> disconnects and returns to `disabled`.
        pool.updateSessionFilters(
          'sess-cust',
          deniedRules: const {'mcp__cust-srv'},
        );
        await h.request('apply_flag_settings', const {
          'settings': {
            'permissions': {
              'deny': ['mcp__cust-srv'],
            },
          },
        });
        status = await h.request('mcp_status');
        entry = (status['mcpServers']! as List).single as Map;
        expect(entry['status'], 'disabled');
        expect(entry['tools'], isEmpty);
      },
    );

    test('evicts least-recently-used idle upstream at maxUpstreams without '
        'interrupting in-flight tool calls and shortens idle timeout under pressure', () async {
      final closedNames = <String>[];
      final callGate = Completer<void>();
      var tick = DateTime.utc(2026, 1, 1);
      final pool = McpPool(
        maxUpstreams: 2,
        idleTimeout: const Duration(seconds: 10),
        pressuredIdleTimeout: const Duration(milliseconds: 200),
        now: () => tick,
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              late _FakeMcpTransport t;
              t = _FakeMcpTransport((self, msg) async {
                final id = msg['id'];
                final method = msg['method'];
                if (method == 'initialize') {
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'protocolVersion': '2025-06-18',
                      'serverInfo': {'name': server.name, 'version': '1.0'},
                      'capabilities': {'tools': {}},
                    },
                  };
                }
                if (method == 'tools/list') {
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'tools': [
                        {
                          'name': 'ping',
                          'inputSchema': {'type': 'object'},
                        },
                      ],
                    },
                  };
                }
                if (method == 'tools/call') {
                  if (server.name == 'srv-a') {
                    await callGate.future;
                  }
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'content': [
                        {'type': 'text', 'text': server.name},
                      ],
                    },
                  };
                }
                return {'jsonrpc': '2.0', 'id': id, 'result': {}};
              });
              return _CloseTrackingFakeTransport(
                t,
                onClose: () => closedNames.add(server.name),
              );
            },
      );
      addTearDown(pool.close);

      McpServer srv(String name) => McpServer(
        name: name,
        scope: 'project',
        config: {
          'command': 'echo',
          'args': [name],
        },
      );

      pool.registerSession(
        McpSessionRegistration(
          sessionKey: 's1',
          cwd: '/repo',
          servers: {
            'srv-a': srv('srv-a'),
            'srv-b': srv('srv-b'),
            'srv-c': srv('srv-c'),
          },
        ),
      );

      // Warm srv-a and srv-b to hit maxUpstreams=2.
      await pool.handleMessage('s1', 'srv-a', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/list',
      });
      tick = tick.add(const Duration(milliseconds: 20));
      await pool.handleMessage('s1', 'srv-b', const {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      tick = tick.add(const Duration(milliseconds: 20));
      expect(pool.stats().liveUpstreamCount, 2);

      // Start an in-flight call on srv-a (the older entry): it must NOT be
      // evicted when srv-c connects; idle srv-b must be evicted instead.
      final inFlightA = pool.handleMessage('s1', 'srv-a', const {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'ping', 'arguments': {}},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await pool.handleMessage('s1', 'srv-c', const {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'tools/list',
      });
      expect(closedNames, contains('srv-b'));
      expect(closedNames, isNot(contains('srv-a')));
      expect(pool.stats().liveUpstreamCount, 2);

      // Finish srv-a call cleanly.
      callGate.complete();
      final replyA = await inFlightA;
      expect((replyA?['result'] as Map)['content'], isNotEmpty);

      // High water (2/2 >= ceil(2*3/4)) applies pressuredIdleTimeout (200ms)
      // instead of idleTimeout (10s).
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(pool.stats().liveUpstreamCount, 0);
    });

    test(
      'crossing high-water mark immediately tightens existing idle timers',
      () async {
        var tick = DateTime.utc(2026, 1, 1);
        final pool = McpPool(
          maxUpstreams: 4, // highWater = ceil(4 * 3 / 4) = 3
          idleTimeout: const Duration(seconds: 30),
          pressuredIdleTimeout: const Duration(milliseconds: 120),
          now: () => tick,
          transportFactory:
              (
                server, {
                required environment,
                required commandEnvironment,
                required cwd,
                oauth,
              }) => _FakeMcpTransport((self, msg) {
                final id = msg['id'];
                final method = msg['method'];
                if (method == 'initialize') {
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {
                      'protocolVersion': '2025-06-18',
                      'serverInfo': {'name': server.name, 'version': '1.0'},
                      'capabilities': {'tools': {}},
                    },
                  };
                }
                if (method == 'tools/list') {
                  return {
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {'tools': const <Object?>[]},
                  };
                }
                return {'jsonrpc': '2.0', 'id': id, 'result': {}};
              }),
        );
        addTearDown(pool.close);

        McpServer srv(String name) => McpServer(
          name: name,
          scope: 'project',
          config: {
            'command': 'echo',
            'args': [name],
          },
        );

        pool.registerSession(
          McpSessionRegistration(
            sessionKey: 's-hw',
            cwd: '/repo',
            servers: {'s1': srv('s1'), 's2': srv('s2'), 's3': srv('s3')},
          ),
        );

        // First two upstreams sit idle under the 30s default idleTimeout.
        await pool.handleMessage('s-hw', 's1', const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        await pool.handleMessage('s-hw', 's2', const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        });
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(pool.stats().liveUpstreamCount, 2);

        // Opening s3 crosses highWater (3/4), tightening s1 & s2 immediately.
        await pool.handleMessage('s-hw', 's3', const {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/list',
        });
        expect(pool.stats().liveUpstreamCount, 3);

        await Future<void>.delayed(const Duration(milliseconds: 280));
        expect(pool.stats().liveUpstreamCount, 0);
      },
    );
  });
}

class _CloseTrackingFakeTransport extends McpTransport {
  _CloseTrackingFakeTransport(this._inner, {required this.onClose});

  final McpTransport _inner;
  final void Function() onClose;

  @override
  Stream<Map<String, Object?>> get messages => _inner.messages;

  @override
  String? get detail => _inner.detail;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(Map<String, Object?> message) => _inner.send(message);

  @override
  Future<void> close() {
    onClose();
    return _inner.close();
  }
}

class _SlowCloseFakeTransport extends _FakeMcpTransport {
  _SlowCloseFakeTransport({
    required FutureOr<Map<String, Object?>?> Function(
      _FakeMcpTransport self,
      Map<String, Object?> message,
    )
    onMessage,
    required this.onCloseAsync,
  }) : super(onMessage);

  final Future<void> Function() onCloseAsync;

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await onCloseAsync();
    await super.close();
  }
}

class _SlowStartFakeTransport extends _FakeMcpTransport {
  _SlowStartFakeTransport({
    required this.startDelay,
    required FutureOr<Map<String, Object?>?> Function(
      _FakeMcpTransport self,
      Map<String, Object?> message,
    )
    onMessage,
  }) : super(onMessage);

  final Future<void>? startDelay;

  @override
  Future<void> start() async {
    if (startDelay != null) await startDelay;
    await super.start();
  }
}

class _FailingStartFakeTransport extends McpTransport {
  _FailingStartFakeTransport(this._gate);

  final Future<void> _gate;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  Future<void> start() => _gate;

  @override
  Future<void> send(Map<String, Object?> message) async {}

  @override
  Future<void> close() async {
    if (!_messages.isClosed) await _messages.close();
  }
}
