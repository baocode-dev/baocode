import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart'
    show
        ProcessTableEntry,
        ProcessTreeSnapshot,
        WindowsChildJob,
        collectProcessTree,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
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
        PosixEscalationPlan,
        ProcessTableEntry,
        ProcessTreePlan,
        ProcessTreeSnapshot,
        WindowsChildJob,
        WindowsProcessIdentity,
        collectProcessTree,
        evaluateWindowsTerminateGuard,
        isProtectedWindowsProcessName,
        parsePosixEtimeSeconds,
        parseProcessTable,
        parseProcessTableWithCommands,
        planPosixEscalation,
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
      windows: false,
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

/// Asynchronously reads the POSIX process table (`pid, ppid, pgid, command`).
Future<({List<ProcessTableEntry> table, Map<int, String> commands})>
_readPosixTable({required bool useIsolate}) async {
  if (Platform.isWindows) {
    return (
      table: const <ProcessTableEntry>[],
      commands: const <int, String>{},
    );
  }
  try {
    final result = useIsolate
        ? await runCommandOnProcessIsolate('ps', const [
            '-ewwo',
            'pid=,ppid=,pgid=,command=',
          ], timeout: const Duration(seconds: 3))
        : await Process.run('ps', const ['-ewwo', 'pid=,ppid=,pgid=,command=']);
    if (result.exitCode != 0) {
      return (
        table: const <ProcessTableEntry>[],
        commands: const <int, String>{},
      );
    }
    return parseProcessTableWithCommands('${result.stdout}');
  } on Object {
    return (
      table: const <ProcessTableEntry>[],
      commands: const <int, String>{},
    );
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
  final read = await _readPosixTable(useIsolate: useIsolate);
  return collectProcessTree(rootPid, read.table, windows: false).descendants;
}

/// Asynchronously captures a [ProcessTreeSnapshot] for [targetPid] before
/// closing stdin or signaling so grandchildren reparented to PID 1 (POSIX) or
/// orphaned after a shell exits (Windows) can still be cleaned up safely.
Future<ProcessTreeSnapshot> snapshotProcessTree(
  int targetPid, {
  int? knownPgid,
  int? expectedCreationTime,
  bool useIsolate = true,
}) async {
  if (targetPid <= 1 || targetPid == pid) {
    return ProcessTreeSnapshot(rootPid: targetPid);
  }
  if (Platform.isWindows) {
    return snapshotProcessTreeSync(
      targetPid,
      expectedCreationTime: expectedCreationTime,
    );
  }
  final read = await _readPosixTable(useIsolate: useIsolate);
  final ownPgid = posixOwnPgid();
  final livePgid = knownPgid ?? posixPgidOf(targetPid);
  final plan = collectProcessTree(
    targetPid,
    read.table,
    ownPgid: ownPgid,
    knownPgid: livePgid,
    windows: false,
  );
  final posixCommands = <int, String>{
    targetPid: ?read.commands[targetPid],
    for (final d in plan.descendants) d: ?read.commands[d],
  };
  return ProcessTreeSnapshot(
    rootPid: targetPid,
    descendants: plan.descendants,
    childIsolatedPgids: plan.childIsolatedPgids,
    rootIsolatedPgids: plan.rootIsolatedPgids,
    posixCommands: posixCommands,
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
/// - Windows: captures a creationTime-monotonic snapshot via Win32 Toolhelp,
///   then terminates verified descendants bottom-up and the verified root via
///   same-handle Win32 checks (`creationTime`, `IsProcessCritical`, protected
///   system process names). Never runs `taskkill /T /F` (sync UI block and
///   PID-reuse BSOD risk).
/// - macOS/Linux: snapshots descendants and safe isolated process groups
///   (`pgid == leaderPid && pgid != ownPgid`), then signals bottom-up
///   (descendants and child groups first, then root and its isolated group) so
///   the root exiting cannot reparent children to PID 1 before signaling.
void killProcessTree(
  int targetPid, [
  ProcessSignal signal = ProcessSignal.sigterm,
  int? pgid,
  int? creationTime,
]) {
  if (targetPid <= 1 || targetPid == pid) return;
  if (Platform.isWindows) {
    final snapshot = snapshotProcessTreeSync(
      targetPid,
      expectedCreationTime: creationTime,
    );
    final expectedRootTime = creationTime ?? snapshot.rootWindowsCreationTime;
    if (expectedRootTime == null || expectedRootTime <= 0) return;
    reapWindowsSnapshotSurvivors(snapshot);
    windowsTerminatePid(targetPid, expectedCreationTime: expectedRootTime);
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
  int? creationTime,
  bool? windows,
  ProcessTreeSnapshot? initialSnapshot,
  WindowsChildJob? childJob,
  Future<bool> Function()? terminateJob,
  Future<void> Function()? gracefulClose,
  Duration? gracefulTimeout,
  ProcessTreeSnapshot Function(int pid, {int? expectedCreationTime})?
  windowsSnapshot,
  void Function(ProcessTreeSnapshot snapshot)? windowsReapSurvivors,
  bool Function(int pid, {int? expectedCreationTime})? windowsTerminate,
}) async {
  if (targetPid <= 1 || targetPid == pid) {
    childJob?.terminateAndClose();
    if (terminateJob != null) await terminateJob();
    return;
  }

  final isWindows = windows ?? Platform.isWindows;
  var preSnapshot = initialSnapshot;
  var alreadyExited = false;
  var exitedUnsupported = false;
  if (exited != null) {
    unawaited(
      exited.then<void>(
        (_) => alreadyExited = true,
        onError: (Object error) {
          // `IsolateProcess.exitCode` fails with UnsupportedError for
          // `ProcessStartMode.detachedWithStdio`; never treat that as exited.
          if (error is UnsupportedError) {
            exitedUnsupported = true;
          } else {
            alreadyExited = true;
          }
        },
      ),
    );
    // Drain pending microtasks so an already-completed [exited] immediately
    // skips live PID snapshotting and prevents signaling a reused PID.
    await Future<void>.delayed(Duration.zero);
  }
  final effectiveExited = exitedUnsupported ? null : exited;
  if (gracefulClose != null && !force) {
    if (!alreadyExited) {
      preSnapshot ??= isWindows
          ? (windowsSnapshot != null
                ? windowsSnapshot(targetPid, expectedCreationTime: creationTime)
                : snapshotProcessTreeSync(
                    targetPid,
                    expectedCreationTime: creationTime,
                    windows: true,
                  ))
          : await snapshotProcessTree(
              targetPid,
              knownPgid: pgid,
              useIsolate: useIsolate,
            );
    }
    try {
      await gracefulClose();
    } on Object {
      // Stdin or control channel may already be closed.
    }
    if (!alreadyExited) {
      alreadyExited = await _waitForExit(
        targetPid,
        exited: effectiveExited,
        timeout: gracefulTimeout ?? timeout,
        useIsolate: useIsolate,
      );
    }
    if (alreadyExited && (preSnapshot == null || preSnapshot.isEmpty)) {
      childJob?.terminateAndClose();
      if (terminateJob != null) await terminateJob();
      onSignaled?.call();
      return;
    }
  }

  if (isWindows) {
    void reapSnapshot(ProcessTreeSnapshot snap) {
      if (windowsReapSurvivors != null) {
        windowsReapSurvivors(snap);
      } else if (windowsTerminate != null) {
        reapWindowsSnapshotSurvivors(snap, terminate: windowsTerminate);
      } else {
        reapWindowsSnapshotSurvivors(snap);
      }
    }

    // Reuse preSnapshot if present; otherwise capture at most one monotonic
    // snapshot BEFORE terminating the job so any grandchild spawned during the
    // Process.start -> Job.attach window can still be reaped precisely by
    // (pid, expectedCreationTime) after TerminateJobObject without ever
    // re-scanning or invoking taskkill.
    final hasJobControl = childJob != null || terminateJob != null;
    final expectedForLive =
        creationTime ?? preSnapshot?.rootWindowsCreationTime;
    final ProcessTreeSnapshot? preJobSnapshot;
    if (preSnapshot != null) {
      preJobSnapshot = preSnapshot;
    } else if (hasJobControl && !alreadyExited) {
      preJobSnapshot = windowsSnapshot != null
          ? windowsSnapshot(targetPid, expectedCreationTime: expectedForLive)
          : snapshotProcessTreeSync(
              targetPid,
              expectedCreationTime: expectedForLive,
              windows: true,
            );
    } else {
      preJobSnapshot = null;
    }

    final jobTerminated =
        (childJob?.terminateAndClose() ?? false) ||
        (terminateJob != null && await terminateJob());
    if (jobTerminated) {
      if (!alreadyExited && effectiveExited != null) {
        alreadyExited = await _waitForExit(
          targetPid,
          exited: effectiveExited,
          timeout: const Duration(milliseconds: 150),
          useIsolate: useIsolate,
        );
      }
      if (preJobSnapshot != null && preJobSnapshot.descendants.isNotEmpty) {
        reapSnapshot(preJobSnapshot);
      }
      onSignaled?.call();
      if (!alreadyExited && effectiveExited != null) {
        await effectiveExited.timeout(timeout, onTimeout: () {});
      }
      return;
    }

    // Inherit preSnapshot's rootWindowsCreationTime and fail closed when a
    // preSnapshot exists without any verified root creationTime so a recycled
    // PID can never be snapshotted or killed.
    final ProcessTreeSnapshot liveSnapshot;
    if (alreadyExited ||
        (preSnapshot != null &&
            (expectedForLive == null || expectedForLive <= 0))) {
      liveSnapshot = ProcessTreeSnapshot(
        rootPid: targetPid,
        rootWindowsCreationTime: expectedForLive,
      );
    } else if (preJobSnapshot != null && preSnapshot == null) {
      liveSnapshot = preJobSnapshot;
    } else {
      liveSnapshot = windowsSnapshot != null
          ? windowsSnapshot(targetPid, expectedCreationTime: expectedForLive)
          : snapshotProcessTreeSync(
              targetPid,
              expectedCreationTime: expectedForLive,
              windows: true,
            );
    }
    final merged = _mergeSnapshots(targetPid, preSnapshot, liveSnapshot);
    reapSnapshot(merged);
    if (!alreadyExited) {
      final expectedRootTime =
          creationTime ??
          merged.rootWindowsCreationTime ??
          liveSnapshot.rootWindowsCreationTime;
      if (expectedRootTime != null && expectedRootTime > 0) {
        if (windowsTerminate != null) {
          windowsTerminate(targetPid, expectedCreationTime: expectedRootTime);
        } else {
          windowsTerminatePid(
            targetPid,
            expectedCreationTime: expectedRootTime,
          );
        }
      }
    }
    onSignaled?.call();
    if (!alreadyExited && effectiveExited != null) {
      await effectiveExited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  // POSIX path.
  final ownPgid = posixOwnPgid();
  final signal = force ? ProcessSignal.sigkill : ProcessSignal.sigterm;
  final ProcessTreeSnapshot merged;

  if (alreadyExited) {
    // Root already exited: do NOT snapshot by targetPid (it may have been
    // reused by an unrelated process). Validate preSnapshot (and any explicit
    // isolated PGID) survivors against the live table instead.
    final fallbackGroups = <int>{
      if (pgid != null &&
          pgid > 1 &&
          pgid == targetPid &&
          ownPgid != null &&
          ownPgid > 1 &&
          pgid != ownPgid)
        pgid,
    };
    merged = _mergeSnapshots(
      targetPid,
      preSnapshot,
      ProcessTreeSnapshot(
        rootPid: targetPid,
        rootIsolatedPgids: fallbackGroups,
      ),
    );
    if (merged.isEmpty) {
      onSignaled?.call();
      return;
    }
    final liveRead = await _readPosixTable(useIsolate: useIsolate);
    final initialPlan = planPosixEscalation(
      targetPid: targetPid,
      rootExited: true,
      merged: merged,
      liveTable: liveRead.table,
      ownPgid: ownPgid,
      knownPgid: pgid,
      initialCommands: merged.posixCommands,
      liveCommands: liveRead.commands,
      isPidAlive: posixIsProcessAlive,
    );
    final hasTargets =
        initialPlan.descendants.isNotEmpty ||
        initialPlan.childGroups.any(
          (g) => posixProcessGroupHasMembers(g, ownPgid: ownPgid),
        ) ||
        initialPlan.rootGroups.any(
          (g) => posixProcessGroupHasMembers(g, ownPgid: ownPgid),
        );
    if (!hasTargets) {
      onSignaled?.call();
      return;
    }
    for (final group in initialPlan.childGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
    for (var i = initialPlan.descendants.length - 1; i >= 0; i--) {
      posixKillPid(initialPlan.descendants[i], signal);
    }
    for (final group in initialPlan.rootGroups) {
      posixKillProcessGroup(group, signal, ownPgid: ownPgid);
    }
    onSignaled?.call();
  } else {
    final liveSnapshot = await snapshotProcessTree(
      targetPid,
      knownPgid: pgid,
      useIsolate: useIsolate,
    );
    merged = _mergeSnapshots(targetPid, preSnapshot, liveSnapshot);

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
    posixKillPid(targetPid, signal);
    onSignaled?.call();
  }

  if (force) {
    if (!alreadyExited && effectiveExited != null) {
      await effectiveExited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  final rootExited = alreadyExited
      ? true
      : await _waitForExit(
          targetPid,
          exited: effectiveExited,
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
  // SIGKILL without signaling unrelated reused PIDs or PGIDs.
  final afterRead = await _readPosixTable(useIsolate: useIsolate);
  final escalation = planPosixEscalation(
    targetPid: targetPid,
    rootExited: rootExited,
    merged: merged,
    liveTable: afterRead.table,
    ownPgid: ownPgid,
    knownPgid: pgid,
    initialCommands: merged.posixCommands,
    liveCommands: afterRead.commands,
    isPidAlive: posixIsProcessAlive,
  );

  for (final group in escalation.childGroups) {
    if (!posixProcessGroupHasMembers(group, ownPgid: ownPgid)) continue;
    posixKillProcessGroup(group, ProcessSignal.sigkill, ownPgid: ownPgid);
  }
  for (var i = escalation.descendants.length - 1; i >= 0; i--) {
    posixKillPid(escalation.descendants[i], ProcessSignal.sigkill);
  }
  for (final group in escalation.rootGroups) {
    if (!posixProcessGroupHasMembers(group, ownPgid: ownPgid)) continue;
    posixKillProcessGroup(group, ProcessSignal.sigkill, ownPgid: ownPgid);
  }
  if (escalation.killRoot) {
    posixKillPid(targetPid, ProcessSignal.sigkill);
  }
  if (!rootExited && effectiveExited != null) {
    await effectiveExited.timeout(timeout, onTimeout: () {});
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
    posixCommands: {...second.posixCommands, ...first.posixCommands},
    windowsCreationTimes: {
      ...first.windowsCreationTimes,
      ...second.windowsCreationTimes,
    },
    rootWindowsCreationTime:
        first.rootWindowsCreationTime ?? second.rootWindowsCreationTime,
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
    } on UnsupportedError {
      // Fall through to live process probing for detachedWithStdio processes.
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
