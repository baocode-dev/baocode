import 'dart:io';

import 'package:bao_agent/src/util/processes.dart';
import 'package:flutter_test/flutter_test.dart';

/// The app, whose child 1432 got a PID that dead processes had before it:
/// `csrss.exe` and `wininit.exe` still name it as their parent.
const _self = 5000;
const _root = 1432;
const _table = <ProcessTableEntry>[
  (pid: _self, ppid: 1, pgid: 0),
  (pid: _root, ppid: _self, pgid: 0),
  (pid: 700, ppid: _root, pgid: 0), // csrss.exe
  (pid: 800, ppid: _root, pgid: 0), // wininit.exe
  (pid: 900, ppid: 800, pgid: 0), // services.exe
  (pid: 1000, ppid: 900, pgid: 0), // svchost.exe
  (pid: 1500, ppid: _root, pgid: 0), // cmd.exe, ours
  (pid: 1600, ppid: 1500, pgid: 0), // node.exe, ours
];
const _created = <int, int>{
  _self: 500,
  _root: 1000,
  700: 100,
  800: 101,
  900: 110,
  1000: 120,
  1500: 1100,
  1600: 1200,
};

WindowsProcessIdentity? Function(int) _identities([
  Map<int, int?> changed = const {},
]) => (id) {
  final created = changed.containsKey(id) ? changed[id] : _created[id];
  if (created == null) return null;
  return (pid: id, creationTime: created, executable: r'C:\x.exe');
};

ProcessTreeSnapshot _plan({
  int root = _root,
  List<ProcessTableEntry> table = _table,
  List<ProcessTableEntry>? later,
  Map<int, int?> changed = const {},
  int? rootCreationTime,
}) {
  var listings = 0;
  return planWindowsProcessTree(
    root,
    listProcesses: () => listings++ == 0 ? table : (later ?? table),
    identityOf: _identities(changed),
    rootCreationTime: rootCreationTime,
    ownPid: _self,
  );
}

void main() {
  group('planWindowsProcessTree', () {
    test('leaves out processes older than the parent PID they name, and all '
        'below them', () {
      final tree = _plan();
      expect(tree.descendants, [1500, 1600]);
      expect(tree.windowsCreationTimes, {_root: 1000, 1500: 1100, 1600: 1200});
    });

    test('takes a child created in the same instant as its parent', () {
      expect(_plan(changed: {1500: 1000}).descendants, [1500, 1600]);
    });

    test('a creation time that cannot be read is not a descendant', () {
      expect(_plan(changed: {1500: null}).descendants, isEmpty);
      expect(_plan(changed: {1600: null}).descendants, [1500]);
      expect(_plan(changed: {_root: null}).windowsCreationTimes, isEmpty);
      // Nor can anything be told without our own.
      expect(_plan(changed: {_self: null}).windowsCreationTimes, isEmpty);
    });

    test('a root PID that passed to another process is left alone', () {
      // Recorded as launched at 1000, now held by a process created at 2000.
      final reused = _plan(changed: {_root: 2000}, rootCreationTime: 1000);
      expect(reused.descendants, isEmpty);
      expect(reused.windowsCreationTimes, isEmpty);
      expect(_plan(rootCreationTime: 1000).descendants, [1500, 1600]);
    });

    test('without a recorded time, the root must be our own child', () {
      // wininit is nobody's child of ours, whatever PID led here.
      expect(_plan(root: 800).windowsCreationTimes, isEmpty);
      // Older than this process: it cannot be a child of it.
      expect(_plan(changed: {_root: 400}).windowsCreationTimes, isEmpty);
    });

    test('a recorded time proves a process an earlier run started', () {
      const table = <ProcessTableEntry>[
        (pid: _root, ppid: 3, pgid: 0),
        (pid: 1500, ppid: _root, pgid: 0),
      ];
      expect(_plan(table: table).windowsCreationTimes, isEmpty);
      expect(_plan(table: table, rootCreationTime: 1000).descendants, [1500]);
    });

    test('an exited root has no tree: its PID proves nothing about the '
        'orphans naming it', () {
      final table = [
        for (final entry in _table)
          if (entry.pid != _root) entry,
      ];
      final tree = _plan(table: table, changed: {_root: null});
      expect(tree.descendants, isEmpty);
      expect(tree.windowsCreationTimes, isEmpty);
    });

    test('a PID that passed on between the listing and the lookup is '
        'dropped, with all below it', () {
      // 1500 exited after the first listing; a new process of another parent
      // has its PID, and a creation time newer than our root's.
      final later = <ProcessTableEntry>[
        for (final entry in _table)
          entry.pid == 1500 ? (pid: 1500, ppid: 900, pgid: 0) : entry,
      ];
      final tree = _plan(later: later);
      expect(tree.descendants, isEmpty);
      expect(tree.windowsCreationTimes, {_root: 1000});
    });

    test('never the app, the System process or the idle one', () {
      expect(_plan(root: _self).windowsCreationTimes, isEmpty);
      expect(_plan(root: 4, rootCreationTime: 1).windowsCreationTimes, isEmpty);
      expect(_plan(root: 0, rootCreationTime: 1).windowsCreationTimes, isEmpty);
    });
  });

  group('windowsMayTerminate', () {
    bool may({
      int expected = 10,
      int? created = 10,
      bool? critical = false,
      int? session = 1,
      int? own = 1,
    }) => windowsMayTerminate(
      expectedCreationTime: expected,
      creationTime: created,
      isCritical: critical,
      sessionId: session,
      ownSessionId: own,
    );

    test('only the very process, not critical, in our session', () {
      expect(may(), isTrue);
      expect(may(critical: true), isFalse, reason: 'critical process');
      expect(may(critical: null), isFalse, reason: 'criticality unknown');
      expect(may(created: 11), isFalse, reason: 'another process');
      expect(may(created: null), isFalse);
      expect(may(expected: 0, created: 0), isFalse);
      expect(may(session: 0), isFalse, reason: 'a service session');
      expect(may(session: null), isFalse);
      expect(may(session: null, own: null), isFalse);
    });
  });

  group('on this machine, with processes the test started', () {
    const harmless = {'cmd.exe', 'ping.exe', 'conhost.exe'};
    String name(int id) =>
        windowsProcessIdentity(id)?.executable.split(r'\').last.toLowerCase() ??
        '';

    Future<Process> startTree() => Process.start('cmd.exe', [
      '/d',
      '/c',
      'cmd /d /c ping -n 60 127.0.0.1',
    ]);

    Future<ProcessTreeSnapshot> snapshotWithPing(int rootPid) async {
      for (var i = 0; i < 200; i++) {
        final tree = snapshotProcessTreeSync(rootPid);
        if (tree.descendants.any((d) => name(d) == 'ping.exe')) return tree;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      fail('no ping.exe under $rootPid');
    }

    Future<bool> allGone(Map<int, int> processes) async {
      for (var i = 0; i < 200; i++) {
        if (processes.entries.every(
          (e) => windowsProcessIdentity(e.key)?.creationTime != e.value,
        )) {
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      return false;
    }

    test('a tree three deep is ended whole, and only with the right creation '
        'time', () async {
      final shell = await startTree();
      // Nothing is left behind even when an expectation fails: the pings end
      // by themselves within a minute.
      addTearDown(shell.kill);
      final tree = await snapshotWithPing(shell.pid);
      expect(tree.descendants.map(name).toSet().difference(harmless), isEmpty);
      expect(tree.descendants.length, greaterThanOrEqualTo(2));

      final created = tree.windowsCreationTimes[shell.pid]!;
      expect(
        windowsTerminatePid(shell.pid, creationTime: created - 1),
        isFalse,
      );
      expect(windowsIsProcessAlive(shell.pid), isTrue);
      expect(
        snapshotProcessTreeSync(
          shell.pid,
          rootCreationTime: created - 1,
        ).windowsCreationTimes,
        isEmpty,
      );

      await killTree(shell.pid, exited: shell.exitCode.then<void>((_) {}));
      await shell.exitCode.timeout(const Duration(seconds: 10));
      expect(await allGone(tree.windowsCreationTimes), isTrue);
    });

    test('a snapshot taken before the shell died still ends its '
        'orphans', () async {
      final shell = await startTree();
      addTearDown(shell.kill);
      final tree = await snapshotWithPing(shell.pid);
      expect(tree.descendants.map(name).toSet().difference(harmless), isEmpty);
      shell.kill();
      await shell.exitCode.timeout(const Duration(seconds: 10));

      await killTree(
        shell.pid,
        exited: shell.exitCode.then<void>((_) {}),
        initialSnapshot: tree,
      );
      expect(await allGone(tree.windowsCreationTimes), isTrue);
    });
  }, skip: !Platform.isWindows);
}
