import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart'
    show
        ProcessTableEntry,
        ProcessTreeSnapshot,
        collectProcessTree,
        parseProcessTable,
        posixIsProcessAlive,
        posixKillPid,
        posixKillProcessGroup,
        posixOwnPgid,
        posixPgidOf,
        posixProcessGroupHasMembers,
        reapWindowsSnapshotSurvivors,
        snapshotProcessTreeSync,
        windowsIsProcessAlive,
        windowsListProcessRelations,
        windowsProcessIdentity,
        windowsTerminatePid;

import 'process_isolate.dart';

export 'package:bao_agent/bao_agent.dart'
    show
        ProcessTableEntry,
        ProcessTreePlan,
        ProcessTreeSnapshot,
        WindowsProcessIdentity,
        collectProcessTree,
        parsePosixEtimeSeconds,
        parseProcessTable,
        posixIsProcessAlive,
        posixKillPid,
        posixKillProcessGroup,
        posixOwnPgid,
        posixPgidOf,
        posixProcessGroupHasMembers,
        snapshotProcessTreeSync,
        trackManagedChildProcess,
        windowsIsProcessAlive,
        windowsListProcessRelations,
        windowsProcessIdentity,
        windowsTerminatePid;

/// Parses `ps -eo pid=,ppid=` (or `pid=,ppid=,pgid=`) output and returns all
/// descendant PIDs of [rootPid] in breadth-first order (children before
/// grandchildren), never including [rootPid], PIDs <= 1, or the current
/// process.
List<int> parseDescendantPids(int rootPid, String psOutput, {int? ownPid}) =>
    collectProcessTree(
      rootPid,
      parseProcessTable(psOutput),
      ownPid: ownPid,
    ).descendants;

/// Synchronously finds all descendant PIDs of [rootPid] on POSIX or Windows.
List<int> descendantPidsSync(int rootPid) {
  if (rootPid <= 1) return const [];
  if (Platform.isWindows) {
    return collectProcessTree(
      rootPid,
      windowsListProcessRelations(),
    ).descendants;
  }
  try {
    final result = Process.runSync('ps', const ['-eo', 'pid=,ppid=,pgid=']);
    if (result.exitCode != 0) return const [];
    return parseDescendantPids(rootPid, '${result.stdout}');
  } on Object {
    return const [];
  }
}

/// Asynchronously reads the POSIX process table (`pid, ppid, pgid`).
Future<List<ProcessTableEntry>> _readPosixTable({
  required bool useIsolate,
}) async {
  if (Platform.isWindows) return const [];
  try {
    final result = useIsolate
        ? await runCommandOnProcessIsolate('ps', const [
            '-eo',
            'pid=,ppid=,pgid=',
          ], timeout: const Duration(seconds: 3))
        : await Process.run('ps', const ['-eo', 'pid=,ppid=,pgid=']);
    if (result.exitCode != 0) return const [];
    return parseProcessTable('${result.stdout}');
  } on Object {
    return const [];
  }
}

/// Asynchronously finds all descendant PIDs of [rootPid] without blocking the
/// main/UI isolate.
Future<List<int>> descendantPids(int rootPid, {bool useIsolate = true}) async {
  if (rootPid <= 1) return const [];
  if (Platform.isWindows) {
    return collectProcessTree(
      rootPid,
      windowsListProcessRelations(),
    ).descendants;
  }
  final table = await _readPosixTable(useIsolate: useIsolate);
  return collectProcessTree(rootPid, table).descendants;
}

/// Asynchronously captures a [ProcessTreeSnapshot] for [targetPid] before
/// closing stdin or signaling so grandchildren reparented to PID 1 (POSIX) or
/// orphaned after a shell exits (Windows) can still be cleaned up safely.
Future<ProcessTreeSnapshot> snapshotProcessTree(
  int targetPid, {
  int? knownPgid,
  bool useIsolate = true,
}) async {
  if (targetPid <= 1 || targetPid == pid) {
    return ProcessTreeSnapshot(rootPid: targetPid);
  }
  if (Platform.isWindows) {
    return snapshotProcessTreeSync(targetPid);
  }
  final table = await _readPosixTable(useIsolate: useIsolate);
  final ownPgid = posixOwnPgid();
  final livePgid = knownPgid ?? posixPgidOf(targetPid);
  final plan = collectProcessTree(
    targetPid,
    table,
    ownPgid: ownPgid,
    knownPgid: livePgid,
  );
  return ProcessTreeSnapshot(
    rootPid: targetPid,
    descendants: plan.descendants,
    childIsolatedPgids: plan.childIsolatedPgids,
    rootIsolatedPgids: plan.rootIsolatedPgids,
  );
}

/// Whether process [targetPid] is currently alive (always returns false for
/// invalid PIDs <= 1).
Future<bool> isProcessAlive(int targetPid, {bool useIsolate = true}) async {
  if (targetPid <= 1) return false;
  if (Platform.isWindows) {
    return windowsIsProcessAlive(targetPid);
  }
  if (posixIsProcessAlive(targetPid)) return true;
  // Double-check via `kill -0` only if FFI was unavailable; otherwise `kill(2)`
  // already gave the authoritative answer in < 10us without spawning a process.
  if (posixOwnPgid() != null) return false;
  try {
    final result = useIsolate
        ? await runCommandOnProcessIsolate('kill', [
            '-0',
            '$targetPid',
          ], timeout: const Duration(seconds: 2))
        : await Process.run('kill', ['-0', '$targetPid']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

/// Returns the command line of [targetPid] on POSIX, or the full executable
/// path on Windows, or null when not running.
Future<String?> processCommandLine(
  int targetPid, {
  bool useIsolate = true,
}) async {
  if (targetPid <= 1) return null;
  if (Platform.isWindows) {
    final identity = windowsProcessIdentity(targetPid);
    if (identity == null || identity.executable.isEmpty) return null;
    return identity.executable;
  }
  try {
    final result = useIsolate
        ? await runCommandOnProcessIsolate('ps', [
            '-o',
            'command=',
            '-p',
            '$targetPid',
          ], timeout: const Duration(seconds: 2))
        : await Process.run('ps', ['-o', 'command=', '-p', '$targetPid']);
    if (result.exitCode != 0) return null;
    final line = '${result.stdout}'.trim();
    return line.isEmpty ? null : line;
  } on Object {
    return null;
  }
}

/// Ends process [targetPid] and every process it started:
/// - Windows: snapshots descendants + `creationTime` via Win32 Toolhelp,
///   runs `taskkill /T /F`, then terminates any verified snapshot survivors.
/// - macOS/Linux: snapshots descendants and safe isolated process groups
///   (`pgid == leaderPid && pgid != ownPgid`), then signals bottom-up
///   (descendants and child groups first, then root and its isolated group) so
///   the root exiting cannot reparent children to PID 1 before signaling.
void killProcessTree(
  int targetPid, [
  ProcessSignal signal = ProcessSignal.sigterm,
  int? pgid,
]) {
  if (targetPid <= 1 || targetPid == pid) return;
  if (Platform.isWindows) {
    final snapshot = snapshotProcessTreeSync(targetPid);
    try {
      Process.runSync('taskkill', ['/T', '/F', '/PID', '$targetPid']);
    } on ProcessException {
      if (!windowsTerminatePid(targetPid)) {
        Process.killPid(targetPid);
      }
    }
    reapWindowsSnapshotSurvivors(snapshot);
    return;
  }

  final snapshot = snapshotProcessTreeSync(targetPid, knownPgid: pgid);
  final ownPgid = posixOwnPgid();
  for (final group in snapshot.childIsolatedPgids) {
    posixKillProcessGroup(group, signal, ownPgid: ownPgid);
  }
  for (var i = snapshot.descendants.length - 1; i >= 0; i--) {
    posixKillPid(snapshot.descendants[i], signal);
  }
  for (final group in snapshot.rootIsolatedPgids) {
    posixKillProcessGroup(group, signal, ownPgid: ownPgid);
  }
  posixKillPid(targetPid, signal);
}

/// Asynchronously terminates [targetPid] and its entire descendant tree
/// without blocking the isolate: polite SIGTERM first (when not [force]),
/// escalating to SIGKILL after [timeout] if any process in the tree survives.
///
/// - If [gracefulClose] is provided (and [force] is false), snapshots the
///   process tree *before* invoking [gracefulClose] (e.g. closing stdin), waits
///   up to [gracefulTimeout] for [targetPid] to exit cleanly, and even if
///   [targetPid] exits on its own, verifies and cleans up any surviving
///   descendants or isolated process-group members captured in the snapshot.
/// - If [onSignaled] is given, it runs right after descendants are snapshotted
///   and the initial signal is sent (before waiting for exit), so callers can
///   close stdin without racing EOF-triggered self-exit against descendant
///   discovery or signal delivery.
Future<void> stopProcessTree(
  int targetPid, {
  Future<void>? exited,
  Duration timeout = const Duration(seconds: 2),
  bool force = false,
  bool useIsolate = true,
  void Function()? onSignaled,
  int? pgid,
  ProcessTreeSnapshot? initialSnapshot,
  Future<void> Function()? gracefulClose,
  Duration? gracefulTimeout,
}) async {
  if (targetPid <= 1 || targetPid == pid) return;

  var preSnapshot = initialSnapshot;
  var alreadyExited = false;
  if (gracefulClose != null && !force) {
    preSnapshot ??= await snapshotProcessTree(
      targetPid,
      knownPgid: pgid,
      useIsolate: useIsolate,
    );
    try {
      await gracefulClose();
    } on Object {
      // Stdin or control channel may already be closed.
    }
    alreadyExited = await _waitForExit(
      targetPid,
      exited: exited,
      timeout: gracefulTimeout ?? timeout,
      useIsolate: useIsolate,
    );
    if (alreadyExited && preSnapshot.isEmpty) {
      onSignaled?.call();
      return;
    }
  }

  if (Platform.isWindows) {
    final liveSnapshot = alreadyExited
        ? ProcessTreeSnapshot(rootPid: targetPid)
        : snapshotProcessTreeSync(targetPid);
    final merged = _mergeSnapshots(targetPid, preSnapshot, liveSnapshot);
    if (!alreadyExited) {
      await _runWindowsTaskkill(targetPid, useIsolate: useIsolate);
    }
    // Reap any verified survivors (e.g. `node.exe` MCP server left behind when
    // `cmd.exe` or the CLI root exited before `taskkill` ran).
    for (var i = merged.descendants.length - 1; i >= 0; i--) {
      final descPid = merged.descendants[i];
      if (descPid <= 1 || descPid == pid) continue;
      final expectedTime = merged.windowsCreationTimes[descPid];
      if (expectedTime == null) continue;
      final live = windowsProcessIdentity(descPid);
      if (live == null || live.creationTime != expectedTime) continue;
      await _runWindowsTaskkill(descPid, useIsolate: useIsolate);
      final stillLive = windowsProcessIdentity(descPid);
      if (stillLive != null && stillLive.creationTime == expectedTime) {
        windowsTerminatePid(descPid);
      }
    }
    onSignaled?.call();
    if (!alreadyExited && exited != null) {
      await exited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  // POSIX path.
  final liveSnapshot = await snapshotProcessTree(
    targetPid,
    knownPgid: pgid,
    useIsolate: useIsolate,
  );
  final merged = _mergeSnapshots(targetPid, preSnapshot, liveSnapshot);
  final ownPgid = posixOwnPgid();
  final signal = force ? ProcessSignal.sigkill : ProcessSignal.sigterm;

  // If the root already exited during gracefulClose, check whether anything in
  // the pre-close snapshot is actually still alive before sending signals.
  if (alreadyExited && !_hasAnyPosixSurvivor(merged, ownPgid: ownPgid)) {
    onSignaled?.call();
    return;
  }

  // Signal leaves and isolated child groups first, then the root and its own
  // isolated group, preventing parent-exit reparenting races.
  for (final group in merged.childIsolatedPgids) {
    posixKillProcessGroup(group, signal, ownPgid: ownPgid);
  }
  for (var i = merged.descendants.length - 1; i >= 0; i--) {
    posixKillPid(merged.descendants[i], signal);
  }
  for (final group in merged.rootIsolatedPgids) {
    posixKillProcessGroup(group, signal, ownPgid: ownPgid);
  }
  if (!alreadyExited) {
    posixKillPid(targetPid, signal);
  }
  onSignaled?.call();

  if (force) {
    if (!alreadyExited && exited != null) {
      await exited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  final rootExited = alreadyExited
      ? true
      : await _waitForExit(
          targetPid,
          exited: exited,
          timeout: timeout,
          useIsolate: useIsolate,
        );

  // Even when the root exited quickly, give signaled grandchildren a brief
  // window (up to [timeout] if they are still alive) or escalate straight to
  // SIGKILL once the grace window has elapsed.
  if (rootExited && _hasAnyPosixSurvivor(merged, ownPgid: ownPgid)) {
    final deadline = DateTime.now().add(
      timeout < const Duration(milliseconds: 500)
          ? timeout
          : const Duration(milliseconds: 500),
    );
    while (DateTime.now().isBefore(deadline) &&
        _hasAnyPosixSurvivor(merged, ownPgid: ownPgid)) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  // Re-scan to catch any newly spawned descendants and escalate survivors to
  // SIGKILL without signaling unrelated reused PIDs.
  final afterTable = await _readPosixTable(useIsolate: useIsolate);
  final afterPlan = collectProcessTree(
    targetPid,
    afterTable,
    ownPgid: ownPgid,
    knownPgid: pgid,
  );
  final byPid = {for (final entry in afterTable) entry.pid: entry};
  final allGroups = <int>{
    ...merged.allIsolatedPgids,
    ...afterPlan.childIsolatedPgids,
    ...afterPlan.rootIsolatedPgids,
  };
  final mergedDescSet = merged.descendants.toSet();

  // Confirm every surviving root of the original tree (either still attached to
  // targetPid / a known ancestor, or reparented to PID 1 after targetPid exited
  // / inside an isolated PGID), then expand any newly spawned descendants of
  // those confirmed survivors so multi-level SIGTERM-ignoring trees (e.g.
  // parent -> child -> grandchild) never escape escalation.
  final confirmedRoots = <int>{
    if (!rootExited || byPid.containsKey(targetPid)) targetPid,
    ...afterPlan.descendants,
  };
  for (final descPid in merged.descendants) {
    final entry = byPid[descPid];
    if (entry == null) continue;
    final attachedToKnown =
        entry.ppid == targetPid ||
        mergedDescSet.contains(entry.ppid) ||
        confirmedRoots.contains(entry.ppid);
    final reparentedFromTree =
        entry.ppid == 1 &&
        (allGroups.contains(entry.pgid) || !byPid.containsKey(targetPid));
    if (attachedToKnown || reparentedFromTree) {
      confirmedRoots.add(descPid);
    }
  }

  final escalatedDescendants = <int>[];
  final escalatedSeen = <int>{};
  final escalatedChildGroups = <int>{
    ...merged.childIsolatedPgids,
    ...afterPlan.childIsolatedPgids,
  };
  for (final root in confirmedRoots) {
    if (root != targetPid && escalatedSeen.add(root)) {
      escalatedDescendants.add(root);
    }
    final subPlan = collectProcessTree(root, afterTable, ownPgid: ownPgid);
    for (final d in subPlan.descendants) {
      if (escalatedSeen.add(d)) escalatedDescendants.add(d);
    }
    escalatedChildGroups.addAll(subPlan.childIsolatedPgids);
  }

  for (final group in escalatedChildGroups) {
    if (!posixProcessGroupHasMembers(group, ownPgid: ownPgid)) continue;
    final leader = byPid[group];
    if (leader != null &&
        !confirmedRoots.contains(group) &&
        !escalatedSeen.contains(group) &&
        !mergedDescSet.contains(group)) {
      continue;
    }
    posixKillProcessGroup(group, ProcessSignal.sigkill, ownPgid: ownPgid);
  }
  for (var i = escalatedDescendants.length - 1; i >= 0; i--) {
    posixKillPid(escalatedDescendants[i], ProcessSignal.sigkill);
  }
  for (final group in {
    ...merged.rootIsolatedPgids,
    ...afterPlan.rootIsolatedPgids,
  }) {
    if (!posixProcessGroupHasMembers(group, ownPgid: ownPgid)) continue;
    // Skip if a brand-new unrelated leader now holds this PID/PGID.
    if (rootExited && byPid.containsKey(group)) continue;
    posixKillProcessGroup(group, ProcessSignal.sigkill, ownPgid: ownPgid);
  }
  if (!rootExited || byPid.containsKey(targetPid)) {
    posixKillPid(targetPid, ProcessSignal.sigkill);
  }
  if (!rootExited && exited != null) {
    await exited.timeout(timeout, onTimeout: () {});
  }
}

ProcessTreeSnapshot _mergeSnapshots(
  int rootPid,
  ProcessTreeSnapshot? first,
  ProcessTreeSnapshot second,
) {
  if (first == null) return second;
  final descendants = <int>[...first.descendants];
  final seen = descendants.toSet();
  for (final d in second.descendants) {
    if (seen.add(d)) descendants.add(d);
  }
  return ProcessTreeSnapshot(
    rootPid: rootPid,
    descendants: descendants,
    childIsolatedPgids: {
      ...first.childIsolatedPgids,
      ...second.childIsolatedPgids,
    },
    rootIsolatedPgids: {
      ...first.rootIsolatedPgids,
      ...second.rootIsolatedPgids,
    },
    windowsCreationTimes: {
      ...first.windowsCreationTimes,
      ...second.windowsCreationTimes,
    },
  );
}

bool _hasAnyPosixSurvivor(
  ProcessTreeSnapshot snapshot, {
  required int? ownPgid,
}) {
  for (final group in snapshot.allIsolatedPgids) {
    if (posixProcessGroupHasMembers(group, ownPgid: ownPgid)) return true;
  }
  for (final descPid in snapshot.descendants) {
    if (posixIsProcessAlive(descPid)) return true;
  }
  return false;
}

Future<bool> _waitForExit(
  int targetPid, {
  required Future<void>? exited,
  required Duration timeout,
  required bool useIsolate,
}) async {
  if (exited != null) {
    try {
      await exited.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (!await isProcessAlive(targetPid, useIsolate: useIsolate)) {
      return true;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  return !await isProcessAlive(targetPid, useIsolate: useIsolate);
}

Future<void> _runWindowsTaskkill(
  int targetPid, {
  required bool useIsolate,
}) async {
  try {
    final result = useIsolate
        ? await runCommandOnProcessIsolate('taskkill', [
            '/T',
            '/F',
            '/PID',
            '$targetPid',
          ], timeout: const Duration(seconds: 5))
        : await Process.run('taskkill', ['/T', '/F', '/PID', '$targetPid']);
    if (result.exitCode != 0 && windowsIsProcessAlive(targetPid)) {
      windowsTerminatePid(targetPid);
    }
  } on Object {
    if (!windowsTerminatePid(targetPid)) {
      Process.killPid(targetPid);
    }
  }
}
