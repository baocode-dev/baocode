import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        ProcessTreeSnapshot,
        collectProcessTree,
        isProcessAlive,
        parseDescendantPids,
        parsePosixEtimeSeconds,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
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

    test('parseProcessTableWithCommands extracts pid/ppid/pgid and full '
        'command strings', () {
      const output = '''
  100    1  100 /usr/bin/baocode --serve
  201  100  100 node /tmp/mcp server.js --port 8080
''';
      final parsed = parseProcessTableWithCommands(output);
      expect(parsed.table, [
        (pid: 100, ppid: 1, pgid: 100),
        (pid: 201, ppid: 100, pgid: 100),
      ]);
      expect(parsed.commands, {
        100: '/usr/bin/baocode --serve',
        201: 'node /tmp/mcp server.js --port 8080',
      });
    });
  });

  group('planPosixEscalation PID/PGID reuse guards', () {
    test('never kills reused targetPid, its new children, or its reused PGID '
        'when rootExited is true', () {
      // Original root 200 (pgid=200) exited, then OS recycled PID 200 to an
      // unrelated process leading PGID 200 with a new child 901.
      const reusedTable = '''
   1    0    1
 100   99  100
 200    1  200
 901  200  200
''';
      final merged = ProcessTreeSnapshot(
        rootPid: 200,
        descendants: const [201],
        rootIsolatedPgids: const {200},
      );
      final plan = planPosixEscalation(
        targetPid: 200,
        rootExited: true,
        merged: merged,
        liveTable: parseProcessTable(reusedTable),
        ownPid: 100,
        ownPgid: 100,
        knownPgid: 200,
        isPidAlive: (p) => p == 200 || p == 901,
      );
      expect(plan.killRoot, isFalse);
      expect(plan.descendants, isEmpty);
      expect(plan.rootGroups, isEmpty);
      expect(plan.childGroups, isEmpty);
    });

    test('still reaps genuine leaderless orphan group & reparented descendants '
        'when rootExited is true and leader PID is dead', () {
      const orphanTable = '''
   1    0    1
 100   99  100
 201    1  200
 202  201  200
''';
      final merged = ProcessTreeSnapshot(
        rootPid: 200,
        descendants: const [201],
        rootIsolatedPgids: const {200},
      );
      final plan = planPosixEscalation(
        targetPid: 200,
        rootExited: true,
        merged: merged,
        liveTable: parseProcessTable(orphanTable),
        ownPid: 100,
        ownPgid: 100,
        knownPgid: 200,
        isPidAlive: (p) => p == 201 || p == 202,
      );
      expect(plan.killRoot, isFalse);
      expect(plan.rootGroups, {200});
      expect(plan.descendants, [201, 202]);
    });

    test('skips descendant PID reused by a different command', () {
      const reusedChildTable = '''
   1    0    1
 100   99  100
 201    1  201
''';
      final merged = ProcessTreeSnapshot(
        rootPid: 200,
        descendants: const [201],
        childIsolatedPgids: const {201},
      );
      final plan = planPosixEscalation(
        targetPid: 200,
        rootExited: true,
        merged: merged,
        liveTable: parseProcessTable(reusedChildTable),
        ownPid: 100,
        ownPgid: 100,
        initialCommands: const {201: 'node mcp-server.js'},
        liveCommands: const {201: '/usr/bin/vim notes.txt'},
        isPidAlive: (p) => p == 201,
      );
      expect(plan.killRoot, isFalse);
      expect(plan.descendants, isEmpty);
      expect(plan.childGroups, isEmpty);
    });

    test('shared-PGID ppid==1 descendant after rootExited fails closed without '
        'exact command match and reaps only when command matches', () {
      // Root 200 shared ownPgid (100), so no isolated groups exist. After 200
      // exits, PID 201 appears with ppid==1 and child 202.
      const table = '''
   1    0    1
 100   99  100
 201    1  100
 202  201  100
''';
      final merged = ProcessTreeSnapshot(
        rootPid: 200,
        descendants: const [201],
      );

      // Without command verification, PID 201 could be an unrelated daemon that
      // reused 201 — must fail closed and skip both 201 and its child 202.
      final withoutCommands = planPosixEscalation(
        targetPid: 200,
        rootExited: true,
        merged: merged,
        liveTable: parseProcessTable(table),
        ownPid: 100,
        ownPgid: 100,
        isPidAlive: (p) => p == 201 || p == 202,
      );
      expect(withoutCommands.killRoot, isFalse);
      expect(withoutCommands.descendants, isEmpty);

      // With matching initial and live commands, 201 is confirmed as the
      // reparented survivor and both 201 and its descendant 202 are reaped.
      final withMatchingCommand = planPosixEscalation(
        targetPid: 200,
        rootExited: true,
        merged: merged,
        liveTable: parseProcessTable(table),
        ownPid: 100,
        ownPgid: 100,
        initialCommands: const {201: 'sleep 60'},
        liveCommands: const {201: 'sleep 60'},
        isPidAlive: (p) => p == 201 || p == 202,
      );
      expect(withMatchingCommand.killRoot, isFalse);
      expect(withMatchingCommand.descendants, [201, 202]);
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

    test('stopProcessTree with completed exited future does not signal an '
        'unrelated live PID', () async {
      final unrelated = await Process.start('sleep', ['30']);
      addTearDown(() async {
        unrelated.kill(ProcessSignal.sigkill);
        await unrelated.exitCode;
      });
      await stopProcessTree(
        unrelated.pid,
        exited: Future<void>.value(),
        timeout: const Duration(milliseconds: 200),
        useIsolate: false,
      );
      expect(await isProcessAlive(unrelated.pid, useIsolate: false), isTrue);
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
