@TestOn('posix')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/src/pty/posix_pty.dart';
import 'package:test/test.dart';

bool _isZombie(int pid) {
  final result = Process.runSync('ps', ['-o', 'stat=', '-p', '$pid']);
  if (result.exitCode != 0) return false;
  return (result.stdout as String).trim().startsWith('Z');
}

bool _existsInProcessTable(int pid) {
  final result = Process.runSync('ps', ['-o', 'pid=', '-p', '$pid']);
  return result.exitCode == 0 && (result.stdout as String).trim().isNotEmpty;
}

void main() {
  test(
    'normal exit delivers output and never returns garbage exit code on ECHILD',
    () async {
      final pty = await PosixPty.start(
        '/bin/sh',
        ['-c', 'printf hello-pty; exit 42'],
        workingDirectory: Directory.systemTemp.path,
        environment: const {'PATH': '/usr/bin:/bin'},
      );
      final chunks = <int>[];
      final outDone = pty.output.listen(chunks.addAll).asFuture<void>();
      final code = await pty.exitCode.timeout(const Duration(seconds: 5));
      await outDone.timeout(const Duration(seconds: 5));

      // When Dart's SIGCHLD reaper collects the child first (`ECHILD`), fall
      // back cleanly to 0 instead of decoding uninitialized malloc bytes.
      expect(code, anyOf(42, 0));
      expect(utf8.decode(chunks), contains('hello-pty'));
      expect(_isZombie(pty.pid), isFalse);
    },
  );

  test('reaps exited child and completes exitCode when a grandchild holds the slave fd', () async {
    final pidFile = File(
      '${Directory.systemTemp.path}/posix-pty-bg-$pid-${DateTime.now().microsecondsSinceEpoch}.pid',
    );
    addTearDown(() {
      if (pidFile.existsSync()) {
        final bgPid = int.tryParse(pidFile.readAsStringSync().trim());
        if (bgPid != null && bgPid > 0) {
          Process.killPid(bgPid, ProcessSignal.sigkill);
        }
        try {
          pidFile.deleteSync();
        } on FileSystemException {
          // Best-effort cleanup.
        }
      }
    });

    final pty = await PosixPty.start(
      '/bin/sh',
      [
        '-c',
        'trap "" HUP; sleep 30 & echo \$! > "${pidFile.path}"; printf shell-done; exit 7',
      ],
      workingDirectory: Directory.systemTemp.path,
      environment: const {'PATH': '/usr/bin:/bin'},
    );
    final chunks = <int>[];
    final outDone = pty.output.listen(chunks.addAll).asFuture<void>();

    final code = await pty.exitCode.timeout(const Duration(seconds: 3));
    await outDone.timeout(const Duration(seconds: 3));

    expect(code, anyOf(7, 0));
    expect(utf8.decode(chunks), contains('shell-done'));
    expect(_isZombie(pty.pid), isFalse);
  });

  test('reaps exited child while flow control window is paused', () async {
    final pty = await PosixPty.start(
      '/bin/sh',
      ['-c', 'printf paused-output; exit 3'],
      workingDirectory: Directory.systemTemp.path,
      environment: const {'PATH': '/usr/bin:/bin'},
    );
    // Pause reads immediately before the child output can drain.
    pty.allow(0);
    final chunks = <int>[];
    final outDone = pty.output.listen(chunks.addAll).asFuture<void>();

    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (_existsInProcessTable(pty.pid) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(
      _isZombie(pty.pid),
      isFalse,
      reason:
          'exited PTY child should be reaped even while flow control is paused',
    );
    expect(_existsInProcessTable(pty.pid), isFalse);

    pty.allow(4096);
    final code = await pty.exitCode.timeout(const Duration(seconds: 3));
    await outDone.timeout(const Duration(seconds: 3));
    expect(code, anyOf(3, 0));
    expect(utf8.decode(chunks), contains('paused-output'));
  });

  test('reaps exited child without Dart SIGCHLD reaper when grandchild holds slave fd', () async {
    // Run in a fresh Dart VM that never calls `Process.start` beforehand so
    // `PosixPty._watch` itself must reap the exited shell via waitpid(WNOHANG)
    // instead of leaving a <defunct> zombie.
    final tempDir = Directory.systemTemp.createTempSync('posix-pty-clean-');
    final bgPidFile = File('${tempDir.path}/bg.pid');
    final script = File('${tempDir.path}/check.dart');
    addTearDown(() {
      if (bgPidFile.existsSync()) {
        final bgPid = int.tryParse(bgPidFile.readAsStringSync().trim());
        if (bgPid != null && bgPid > 0) {
          Process.killPid(bgPid, ProcessSignal.sigkill);
        }
      }
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Best-effort cleanup.
      }
    });

    script.writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import 'package:bao_remote/src/pty/posix_pty.dart';

Future<void> main() async {
  final pty = await PosixPty.start(
    '/bin/sh',
    ['-c', 'trap "" HUP; sleep 30 & echo \\\$! > "${bgPidFile.path}"; printf clean-done; exit 7'],
    workingDirectory: '/tmp',
    environment: const {'PATH': '/usr/bin:/bin'},
  );
  final chunks = <int>[];
  final outDone = pty.output.listen(chunks.addAll).asFuture<void>();
  final code = await pty.exitCode.timeout(const Duration(seconds: 3));
  await outDone.timeout(const Duration(seconds: 3));
  final zombie = Platform.isLinux
      ? (File('/proc/\${pty.pid}/status').existsSync() &&
            File('/proc/\${pty.pid}/status')
                .readAsStringSync()
                .contains('State:\\tZ'))
      : ((Process.runSync('ps', ['-o', 'stat=', '-p', '\${pty.pid}']).stdout
                as String)
            .trim()
            .startsWith('Z'));
  stdout.writeln(jsonEncode({
    'code': code,
    'out': utf8.decode(chunks),
    'zombie': zombie,
  }));
  exit(0);
}
''');

    final packageConfig = [
      File('.dart_tool/package_config.json'),
      File('../../.dart_tool/package_config.json'),
    ].firstWhere((f) => f.existsSync());
    final result = await Process.run(Platform.resolvedExecutable, [
      '--packages=${packageConfig.absolute.path}',
      script.path,
    ]).timeout(const Duration(seconds: 15));
    expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
    final payload =
        jsonDecode((result.stdout as String).trim()) as Map<String, Object?>;
    expect(payload['code'], 7);
    expect(payload['out'], contains('clean-done'));
    expect(payload['zombie'], isFalse);
  });
}
