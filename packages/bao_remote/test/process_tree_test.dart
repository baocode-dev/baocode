import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        collectProcessTree,
        isProcessAlive,
        parseDescendantPids,
        parsePosixEtimeSeconds,
        parseProcessTable,
        posixKillProcessGroup,
        posixOwnPgid,
        stopProcessTree;
import 'package:test/test.dart';

void main() {
  group('parseProcessTable & collectProcessTree', () {
    test('collects multi-level descendants and isolated PGIDs safely', () {
      const psOutput = '''
   1    0    1
 100   99  100
 200  100  200
 201  200  200
 202  200  202
 203  202  202
 300  100  100
 301  300  100
''';
      final table = parseProcessTable(psOutput);
      // BaoCode itself is pid=100, pgid=100.
      final isolatedPlan = collectProcessTree(
        200,
        table,
        ownPid: 100,
        ownPgid: 100,
      );
      expect(isolatedPlan.descendants, [201, 202, 203]);
      expect(isolatedPlan.rootIsolatedPgids, {200});
      expect(isolatedPlan.childIsolatedPgids, {202});

      // Child 300 shares BaoCode's own PGID (100) — must NOT be marked isolated.
      final sharedPlan = collectProcessTree(
        300,
        table,
        ownPid: 100,
        ownPgid: 100,
      );
      expect(sharedPlan.descendants, [301]);
      expect(sharedPlan.rootIsolatedPgids, isEmpty);
      expect(sharedPlan.childIsolatedPgids, isEmpty);
    });

    test('never includes ownPid, rootPid, PIDs <= 1, or ownPgid', () {
      const psOutput = '''
   1    0    1
 500  400  500
 501  500  500
 502  501  502
''';
      expect(parseDescendantPids(500, psOutput, ownPid: 501), isEmpty);
      final plan = collectProcessTree(
        500,
        parseProcessTable(psOutput),
        ownPid: 500,
        ownPgid: 500,
        knownPgid: 500,
      );
      expect(plan.rootIsolatedPgids, isEmpty);
    });

    test('parsePosixEtimeSeconds parses mm:ss, hh:mm:ss, and dd-hh:mm:ss', () {
      expect(parsePosixEtimeSeconds('00:05'), 5);
      expect(parsePosixEtimeSeconds('03:15'), 195);
      expect(parsePosixEtimeSeconds('01:02:03'), 3723);
      expect(parsePosixEtimeSeconds('2-01:02:03'), 2 * 86400 + 3723);
      expect(parsePosixEtimeSeconds('bad'), isNull);
    });
  });

  group('POSIX live process-tree cleanup', () {
    test('stopProcessTree kills parent -> child -> SIGTERM-ignoring grandchild '
        'without harming current process', () async {
      final parent = await Process.start('/bin/sh', [
        '-c',
        'sh -c \'trap "" TERM; sleep 60 & echo GC:\$!; wait\' & echo CH:\$!; wait',
      ]);
      final lines = <String>[];
      final ready = Completer<void>();
      final sub = parent.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            lines.add(line.trim());
            if (lines.any((l) => l.startsWith('CH:')) &&
                lines.any((l) => l.startsWith('GC:')) &&
                !ready.isCompleted) {
              ready.complete();
            }
          });
      addTearDown(sub.cancel);

      await ready.future.timeout(const Duration(seconds: 5));
      final childPid = int.parse(
        lines.firstWhere((l) => l.startsWith('CH:')).substring(3),
      );
      final grandchildPid = int.parse(
        lines.firstWhere((l) => l.startsWith('GC:')).substring(3),
      );

      expect(await isProcessAlive(parent.pid, useIsolate: false), isTrue);
      expect(await isProcessAlive(childPid, useIsolate: false), isTrue);
      expect(await isProcessAlive(grandchildPid, useIsolate: false), isTrue);

      await stopProcessTree(
        parent.pid,
        exited: parent.exitCode.then<void>((_) {}),
        timeout: const Duration(milliseconds: 300),
        useIsolate: false,
      );

      await _waitUntilDead(parent.pid);
      await _waitUntilDead(childPid);
      await _waitUntilDead(grandchildPid);

      expect(await isProcessAlive(parent.pid, useIsolate: false), isFalse);
      expect(await isProcessAlive(childPid, useIsolate: false), isFalse);
      expect(await isProcessAlive(grandchildPid, useIsolate: false), isFalse);
      // Test runner itself is untouched.
      expect(await isProcessAlive(pid, useIsolate: false), isTrue);
    });

    test('stopProcessTree with gracefulClose still sweeps grandchild left '
        'alive after parent exits cleanly on stdin EOF', () async {
      // Parent starts a background sleep grandchild, reads one line from stdin,
      // and exits 0 on EOF without cleaning up its grandchild.
      final parent = await Process.start('/bin/sh', [
        '-c',
        'sleep 60 </dev/null >/dev/null 2>&1 & echo GC:\$!; cat >/dev/null; exit 0',
      ]);
      final ready = Completer<int>();
      final sub = parent.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('GC:') && !ready.isCompleted) {
              ready.complete(int.parse(line.substring(3).trim()));
            }
          });
      addTearDown(sub.cancel);

      final grandchildPid = await ready.future.timeout(
        const Duration(seconds: 5),
      );
      expect(await isProcessAlive(grandchildPid, useIsolate: false), isTrue);

      await stopProcessTree(
        parent.pid,
        exited: parent.exitCode.then<void>((_) {}),
        timeout: const Duration(milliseconds: 400),
        useIsolate: false,
        gracefulClose: () => parent.stdin.close().catchError((Object _) {}),
        gracefulTimeout: const Duration(seconds: 2),
      );

      await _waitUntilDead(grandchildPid);
      expect(await isProcessAlive(grandchildPid, useIsolate: false), isFalse);
    });

    test('posixKillProcessGroup refuses to signal own process group or invalid '
        'PGIDs', () {
      final selfPgid = posixOwnPgid();
      expect(selfPgid, isNotNull);
      expect(posixKillProcessGroup(selfPgid!, ProcessSignal.sigkill), isFalse);
      expect(posixKillProcessGroup(1, ProcessSignal.sigkill), isFalse);
      expect(posixKillProcessGroup(0, ProcessSignal.sigkill), isFalse);
      expect(posixKillProcessGroup(-5, ProcessSignal.sigkill), isFalse);
    });
  }, skip: Platform.isWindows ? 'POSIX-only live process-tree test' : null);
}

Future<void> _waitUntilDead(int targetPid) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (!await isProcessAlive(targetPid, useIsolate: false)) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}
