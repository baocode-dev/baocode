import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/mcp/host_mcp_hub_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _RealHttpOverrides extends HttpOverrides {}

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
  });
}
