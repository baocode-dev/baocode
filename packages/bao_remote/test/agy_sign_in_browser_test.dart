import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('patchAgyOnboardingUrl', () {
    test('appends useWebSocket=false to loopback ACP onboarding URLs', () {
      expect(
        patchAgyOnboardingUrl(
          'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1',
        ),
        'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
      );
      expect(
        patchAgyOnboardingUrl(
          'http://localhost:8080/onboarding?acpOnboarding=1',
        ),
        'http://localhost:8080/onboarding?acpOnboarding=1&useWebSocket=false',
      );
      expect(
        patchAgyOnboardingUrl(
          'http://[::1]:8080/onboarding?acpOnboarding=1&foo=bar',
        ),
        'http://[::1]:8080/onboarding?acpOnboarding=1&foo=bar&useWebSocket=false',
      );
    });

    test('inserts before fragment and keeps existing encoding verbatim', () {
      expect(
        patchAgyOnboardingUrl(
          'http://127.0.0.1:60725/onboarding?login=true&next=%2Fchat&acpOnboarding=1#step=2',
        ),
        'http://127.0.0.1:60725/onboarding?login=true&next=%2Fchat&acpOnboarding=1&useWebSocket=false#step=2',
      );
    });

    test('returns null when already parameterized or not affected', () {
      const unchanged = [
        '',
        'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
        'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=true',
        'http://127.0.0.1:60725/onboarding?useWebSocket=false&acpOnboarding=1',
        'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=10',
        'http://127.0.0.1:60725/onboarding?login=true',
        'http://127.0.0.1:60725/other/onboarding?acpOnboarding=1',
        'http://127.0.0.1/onboarding?acpOnboarding=1',
        'http://127.0.0.1:0/onboarding?acpOnboarding=1',
        'https://127.0.0.1:60725/onboarding?acpOnboarding=1',
        'http://example.com:60725/onboarding?acpOnboarding=1',
        'http://127.0.0.1:80@evil.com/onboarding?acpOnboarding=1',
        'https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback',
      ];
      for (final url in unchanged) {
        expect(patchAgyOnboardingUrl(url), isNull, reason: url);
      }
    });
  });

  group('extractAgyOnboardingLogUrl', () {
    test('extracts and patches glog browser-open line including CRLF', () {
      expect(
        extractAgyOnboardingLogUrl(
          'I1216 18:14:01.789715      41 manager.go:1220] Opening browser for Google sign-in: http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1\r',
        ),
        'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
      );
      expect(
        extractAgyOnboardingLogUrl(
          'I1216 18:14:01.789715      41 manager.go:1220] Opening browser for Google sign-in: http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
        ),
        isNull,
      );
      expect(
        extractAgyOnboardingLogUrl(
          'I1216 18:14:01.789715      41 serve.go:30] Starting ACP server',
        ),
        isNull,
      );
    });
  });

  group('isAgyWebSocketOnboardingRegression', () {
    test(
      'matches versions >= 1.5.32 and defaults unknown versions to true',
      () {
        expect(isAgyWebSocketOnboardingRegression('1.5.25'), isFalse);
        expect(isAgyWebSocketOnboardingRegression('1.5.31'), isFalse);
        expect(isAgyWebSocketOnboardingRegression('1.4.99'), isFalse);
        expect(isAgyWebSocketOnboardingRegression('1.5.32'), isTrue);
        expect(isAgyWebSocketOnboardingRegression('v1.5.32'), isTrue);
        expect(isAgyWebSocketOnboardingRegression('1.5.33'), isTrue);
        expect(isAgyWebSocketOnboardingRegression('1.6.0'), isTrue);
        expect(isAgyWebSocketOnboardingRegression('2.0.0'), isTrue);
        expect(isAgyWebSocketOnboardingRegression(null), isTrue);
        expect(isAgyWebSocketOnboardingRegression(''), isTrue);
        expect(isAgyWebSocketOnboardingRegression('custom'), isTrue);
      },
    );
  });

  group('isAgyOnboardingWebSocketMissing', () {
    test('returns true only when /connect-websocket returns 200 text/html', () async {
      var status = HttpStatus.ok;
      var contentType = ContentType.html;
      String? seenUpgrade;
      String? seenPath;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        seenPath = req.uri.path;
        seenUpgrade = req.headers.value(HttpHeaders.upgradeHeader);
        req.response.statusCode = status;
        req.response.headers.contentType = contentType;
        req.response.write('<html></html>');
        await req.response.close();
      });

      final url = Uri.parse(
        'http://127.0.0.1:${server.port}/onboarding?login=true&acpOnboarding=1',
      );
      expect(await isAgyOnboardingWebSocketMissing(url), isTrue);
      expect(seenPath, '/connect-websocket');
      expect(seenUpgrade, 'websocket');

      status = HttpStatus.badRequest;
      expect(await isAgyOnboardingWebSocketMissing(url), isFalse);

      status = HttpStatus.forbidden;
      expect(await isAgyOnboardingWebSocketMissing(url), isFalse);

      status = HttpStatus.ok;
      contentType = ContentType.json;
      expect(await isAgyOnboardingWebSocketMissing(url), isFalse);
    });
  });

  group('AgySignInBrowserShim', () {
    test('rewrites onboarding URLs, preserves other calls, restores PATH, and cleans up', () async {
      final root = await Directory.systemTemp.createTemp('agy-shim-test-');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final realBin = await Directory(p.join(root.path, 'real bin')).create();
      final outFile = File(p.join(root.path, 'out.txt'));
      final realLauncher = File(p.join(realBin.path, 'fake-open'));
      await realLauncher.writeAsString('''#!/bin/sh
printf 'PATH=%s\\nORIG=%s\\nARGC=%d\\n' "\$PATH" "\${BAOCODE_AGY_ORIG_PATH-UNSET}" "\$#" > "\$TEST_OUT"
for arg in "\$@"; do
  printf 'ARG=%s\\n' "\$arg" >> "\$TEST_OUT"
done
''');
      await Process.run('chmod', ['700', realLauncher.path]);

      final origPath = '${realBin.path}:/usr/bin:/bin';
      final shim = await AgySignInBrowserShim.prepare(
        {'PATH': origPath, 'TEST_OUT': outFile.path},
        parent: root,
        launcher: 'fake-open',
      );
      expect(shim, isNotNull);
      final shimDir = shim!.directory;

      Future<Map<String, Object>> invoke(List<String> args) async {
        if (outFile.existsSync()) outFile.deleteSync();
        final result = await Process.run(
          'fake-open',
          args,
          environment: shim.environment,
          includeParentEnvironment: false,
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final lines = const LineSplitter().convert(
          await outFile.readAsString(),
        );
        return {
          'PATH': lines[0].substring('PATH='.length),
          'ORIG': lines[1].substring('ORIG='.length),
          'ARGS': [
            for (final line in lines.skip(3)) line.substring('ARG='.length),
          ],
        };
      }

      final cases = <(List<String>, List<String>)>[
        (
          ['http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1'],
          [
            'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
          ],
        ),
        (
          ['http://localhost:8080/onboarding?acpOnboarding=1'],
          [
            'http://localhost:8080/onboarding?acpOnboarding=1&useWebSocket=false',
          ],
        ),
        (
          ['http://[::1]:8080/onboarding?acpOnboarding=1&foo=bar#step=2'],
          [
            'http://[::1]:8080/onboarding?acpOnboarding=1&foo=bar&useWebSocket=false#step=2',
          ],
        ),
        (
          [
            'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=true',
          ],
          [
            'http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=1&useWebSocket=true',
          ],
        ),
        (
          ['http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=10'],
          ['http://127.0.0.1:60725/onboarding?login=true&acpOnboarding=10'],
        ),
        (
          ['http://127.0.0.1:60725/foo/onboarding?acpOnboarding=1'],
          ['http://127.0.0.1:60725/foo/onboarding?acpOnboarding=1'],
        ),
        (
          ['http://127.0.0.1:80@evil.com/onboarding?acpOnboarding=1'],
          ['http://127.0.0.1:80@evil.com/onboarding?acpOnboarding=1'],
        ),
        (
          ['http://127.0.0.1:0/onboarding?acpOnboarding=1'],
          ['http://127.0.0.1:0/onboarding?acpOnboarding=1'],
        ),
        (
          [
            'https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcb',
          ],
          [
            'https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcb',
          ],
        ),
        (
          ['-a', 'Safari', 'http://127.0.0.1:60725/onboarding?acpOnboarding=1'],
          ['-a', 'Safari', 'http://127.0.0.1:60725/onboarding?acpOnboarding=1'],
        ),
      ];

      for (final (input, expected) in cases) {
        final seen = await invoke(input);
        expect(seen['PATH'], origPath);
        expect(seen['ORIG'], 'UNSET');
        expect(seen['ARGS'], expected, reason: '$input');
      }

      await shim.dispose();
      expect(shimDir.existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'POSIX shell shim' : false);
  });

  group('AgyOnboardingLogWatcher', () {
    test('opens patched URL once after full line is written', () async {
      final root = await Directory.systemTemp.createTemp('agy-log-test-');
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final opened = <String>[];
      final firstOpened = Completer<String>();
      final watcher = await AgyOnboardingLogWatcher.start(
        parent: root,
        pollInterval: const Duration(milliseconds: 15),
        openDelay: const Duration(milliseconds: 10),
        isWebSocketMissing: (_) async => true,
        onUrl: (url) async {
          opened.add(url);
          if (!firstOpened.isCompleted) firstOpened.complete(url);
        },
      );
      expect(watcher, isNotNull);
      final logDir = watcher!.directory;
      expect(watcher.arguments, ['--log-file', watcher.logFile.path]);

      // Write partial line first; should not fire until newline arrives.
      const line =
          'I1216 18:14:01.789 manager.go:1220] Opening browser for Google sign-in: '
          'http://127.0.0.1:61000/onboarding?login=true&acpOnboarding=1';
      await watcher.logFile.writeAsString(line.substring(0, 60));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(opened, isEmpty);

      // Finish line and duplicate it; should only open once.
      await watcher.logFile.writeAsString(
        '${line.substring(60)}\n$line\n',
        mode: FileMode.append,
      );
      final url = await firstOpened.future.timeout(const Duration(seconds: 2));
      expect(
        url,
        'http://127.0.0.1:61000/onboarding?login=true&acpOnboarding=1&useWebSocket=false',
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(opened, hasLength(1));

      await watcher.dispose();
      expect(logDir.existsSync(), isFalse);
    });

    test(
      'skips opening when /connect-websocket is present or disposed early',
      () async {
        final root = await Directory.systemTemp.createTemp('agy-log-skip-');
        addTearDown(() async {
          if (root.existsSync()) await root.delete(recursive: true);
        });
        final opened = <String>[];
        final watcher = await AgyOnboardingLogWatcher.start(
          parent: root,
          pollInterval: const Duration(milliseconds: 15),
          openDelay: Duration.zero,
          isWebSocketMissing: (_) async => false,
          onUrl: (url) async => opened.add(url),
        );
        await watcher!.logFile.writeAsString(
          'I1216 18:14:01 manager.go:1220] Opening browser for Google sign-in: '
          'http://127.0.0.1:61001/onboarding?login=true&acpOnboarding=1\n',
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(opened, isEmpty);
        await watcher.dispose();

        final delayed = await AgyOnboardingLogWatcher.start(
          parent: root,
          pollInterval: const Duration(milliseconds: 15),
          openDelay: const Duration(milliseconds: 200),
          isWebSocketMissing: (_) async => true,
          onUrl: (url) async => opened.add(url),
        );
        await delayed!.logFile.writeAsString(
          'I1216 18:14:01 manager.go:1220] Opening browser for Google sign-in: '
          'http://127.0.0.1:61002/onboarding?login=true&acpOnboarding=1\n',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await delayed.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(opened, isEmpty);
      },
    );
  });
}
