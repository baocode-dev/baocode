import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        WindowsProcessIdentity,
        parsePosixEtimeSeconds,
        posixIsProcessAlive,
        posixKillProcessGroup,
        posixOwnPgid,
        posixPgidOf,
        posixProcessGroupHasMembers,
        runCommandOnProcessIsolate,
        stopProcessTree,
        trackManagedChildProcess,
        windowsIsProcessAlive,
        windowsProcessIdentity;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'data_dir.dart' show writeFileAtomically;

/// The parent and command line of a running process.
typedef RunningProcess = ({int parent, String command});

/// One live member of a POSIX process group returned by `ps`.
typedef ProcessGroupMember = ({
  int pid,
  int ppid,
  int pgid,
  int? etimeSeconds,
  String command,
});

class _TrackedChild {
  const _TrackedChild({
    this.command,
    this.pgid,
    this.startedAt,
    this.creationTime,
  });

  final String? command;
  final int? pgid;
  final int? startedAt;
  final int? creationTime;
}

/// Child processes of one kind the app has running (Claude Code, language
/// servers, plugin hosts, terminals), kept in a file so that a later start can
/// end those a previous one left behind: after a crash, a force quit, or a hot
/// restart (which keeps the app's process, and with it the children's pipes, so
/// they would never see their input end).
///
/// On POSIX, each entry records the child's pid, the app's pid, the child's
/// command line as `ps` showed it once started, and — when the child leads an
/// isolated process group (`pgid == pid != ownPgid`) — its `pgid` and
/// `startedAt` timestamp so reparented grandchildren (`ppid == 1`) surviving a
/// dead leader can still be reaped safely without risking PGID-reuse false
/// positives.
///
/// On Windows, each entry records the process's exact Win32 `FILETIME`
/// `creationTime` and executable path via `GetProcessTimes` +
/// `QueryFullProcessImageNameW` (in-memory FFI, zero subprocesses), so reused
/// PIDs are never signaled by mistake. Additionally, [add] synchronously binds
/// the child to BaoCode's `KILL_ON_JOB_CLOSE` managed Win32 Job Object.
class ChildProcessRegistry {
  ChildProcessRegistry({
    required this.file,
    int? ownPid,
    int? ownPgid,
    bool? isWindows,
    this.lookup = psLookup,
    this.signal = _signal,
    bool Function(int pid, int creationTime)? windowsSignal,
    this.recognizes = _never,
    Future<int?> Function(int pid)? lookupPgid,
    Future<List<ProcessGroupMember>> Function(int pgid)? lookupGroupMembers,
    bool Function(int pgid)? signalGroup,
    Future<WindowsProcessIdentity?> Function(int pid)? windowsLookup,
    Future<bool> Function(int pid)? isParentAlive,
    DateTime Function()? now,
  }) : ownPid = ownPid ?? pid,
       _ownPgidOverride = ownPgid,
       _isWindows = isWindows ?? Platform.isWindows,
       _lookupPgid =
           lookupPgid ??
           (identical(lookup, psLookup) ? _defaultPgidLookup : null),
       _lookupGroupMembers = lookupGroupMembers ?? psGroupMembersLookup,
       _signalGroup = signalGroup ?? _defaultSignalGroup,
       _windowsSignal =
           windowsSignal ??
           (identical(signal, _signal) ? _signal : (pid, _) => signal(pid)),
       _windowsLookup = windowsLookup ?? _defaultWindowsLookup,
       _isParentAlive = isParentAlive ?? _defaultIsParentAlive,
       _now = now ?? DateTime.now;

  final File file;
  final int ownPid;
  final int? _ownPgidOverride;
  final bool _isWindows;

  /// The parent and command line of a running process; null when none runs.
  final Future<RunningProcess?> Function(int pid) lookup;
  final bool Function(int pid) signal;

  /// [signal] on Windows, told when the recorded process was created: one left
  /// by an earlier run is not this process's child, so only that tells it is
  /// still the same.
  final bool Function(int pid, int creationTime) _windowsSignal;

  /// Whether a command line is of this kind, for entries without one.
  final bool Function(String command) recognizes;

  final Future<int?> Function(int pid)? _lookupPgid;
  final Future<List<ProcessGroupMember>> Function(int pgid) _lookupGroupMembers;
  final bool Function(int pgid) _signalGroup;
  final Future<WindowsProcessIdentity?> Function(int pid) _windowsLookup;
  final Future<bool> Function(int pid) _isParentAlive;
  final DateTime Function() _now;

  /// This run's children and their identity metadata.
  final Map<int, _TrackedChild> _children = {};

  /// Entries of other apps still running, kept as they were.
  final List<Map<String, Object?>> _others = [];
  Future<void> _writes = Future.value();

  int? get _ownPgid => _isWindows ? null : (_ownPgidOverride ?? posixOwnPgid());

  /// Completes once what a previous run left is ended; started on first use.
  Future<void> get reaped => _reaped ??= _reap();
  Future<void>? _reaped;

  Future<void> _reap() async {
    await _sweepAsides();
    try {
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return;
      if (_isWindows) {
        await _reapWindows(decoded);
      } else {
        await _reapPosix(decoded);
      }
    } on Object {
      // A missing or unreadable file: nothing to reap.
    }
    await _save();
  }

  Future<void> _reapPosix(List<Object?> decoded) async {
    final selfPgid = _ownPgid;
    final reapStartedMs = _now().millisecondsSinceEpoch;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final (child, parent) = (entry['pid'], entry['parent']);
      if (child is! int || parent is! int) continue;
      final command = entry['command'];
      final recordedPgid = entry['pgid'] is int ? entry['pgid'] as int : null;
      final recordedStartedAt = entry['startedAt'] is int
          ? entry['startedAt'] as int
          : null;
      final running = await lookup(child);
      if (running != null) {
        final same = command is String
            ? running.command == command
            : recognizes(running.command);
        if (!same) continue;
        if (running.parent == 1 || running.parent == ownPid) {
          signal(child);
        } else if (running.parent == parent) {
          _others.add({
            'pid': child,
            'parent': parent,
            if (command is String) 'command': command,
            'pgid': ?recordedPgid,
            'startedAt': ?recordedStartedAt,
          });
        }
        continue;
      }

      // The direct child exited (or died during crash/EOF), but if it led an
      // isolated process group (`pgid == child && pgid != ownPgid`), verify
      // whether any reparented grandchildren remain alive in that leaderless
      // group and reap the group safely.
      if (recordedPgid == null ||
          recordedPgid != child ||
          recordedPgid <= 1 ||
          selfPgid == null ||
          selfPgid <= 1 ||
          recordedPgid == selfPgid) {
        continue;
      }
      final members = await _lookupGroupMembers(recordedPgid);
      if (_isSafeOrphanGroupToReap(
        pgid: recordedPgid,
        members: members,
        recordedStartedAt: recordedStartedAt,
        reapStartedMs: reapStartedMs,
      )) {
        _signalGroup(recordedPgid);
      }
    }
  }

  bool _isSafeOrphanGroupToReap({
    required int pgid,
    required List<ProcessGroupMember> members,
    required int? recordedStartedAt,
    required int reapStartedMs,
  }) {
    // Fail-closed: require a recorded launch timestamp so stale or legacy
    // entries without time bounds can never reap an unrelated orphan group.
    if (members.isEmpty || recordedStartedAt == null) return false;
    final memberPids = <int>{for (final m in members) m.pid};
    for (final member in members) {
      // Never touch invalid PIDs, ourselves, mismatched PGIDs, or a group
      // whose leader PID is alive (since [lookup] for [pgid] already failed or
      // did not match, a live leader means the PID/PGID was reused).
      if (member.pid <= 1 ||
          member.pid == ownPid ||
          member.pid == pgid ||
          member.pgid != pgid) {
        return false;
      }
      // Every surviving member of a leaderless orphan group must have been
      // reparented to PID 1, belong to this process (hot restart), or have
      // another member of this same group as its parent.
      final orphanParent =
          member.ppid == 1 ||
          member.ppid == ownPid ||
          memberPids.contains(member.ppid);
      if (!orphanParent) return false;

      // Fail-closed when elapsed time cannot be parsed.
      final etimeSeconds = member.etimeSeconds;
      if (etimeSeconds == null) return false;
      final memberStartMs = reapStartedMs - etimeSeconds * 1000;
      if (memberStartMs < recordedStartedAt - 15000 ||
          memberStartMs > reapStartedMs + 5000) {
        return false;
      }
    }
    return true;
  }

  Future<void> _reapWindows(List<Object?> decoded) async {
    final parentAliveCache = <int, bool>{ownPid: true};

    Future<bool> otherParentAlive(int parentPid) async {
      if (parentPid <= 1 || parentPid == ownPid) return false;
      if (parentAliveCache.containsKey(parentPid)) {
        return parentAliveCache[parentPid]!;
      }
      return parentAliveCache[parentPid] = await _isParentAlive(parentPid);
    }

    for (final entry in decoded) {
      if (entry is! Map) continue;
      final (child, parent) = (entry['pid'], entry['parent']);
      if (child is! int || parent is! int || child <= 1 || child == ownPid) {
        continue;
      }
      final command = entry['command'];
      final creationTime = entry['creationTime'] is int
          ? entry['creationTime'] as int
          : null;

      if (parent != ownPid && await otherParentAlive(parent)) {
        _others.add({
          'pid': child,
          'parent': parent,
          if (command is String) 'command': command,
          'creationTime': ?creationTime,
        });
        continue;
      }

      final running = await _windowsLookup(child);
      if (running == null || creationTime == null) continue;
      if (!_matchesWindowsEntry(
        running: running,
        recordedCommand: command is String ? command : null,
        recordedCreationTime: creationTime,
      )) {
        continue;
      }
      _windowsSignal(child, creationTime);
    }
  }

  /// Whether [running] is the recorded process, proven by both its creation
  /// time and its image: an entry or a lookup missing either proves nothing.
  bool _matchesWindowsEntry({
    required WindowsProcessIdentity running,
    required String? recordedCommand,
    required int recordedCreationTime,
  }) =>
      running.creationTime == recordedCreationTime &&
      recordedCommand != null &&
      recordedCommand.isNotEmpty &&
      running.executable.isNotEmpty &&
      _sameWindowsPath(running.executable, recordedCommand);

  static bool _sameWindowsPath(String a, String b) =>
      a.replaceAll('\\', '/').toLowerCase() ==
      b.replaceAll('\\', '/').toLowerCase();

  /// Records [child]; its command line (and PGID / Windows creation time) is
  /// looked up unless given. On Windows, immediately binds [child] to BaoCode's
  /// `KILL_ON_JOB_CLOSE` managed Job Object before awaiting [reaped].
  Future<void> add(int child, {String? command, int? pgid}) async {
    if (Platform.isWindows) {
      trackManagedChildProcess(child);
    }
    // Read now, while whoever started the child still holds it: after waiting
    // for [reaped] a short-lived one's PID may be another process's, which
    // would then be recorded as ours.
    final launched = _isWindows
        ? _windowsLookup(child).then<WindowsProcessIdentity?>(
            (identity) => identity,
            onError: (Object _) => null,
          )
        : null;
    await reaped;
    int? resolvedPgid = pgid;
    int? startedAt;
    int? creationTime;

    if (_isWindows) {
      final identity = await launched;
      if (identity != null) {
        creationTime = identity.creationTime;
        if (command == null && identity.executable.isNotEmpty) {
          command = identity.executable;
        }
      }
    } else {
      if (command == null) {
        try {
          command = (await lookup(child))?.command;
        } on Object {
          // Recorded without one: only [recognizes] can end it later.
        }
      }
      final selfPgid = _ownPgid;
      if (resolvedPgid == null && _lookupPgid != null) {
        try {
          resolvedPgid = await _lookupPgid(child);
        } on Object {
          resolvedPgid = null;
        }
      }
      if (resolvedPgid != null &&
          resolvedPgid == child &&
          resolvedPgid > 1 &&
          selfPgid != null &&
          selfPgid > 1 &&
          resolvedPgid != selfPgid) {
        startedAt = _now().millisecondsSinceEpoch;
      } else {
        resolvedPgid = null;
      }
    }

    _children[child] = _TrackedChild(
      command: command,
      pgid: resolvedPgid,
      startedAt: startedAt,
      creationTime: creationTime,
    );
    await _save();
  }

  Future<void> remove(int child) async {
    await reaped;
    if (_children.containsKey(child)) {
      _children.remove(child);
      await _save();
    }
  }

  Future<void> _save() => _writes = _writes.then((_) async {
    try {
      await file.parent.create(recursive: true);
      // Written aside, then renamed over: a reader (the next run, reaping)
      // never sees half a file.
      await writeFileAtomically(
        file,
        jsonEncode([
          ..._others,
          for (final MapEntry(key: child, value: meta) in _children.entries)
            {
              'pid': child,
              'parent': ownPid,
              'command': ?meta.command,
              'pgid': ?meta.pgid,
              'startedAt': ?meta.startedAt,
              'creationTime': ?meta.creationTime,
            },
        ]),
      );
    } on FileSystemException {
      // Best effort: at worst a leftover is not found next time.
    }
  });

  /// Completes once every change made so far is written: awaited as the
  /// app quits, so that it does not end mid-write (leaving the file aside
  /// behind, and the list out of date).
  Future<void> flush() async {
    final reaped = _reaped;
    if (reaped == null) return; // Never used: nothing to write.
    await reaped;
    // A removal under way (past its own wait for [reaped]) is chained on
    // first.
    await Future<void>.value();
    Future<void> writes;
    do {
      writes = _writes;
      await writes;
    } while (!identical(writes, _writes));
  }

  /// How long a file written aside may be left before [_sweepAsides] takes
  /// it for one a run left behind (writing it takes milliseconds).
  static const staleAside = Duration(minutes: 1);

  /// Removes the files written aside (`<file>.<pid>[.<n>].tmp`) that runs
  /// ended before renaming: this process's, and any older than
  /// [staleAside] (another copy of the app may be writing its own now).
  Future<void> _sweepAsides() async {
    final aside = RegExp(
      '^${RegExp.escape(p.basename(file.path))}\\.(\\d+)(?:\\.\\d+)?\\.tmp\$',
    );
    final staleBefore = _now().subtract(staleAside);
    try {
      await for (final entity in file.parent.list(followLinks: false)) {
        if (entity is! File) continue;
        final match = aside.firstMatch(p.basename(entity.path));
        if (match == null) continue;
        try {
          if (int.parse(match[1]!) == ownPid ||
              (await entity.lastModified()).isBefore(staleBefore)) {
            await entity.delete();
          }
        } on FileSystemException {
          // Gone already, or not ours to remove.
        }
      }
    } on FileSystemException {
      // No folder yet: nothing left aside.
    }
  }

  /// [lookup] by `ps`.
  static Future<RunningProcess?> psLookup(int child) async {
    final result = await runCommandOnProcessIsolate('ps', [
      '-o',
      'ppid=,command=',
      '-p',
      '$child',
    ]);
    if (result.exitCode != 0) return null;
    final line = '${result.stdout}'.trim();
    final space = line.indexOf(' ');
    if (space < 0) return null;
    final parent = int.tryParse(line.substring(0, space));
    if (parent == null) return null;
    return (parent: parent, command: line.substring(space + 1).trim());
  }

  /// Queries all live POSIX processes currently in process group [pgid].
  static Future<List<ProcessGroupMember>> psGroupMembersLookup(int pgid) async {
    if (Platform.isWindows || pgid <= 1) return const [];
    try {
      final result = await runCommandOnProcessIsolate('ps', const [
        '-ewwo',
        'pid=,ppid=,pgid=,etime=,command=',
      ], timeout: const Duration(seconds: 3));
      if (result.exitCode != 0) return const [];
      return parseGroupMembers('${result.stdout}', pgid);
    } on Object {
      return const [];
    }
  }

  /// Parses `ps -ewwo pid=,ppid=,pgid=,etime=,command=` output and returns
  /// every entry belonging to [pgid].
  static List<ProcessGroupMember> parseGroupMembers(String psOutput, int pgid) {
    final members = <ProcessGroupMember>[];
    final pattern = RegExp(r'^(\d+)\s+(\d+)\s+(\d+)\s+(\S+)\s*(.*)$');
    for (final rawLine in psOutput.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = pattern.firstMatch(line);
      if (match == null) continue;
      final mPgid = int.tryParse(match.group(3)!);
      if (mPgid != pgid) continue;
      final mPid = int.tryParse(match.group(1)!);
      final mPpid = int.tryParse(match.group(2)!);
      if (mPid == null || mPpid == null) continue;
      members.add((
        pid: mPid,
        ppid: mPpid,
        pgid: mPgid!,
        etimeSeconds: parsePosixEtimeSeconds(match.group(4)!),
        command: match.group(5)!.trim(),
      ));
    }
    return members;
  }

  static Future<int?> _defaultPgidLookup(int child) async => posixPgidOf(child);

  static Future<WindowsProcessIdentity?> _defaultWindowsLookup(
    int child,
  ) async => windowsProcessIdentity(child);

  static Future<bool> _defaultIsParentAlive(int parentPid) async =>
      windowsIsProcessAlive(parentPid);

  static bool _signal(int child, [int? creationTime]) {
    unawaited(
      stopProcessTree(
        child,
        rootCreationTime: creationTime,
        timeout: const Duration(milliseconds: 1500),
      ),
    );
    return true;
  }

  static bool _defaultSignalGroup(int pgid) =>
      signalOrphanGroupWithEscalation(pgid, ownPgid: posixOwnPgid());

  /// Sends `SIGTERM` to a verified leaderless orphan POSIX process group and
  /// escalates to `SIGKILL` after [escalationDelay] only if the leader PID is
  /// still dead (not reused by a new leader) and group members remain alive.
  @visibleForTesting
  static bool signalOrphanGroupWithEscalation(
    int pgid, {
    required int? ownPgid,
    Duration escalationDelay = const Duration(milliseconds: 1500),
    bool Function(int pgid, ProcessSignal signal, {int? ownPgid})? killGroup,
    bool Function(int pgid, {int? ownPgid})? hasMembers,
    bool Function(int pid)? isLeaderAlive,
  }) {
    final sendGroup = killGroup ?? posixKillProcessGroup;
    final checkMembers = hasMembers ?? posixProcessGroupHasMembers;
    final checkLeaderAlive = isLeaderAlive ?? posixIsProcessAlive;
    if (checkLeaderAlive(pgid)) return false;
    if (!sendGroup(pgid, ProcessSignal.sigterm, ownPgid: ownPgid)) {
      return false;
    }
    unawaited(
      Future<void>.delayed(escalationDelay, () {
        // Re-verify the leader PID has not been recycled before escalating
        // `-pgid` to SIGKILL.
        if (checkLeaderAlive(pgid)) return;
        if (checkMembers(pgid, ownPgid: ownPgid)) {
          sendGroup(pgid, ProcessSignal.sigkill, ownPgid: ownPgid);
        }
      }),
    );
    return true;
  }

  static bool _never(String command) => false;
}
