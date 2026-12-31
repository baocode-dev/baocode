import 'dart:ffi';
import 'dart:io';

/// One row from an OS process listing: process ID, parent process ID, and
/// POSIX process group ID (0 on Windows).
typedef ProcessTableEntry = ({int pid, int ppid, int pgid});

/// Pure structural plan of what to signal when tearing down a process tree.
typedef ProcessTreePlan = ({
  List<int> descendants,
  Set<int> childIsolatedPgids,
  Set<int> rootIsolatedPgids,
});

/// Pure escalation plan computed before sending follow-up `SIGTERM`/`SIGKILL`
/// signals on POSIX so reused PIDs and reused PGID leaders are never targeted.
typedef PosixEscalationPlan = ({
  bool killRoot,
  List<int> descendants,
  Set<int> childGroups,
  Set<int> rootGroups,
});

/// Live identity of a Windows process obtained via Win32 FFI without spawning
/// any helper subprocess.
typedef WindowsProcessIdentity = ({
  int pid,
  int creationTime,
  String executable,
});

/// Point-in-time snapshot of a process's descendant tree (and any isolated
/// POSIX process groups, POSIX command lines, or Windows descendant creation
/// timestamps) captured before signaling or closing stdin so reparenting cannot
/// hide grandchildren and PID reuse cannot cause misdirected kills.
class ProcessTreeSnapshot {
  const ProcessTreeSnapshot({
    required this.rootPid,
    this.descendants = const [],
    this.childIsolatedPgids = const {},
    this.rootIsolatedPgids = const {},
    this.posixCommands = const {},
    this.windowsCreationTimes = const {},
  });

  final int rootPid;

  /// Descendant PIDs in breadth-first order (children before grandchildren).
  final List<int> descendants;

  /// Isolated POSIX process groups owned by descendants (`pgid == descPid`
  /// and `pgid != ownPgid`).
  final Set<int> childIsolatedPgids;

  /// Isolated POSIX process group owned by [rootPid] (`pgid == rootPid` and
  /// `pgid != ownPgid`).
  final Set<int> rootIsolatedPgids;

  /// On POSIX, command lines captured alongside [rootPid] and [descendants] so
  /// follow-up escalation can confirm `ppid == 1` reparented survivors and skip
  /// recycled PIDs even when the tree shares the host process group.
  final Map<int, String> posixCommands;

  /// On Windows, exact 100ns FILETIME creation timestamps of the verified
  /// [rootPid] and [descendants]. A process without one is never terminated.
  final Map<int, int> windowsCreationTimes;

  bool get isEmpty =>
      descendants.isEmpty &&
      childIsolatedPgids.isEmpty &&
      rootIsolatedPgids.isEmpty;

  Set<int> get allIsolatedPgids => {
    ...childIsolatedPgids,
    ...rootIsolatedPgids,
  };
}

/// Parses `ps -eo pid=,ppid=,pgid=` (or two-column `ps -eo pid=,ppid=`) output.
List<ProcessTableEntry> parseProcessTable(String psOutput) {
  final entries = <ProcessTableEntry>[];
  for (final rawLine in psOutput.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final entryPid = int.tryParse(parts[0]);
    final entryPpid = int.tryParse(parts[1]);
    final entryPgid = parts.length >= 3 ? (int.tryParse(parts[2]) ?? 0) : 0;
    if (entryPid == null || entryPpid == null || entryPid <= 0) continue;
    entries.add((pid: entryPid, ppid: entryPpid, pgid: entryPgid));
  }
  return entries;
}

/// Parses `ps -ewwo pid=,ppid=,pgid=,command=` output into both the process
/// table and per-PID command strings.
({List<ProcessTableEntry> table, Map<int, String> commands})
parseProcessTableWithCommands(String psOutput) {
  final table = <ProcessTableEntry>[];
  final commands = <int, String>{};
  final pattern = RegExp(r'^(\d+)\s+(\d+)\s+(\d+)\s*(.*)$');
  for (final rawLine in psOutput.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final match = pattern.firstMatch(line);
    if (match == null) continue;
    final entryPid = int.tryParse(match.group(1)!);
    final entryPpid = int.tryParse(match.group(2)!);
    final entryPgid = int.tryParse(match.group(3)!);
    if (entryPid == null ||
        entryPpid == null ||
        entryPgid == null ||
        entryPid <= 0) {
      continue;
    }
    table.add((pid: entryPid, ppid: entryPpid, pgid: entryPgid));
    final cmd = match.group(4)!.trim();
    if (cmd.isNotEmpty) commands[entryPid] = cmd;
  }
  return (table: table, commands: commands);
}

/// Computes the breadth-first descendant list and safe isolated POSIX process
/// groups for [rootPid] from [table].
///
/// Safety invariants:
/// - Never includes [rootPid], PIDs `<= 1`, or [ownPid] in `descendants`.
/// - Never includes `pgid <= 1` or `pgid == ownPgid` in any isolated group set.
/// - Only marks a process group as isolated when `pgid == leaderPid` (proving
///   that process leads its own group rather than sharing BaoCode's group).
ProcessTreePlan collectProcessTree(
  int rootPid,
  List<ProcessTableEntry> table, {
  int? ownPid,
  int? ownPgid,
  int? knownPgid,
}) {
  final selfPid = ownPid ?? pid;
  final byPid = <int, ProcessTableEntry>{};
  final childrenByParent = <int, List<int>>{};
  for (final entry in table) {
    byPid[entry.pid] = entry;
    if (entry.pid <= 1 || entry.pid == selfPid) continue;
    (childrenByParent[entry.ppid] ??= []).add(entry.pid);
  }

  final descendants = <int>[];
  final visited = <int>{rootPid};
  final queue = <int>[rootPid];
  var head = 0;
  while (head < queue.length) {
    final current = queue[head++];
    final children = childrenByParent[current];
    if (children == null) continue;
    for (final child in children) {
      if (visited.add(child)) {
        descendants.add(child);
        queue.add(child);
      }
    }
  }

  bool isSafeIsolatedGroup(int groupId, int leaderPid) =>
      groupId > 1 &&
      groupId == leaderPid &&
      ownPgid != null &&
      ownPgid > 1 &&
      groupId != ownPgid;

  final rootIsolatedPgids = <int>{};
  final rootEntry = byPid[rootPid];
  if (rootEntry != null && isSafeIsolatedGroup(rootEntry.pgid, rootPid)) {
    rootIsolatedPgids.add(rootEntry.pgid);
  } else if (knownPgid != null && isSafeIsolatedGroup(knownPgid, rootPid)) {
    rootIsolatedPgids.add(knownPgid);
  }

  final childIsolatedPgids = <int>{};
  for (final descPid in descendants) {
    final entry = byPid[descPid];
    if (entry != null && isSafeIsolatedGroup(entry.pgid, descPid)) {
      childIsolatedPgids.add(entry.pgid);
    }
  }

  return (
    descendants: descendants,
    childIsolatedPgids: childIsolatedPgids,
    rootIsolatedPgids: rootIsolatedPgids,
  );
}

/// The Windows tree under [rootPid], holding only processes proven to be in
/// it. Windows keeps a process's parent PID after the parent is gone and hands
/// that PID to a new process, so a parent PID alone says nothing: a new child
/// of ours that gets `wininit.exe`'s dead parent's PID would otherwise "own"
/// `wininit.exe` and every service below it.
///
/// - The root must be the process that was started: created at
///   [rootCreationTime] when that is known, else a child of this process that
///   is not older than it. Otherwise nothing is returned.
/// - A descendant must name a member as parent and not be older than it. One
///   whose creation time cannot be read is not a descendant.
/// - [listProcesses] is read again after the creation times: a PID that passed
///   to another process in between is dropped.
///
/// Anything doubtful is left out: a leftover process is better than a wrong
/// one ended.
ProcessTreeSnapshot planWindowsProcessTree(
  int rootPid, {
  required List<ProcessTableEntry> Function() listProcesses,
  required WindowsProcessIdentity? Function(int pid) identityOf,
  int? rootCreationTime,
  int? ownPid,
}) {
  final selfPid = ownPid ?? pid;
  final none = ProcessTreeSnapshot(rootPid: rootPid);
  if (rootPid <= _windowsSystemPid || rootPid == selfPid) return none;
  final table = listProcesses();
  final root = identityOf(rootPid);
  if (root == null || root.creationTime <= 0) return none;
  if (rootCreationTime != null) {
    if (root.creationTime != rootCreationTime) return none;
  } else {
    final self = identityOf(selfPid);
    if (self == null || root.creationTime < self.creationTime) return none;
  }

  final times = <int, int>{rootPid: root.creationTime};
  final parents = <int, int>{};
  final found = <int>[];
  final plan = collectProcessTree(rootPid, table, ownPid: selfPid);
  final parentOf = {for (final entry in table) entry.pid: entry.ppid};
  // Breadth-first, so a parent is decided before its children.
  for (final child in plan.descendants) {
    final parent = parentOf[child]!;
    final parentTime = times[parent];
    if (child <= _windowsSystemPid || parentTime == null) continue;
    final identity = identityOf(child);
    if (identity == null || identity.creationTime < parentTime) continue;
    times[child] = identity.creationTime;
    parents[child] = parent;
    found.add(child);
  }

  final now = {for (final entry in listProcesses()) entry.pid: entry.ppid};
  if (rootCreationTime == null && now[rootPid] != selfPid) return none;
  final descendants = <int>[];
  for (final child in found) {
    if (now[child] == parents[child] && times.containsKey(parents[child])) {
      descendants.add(child);
    } else {
      times.remove(child);
    }
  }
  return ProcessTreeSnapshot(
    rootPid: rootPid,
    descendants: descendants,
    windowsCreationTimes: times,
  );
}

/// Whether Windows may terminate a process, from what was read on the very
/// handle that would terminate it. Anything that could not be read says no:
/// - it is still the process created at [expectedCreationTime];
/// - Windows does not mark it critical (ending one stops the machine);
/// - it is in this process's logon session.
bool windowsMayTerminate({
  required int expectedCreationTime,
  required int? creationTime,
  required bool? isCritical,
  required int? sessionId,
  required int? ownSessionId,
}) =>
    expectedCreationTime > 0 &&
    creationTime == expectedCreationTime &&
    isCritical == false &&
    sessionId != null &&
    sessionId == ownSessionId;

/// Computes which POSIX PIDs and isolated process groups are safe to signal
/// during follow-up cleanup or `SIGKILL` escalation.
///
/// Safety invariants against PID/PGID reuse:
/// - When [rootExited] is true, [targetPid] is NEVER targeted (`killRoot` is
///   false), children of a live [targetPid] in [liveTable] are NEVER followed,
///   and any group in `rootIsolatedPgids` whose leader PID is alive (in
///   [liveTable] or via [isPidAlive]) is skipped as a reused PGID.
/// - Descendants in [merged] whose live command line differs from
///   [initialCommands] (when both are supplied) are skipped as reused PIDs.
/// - Only isolated groups with `pgid > 1 && pgid != ownPgid` are returned.
PosixEscalationPlan planPosixEscalation({
  required int targetPid,
  required bool rootExited,
  required ProcessTreeSnapshot merged,
  required List<ProcessTableEntry> liveTable,
  int? ownPid,
  int? ownPgid,
  int? knownPgid,
  Map<int, String>? initialCommands,
  Map<int, String>? liveCommands,
  bool Function(int pid)? isPidAlive,
}) {
  final selfPid = ownPid ?? pid;
  final byPid = {for (final entry in liveTable) entry.pid: entry};
  final afterPlan = rootExited
      ? null
      : collectProcessTree(
          targetPid,
          liveTable,
          ownPid: selfPid,
          ownPgid: ownPgid,
          knownPgid: knownPgid,
        );

  bool sameCommandIfKnown(int target) {
    final before = initialCommands?[target];
    final after = liveCommands?[target];
    if (before == null || before.isEmpty || after == null || after.isEmpty) {
      return true;
    }
    return before == after;
  }

  bool hasExactCommandMatch(int target) {
    final before = initialCommands?[target];
    final after = liveCommands?[target];
    return before != null &&
        before.isNotEmpty &&
        after != null &&
        after.isNotEmpty &&
        before == after;
  }

  final allGroups = <int>{
    ...merged.allIsolatedPgids,
    ...?afterPlan?.childIsolatedPgids,
    ...?afterPlan?.rootIsolatedPgids,
  };

  final confirmedRoots = <int>{
    if (!rootExited) targetPid,
    ...?afterPlan?.descendants,
  };

  for (final descPid in merged.descendants) {
    if (descPid <= 1 || descPid == selfPid) continue;
    final entry = byPid[descPid];
    if (entry == null) continue;
    if (!sameCommandIfKnown(descPid)) continue;
    final attachedToKnown =
        (!rootExited && entry.ppid == targetPid) ||
        confirmedRoots.contains(entry.ppid);
    // For a descendant reparented to PID 1, require either membership in an
    // isolated process group from this tree or an exact command-line match so
    // a recycled PID belonging to an unrelated daemon/process is never killed.
    final reparentedFromTree =
        entry.ppid == 1 &&
        (allGroups.contains(entry.pgid) || hasExactCommandMatch(descPid));
    if (attachedToKnown || reparentedFromTree) {
      confirmedRoots.add(descPid);
    }
  }

  final escalatedDescendants = <int>[];
  final escalatedSeen = <int>{};
  final candidateChildGroups = <int>{
    ...merged.childIsolatedPgids,
    ...?afterPlan?.childIsolatedPgids,
  };
  for (final root in confirmedRoots) {
    if (root != targetPid && escalatedSeen.add(root)) {
      escalatedDescendants.add(root);
    }
    final subPlan = collectProcessTree(
      root,
      liveTable,
      ownPid: selfPid,
      ownPgid: ownPgid,
    );
    for (final d in subPlan.descendants) {
      if (escalatedSeen.add(d)) escalatedDescendants.add(d);
    }
    candidateChildGroups.addAll(subPlan.childIsolatedPgids);
  }

  bool isSafeGroup(int group) =>
      group > 1 && ownPgid != null && ownPgid > 1 && group != ownPgid;

  final safeChildGroups = <int>{};
  for (final group in candidateChildGroups) {
    if (!isSafeGroup(group)) continue;
    final leader = byPid[group];
    if (leader != null) {
      if (!confirmedRoots.contains(group) && !escalatedSeen.contains(group)) {
        continue;
      }
      if (!sameCommandIfKnown(group)) continue;
    } else if (isPidAlive?.call(group) ?? false) {
      continue;
    }
    safeChildGroups.add(group);
  }

  final safeRootGroups = <int>{};
  for (final group in {
    ...merged.rootIsolatedPgids,
    ...?afterPlan?.rootIsolatedPgids,
  }) {
    if (!isSafeGroup(group)) continue;
    if (rootExited) {
      // If the leader PID is alive after root exited, the PID/PGID was reused
      // by an unrelated process — never signal its process group.
      if (byPid.containsKey(group) || (isPidAlive?.call(group) ?? false)) {
        continue;
      }
    }
    safeRootGroups.add(group);
  }

  return (
    killRoot: !rootExited,
    descendants: escalatedDescendants,
    childGroups: safeChildGroups,
    rootGroups: safeRootGroups,
  );
}

/// Parses POSIX `ps -o etime=` (`[[dd-]hh:]mm:ss`) into elapsed seconds.
/// Returns `null` when [raw] does not match the POSIX format.
int? parsePosixEtimeSeconds(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  var days = 0;
  var rest = text;
  final dash = rest.indexOf('-');
  if (dash >= 0) {
    final parsedDays = int.tryParse(rest.substring(0, dash));
    if (parsedDays == null || parsedDays < 0) return null;
    days = parsedDays;
    rest = rest.substring(dash + 1);
  }
  final parts = rest.split(':');
  if (parts.length == 2) {
    final minutes = int.tryParse(parts[0]);
    final seconds = int.tryParse(parts[1]);
    if (minutes == null || seconds == null || minutes < 0 || seconds < 0) {
      return null;
    }
    return days * 86400 + minutes * 60 + seconds;
  }
  if (parts.length == 3) {
    final hours = int.tryParse(parts[0]);
    final minutes = int.tryParse(parts[1]);
    final seconds = int.tryParse(parts[2]);
    if (hours == null ||
        minutes == null ||
        seconds == null ||
        hours < 0 ||
        minutes < 0 ||
        seconds < 0) {
      return null;
    }
    return days * 86400 + hours * 3600 + minutes * 60 + seconds;
  }
  return null;
}

/// Maps [signal] to its POSIX signal number (identical on macOS and Linux for
/// the standard termination signals).
int? posixSignalNumber(ProcessSignal signal) => switch (signal) {
  ProcessSignal.sighup => 1,
  ProcessSignal.sigint => 2,
  ProcessSignal.sigquit => 3,
  ProcessSignal.sigkill => 9,
  ProcessSignal.sigterm => 15,
  _ => null,
};

/// Returns the current process's POSIX process group ID, or `null` on Windows
/// or when unavailable.
int? posixOwnPgid() {
  if (Platform.isWindows) return null;
  final pgid = _Posix.instance?.getpgrp() ?? -1;
  return pgid > 1 ? pgid : null;
}

/// Returns the POSIX process group ID of [targetPid], or `null` on Windows or
/// when [targetPid] is not running.
int? posixPgidOf(int targetPid) {
  if (Platform.isWindows || targetPid <= 1) return null;
  final pgid = _Posix.instance?.getpgid(targetPid) ?? -1;
  return pgid > 1 ? pgid : null;
}

/// Sends [signal] to a single POSIX PID. Never signals PIDs `<= 1` or the
/// current process. Swallows `ESRCH`/`EPERM`.
bool posixKillPid(int targetPid, ProcessSignal signal) {
  if (Platform.isWindows || targetPid <= 1 || targetPid == pid) return false;
  final sigNum = posixSignalNumber(signal);
  final posix = _Posix.instance;
  if (sigNum != null && posix != null) {
    return posix.kill(targetPid, sigNum) == 0;
  }
  try {
    return Process.killPid(targetPid, signal);
  } on Object {
    return false;
  }
}

/// Sends [signal] to POSIX process group `-pgid`.
///
/// Safety guard: refuses `pgid <= 1` and refuses whenever [pgid] equals
/// [ownPgid] (or the current process's live `getpgrp()`), so BaoCode can never
/// signal its own process group.
bool posixKillProcessGroup(int pgid, ProcessSignal signal, {int? ownPgid}) {
  if (Platform.isWindows || pgid <= 1) return false;
  final selfPgid = ownPgid ?? posixOwnPgid();
  if (selfPgid == null || selfPgid <= 1 || pgid == selfPgid) return false;
  final sigNum = posixSignalNumber(signal);
  final posix = _Posix.instance;
  if (sigNum == null || posix == null) return false;
  return posix.kill(-pgid, sigNum) == 0;
}

/// Returns whether any process still exists in POSIX process group [pgid].
bool posixProcessGroupHasMembers(int pgid, {int? ownPgid}) {
  if (Platform.isWindows || pgid <= 1) return false;
  final selfPgid = ownPgid ?? posixOwnPgid();
  if (selfPgid == null || selfPgid <= 1 || pgid == selfPgid) return false;
  final posix = _Posix.instance;
  if (posix == null) return false;
  if (posix.kill(-pgid, 0) == 0) return true;
  // EPERM (1 on macOS and Linux) means at least one member exists.
  return posix.errnoValue == 1;
}

/// Returns whether POSIX process [targetPid] is alive via `kill(pid, 0)`.
bool posixIsProcessAlive(int targetPid) {
  if (Platform.isWindows || targetPid <= 1) return false;
  final posix = _Posix.instance;
  if (posix == null) return false;
  if (posix.kill(targetPid, 0) == 0) return true;
  return posix.errnoValue == 1;
}

/// Assigns a managed child process [childPid] to BaoCode's process-wide
/// Windows Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, without
/// `BREAKAWAY_OK`) so a crash or Task Manager termination automatically
/// destroys the child and every descendant (`node.exe`, MCP servers, CLI
/// helpers) in kernel space without letting managed children escape.
///
/// No-op returning `false` on non-Windows platforms.
bool trackManagedChildProcess(int childPid) {
  if (!Platform.isWindows || childPid <= 1 || childPid == pid) return false;
  return _Win32.instance?.assignToManagedJob(childPid) ?? false;
}

/// Dedicated Win32 Job Object owning a single managed child process tree
/// (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, without `BREAKAWAY_OK`).
///
/// Assigning each long-lived child (stdio MCP server, CLI transport, plugin
/// host, LSP, shell command) to its own [WindowsChildJob] lets BaoCode
/// atomically destroy the entire descendant tree (`cmd -> npx -> cmd -> node`)
/// in kernel space via [terminateAndClose] without spawning `taskkill.exe` or
/// racing PID reuse, while still guaranteeing kernel-enforced teardown if
/// BaoCode crashes.
class WindowsChildJob {
  WindowsChildJob._(
    this.rootPid,
    this._handle,
    this._terminateHandle,
    this._closeHandle, {
    this.rootCreationTime,
  });

  /// Creates a test double backed by injected Win32 handle callbacks so job
  /// lifecycle and idempotency can be tested on every platform.
  factory WindowsChildJob.forTest({
    required int rootPid,
    int handle = 1,
    required bool Function(int handle) terminateHandle,
    required void Function(int handle) closeHandle,
    int? rootCreationTime,
  }) => WindowsChildJob._(
    rootPid,
    handle,
    terminateHandle,
    closeHandle,
    rootCreationTime: rootCreationTime,
  );

  final int rootPid;

  /// When the process [rootPid] was launched as, was created (`FILETIME`),
  /// read while its starter held it: a later process with the same PID is
  /// told apart by it.
  final int? rootCreationTime;
  int _handle;
  bool _terminated = false;
  final bool Function(int handle) _terminateHandle;
  final void Function(int handle) _closeHandle;

  /// Whether the underlying Win32 Job Object handle has been closed.
  bool get isClosed => _handle == 0;

  /// Whether `TerminateJobObject` succeeded for this job.
  bool get wasTerminated => _terminated;

  /// Creates a dedicated `KILL_ON_JOB_CLOSE` Win32 Job Object (without
  /// `BREAKAWAY_OK`) and assigns [childPid] to it. Returns `null` on
  /// non-Windows platforms or if Win32 rejects job assignment.
  static WindowsChildJob? attach(int childPid) {
    if (!Platform.isWindows || childPid <= 1 || childPid == pid) return null;
    final win32 = _Win32.instance;
    if (win32 == null) return null;
    final handle = win32.createChildJobAndAssign(childPid);
    if (handle == 0) return null;
    return WindowsChildJob._(
      childPid,
      handle,
      win32.terminateJobObject,
      win32.closeHandle,
      rootCreationTime: win32.processIdentity(childPid)?.creationTime,
    );
  }

  /// Atomically terminates every process in this job via Win32
  /// `TerminateJobObject` and closes the handle. Idempotent.
  bool terminateAndClose() {
    final handle = _handle;
    if (handle == 0) return _terminated;
    _handle = 0;
    var ok = false;
    try {
      ok = _terminateHandle(handle);
      _terminated = ok;
    } finally {
      _closeHandle(handle);
    }
    return ok;
  }

  /// Closes the Win32 Job Object handle. Because `KILL_ON_JOB_CLOSE` is set,
  /// closing the last handle also reaps any surviving descendants in this job
  /// and frees the kernel handle. Idempotent.
  void close() {
    final handle = _handle;
    if (handle == 0) return;
    _handle = 0;
    _closeHandle(handle);
  }
}

/// Enumerates all running Windows processes (`pid`, `ppid`) in memory via
/// `CreateToolhelp32Snapshot` (~1ms, no child processes, no console window).
List<ProcessTableEntry> windowsListProcessRelations() {
  if (!Platform.isWindows) return const [];
  return _Win32.instance?.listProcessRelations() ?? const [];
}

/// Queries a Windows process's exact 100ns `FILETIME` creation timestamp and
/// full executable image path via `OpenProcess` + `GetProcessTimes` +
/// `QueryFullProcessImageNameW`. Returns `null` if the process is not alive or
/// cannot be queried.
WindowsProcessIdentity? windowsProcessIdentity(int targetPid) {
  if (!Platform.isWindows || targetPid <= 1) return null;
  return _Win32.instance?.processIdentity(targetPid);
}

/// Returns whether Windows process [targetPid] is alive (exit code is
/// `STILL_ACTIVE`).
bool windowsIsProcessAlive(int targetPid) {
  if (!Platform.isWindows || targetPid <= 1) return false;
  return _Win32.instance?.isProcessAlive(targetPid) ?? false;
}

/// Terminates Windows process [targetPid] via `TerminateProcess`, only when it
/// is still the process created at [creationTime] and [windowsMayTerminate]
/// allows it: a PID alone never does.
bool windowsTerminatePid(int targetPid, {required int creationTime}) {
  if (!Platform.isWindows ||
      targetPid <= _windowsSystemPid ||
      targetPid == pid) {
    return false;
  }
  return _Win32.instance?.terminatePid(targetPid, creationTime) ?? false;
}

/// Captures a synchronous [ProcessTreeSnapshot] for [targetPid] on the current
/// platform. [rootCreationTime] is Windows' alone: when the process launched
/// as [targetPid] was created (see [planWindowsProcessTree]).
ProcessTreeSnapshot snapshotProcessTreeSync(
  int targetPid, {
  int? knownPgid,
  int? rootCreationTime,
}) {
  if (targetPid <= 1 || targetPid == pid) {
    return ProcessTreeSnapshot(rootPid: targetPid);
  }
  if (Platform.isWindows) {
    return planWindowsProcessTree(
      targetPid,
      listProcesses: windowsListProcessRelations,
      identityOf: windowsProcessIdentity,
      rootCreationTime: rootCreationTime,
    );
  }
  try {
    final result = Process.runSync('ps', const [
      '-ewwo',
      'pid=,ppid=,pgid=,command=',
    ]);
    final parsed = result.exitCode == 0
        ? parseProcessTableWithCommands('${result.stdout}')
        : (table: const <ProcessTableEntry>[], commands: const <int, String>{});
    final ownPgid = posixOwnPgid();
    final livePgid = knownPgid ?? posixPgidOf(targetPid);
    final plan = collectProcessTree(
      targetPid,
      parsed.table,
      ownPgid: ownPgid,
      knownPgid: livePgid,
    );
    final posixCommands = <int, String>{
      targetPid: ?parsed.commands[targetPid],
      for (final d in plan.descendants) d: ?parsed.commands[d],
    };
    return ProcessTreeSnapshot(
      rootPid: targetPid,
      descendants: plan.descendants,
      childIsolatedPgids: plan.childIsolatedPgids,
      rootIsolatedPgids: plan.rootIsolatedPgids,
      posixCommands: posixCommands,
    );
  } on Object {
    final ownPgid = posixOwnPgid();
    final livePgid = knownPgid ?? posixPgidOf(targetPid);
    final rootGroups = <int>{
      if (livePgid != null &&
          livePgid == targetPid &&
          livePgid > 1 &&
          ownPgid != null &&
          livePgid != ownPgid)
        livePgid,
    };
    return ProcessTreeSnapshot(
      rootPid: targetPid,
      rootIsolatedPgids: rootGroups,
    );
  }
}

/// Checks [snapshot] on Windows and terminates any descendant that is still
/// running with the exact same `creationTime` recorded in the snapshot.
void reapWindowsSnapshotSurvivors(
  ProcessTreeSnapshot snapshot, {
  WindowsProcessIdentity? Function(int pid)? identityOf,
  bool Function(int pid)? terminate,
}) {
  final useRealWin32 = identityOf == null && terminate == null;
  if ((useRealWin32 && !Platform.isWindows) || snapshot.descendants.isEmpty) {
    return;
  }
  final lookup = identityOf ?? windowsProcessIdentity;
  for (var i = snapshot.descendants.length - 1; i >= 0; i--) {
    final descPid = snapshot.descendants[i];
    if (descPid <= 1 || descPid == pid) continue;
    final expectedTime = snapshot.windowsCreationTimes[descPid];
    if (expectedTime == null) continue;
    final live = lookup(descPid);
    if (live == null || live.creationTime != expectedTime) continue;
    if (terminate != null) {
      terminate(descPid);
    } else {
      // Checked once more on the handle that terminates it.
      windowsTerminatePid(descPid, creationTime: expectedTime);
    }
  }
}

// --- POSIX libc FFI ----------------------------------------------------------

final class _Posix {
  _Posix._(DynamicLibrary libc)
    : kill = libc
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'kill',
            isLeaf: true,
          ),
      getpgrp = libc.lookupFunction<Int32 Function(), int Function()>(
        'getpgrp',
        isLeaf: true,
      ),
      getpgid = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'getpgid',
        isLeaf: true,
      ),
      _errno = libc
          .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
            Platform.isMacOS ? '__error' : '__errno_location',
            isLeaf: true,
          );

  static _Posix? _cached;
  static bool _attempted = false;

  static _Posix? get instance {
    if (_attempted) return _cached;
    _attempted = true;
    try {
      _cached = _Posix._(DynamicLibrary.process());
    } on Object {
      _cached = null;
    }
    return _cached;
  }

  final int Function(int, int) kill;
  final int Function() getpgrp;
  final int Function(int) getpgid;
  final Pointer<Int32> Function() _errno;

  int get errnoValue => _errno().value;
}

// --- Windows kernel32 FFI ----------------------------------------------------

const _heapZeroMemory = 0x00000008;
/// The `System` process, and below it the idle one.
const _windowsSystemPid = 4;
const _processTerminate = 0x0001;
const _processSetQuota = 0x0100;
const _processQueryLimitedInformation = 0x1000;
const _stillActive = 259;
const _errorAccessDenied = 5;
const _th32csSnapProcess = 0x00000002;
const _jobObjectExtendedLimitInformation = 9;
const _jobObjectLimitKillOnJobClose = 0x00002000;

final class _FileTime extends Struct {
  @Uint32()
  external int dwLowDateTime;

  @Uint32()
  external int dwHighDateTime;

  int get value => (dwHighDateTime << 32) | dwLowDateTime;
}

final class _JobObjectBasicLimitInformation extends Struct {
  @Int64()
  external int perProcessUserTimeLimit;

  @Int64()
  external int perJobUserTimeLimit;

  @Uint32()
  external int limitFlags;

  @IntPtr()
  external int minimumWorkingSetSize;

  @IntPtr()
  external int maximumWorkingSetSize;

  @Uint32()
  external int activeProcessLimit;

  @IntPtr()
  external int affinity;

  @Uint32()
  external int priorityClass;

  @Uint32()
  external int schedulingClass;
}

final class _IoCounters extends Struct {
  @Uint64()
  external int readOperationCount;

  @Uint64()
  external int writeOperationCount;

  @Uint64()
  external int otherOperationCount;

  @Uint64()
  external int readTransferCount;

  @Uint64()
  external int writeTransferCount;

  @Uint64()
  external int otherTransferCount;
}

final class _JobObjectExtendedLimitInformation extends Struct {
  external _JobObjectBasicLimitInformation basicLimitInformation;
  external _IoCounters ioInfo;

  @IntPtr()
  external int processMemoryLimit;

  @IntPtr()
  external int jobMemoryLimit;

  @IntPtr()
  external int peakProcessMemoryUsed;

  @IntPtr()
  external int peakJobMemoryUsed;
}

final class _ProcessEntry32W extends Struct {
  @Uint32()
  external int dwSize;

  @Uint32()
  external int cntUsage;

  @Uint32()
  external int th32ProcessID;

  @IntPtr()
  external int th32DefaultHeapID;

  @Uint32()
  external int th32ModuleID;

  @Uint32()
  external int cntThreads;

  @Uint32()
  external int th32ParentProcessID;

  @Int32()
  external int pcPriClassBase;

  @Uint32()
  external int dwFlags;

  @Array(260)
  external Array<Uint16> szExeFile;
}

final class _Win32 {
  _Win32._(DynamicLibrary kernel32)
    : _getProcessHeap = kernel32
          .lookupFunction<IntPtr Function(), int Function()>(
            'GetProcessHeap',
            isLeaf: true,
          ),
      _heapAlloc = kernel32
          .lookupFunction<
            Pointer<Void> Function(IntPtr, Uint32, IntPtr),
            Pointer<Void> Function(int, int, int)
          >('HeapAlloc', isLeaf: true),
      _heapFree = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32, Pointer<Void>),
            int Function(int, int, Pointer<Void>)
          >('HeapFree', isLeaf: true),
      _closeHandle = kernel32
          .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
            'CloseHandle',
            isLeaf: true,
          ),
      _getLastError = kernel32
          .lookupFunction<Uint32 Function(), int Function()>(
            'GetLastError',
            isLeaf: true,
          ),
      _openProcess = kernel32
          .lookupFunction<
            IntPtr Function(Uint32, Int32, Uint32),
            int Function(int, int, int)
          >('OpenProcess', isLeaf: true),
      _terminateProcess = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32),
            int Function(int, int)
          >('TerminateProcess', isLeaf: true),
      _isProcessCritical = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Pointer<Int32>),
            int Function(int, Pointer<Int32>)
          >('IsProcessCritical', isLeaf: true),
      _processIdToSessionId = kernel32
          .lookupFunction<
            Int32 Function(Uint32, Pointer<Uint32>),
            int Function(int, Pointer<Uint32>)
          >('ProcessIdToSessionId', isLeaf: true),
      _getExitCodeProcess = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Pointer<Uint32>),
            int Function(int, Pointer<Uint32>)
          >('GetExitCodeProcess', isLeaf: true),
      _getProcessTimes = kernel32
          .lookupFunction<
            Int32 Function(
              IntPtr,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
            ),
            int Function(
              int,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
              Pointer<_FileTime>,
            )
          >('GetProcessTimes', isLeaf: true),
      _queryFullProcessImageNameW = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32, Pointer<Uint16>, Pointer<Uint32>),
            int Function(int, int, Pointer<Uint16>, Pointer<Uint32>)
          >('QueryFullProcessImageNameW', isLeaf: true),
      _createToolhelp32Snapshot = kernel32
          .lookupFunction<
            IntPtr Function(Uint32, Uint32),
            int Function(int, int)
          >('CreateToolhelp32Snapshot', isLeaf: true),
      _process32FirstW = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Pointer<_ProcessEntry32W>),
            int Function(int, Pointer<_ProcessEntry32W>)
          >('Process32FirstW', isLeaf: true),
      _process32NextW = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Pointer<_ProcessEntry32W>),
            int Function(int, Pointer<_ProcessEntry32W>)
          >('Process32NextW', isLeaf: true),
      _createJobObjectW = kernel32
          .lookupFunction<
            IntPtr Function(Pointer<Void>, Pointer<Uint16>),
            int Function(Pointer<Void>, Pointer<Uint16>)
          >('CreateJobObjectW', isLeaf: true),
      _setInformationJobObject = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32),
            int Function(int, int, Pointer<Void>, int)
          >('SetInformationJobObject', isLeaf: true),
      _assignProcessToJobObject = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, IntPtr),
            int Function(int, int)
          >('AssignProcessToJobObject', isLeaf: true),
      _terminateJobObject = kernel32
          .lookupFunction<
            Int32 Function(IntPtr, Uint32),
            int Function(int, int)
          >('TerminateJobObject', isLeaf: true);

  static _Win32? _cached;
  static bool _attempted = false;

  static _Win32? get instance {
    if (_attempted) return _cached;
    _attempted = true;
    try {
      _cached = _Win32._(DynamicLibrary.open('kernel32.dll'));
    } on Object {
      _cached = null;
    }
    return _cached;
  }

  final int Function() _getProcessHeap;
  final Pointer<Void> Function(int, int, int) _heapAlloc;
  final int Function(int, int, Pointer<Void>) _heapFree;
  final int Function(int) _closeHandle;
  final int Function() _getLastError;
  final int Function(int, int, int) _openProcess;
  final int Function(int, int) _terminateProcess;
  final int Function(int, Pointer<Int32>) _isProcessCritical;
  final int Function(int, Pointer<Uint32>) _processIdToSessionId;
  final int Function(int, Pointer<Uint32>) _getExitCodeProcess;
  final int Function(
    int,
    Pointer<_FileTime>,
    Pointer<_FileTime>,
    Pointer<_FileTime>,
    Pointer<_FileTime>,
  )
  _getProcessTimes;
  final int Function(int, int, Pointer<Uint16>, Pointer<Uint32>)
  _queryFullProcessImageNameW;
  final int Function(int, int) _createToolhelp32Snapshot;
  final int Function(int, Pointer<_ProcessEntry32W>) _process32FirstW;
  final int Function(int, Pointer<_ProcessEntry32W>) _process32NextW;
  final int Function(Pointer<Void>, Pointer<Uint16>) _createJobObjectW;
  final int Function(int, int, Pointer<Void>, int) _setInformationJobObject;
  final int Function(int, int) _assignProcessToJobObject;
  final int Function(int, int) _terminateJobObject;

  int _managedJob = 0;
  bool _jobAttempted = false;

  int _createKillOnCloseJob() {
    // Non-inheritable anonymous job handle without BREAKAWAY_OK: closes
    // automatically when closed explicitly or when this process exits/crashes,
    // triggering KILL_ON_JOB_CLOSE across the entire descendant tree.
    final job = _createJobObjectW(nullptr, nullptr);
    if (job == 0) return 0;
    final heap = _getProcessHeap();
    final size = sizeOf<_JobObjectExtendedLimitInformation>();
    final info = _heapAlloc(
      heap,
      _heapZeroMemory,
      size,
    ).cast<_JobObjectExtendedLimitInformation>();
    if (info == nullptr) {
      _closeHandle(job);
      return 0;
    }
    try {
      info.ref.basicLimitInformation.limitFlags = _jobObjectLimitKillOnJobClose;
      if (_setInformationJobObject(
            job,
            _jobObjectExtendedLimitInformation,
            info.cast(),
            size,
          ) ==
          0) {
        _closeHandle(job);
        return 0;
      }
      return job;
    } finally {
      _heapFree(heap, 0, info.cast());
    }
  }

  int _ensureManagedJob() {
    if (_jobAttempted) return _managedJob;
    _jobAttempted = true;
    return _managedJob = _createKillOnCloseJob();
  }

  bool assignToManagedJob(int childPid) {
    final job = _ensureManagedJob();
    if (job == 0) return false;
    final handle = _openProcess(
      _processSetQuota | _processTerminate,
      0,
      childPid,
    );
    if (handle == 0) return false;
    try {
      return _assignProcessToJobObject(job, handle) != 0;
    } finally {
      _closeHandle(handle);
    }
  }

  int createChildJobAndAssign(int childPid) {
    final job = _createKillOnCloseJob();
    if (job == 0) return 0;
    final handle = _openProcess(
      _processSetQuota | _processTerminate,
      0,
      childPid,
    );
    if (handle == 0) {
      _closeHandle(job);
      return 0;
    }
    try {
      if (_assignProcessToJobObject(job, handle) == 0) {
        _closeHandle(job);
        return 0;
      }
      return job;
    } finally {
      _closeHandle(handle);
    }
  }

  bool terminateJobObject(int jobHandle) =>
      jobHandle != 0 && _terminateJobObject(jobHandle, 1) != 0;

  void closeHandle(int handle) {
    if (handle != 0) _closeHandle(handle);
  }

  List<ProcessTableEntry> listProcessRelations() {
    final snapshot = _createToolhelp32Snapshot(_th32csSnapProcess, 0);
    if (snapshot == 0 || snapshot == -1) return const [];
    final heap = _getProcessHeap();
    final size = sizeOf<_ProcessEntry32W>();
    final entry = _heapAlloc(
      heap,
      _heapZeroMemory,
      size,
    ).cast<_ProcessEntry32W>();
    if (entry == nullptr) {
      _closeHandle(snapshot);
      return const [];
    }
    try {
      entry.ref.dwSize = size;
      final out = <ProcessTableEntry>[];
      if (_process32FirstW(snapshot, entry) != 0) {
        do {
          final entryPid = entry.ref.th32ProcessID;
          if (entryPid > 0) {
            out.add((
              pid: entryPid,
              ppid: entry.ref.th32ParentProcessID,
              pgid: 0,
            ));
          }
          entry.ref.dwSize = size;
        } while (_process32NextW(snapshot, entry) != 0);
      }
      return out;
    } finally {
      _heapFree(heap, 0, entry.cast());
      _closeHandle(snapshot);
    }
  }

  bool isProcessAlive(int targetPid) {
    final handle = _openProcess(_processQueryLimitedInformation, 0, targetPid);
    if (handle == 0) {
      // ERROR_ACCESS_DENIED (5) means the process exists at a higher privilege
      // or integrity level; treat as alive so cross-privilege app instances are
      // never misclassified as dead.
      return _getLastError() == _errorAccessDenied;
    }
    final heap = _getProcessHeap();
    final codePtr = _heapAlloc(
      heap,
      _heapZeroMemory,
      sizeOf<Uint32>(),
    ).cast<Uint32>();
    if (codePtr == nullptr) {
      _closeHandle(handle);
      return false;
    }
    try {
      return _getExitCodeProcess(handle, codePtr) != 0 &&
          codePtr.value == _stillActive;
    } finally {
      _heapFree(heap, 0, codePtr.cast());
      _closeHandle(handle);
    }
  }

  WindowsProcessIdentity? processIdentity(int targetPid) {
    final handle = _openProcess(_processQueryLimitedInformation, 0, targetPid);
    if (handle == 0) return null;
    try {
      return _identityOfHandle(targetPid, handle);
    } finally {
      _closeHandle(handle);
    }
  }

  WindowsProcessIdentity? _identityOfHandle(int targetPid, int handle) {
    final heap = _getProcessHeap();
    final codePtr = _heapAlloc(
      heap,
      _heapZeroMemory,
      sizeOf<Uint32>(),
    ).cast<Uint32>();
    final times = _heapAlloc(
      heap,
      _heapZeroMemory,
      4 * sizeOf<_FileTime>(),
    ).cast<_FileTime>();
    const maxChars = 1024;
    final nameBuf = _heapAlloc(
      heap,
      _heapZeroMemory,
      maxChars * sizeOf<Uint16>(),
    ).cast<Uint16>();
    final sizePtr = _heapAlloc(
      heap,
      _heapZeroMemory,
      sizeOf<Uint32>(),
    ).cast<Uint32>();
    try {
      if (codePtr == nullptr ||
          times == nullptr ||
          nameBuf == nullptr ||
          sizePtr == nullptr) {
        return null;
      }
      if (_getExitCodeProcess(handle, codePtr) == 0 ||
          codePtr.value != _stillActive) {
        return null;
      }
      if (_getProcessTimes(handle, times, times + 1, times + 2, times + 3) ==
          0) {
        return null;
      }
      sizePtr.value = maxChars;
      var executable = '';
      if (_queryFullProcessImageNameW(handle, 0, nameBuf, sizePtr) != 0) {
        final len = sizePtr.value;
        if (len > 0 && len < maxChars) {
          executable = String.fromCharCodes(nameBuf.asTypedList(len));
        }
      }
      return (
        pid: targetPid,
        creationTime: times.ref.value,
        executable: executable,
      );
    } finally {
      if (codePtr != nullptr) _heapFree(heap, 0, codePtr.cast());
      if (times != nullptr) _heapFree(heap, 0, times.cast());
      if (nameBuf != nullptr) _heapFree(heap, 0, nameBuf.cast());
      if (sizePtr != nullptr) _heapFree(heap, 0, sizePtr.cast());
    }
  }

  bool terminatePid(int targetPid, int expectedCreationTime) {
    // While this handle is open the PID cannot pass to another process.
    final handle = _openProcess(
      _processTerminate | _processQueryLimitedInformation,
      0,
      targetPid,
    );
    if (handle == 0) return false;
    final heap = _getProcessHeap();
    final out = _heapAlloc(
      heap,
      _heapZeroMemory,
      sizeOf<Uint32>(),
    ).cast<Uint32>();
    try {
      if (out == nullptr) return false;
      bool? isCritical;
      if (_isProcessCritical(handle, out.cast()) != 0) {
        isCritical = out.value != 0;
      }
      int? sessionOf(int id) =>
          _processIdToSessionId(id, out) != 0 ? out.value : null;
      if (!windowsMayTerminate(
        expectedCreationTime: expectedCreationTime,
        creationTime: _identityOfHandle(targetPid, handle)?.creationTime,
        isCritical: isCritical,
        sessionId: sessionOf(targetPid),
        ownSessionId: sessionOf(pid),
      )) {
        return false;
      }
      return _terminateProcess(handle, 1) != 0;
    } finally {
      if (out != nullptr) _heapFree(heap, 0, out.cast());
      _closeHandle(handle);
    }
  }
}
