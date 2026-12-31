import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:path/path.dart' as p;

/// The list is written aside and renamed over; nothing written aside is
/// left behind, whatever happens.
void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('baocode-registry');
    file = File(p.join(dir.path, 'claude-processes.json'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ChildProcessRegistry registry({int ownPid = 4242}) => ChildProcessRegistry(
    file: file,
    ownPid: ownPid,
    lookup: (_) async => null,
    signal: (_) => false,
  );

  List<String> names() =>
      [for (final entity in dir.listSync()) p.basename(entity.path)]..sort();

  test('writes leave nothing aside', () async {
    final processes = registry();
    await processes.add(7, command: 'sleep 30');
    await processes.add(8, command: 'sleep 31');
    await processes.remove(7);
    expect(names(), ['claude-processes.json']);
    expect(jsonDecode(file.readAsStringSync()), [
      {'pid': 8, 'parent': 4242, 'command': 'sleep 31'},
    ]);
  });

  test('a write that fails leaves nothing aside', () async {
    // The list's name taken by a folder: neither rename nor write can do.
    Directory(file.path).createSync();
    File(p.join(file.path, 'inside')).writeAsStringSync('');
    final processes = registry();
    await processes.add(7, command: 'sleep 30');
    await processes.flush();
    expect(names(), ['claude-processes.json']);
  });

  test('files left aside by ended runs are swept, not those being '
      'written', () async {
    final old = DateTime.now().subtract(const Duration(hours: 1));
    File aside(String name, {DateTime? modified}) {
      final aside = File(p.join(dir.path, name))..writeAsStringSync('[]');
      if (modified != null) aside.setLastModifiedSync(modified);
      return aside;
    }

    aside('claude-processes.json.111.tmp', modified: old);
    aside('claude-processes.json.333.4.tmp', modified: old);
    // This process's own, however recent: it is not writing it now.
    aside('claude-processes.json.4242.tmp');
    // Another copy of the app, writing just now.
    aside('claude-processes.json.222.tmp');
    // Not the list's.
    aside('lsp-processes.json.111.tmp', modified: old);
    aside('claude-processes.json.bak', modified: old);

    await registry().reaped;
    expect(names(), [
      'claude-processes.json.222.tmp',
      'claude-processes.json.bak',
      'lsp-processes.json.111.tmp',
    ]);
  });

  test('flush waits for a removal under way', () async {
    final processes = registry();
    await processes.add(7, command: 'sleep 30');
    // As a process's exit does: not awaited.
    processes.remove(7).ignore();
    await processes.flush();
    expect(jsonDecode(file.readAsStringSync()), isEmpty);
  });

  test('flush of a list never used writes nothing', () async {
    await registry().flush();
    expect(names(), isEmpty);
  });

  group('POSIX isolated PGID orphan reaping', () {
    test(
      'records isolated pgid and reaps leaderless orphan group safely',
      () async {
        final fixedNow = DateTime.fromMillisecondsSinceEpoch(1_700_000_050_000);
        final recorded = ChildProcessRegistry(
          file: file,
          ownPid: 4242,
          ownPgid: 4200,
          isWindows: false,
          lookup: (_) async => (parent: 4242, command: 'bun runner.js'),
          lookupPgid: (child) async => child, // child leads its own group
          signal: (_) => false,
          now: () => fixedNow,
        );
        await recorded.add(7001);
        await recorded.flush();

        final saved = jsonDecode(file.readAsStringSync()) as List;
        expect(saved, [
          {
            'pid': 7001,
            'parent': 4242,
            'command': 'bun runner.js',
            'pgid': 7001,
            'startedAt': fixedNow.millisecondsSinceEpoch,
          },
        ]);

        // Next app run: leader 7001 is dead, but reparented grandchild 7002
        // survives in leaderless process group 7001 with ppid=1.
        final signaledGroups = <int>[];
        final reaper = ChildProcessRegistry(
          file: file,
          ownPid: 5000,
          ownPgid: 5000,
          isWindows: false,
          lookup: (_) async => null,
          lookupGroupMembers: (pgid) async => pgid == 7001
              ? [
                  (
                    pid: 7002,
                    ppid: 1,
                    pgid: 7001,
                    etimeSeconds: 20,
                    command: 'node mcp-server.js',
                  ),
                ]
              : const [],
          signal: (_) => false,
          signalGroup: (pgid) {
            signaledGroups.add(pgid);
            return true;
          },
          now: () => fixedNow.add(const Duration(seconds: 25)),
        );
        await reaper.reaped;
        expect(signaledGroups, [7001]);
      },
    );

    test('refuses to reap PGID when equal to ownPgid, leader reused, '
        'non-orphan member, missing startedAt/etime, or timestamp predates launch', () async {
      final baseMs = 1_700_000_050_000;
      file.writeAsStringSync(
        jsonEncode([
          // Case 1: pgid == ownPgid (must NEVER signal BaoCode's own group).
          {'pid': 5000, 'parent': 4000, 'pgid': 5000, 'startedAt': baseMs},
          // Case 2: leader PID reused and alive in the group.
          {'pid': 7101, 'parent': 4000, 'pgid': 7101, 'startedAt': baseMs},
          // Case 3: member has an unrelated live parent (not ppid=1 / group).
          {'pid': 7201, 'parent': 4000, 'pgid': 7201, 'startedAt': baseMs},
          // Case 4: member predates recorded startedAt by > 15s.
          {'pid': 7301, 'parent': 4000, 'pgid': 7301, 'startedAt': baseMs},
          // Case 5: missing startedAt (fail-closed).
          {'pid': 7401, 'parent': 4000, 'pgid': 7401},
          // Case 6: member etimeSeconds is null (fail-closed).
          {'pid': 7501, 'parent': 4000, 'pgid': 7501, 'startedAt': baseMs},
        ]),
      );

      final signaledGroups = <int>[];
      final reaper = ChildProcessRegistry(
        file: file,
        ownPid: 5000,
        ownPgid: 5000,
        isWindows: false,
        lookup: (_) async => null,
        lookupGroupMembers: (pgid) async => switch (pgid) {
          7101 => [
            (
              pid: 7101,
              ppid: 1,
              pgid: 7101,
              etimeSeconds: 5,
              command: 'unrelated-reused-leader',
            ),
          ],
          7201 => [
            (
              pid: 7202,
              ppid: 9999,
              pgid: 7201,
              etimeSeconds: 5,
              command: 'child-of-other-process',
            ),
          ],
          7301 => [
            (
              pid: 7302,
              ppid: 1,
              pgid: 7301,
              etimeSeconds: 300,
              command: 'ancient-unrelated-daemon',
            ),
          ],
          7401 => [
            (
              pid: 7402,
              ppid: 1,
              pgid: 7401,
              etimeSeconds: 5,
              command: 'no-started-at-orphan',
            ),
          ],
          7501 => [
            (
              pid: 7502,
              ppid: 1,
              pgid: 7501,
              etimeSeconds: null,
              command: 'unparseable-etime-orphan',
            ),
          ],
          _ => const [],
        },
        signal: (_) => false,
        signalGroup: (pgid) {
          signaledGroups.add(pgid);
          return true;
        },
        now: () => DateTime.fromMillisecondsSinceEpoch(baseMs + 30_000),
      );
      await reaper.reaped;
      expect(signaledGroups, isEmpty);
    });

    test('signalOrphanGroupWithEscalation skips delayed SIGKILL when leader '
        'PID is recycled during grace period', () async {
      final signals = <(int, ProcessSignal)>[];
      var leaderAlive = false;
      final sent = ChildProcessRegistry.signalOrphanGroupWithEscalation(
        7777,
        ownPgid: 5000,
        escalationDelay: const Duration(milliseconds: 30),
        killGroup: (pgid, sig, {int? ownPgid}) {
          signals.add((pgid, sig));
          return true;
        },
        hasMembers: (_, {int? ownPgid}) => true,
        isLeaderAlive: (_) => leaderAlive,
      );
      expect(sent, isTrue);
      expect(signals, [(7777, ProcessSignal.sigterm)]);

      // Simulate group emptying and OS recycling PID 7777 to a new leader
      // before the SIGKILL escalation fires.
      leaderAlive = true;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(signals, [(7777, ProcessSignal.sigterm)]);
    });

    test('signalOrphanGroupWithEscalation escalates to SIGKILL when leader '
        'stays dead and orphan members survive', () async {
      final signals = <(int, ProcessSignal)>[];
      final sent = ChildProcessRegistry.signalOrphanGroupWithEscalation(
        7778,
        ownPgid: 5000,
        escalationDelay: const Duration(milliseconds: 30),
        killGroup: (pgid, sig, {int? ownPgid}) {
          signals.add((pgid, sig));
          return true;
        },
        hasMembers: (_, {int? ownPgid}) => true,
        isLeaderAlive: (_) => false,
      );
      expect(sent, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(signals, [
        (7778, ProcessSignal.sigterm),
        (7778, ProcessSignal.sigkill),
      ]);
    });

    test('parseGroupMembers extracts only matching pgid with etime', () {
      const sample = '''
  100     1   100 01:00:00 /sbin/launchd
 7002     1  7001    00:42 /usr/local/bin/node /tmp/mcp.js
 7003  7002  7001 1-02:03:04 /Applications/Chrome
''';
      final members = ChildProcessRegistry.parseGroupMembers(sample, 7001);
      expect(members.length, 2);
      expect(members[0].pid, 7002);
      expect(members[0].ppid, 1);
      expect(members[0].etimeSeconds, 42);
      expect(members[0].command, '/usr/local/bin/node /tmp/mcp.js');
      expect(members[1].pid, 7003);
      expect(members[1].etimeSeconds, 86400 + 2 * 3600 + 3 * 60 + 4);
    });
  });

  group('Windows crash/hot-restart reaping', () {
    test('reaps matching creationTime orphans & hot-restart children, '
        'ignores reused PIDs, and preserves other live app instances', () async {
      file.writeAsStringSync(
        jsonEncode([
          // Dead parent + exact creationTime + executable -> REAP.
          {
            'pid': 101,
            'parent': 800,
            'command': r'C:\Program Files\nodejs\node.exe',
            'creationTime': 133000000000000001,
          },
          // Hot restart (same ownPid) + exact creationTime -> REAP.
          {
            'pid': 102,
            'parent': 900,
            'command': r'C:\Users\me\.baocode\bun.exe',
            'creationTime': 133000000000000002,
          },
          // Reused PID (different creationTime) -> DO NOT REAP.
          {
            'pid': 103,
            'parent': 800,
            'command': r'C:\Program Files\nodejs\node.exe',
            'creationTime': 133000000000000003,
          },
          // Owned by another live BaoCode instance (parent 850 alive) -> KEEP.
          {
            'pid': 104,
            'parent': 850,
            'command': r'C:\Users\me\.baocode\bun.exe',
            'creationTime': 133000000000000004,
          },
        ]),
      );

      final signaled = <int>[];
      final winRegistry = ChildProcessRegistry(
        file: file,
        ownPid: 900,
        isWindows: true,
        isParentAlive: (parentPid) async => parentPid == 850,
        windowsLookup: (targetPid) async => switch (targetPid) {
          101 => (
            pid: 101,
            creationTime: 133000000000000001,
            executable: r'c:/program files/nodejs/node.exe',
          ),
          102 => (
            pid: 102,
            creationTime: 133000000000000002,
            executable: r'C:\Users\me\.baocode\bun.exe',
          ),
          103 => (
            pid: 103,
            creationTime: 999999999999999999,
            executable: r'C:\Program Files\nodejs\node.exe',
          ),
          _ => null,
        },
        signal: (targetPid) {
          signaled.add(targetPid);
          return true;
        },
      );

      await winRegistry.reaped;
      expect(signaled, [101, 102]);
      expect(jsonDecode(file.readAsStringSync()), [
        {
          'pid': 104,
          'parent': 850,
          'command': r'C:\Users\me\.baocode\bun.exe',
          'creationTime': 133000000000000004,
        },
      ]);
    });

    test(
      'refuses legacy Windows entries missing creationTime even when path '
      'or recognizes matches, and forwards creationTime to signalWindows',
      () async {
        file.writeAsStringSync(
          jsonEncode([
            // Missing creationTime completely.
            {
              'pid': 201,
              'parent': 800,
              'command': r'C:\Program Files\nodejs\node.exe',
            },
            // Explicit null creationTime.
            {
              'pid': 202,
              'parent': 800,
              'command': r'C:\Program Files\nodejs\node.exe',
              'creationTime': null,
            },
            // Zero creationTime.
            {
              'pid': 203,
              'parent': 800,
              'command': r'C:\Program Files\nodejs\node.exe',
              'creationTime': 0,
            },
            // Valid entry -> reaped via signalWindows with exact creationTime.
            {
              'pid': 204,
              'parent': 800,
              'command': r'C:\Program Files\nodejs\node.exe',
              'creationTime': 133000000000000204,
            },
          ]),
        );

        final lookedUp = <int>[];
        final signaledWithTime = <(int, int?)>[];
        final legacySignaled = <int>[];
        final winRegistry = ChildProcessRegistry(
          file: file,
          ownPid: 900,
          isWindows: true,
          recognizes: (_) => true,
          windowsLookup: (targetPid) async {
            lookedUp.add(targetPid);
            return (
              pid: targetPid,
              creationTime: 133000000000000204,
              executable: r'C:\Program Files\nodejs\node.exe',
            );
          },
          signal: (targetPid) {
            legacySignaled.add(targetPid);
            return true;
          },
          signalWindows: (targetPid, {creationTime, exited}) {
            signaledWithTime.add((targetPid, creationTime));
            return true;
          },
        );

        await winRegistry.reaped;
        expect(lookedUp, [204]);
        expect(legacySignaled, isEmpty);
        expect(signaledWithTime, [(204, 133000000000000204)]);
      },
    );

    test(
      'default _signal branch runs cleanly for verified Windows entry',
      () async {
        file.writeAsStringSync(
          jsonEncode([
            {
              'pid': 99999999,
              'parent': 800,
              'command': r'C:\Program Files\nodejs\node.exe',
              'creationTime': 133000000000000999,
            },
          ]),
        );
        var lookedUp = false;
        final winRegistry = ChildProcessRegistry(
          file: file,
          ownPid: 900,
          isWindows: true,
          windowsLookup: (targetPid) async {
            lookedUp = true;
            return (
              pid: targetPid,
              creationTime: 133000000000000999,
              executable: r'C:\Program Files\nodejs\node.exe',
            );
          },
        );
        await winRegistry.reaped;
        // Let the unawaited default stopProcessTree finish cleanly on POSIX.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(lookedUp, isTrue);
        expect(jsonDecode(file.readAsStringSync()), isEmpty);
      },
    );
  });
}
