import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        ProcessTreeSnapshot,
        WindowsChildJob,
        collectProcessTree,
        isProcessAlive,
        parseDescendantPids,
        parsePosixEtimeSeconds,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
        posixKillProcessGroup,
        posixOwnPgid,
        snapshotProcessTreeSync,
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
        windows: false,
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
        windows: false,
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
        windows: false,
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

  group('stopProcessTree Windows safety guards', () {
    test('jobTerminated == true never re-snapshots or terminates root, but '
        'precisely sweeps pre-job verified descendants', () async {
      final events = <String>[];
      final job = WindowsChildJob.forTest(
        rootPid: 600,
        handle: 77,
        terminateHandle: (h) {
          events.add('job-terminate:$h');
          return true;
        },
        closeHandle: (h) => events.add('job-close:$h'),
      );
      await stopProcessTree(
        600,
        windows: true,
        childJob: job,
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 600,
          descendants: [25000],
          windowsCreationTimes: {25000: 10005},
          rootWindowsCreationTime: 10000,
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          events.add('snapshot:$targetPid');
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsReapSurvivors: (snap) =>
            events.add('reap:${snap.descendants.join(",")}'),
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid');
          return true;
        },
        onSignaled: () => events.add('signaled'),
      );
      expect(events, [
        'job-terminate:77',
        'job-close:77',
        'reap:25000',
        'signaled',
      ]);

      // Empty initialSnapshot skips reap too.
      final emptyEvents = <String>[];
      final jobEmpty = WindowsChildJob.forTest(
        rootPid: 601,
        handle: 78,
        terminateHandle: (h) {
          emptyEvents.add('job-terminate:$h');
          return true;
        },
        closeHandle: (h) => emptyEvents.add('job-close:$h'),
      );
      await stopProcessTree(
        601,
        windows: true,
        childJob: jobEmpty,
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 601,
          rootWindowsCreationTime: 10001,
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          emptyEvents.add('snapshot:$targetPid');
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsReapSurvivors: (_) => emptyEvents.add('reap'),
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          emptyEvents.add('terminate:$targetPid');
          return true;
        },
        onSignaled: () => emptyEvents.add('signaled'),
      );
      expect(emptyEvents, ['job-terminate:78', 'job-close:78', 'signaled']);
    });

    test('liveSnapshot inherits preSnapshot.rootWindowsCreationTime and fails '
        'closed when preSnapshot lacks creationTime', () async {
      final seenExpected = <int?>[];
      await stopProcessTree(
        700,
        windows: true,
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 700,
          descendants: [701],
          windowsCreationTimes: {701: 2005},
          rootWindowsCreationTime: 2000,
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          seenExpected.add(expectedCreationTime);
          return ProcessTreeSnapshot(
            rootPid: targetPid,
            rootWindowsCreationTime: expectedCreationTime,
          );
        },
        windowsReapSurvivors: (_) {},
        windowsTerminate: (_, {expectedCreationTime}) => true,
      );
      expect(seenExpected, [2000]);

      // When preSnapshot has no rootWindowsCreationTime and caller didn't pass
      // creationTime, fail closed without calling windowsSnapshot or terminate.
      var snapshotted = false;
      var terminated = false;
      await stopProcessTree(
        702,
        windows: true,
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 702,
          descendants: [703],
          windowsCreationTimes: {703: 3005},
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          snapshotted = true;
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsReapSurvivors: (_) {},
        windowsTerminate: (_, {expectedCreationTime}) {
          terminated = true;
          return true;
        },
      );
      expect(snapshotted, isFalse);
      expect(terminated, isFalse);
    });

    test('UnsupportedError from detached exitCode does not skip termination '
        'or throw in stopProcessTree', () async {
      final events = <String>[];
      await stopProcessTree(
        800,
        windows: true,
        creationTime: 4000,
        exited: Future<void>.error(
          UnsupportedError('Cannot get exitCode of detached process'),
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          events.add('snapshot:$targetPid@$expectedCreationTime');
          return ProcessTreeSnapshot(
            rootPid: targetPid,
            rootWindowsCreationTime: expectedCreationTime,
          );
        },
        windowsReapSurvivors: (_) => events.add('reap'),
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid@$expectedCreationTime');
          return true;
        },
        onSignaled: () => events.add('signaled'),
      );
      expect(events, [
        'snapshot:800@4000',
        'reap',
        'terminate:800@4000',
        'signaled',
      ]);
    });

    test('fallback without job uses monotonic snapshot and terminates verified '
        'descendants bottom-up then verified root (#2009)', () async {
      final events = <String>[];
      const table = [
        (pid: 600, ppid: 4, pgid: 0),
        (pid: 700, ppid: 600, pgid: 0), // wininit
        (pid: 1440, ppid: 700, pgid: 0), // services
        (pid: 4404, ppid: 1440, pgid: 0), // svchost
        (pid: 25000, ppid: 600, pgid: 0), // node
        (pid: 25001, ppid: 25000, pgid: 0), // mcp
      ];
      final ids = {
        600: (pid: 600, creationTime: 10000, executable: r'C:\app\child.exe'),
        700: (
          pid: 700,
          creationTime: 100,
          executable: r'C:\Windows\System32\wininit.exe',
        ),
        1440: (
          pid: 1440,
          creationTime: 110,
          executable: r'C:\Windows\System32\services.exe',
        ),
        4404: (
          pid: 4404,
          creationTime: 120,
          executable: r'C:\Windows\System32\svchost.exe',
        ),
        25000: (
          pid: 25000,
          creationTime: 10005,
          executable: r'C:\node\node.exe',
        ),
        25001: (
          pid: 25001,
          creationTime: 10010,
          executable: r'C:\node\mcp.exe',
        ),
      };
      await stopProcessTree(
        600,
        windows: true,
        creationTime: 10000,
        windowsSnapshot: (targetPid, {expectedCreationTime}) =>
            snapshotProcessTreeSync(
              targetPid,
              windows: true,
              expectedCreationTime: expectedCreationTime,
              windowsListRelations: () => table,
              windowsIdentityOf: (p) => ids[p],
            ),
        windowsReapSurvivors: (snap) {
          events.add('reap:${snap.descendants.join(",")}');
        },
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid@$expectedCreationTime');
          return true;
        },
        onSignaled: () => events.add('signaled'),
      );
      expect(events, ['reap:25000,25001', 'terminate:600@10000', 'signaled']);
    });

    test('completed exited future skips snapshot and root terminate on '
        'Windows', () async {
      final events = <String>[];
      await stopProcessTree(
        600,
        windows: true,
        exited: Future<void>.value(),
        initialSnapshot: const ProcessTreeSnapshot(
          rootPid: 600,
          descendants: [25000],
          windowsCreationTimes: {25000: 10005},
          rootWindowsCreationTime: 10000,
        ),
        windowsSnapshot: (targetPid, {expectedCreationTime}) {
          events.add('snapshot:$targetPid');
          return ProcessTreeSnapshot(rootPid: targetPid);
        },
        windowsReapSurvivors: (snap) {
          events.add('reap:${snap.descendants.join(",")}');
        },
        windowsTerminate: (targetPid, {expectedCreationTime}) {
          events.add('terminate:$targetPid');
          return true;
        },
        onSignaled: () => events.add('signaled'),
      );
      expect(events, ['reap:25000', 'signaled']);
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
