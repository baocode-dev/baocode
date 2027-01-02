import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/process_transport_io.dart';
import 'package:baocode/mcp/host_mcp_hub_io.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:baocode/scheduler/builtin_scheduler.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

class _FakeScheduler extends BuiltinScheduler {
  _FakeScheduler(this.binDir);

  @override
  final String binDir;

  @override
  bool get isRunning => true;

  @override
  String get baseUrl => 'http://127.0.0.1:1';

  @override
  TaskSchedulerService get service => throw UnimplementedError();

  @override
  Map<String, String> buildEnvironmentOverlay({
    Map<String, String> baseEnvironment = const {},
    String? sessionId,
  }) => BuiltinScheduler.buildOverlay(
    binDir: binDir,
    url: baseUrl,
    token: 'test-token',
    baseEnvironment: baseEnvironment,
    sessionId: sessionId,
    isWindows: Platform.isWindows,
  );

  @override
  void attachWorkspace(Workspace workspace) {}

  @override
  Future<void> stop() async {}
}

String _mockServerScript(String logPath) =>
    '''
#!/bin/sh
printf '%s\\n' "\$\$|\${BAOCODE_SESSION_ID-}|\${CLAUDE_CODE_SESSION_ID-}|\${EXPANDED_SID-}|\${EXPANDED_CSID-}" >> "$logPath"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"capabilities\\":{\\"tools\\":{}},\\"serverInfo\\":{\\"name\\":\\"mock\\",\\"version\\":\\"1.0\\"}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"ping\\",\\"inputSchema\\":{\\"type\\":\\"object\\"}}]}}"
      ;;
  esac
done
''';

Future<Map<String, Object?>> _postHub(
  String url,
  Map<String, String> headers,
  Map<String, Object?> payload,
) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(url));
    req.headers.contentType = ContentType.json;
    headers.forEach(req.headers.set);
    req.write(jsonEncode(payload));
    final res = await req.close();
    return (jsonDecode(await utf8.decodeStream(res)) as Map)
        .cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

Future<void> _waitForLines(File log, int count) async {
  for (var i = 0; i < 100; i++) {
    if (log.existsSync() &&
        log.readAsLinesSync().where((l) => l.trim().isNotEmpty).length >=
            count) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('CLI MCP hub session identity', () {
    late Directory temp;
    late String home;
    late String cwd;
    late Map<String, String> baseEnv;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('remote_claude_mcp_hub_');
      home = p.join(temp.path, 'home');
      cwd = p.join(temp.path, 'repo');
      Directory(home).createSync(recursive: true);
      Directory(cwd).createSync(recursive: true);
      baseEnv = {
        'HOME': home,
        'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      };
      BuiltinScheduler.current = _FakeScheduler(p.join(temp.path, 'bin'));
      DesktopMcpHub.hubFactory = () => HostMcpHub(
        schemaCacheFile: p.join(temp.path, 'cache', 'mcp-schema-cache.json'),
        idleTimeout: const Duration(seconds: 10),
      );
    });

    tearDown(() async {
      await DesktopMcpHub.disposeShared();
      DesktopMcpHub.hubFactory = null;
      BuiltinScheduler.current = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('buildCliMcpHubEnvironment binds prepared session id to '
        'BAOCODE_SESSION_ID and CLAUDE_CODE_SESSION_ID', () async {
      const uuidA = '11111111-2222-4333-8444-555555555555';
      const uuidB = '66666666-7777-4888-8999-aaaaaaaaaaaa';
      final fresh = ProcessTransport.prepareScheduleLaunch(
        ClaudeLaunch(cwd: cwd),
        schedulerAvailable: true,
        generateUuid: () => uuidA,
      );
      final repeated = ProcessTransport.prepareScheduleLaunch(
        fresh.launch,
        schedulerAvailable: true,
        generateUuid: () => throw StateError('must not allocate a second id'),
      );
      expect(repeated.sessionId, uuidA);
      expect(
        repeated.launch.arguments.where((a) => a == '--session-id'),
        hasLength(1),
      );
      expect(
        repeated.launch.arguments,
        containsAllInOrder(['--session-id', uuidA]),
      );

      Future<Map<String, String>> envFor(
        ClaudeLaunch launch,
        String? sessionId,
      ) => buildCliMcpHubEnvironment(
        launch,
        sessionId: sessionId,
        baseEnvironment: baseEnv,
        proxyEnvironment: const {},
        certificatesEnvironment: const {},
        bashEnvironment: const {},
      );

      final freshEnv = await envFor(fresh.launch, fresh.sessionId);
      expect(freshEnv[ScheduleEnvironmentVariables.sessionId], uuidA);
      expect(freshEnv['CLAUDE_CODE_SESSION_ID'], uuidA);

      final resumed = ProcessTransport.prepareScheduleLaunch(
        ClaudeLaunch(cwd: cwd, resume: uuidB),
        schedulerAvailable: true,
        generateUuid: () => throw StateError('must not allocate on resume'),
      );
      expect(resumed.sessionId, uuidB);
      final resumedEnv = await envFor(resumed.launch, resumed.sessionId);
      expect(resumedEnv[ScheduleEnvironmentVariables.sessionId], uuidB);
      expect(resumedEnv['CLAUDE_CODE_SESSION_ID'], uuidB);
      expect(resumed.launch.arguments, containsAllInOrder(['--resume', uuidB]));

      BuiltinScheduler.current = null;
      final withoutScheduler = await envFor(fresh.launch, fresh.sessionId);
      expect(withoutScheduler[ScheduleEnvironmentVariables.sessionId], uuidA);
      expect(withoutScheduler['CLAUDE_CODE_SESSION_ID'], uuidA);
      expect(
        withoutScheduler.containsKey(ScheduleEnvironmentVariables.url),
        isFalse,
      );

      final none = await envFor(ClaudeLaunch(cwd: cwd), null);
      expect(none.containsKey(ScheduleEnvironmentVariables.sessionId), isFalse);
      expect(none.containsKey('CLAUDE_CODE_SESSION_ID'), isFalse);
    });

    test('two sessions with isolated stdio MCP each receive their own real '
        'session UUIDs', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final log = File(p.join(temp.path, 'isolated_env.log'))
          ..writeAsStringSync('');
        final script = File(p.join(temp.path, 'isolated_mcp.sh'))
          ..writeAsStringSync(_mockServerScript(log.path));
        await Process.run('chmod', ['+x', script.path]);
        final flagSettings = <String, Object?>{
          'mcpServers': {
            'iso-srv': {
              'command': '/bin/sh',
              'args': [script.path],
              'isolated': true,
              'env': {
                'EXPANDED_SID': r'${BAOCODE_SESSION_ID}',
                'EXPANDED_CSID': r'${CLAUDE_CODE_SESSION_ID}',
              },
            },
          },
        };

        Future<({HostMcpSessionLease lease, String uuid})> register(
          String uuid,
        ) async {
          final launch = ProcessTransport.prepareScheduleLaunch(
            ClaudeLaunch(cwd: cwd),
            schedulerAvailable: true,
            generateUuid: () => uuid,
          ).launch;
          final env = await buildCliMcpHubEnvironment(
            launch,
            sessionId: uuid,
            baseEnvironment: baseEnv,
            proxyEnvironment: const {},
            certificatesEnvironment: const {},
            bashEnvironment: const {},
          );
          final reg = await DesktopMcpHub.registerLocalSession(
            environment: env,
            cwd: cwd,
            flagSettings: flagSettings,
          );
          final lease = reg.lease!;
          addTearDown(lease.dispose);
          return (lease: lease, uuid: uuid);
        }

        const uuidA = 'aaaaaaaa-1111-4222-8333-444444444444';
        const uuidB = 'bbbbbbbb-1111-4222-8333-444444444444';
        final a = await register(uuidA);
        final b = await register(uuidB);

        for (final reg in [a, b]) {
          final cfg = reg.lease.hubServerConfigs['iso-srv']!;
          final res = await _postHub(
            cfg['url']! as String,
            (cfg['headers']! as Map).cast<String, String>(),
            const {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'},
          );
          expect(res['error'], isNull);
        }
        await _waitForLines(log, 2);
        final lines = log
            .readAsLinesSync()
            .where((l) => l.trim().isNotEmpty)
            .toList();
        expect(lines, hasLength(2));
        final bySession = {
          for (final line in lines) line.split('|')[1]: line.split('|'),
        };
        for (final uuid in [uuidA, uuidB]) {
          final fields = bySession[uuid];
          expect(fields, isNotNull, reason: 'missing spawn for $uuid');
          expect(fields![2], uuid);
          expect(fields[3], uuid);
          expect(fields[4], uuid);
        }
      }, _RealHttpOverrides());
    }, skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null);

    test(
      'shared stdio MCP strips BAOCODE_SESSION_ID and CLAUDE_CODE_SESSION_ID '
      'across sessions',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final log = File(p.join(temp.path, 'shared_env.log'))
            ..writeAsStringSync('');
          final script = File(p.join(temp.path, 'shared_mcp.sh'))
            ..writeAsStringSync(_mockServerScript(log.path));
          await Process.run('chmod', ['+x', script.path]);
          final flagSettings = <String, Object?>{
            'mcpServers': {
              'shared-srv': {
                'command': '/bin/sh',
                'args': [script.path],
              },
            },
          };

          const uuidA = 'cccccccc-1111-4222-8333-444444444444';
          const uuidB = 'dddddddd-1111-4222-8333-444444444444';
          for (final uuid in [uuidA, uuidB]) {
            final launch = ProcessTransport.prepareScheduleLaunch(
              ClaudeLaunch(cwd: cwd),
              schedulerAvailable: true,
              generateUuid: () => uuid,
            ).launch;
            final env = await buildCliMcpHubEnvironment(
              launch,
              sessionId: uuid,
              baseEnvironment: baseEnv,
              proxyEnvironment: const {},
              certificatesEnvironment: const {},
              bashEnvironment: const {},
            );
            final reg = await DesktopMcpHub.registerLocalSession(
              environment: env,
              cwd: cwd,
              flagSettings: flagSettings,
            );
            final lease = reg.lease!;
            addTearDown(lease.dispose);
            final cfg = lease.hubServerConfigs['shared-srv']!;
            final res = await _postHub(
              cfg['url']! as String,
              (cfg['headers']! as Map).cast<String, String>(),
              const {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'},
            );
            expect(res['error'], isNull);
          }
          await _waitForLines(log, 1);
          final lines = log
              .readAsLinesSync()
              .where((l) => l.trim().isNotEmpty)
              .toList();
          expect(lines, hasLength(1), reason: 'shared upstream must be reused');
          final fields = lines.single.split('|');
          expect(fields[1], isEmpty);
          expect(fields[2], isEmpty);
          expect(lines.single, isNot(contains(uuidA)));
          expect(lines.single, isNot(contains(uuidB)));
        }, _RealHttpOverrides());
      },
      skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null,
    );

    test('MCP config referencing CLAUDE_CODE_SESSION_ID is isolated', () {
      expect(
        McpPool.classifyScope(
          McpServer(
            name: 'srv',
            scope: 'user',
            config: const {
              'command': 'npx',
              'args': ['-y', '@scope/pkg'],
              'env': {'SID': r'${CLAUDE_CODE_SESSION_ID}'},
            },
          ),
        ),
        McpPoolScope.isolated,
      );
    });
  });
}
