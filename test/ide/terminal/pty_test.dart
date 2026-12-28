@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/ide/terminal/pty.dart';
import 'package:baocode/ide/terminal/pty_io.dart';
import 'package:baocode/ide/terminal/terminal_shell.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:path/path.dart' as p;

/// The app's side of its terminals' processes: the record of them, stopping
/// them all, and the environment a terminal gives. The pseudo terminal
/// itself is bao_pty's, tested there. Only `/bin/sh -c` with fixed
/// commands, in a folder of the test's own.
void main() {
  late Directory dir;
  late File registryFile;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('baocode-pty');
    registryFile = File(p.join(dir.path, 'pty-processes.json'));
    // Never the user's own list, nor their processes.
    PtyProcesses.registry = ChildProcessRegistry(
      file: registryFile,
      lookup: (_) async => null,
      signal: (_) => false,
    );
  });
  tearDown(() async {
    await PtyProcesses.registry.flush();
    dir.deleteSync(recursive: true);
  });

  const timeout = Duration(seconds: 10);

  /// A terminal running `/bin/sh -c script`, with what it printed so far.
  Future<(Pty, StringBuffer)> sh(
    String script, {
    Map<String, String>? environment,
  }) async {
    final pty = await startPty(
      PtyLaunch(
        executable: '/bin/sh',
        arguments: ['-c', script],
        workingDirectory: dir.path,
        environment:
            environment ??
            const {'PATH': '/usr/bin:/bin', 'TERM': 'xterm-256color'},
      ),
    );
    final printed = StringBuffer();
    const Utf8Decoder(allowMalformed: true)
        .bind(pty.output)
        .listen(printed.write);
    return (pty, printed);
  }

  test('runs with the environment a terminal gives', () async {
    final environment = terminalEnvironment(
      const {'PATH': '/usr/bin:/bin', 'LANG': 'C'},
      os: Platform.isMacOS ? TerminalOs.macOS : TerminalOs.linux,
      locale: 'en_US',
    );
    final (pty, printed) = await sh(
      r'echo "term=$TERM program=$TERM_PROGRAM lang=$LANG"',
      environment: environment,
    );
    expect(await pty.exitCode.timeout(timeout), 0);
    expect(
      printed.toString(),
      contains('term=xterm-256color program=baocode lang=en_US.UTF-8'),
    );
  });

  group('launch environment', () {
    const cached = {
      'SHELL': '/chosen/bash',
      'PATH': '/cached/bin',
      'BAOCODE_TEST_CACHE_ONLY': 'cached',
    };
    setUp(() => ClaudeEnvironment.use(cached));
    tearDown(() => ClaudeEnvironment.use(null));

    test('login shells do not inherit the cached environment', () async {
      for (final shell in const <TerminalShell>[
        (executable: '/bin/bash', arguments: ['-l']),
        (executable: '/bin/zsh', arguments: ['-il']),
        (executable: '/bin/fish', arguments: ['-i', '--login']),
      ]) {
        final launch = await terminalLaunch(
          dir.path,
          shell: shell,
          shellIntegration: false,
        );
        // Compared, not shown: a failure must not log the real environment.
        expect(
          launch.environment!['PATH'] == Platform.environment['PATH'],
          isTrue,
        );
        expect(
          launch.environment!['BAOCODE_TEST_CACHE_ONLY'] ==
              Platform.environment['BAOCODE_TEST_CACHE_ONLY'],
          isTrue,
        );
      }
      expect(identical(await ClaudeEnvironment.of(), cached), isTrue);
    });

    test(
      'non-login and custom arguments retain the resolved environment',
      () async {
        for (final shell in const <TerminalShell>[
          (executable: '/bin/bash', arguments: []),
          (executable: '/bin/zsh', arguments: ['-f', '-l']),
          (executable: '/bin/bash', arguments: ['-c', 'echo', '--login']),
          (executable: '/custom/shell', arguments: ['--login']),
        ]) {
          final launch = await terminalLaunch(
            dir.path,
            shell: shell,
            shellIntegration: false,
          );
          expect(launch.environment!['BAOCODE_TEST_CACHE_ONLY'], 'cached');
        }
      },
    );

    test(
      'the default shell still comes from the resolved environment',
      () async {
        final launch = await terminalLaunch(dir.path, shellIntegration: false);
        expect(launch.executable, cached['SHELL']);
        expect(launch.arguments, Platform.isMacOS ? ['-l'] : isEmpty);
        expect(
          launch.environment!['BAOCODE_TEST_CACHE_ONLY'] ==
              (Platform.isMacOS
                  ? Platform.environment['BAOCODE_TEST_CACHE_ONLY']
                  : 'cached'),
          isTrue,
        );
      },
    );
  });

  test('is recorded while it runs', () async {
    Future<void> expectRegistry(Object? expected) async {
      final deadline = DateTime.now().add(timeout);
      Object? last;
      while (DateTime.now().isBefore(deadline)) {
        if (registryFile.existsSync()) {
          try {
            last = jsonDecode(registryFile.readAsStringSync());
            if (jsonEncode(last) == jsonEncode(expected)) return;
          } on FormatException {
            // File may still be mid-write.
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(last, expected);
    }

    final (pty, _) = await sh('read x');
    await PtyProcesses.registry.reaped;
    await expectRegistry([
      {'pid': pty.pid, 'parent': pid},
    ]);
    pty.writeText('\n');
    await pty.exitCode.timeout(timeout);
    await expectRegistry(const []);
  });

  test('stopPtyProcesses hangs up every terminal and waits', () async {
    final (first, _) = await sh('sleep 10');
    final (second, printed) = await sh(
      "trap '' HUP INT TERM; echo ready; while :; do sleep 1; done",
    );
    // Its signals ignored before they come (a busy machine may start the
    // shell later than any fixed wait).
    final deadline = DateTime.now().add(timeout);
    while (!printed.toString().contains('ready')) {
      expect(DateTime.now().isBefore(deadline), isTrue, reason: '$printed');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await PtyProcesses.stopAll(timeout: const Duration(milliseconds: 500));
    expect(await first.exitCode.timeout(timeout), -PtySignal.hangup.number);
    expect(await second.exitCode.timeout(timeout), -PtySignal.kill.number);
  });
}
