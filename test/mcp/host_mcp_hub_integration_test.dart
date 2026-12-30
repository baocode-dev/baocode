import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/extension_switches.dart';
import 'package:baocode/kernel/plugins/plugin_channel.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/mcp/host_mcp_hub_io.dart';
import 'package:baocode/models/launch_environment.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

class _FakeClaudeTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();
  final List<Map<String, Object?>> written = [];
  bool closed = false;

  void emit(Map<String, Object?> msg) {
    if (!_messages.isClosed) _messages.add(msg);
  }

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
  }

  @override
  void close() {
    closed = true;
    if (!_exited.isCompleted) _exited.complete();
    if (!_messages.isClosed) unawaited(_messages.close());
  }

  @override
  Future<void> get exited => _exited.future;
}

class _MockPluginChannel implements PluginTransportChannel {
  _MockPluginChannel(this._onFrame);

  final FutureOr<void> Function(_MockPluginChannel ch, Map<String, Object?> msg)
  _onFrame;
  final StreamController<String> _stdout = StreamController<String>();
  final StreamController<String> _stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();

  void sendResult(Object id, Object? result) {
    if (!_stdout.isClosed) {
      _stdout.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line) as Map<String, Object?>;
    _onFrame(this, decoded);
  }

  @override
  Future<void> close() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

void main() {
  group('DesktopMcpHub & ClaudeLaunch integration', () {
    late Directory temp;
    late String home;
    late String cwd;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('desktop_mcp_hub_');
      home = p.join(temp.path, 'home');
      cwd = p.join(temp.path, 'repo');
      Directory(home).createSync(recursive: true);
      Directory(cwd).createSync(recursive: true);
      DesktopMcpHub.hubFactory = () => HostMcpHub(
        schemaCacheFile: p.join(temp.path, 'cache', 'mcp-schema-cache.json'),
        idleTimeout: const Duration(seconds: 10),
      );
    });

    tearDown(() async {
      await DesktopMcpHub.disposeShared();
      DesktopMcpHub.hubFactory = null;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('registerLocalSession returns null lease when no stdio servers exist '
        'and separates stdio vs remote HTTP servers when configured', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final env = {
          'HOME': home,
          'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
        };

        // 1. Only HTTP server configured -> zero stdio lease, hub not started.
        File(p.join(home, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'remote-only': {'type': 'http', 'url': 'https://mcp.example.com'},
            },
          }),
        );
        final noStdio = await DesktopMcpHub.registerLocalSession(
          environment: env,
          cwd: cwd,
        );
        expect(noStdio.lease, isNull);
        expect(noStdio.remoteServers.keys, ['remote-only']);
        expect((await DesktopMcpHub.sharedStats()).sessionCount, 0);

        // 2. Mixed stdio + HTTP -> stdio goes into shared HostMcpHub lease,
        //    HTTP stays in remoteServers, and lease.dispose() revokes the route.
        File(p.join(home, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'local-npx': {
                'command': 'npx',
                'args': ['-y', '@mastergo/vibe-mcp'],
              },
              'remote-http': {'type': 'http', 'url': 'https://mcp.example.com'},
            },
          }),
        );
        final mixed = await DesktopMcpHub.registerLocalSession(
          environment: env,
          cwd: cwd,
        );
        expect(mixed.lease, isNotNull);
        expect(mixed.lease!.hubServerConfigs.keys, ['local-npx']);
        expect(
          mixed.lease!.hubServerConfigs['local-npx']!['baocodeHub'],
          isTrue,
        );
        expect(
          mixed.lease!.hubServerConfigs['local-npx']!['originalType'],
          'stdio',
        );
        expect(mixed.remoteServers.keys, ['remote-http']);
        // Registering spawns 0 upstream processes.
        final stats = await DesktopMcpHub.sharedStats();
        expect(stats.sessionCount, 1);
        expect(stats.liveUpstreamCount, 0);

        // Disposing the lease revokes the HTTP route immediately (404).
        final endpointUrl = Uri.parse(
          mixed.lease!.hubServerConfigs['local-npx']!['url']! as String,
        );
        final headers =
            (mixed.lease!.hubServerConfigs['local-npx']!['headers']! as Map)
                .cast<String, String>();
        await mixed.lease!.dispose();
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final req = await client.postUrl(endpointUrl);
        req.headers.contentType = ContentType.json;
        headers.forEach(req.headers.set);
        req.write(
          jsonEncode(const {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'}),
        );
        final res = await req.close();
        await res.drain<void>();
        expect(res.statusCode, HttpStatus.notFound);
      }, _RealHttpOverrides());
    });

    test('ClaudeLaunch.withMcpConfigFile emits --strict-mcp-config and '
        '--mcp-config <file> without altering default arguments', () {
      const base = ClaudeLaunch(cwd: '/repo', sdkServers: ['baocode']);
      expect(base.arguments, isNot(contains('--strict-mcp-config')));
      expect(base.arguments, contains('--mcp-config'));

      final hubbed = base.withMcpConfigFile('/tmp/mcp-hub.json');
      final args = hubbed.arguments;
      expect(args, contains('--strict-mcp-config'));
      final idx = args.indexOf('--mcp-config');
      expect(idx, greaterThanOrEqualTo(0));
      expect(args[idx + 1], '/tmp/mcp-hub.json');
      expect(args, containsAllInOrder(['--allowedTools', 'mcp__baocode']));
    });

    test('buildCliMcpHubEnvironment merges proxy, TLS CA, bash, entrypoint, '
        'and clears inherited model vars when launch.env is set', () async {
      final launch = ClaudeLaunch(
        cwd: cwd,
        env: const {'ANTHROPIC_BASE_URL': 'http://127.0.0.1:9999'},
      );
      final env = await buildCliMcpHubEnvironment(
        launch,
        baseEnvironment: const {
          'PATH': '/usr/bin',
          'ANTHROPIC_API_KEY': 'stale-user-key',
          'CUSTOM_VAR': 'keep-me',
        },
        proxyEnvironment: const {
          'HTTP_PROXY': 'http://127.0.0.1:7890',
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
        },
        certificatesEnvironment: const {
          'NODE_EXTRA_CA_CERTS': '/etc/ssl/corp-ca.pem',
        },
        bashEnvironment: const {
          'CLAUDE_CODE_GIT_BASH_PATH': r'C:\BaoBash\bash.exe',
        },
      );
      expect(env['HTTP_PROXY'], 'http://127.0.0.1:7890');
      expect(env['HTTPS_PROXY'], 'http://127.0.0.1:7890');
      expect(env['NODE_EXTRA_CA_CERTS'], '/etc/ssl/corp-ca.pem');
      expect(env['CLAUDE_CODE_GIT_BASH_PATH'], r'C:\BaoBash\bash.exe');
      expect(env['CUSTOM_VAR'], 'keep-me');
      expect(env[ClaudeModelVariables.apiKey], '');
      expect(env['API_TIMEOUT_MS'], '360000');
    });

    test(
      'CLI hub wrapper keeps initially-disabled servers for mid-session '
      're-enable, intercepts mcp_reconnect, and redacts mcp_status',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final spawnLog = File(p.join(temp.path, 'cli_spawns.log'))
            ..writeAsStringSync('');
          final script = File(p.join(temp.path, 'cli_mock_mcp.sh'))
            ..writeAsStringSync('''
#!/bin/sh
echo "spawn:\$\$" >> "${spawnLog.path}"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"capabilities\\":{\\"tools\\":{}},\\"serverInfo\\":{\\"name\\":\\"cli-mock\\",\\"version\\":\\"1.0\\"}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"ping\\",\\"inputSchema\\":{\\"type\\":\\"object\\"}}]}}"
      ;;
  esac
done
''');
          await Process.run('chmod', ['+x', script.path]);

          final env = {
            'HOME': home,
            'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
            'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          };
          File(p.join(home, '.claude.json')).writeAsStringSync(
            jsonEncode({
              'mcpServers': {
                'toggle-srv': {
                  'command': '/bin/sh',
                  'args': [script.path],
                },
              },
            }),
          );

          // Register with toggle-srv initially disabled.
          final reg = await DesktopMcpHub.registerLocalSession(
            environment: env,
            cwd: cwd,
            disabledServers: const {'toggle-srv'},
          );
          final lease = reg.lease!;
          addTearDown(lease.dispose);

          // 1. Both lease.endpoints and buildCliMcpConfigServers MUST retain
          //    initially-disabled servers so mid-session re-enable works.
          expect(lease.endpoints.map((e) => e['name']), contains('toggle-srv'));
          final cliServers = buildCliMcpConfigServers(
            remoteServers: reg.remoteServers,
            hubServerConfigs: lease.hubServerConfigs,
            sdkServers: const ['baocode'],
          );
          expect(cliServers.keys, containsAll(['toggle-srv', 'baocode']));

          final hubUrl =
              lease.hubServerConfigs['toggle-srv']!['url']! as String;
          final hubHeaders =
              (lease.hubServerConfigs['toggle-srv']!['headers']! as Map)
                  .cast<String, String>();
          final hubToken = Uri.parse(hubUrl).pathSegments[1];

          Future<Map<String, Object?>> postHub(
            Map<String, Object?> payload,
          ) async {
            final client = HttpClient();
            try {
              final req = await client.postUrl(Uri.parse(hubUrl));
              req.headers.contentType = ContentType.json;
              hubHeaders.forEach(req.headers.set);
              req.write(jsonEncode(payload));
              final res = await req.close();
              final raw = await utf8.decodeStream(res);
              return (jsonDecode(raw) as Map).cast<String, Object?>();
            } finally {
              client.close(force: true);
            }
          }

          // Disabled at startup -> rejected with 0 spawns.
          final denied = await postHub(const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'initialize',
          });
          expect((denied['error']! as Map)['code'], -32000);
          expect(spawnLog.readAsStringSync().trim(), isEmpty);

          // Wrap a fake CLI transport with _HubLeasedClaudeTransport.
          final fakeInner = _FakeClaudeTransport();
          final wrapped = wrapHubLeasedClaudeTransport(fakeInner, lease);
          addTearDown(wrapped.close);

          // 2. Re-enable mid-session via apply_flag_settings -> lease updates
          //    BEFORE inner.write receives apply_flag_settings!
          wrapped.write({
            'type': 'control_request',
            'request_id': 'req-enable',
            'request': {
              'subtype': 'apply_flag_settings',
              'settings': const {McpBridge.disabledServersKey: <String>[]},
            },
          });
          for (var i = 0; i < 50 && fakeInner.written.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(fakeInner.written, hasLength(1));

          // Now initialize succeeds and spawns upstream #1.
          final allowed = await postHub(const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'initialize',
          });
          expect(allowed['error'], isNull);
          expect(
            spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
            hasLength(1),
          );

          // 3. mcp_reconnect intercepts and triggers Hub reconnect BEFORE
          //    forwarding to inner CLI!
          wrapped.write(const {
            'type': 'control_request',
            'request_id': 'req-recon',
            'request': {'subtype': 'mcp_reconnect', 'serverName': 'toggle-srv'},
          });
          for (var i = 0; i < 100 && fakeInner.written.length < 2; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(fakeInner.written, hasLength(2));
          expect(
            spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
            hasLength(2),
            reason:
                'mcp_reconnect must tear down & re-probe Hub upstream first',
          );

          // 4. mcp_status from inner CLI is sanitized: config.type == 'stdio',
          //    and hub URL/token are redacted from error.
          final sanitized = wrapped.messages.first;
          fakeInner.emit({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': 'req-status',
              'response': {
                'mcpServers': [
                  {
                    'name': 'toggle-srv',
                    'status': 'failed',
                    'error': 'POST $hubUrl failed (Bearer $hubToken)',
                    'config': {'type': 'http', 'url': hubUrl},
                  },
                ],
              },
            },
          });
          final msg = await sanitized;
          final srvOut =
              ((((msg['response']! as Map)['response']! as Map)['mcpServers']!
                          as List)
                      .single
                  as Map);
          expect(srvOut['config'], {'type': 'stdio'});
          expect('${srvOut['error']}', isNot(contains(hubToken)));
          expect('${srvOut['error']}', isNot(contains('/mcp/')));
        }, _RealHttpOverrides());
      },
      skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null,
    );

    test('CLI hub wrapper hides initial Customize-disabled red error, '
        'auto-reconnects on apply_flag_settings re-enable, syncs mcp_toggle, '
        'and redacts mcp_status', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final spawnLog = File(p.join(temp.path, 'cli_customize_spawns.log'))
          ..writeAsStringSync('');
        final script = File(p.join(temp.path, 'cli_customize_mcp.sh'))
          ..writeAsStringSync('''
#!/bin/sh
echo "spawn:\$\$" >> "${spawnLog.path}"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"capabilities\\":{\\"tools\\":{}},\\"serverInfo\\":{\\"name\\":\\"cust-cli\\",\\"version\\":\\"1.0\\"}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"inspect\\",\\"inputSchema\\":{\\"type\\":\\"object\\"}}]}}"
      ;;
  esac
done
''');
        await Process.run('chmod', ['+x', script.path]);

        final env = {
          'HOME': home,
          'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        };
        File(p.join(home, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'cust-srv': {
                'command': '/bin/sh',
                'args': [script.path],
              },
              'proj-off': {
                'command': '/bin/sh',
                'args': [script.path],
              },
            },
            'projects': {
              cwd: {
                'disabledMcpServers': ['proj-off'],
              },
            },
          }),
        );

        final reg = await DesktopMcpHub.registerLocalSession(
          environment: env,
          cwd: cwd,
          deniedRules: const {'mcp__cust-srv'},
        );
        final lease = reg.lease!;
        addTearDown(lease.dispose);

        final fakeInner = _FakeClaudeTransport();
        final wrapped = wrapHubLeasedClaudeTransport(
          fakeInner,
          lease,
          null,
          reg.projectDisabledServers,
          const {},
          const {'mcp__cust-srv'},
        );
        addTearDown(wrapped.close);

        // 1. CLI startup mcp_status reports failed due to hub -32000 ->
        //    wrapper presents Customize-disabled server cleanly as `disabled`.
        final custUrl = lease.hubServerConfigs['cust-srv']!['url']! as String;
        final custHeaders =
            (lease.hubServerConfigs['cust-srv']!['headers']! as Map)
                .cast<String, String>();
        final projUrl = lease.hubServerConfigs['proj-off']!['url']! as String;
        final projHeaders =
            (lease.hubServerConfigs['proj-off']!['headers']! as Map)
                .cast<String, String>();

        final startupStatusFuture = wrapped.messages.first;
        fakeInner.emit({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': 'req-start',
            'response': {
              'mcpServers': [
                {
                  'name': 'cust-srv',
                  'status': 'failed',
                  'error': 'MCP server "cust-srv" is disabled ($custUrl)',
                  'config': {'type': 'http', 'url': custUrl},
                },
                {
                  'name': 'proj-off',
                  'status': 'failed',
                  'error': 'MCP server "proj-off" is disabled ($projUrl)',
                  'config': {'type': 'http', 'url': projUrl},
                },
              ],
            },
          },
        });
        final startupMsg = await startupStatusFuture;
        final serversOut =
            ((((startupMsg['response']! as Map)['response']!
                        as Map)['mcpServers']!
                    as List)
                .cast<Map<Object?, Object?>>());
        for (final srv in serversOut) {
          expect(srv['status'], 'disabled');
          expect(srv['error'], isNull);
          expect(srv['tools'], isEmpty);
          expect(srv['config'], {'type': 'stdio'});
        }

        // 2. Customize re-enables cust-srv via apply_flag_settings ->
        //    wrapper forwards apply_flag_settings AND auto-issues internal
        //    mcp_reconnect for cust-srv (NOT proj-off), and swallows its reply!
        final received = <Map<String, Object?>>[];
        final sub = wrapped.messages.listen(received.add);
        addTearDown(sub.cancel);

        wrapped.write(const {
          'type': 'control_request',
          'request_id': 'req-reenable',
          'request': {
            'subtype': 'apply_flag_settings',
            'settings': {
              'permissions': {'deny': <String>[]},
            },
          },
        });
        for (var i = 0; i < 60 && fakeInner.written.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        expect(fakeInner.written, hasLength(2));
        expect(
          (fakeInner.written[0]['request']! as Map)['subtype'],
          'apply_flag_settings',
        );
        final autoReconnect = fakeInner.written[1];
        expect((autoReconnect['request']! as Map)['subtype'], 'mcp_reconnect');
        expect((autoReconnect['request']! as Map)['serverName'], 'cust-srv');
        final internalReqId = autoReconnect['request_id']! as String;

        // Swallows internal synthetic reconnect response; passes normal ones.
        fakeInner.emit({
          'type': 'control_response',
          'response': {'subtype': 'success', 'request_id': internalReqId},
        });
        fakeInner.emit(const {
          'type': 'control_response',
          'response': {'subtype': 'success', 'request_id': 'req-reenable'},
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(received, hasLength(1));
        expect(
          (received.single['response']! as Map)['request_id'],
          'req-reenable',
        );

        Future<Map<String, Object?>> postUrl(
          String url,
          Map<String, String> headers,
          Map<String, Object?> body,
        ) async {
          final client = HttpClient();
          try {
            final req = await client.postUrl(Uri.parse(url));
            req.headers.contentType = ContentType.json;
            headers.forEach(req.headers.set);
            req.write(jsonEncode(body));
            final res = await req.close();
            return (jsonDecode(await utf8.decodeStream(res)) as Map)
                .cast<String, Object?>();
          } finally {
            client.close(force: true);
          }
        }

        // Hub immediately allows initialize + tools/list on cust-srv now!
        final custInit = await postUrl(custUrl, custHeaders, const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
        });
        expect(custInit['error'], isNull);

        // 3. mcp_toggle(proj-off, true) updates Hub projectDisabledServers
        //    BEFORE forwarding mcp_toggle to CLI.
        wrapped.write(const {
          'type': 'control_request',
          'request_id': 'req-toggle-on',
          'request': {
            'subtype': 'mcp_toggle',
            'serverName': 'proj-off',
            'enabled': true,
          },
        });
        for (var i = 0; i < 60 && fakeInner.written.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        expect(
          (fakeInner.written[2]['request']! as Map)['subtype'],
          'mcp_toggle',
        );
        final projInit = await postUrl(projUrl, projHeaders, const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'initialize',
        });
        expect(projInit['error'], isNull);
      }, _RealHttpOverrides());
    }, skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null);

    test('PluginClaudeTransport (claude-stream) intercepts mcp_reconnect for '
        'Hub-managed stdio servers', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final spawnLog = File(p.join(temp.path, 'plugin_spawns.log'))
          ..writeAsStringSync('');
        final script = File(p.join(temp.path, 'plugin_mock_mcp.sh'))
          ..writeAsStringSync('''
#!/bin/sh
echo "spawn:\$\$" >> "${spawnLog.path}"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"capabilities\\":{\\"tools\\":{}},\\"serverInfo\\":{\\"name\\":\\"plg-mock\\",\\"version\\":\\"1.0\\"}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"hello\\",\\"inputSchema\\":{\\"type\\":\\"object\\"}}]}}"
      ;;
  esac
done
''');
        await Process.run('chmod', ['+x', script.path]);

        final env = {
          'HOME': home,
          'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        };
        File(p.join(home, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'plg-stdio': {
                'command': '/bin/sh',
                'args': [script.path],
              },
            },
          }),
        );

        final process = PluginProcess(
          pluginId: 'test-plg',
          pluginDir: temp.path,
          entryPath: 'src/index.ts',
          pluginDataDir: p.join(temp.path, 'data'),
          logsDir: p.join(temp.path, 'logs'),
          channelFactory: (_) async => _MockPluginChannel((ch, msg) {
            final id = msg['id'];
            if (id == null) return;
            switch (msg['method']) {
              case 'initialize':
                ch.sendResult(id, {'protocolVersion': 2});
              case 'session/create':
              case 'session/dispose':
              case 'shutdown':
                ch.sendResult(id, {'ok': true});
              case 'session/rawControl':
                ch.sendResult(id, const <String, Object?>{});
            }
          }),
        );
        addTearDown(process.stop);

        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(
            cwd: cwd,
            switches: const ExtensionSwitches(disabledServers: {}),
          ),
          pluginId: 'test-plg',
          label: 'TestPlg',
          protocolMode: 'claude-stream',
          store: SessionStore(sessionId: 'plg-s1', cwd: cwd),
          environment: env,
          brief: const ForeignBrief(),
          createKernel: (ctx) => PluginKernel(
            descriptor: KernelDescriptor(
              id: 'test-plg',
              label: 'TestPlg',
              icon: Icons.hub_outlined,
              description: 'Test',
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: process,
            instanceId: 'inst-plg-1',
            initialCapabilities: const {KernelCapability.mcp},
          ),
        );
        addTearDown(transport.close);

        final responses = <String, Map<String, Object?>>{};
        final sub = transport.messages.listen((msg) {
          if (msg['type'] == 'control_response') {
            final r = (msg['response']! as Map).cast<String, Object?>();
            responses[r['request_id']! as String] = r;
          }
        });
        addTearDown(sub.cancel);

        Future<Map<String, Object?>> control(
          String id,
          String subtype, [
          Map<String, Object?> extra = const {},
        ]) async {
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, ...extra},
          });
          for (var i = 0; i < 150 && !responses.containsKey(id); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          return responses.remove(id)!;
        }

        await control('c1', 'initialize', const {'sdkMcpServers': <String>[]});
        expect(spawnLog.readAsStringSync().trim(), isEmpty);

        // Sending mcp_reconnect for a Hub-managed stdio server MUST trigger
        // Hub reconnect (cold-probing upstream #1) and return success.
        final r1 = await control('c2', 'mcp_reconnect', const {
          'serverName': 'plg-stdio',
        });
        expect(r1['subtype'], 'success');
        expect(
          spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
          hasLength(1),
        );

        // Second mcp_reconnect invalidates cache and respawns upstream #2.
        final r2 = await control('c3', 'mcp_reconnect', const {
          'serverName': 'plg-stdio',
        });
        expect(r2['subtype'], 'success');
        expect(
          spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
          hasLength(2),
        );
      }, _RealHttpOverrides());
    }, skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null);

    test('PluginClaudeTransport (ACP non-stream) intercepts mcp_reconnect for '
        'Hub-managed stdio servers', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final spawnLog = File(p.join(temp.path, 'acp_spawns.log'))
          ..writeAsStringSync('');
        final script = File(p.join(temp.path, 'acp_mock_mcp.sh'))
          ..writeAsStringSync('''
#!/bin/sh
echo "spawn:\$\$" >> "${spawnLog.path}"
while IFS= read -r line; do
  case "\$line" in
    *'"method":"initialize"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"protocolVersion\\":\\"2025-06-18\\",\\"capabilities\\":{\\"tools\\":{}},\\"serverInfo\\":{\\"name\\":\\"acp-mock\\",\\"version\\":\\"1.0\\"}}}"
      ;;
    *'"method":"tools/list"'*)
      id=\$(echo "\$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
      echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":\$id,\\"result\\":{\\"tools\\":[{\\"name\\":\\"hello\\",\\"inputSchema\\":{\\"type\\":\\"object\\"}}]}}"
      ;;
  esac
done
''');
        await Process.run('chmod', ['+x', script.path]);

        final env = {
          'HOME': home,
          'CLAUDE_CONFIG_DIR': p.join(home, '.claude'),
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        };
        File(p.join(home, '.claude.json')).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'acp-stdio': {
                'command': '/bin/sh',
                'args': [script.path],
              },
            },
          }),
        );

        final process = PluginProcess(
          pluginId: 'test-acp',
          pluginDir: temp.path,
          entryPath: 'src/index.ts',
          pluginDataDir: p.join(temp.path, 'data'),
          logsDir: p.join(temp.path, 'logs'),
          channelFactory: (_) async => _MockPluginChannel((ch, msg) {
            final id = msg['id'];
            if (id == null) return;
            switch (msg['method']) {
              case 'initialize':
                ch.sendResult(id, {'protocolVersion': 2});
              case 'session/create':
              case 'session/dispose':
              case 'shutdown':
                ch.sendResult(id, {'ok': true});
              case 'session/mcp':
                ch.sendResult(id, {'ok': true});
            }
          }),
        );
        addTearDown(process.stop);

        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(cwd: cwd),
          pluginId: 'test-acp',
          label: 'TestAcp',
          store: SessionStore(sessionId: 'acp-s1', cwd: cwd),
          environment: env,
          brief: const ForeignBrief(),
          createKernel: (ctx) => PluginKernel(
            descriptor: KernelDescriptor(
              id: 'test-acp',
              label: 'TestAcp',
              icon: Icons.hub_outlined,
              description: 'Test',
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: process,
            instanceId: 'inst-acp-1',
            initialCapabilities: const {KernelCapability.mcp},
          ),
        );
        addTearDown(transport.close);

        final responses = <String, Map<String, Object?>>{};
        final sub = transport.messages.listen((msg) {
          if (msg['type'] == 'control_response') {
            final r = (msg['response']! as Map).cast<String, Object?>();
            responses[r['request_id']! as String] = r;
          }
        });
        addTearDown(sub.cancel);

        Future<Map<String, Object?>> control(
          String id,
          String subtype, [
          Map<String, Object?> extra = const {},
        ]) async {
          transport.write({
            'type': 'control_request',
            'request_id': id,
            'request': {'subtype': subtype, ...extra},
          });
          for (var i = 0; i < 150 && !responses.containsKey(id); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          return responses.remove(id)!;
        }

        await control('a1', 'initialize', const {'sdkMcpServers': <String>[]});
        final r1 = await control('a2', 'mcp_reconnect', const {
          'serverName': 'acp-stdio',
        });
        expect(r1['subtype'], 'success');
        expect(
          spawnLog.readAsLinesSync().where((l) => l.trim().isNotEmpty),
          hasLength(1),
        );
      }, _RealHttpOverrides());
    }, skip: Platform.isWindows ? 'POSIX /bin/sh mock stdio MCP script' : null);
  });
}
