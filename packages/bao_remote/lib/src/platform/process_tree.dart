import 'dart:async';
import 'dart:io';

import 'process_isolate.dart';

/// Parses `ps -eo pid=,ppid=` output and returns all descendant PIDs of
/// [rootPid] in breadth-first order (children before grandchildren), never
/// including [rootPid], PIDs <= 1, or the current process.
List<int> parseDescendantPids(int rootPid, String psOutput, {int? ownPid}) {
  final self = ownPid ?? pid;
  final childrenByParent = <int, List<int>>{};
  for (final rawLine in psOutput.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final match = RegExp(r'^(\d+)\s+(\d+)$').firstMatch(line);
    if (match == null) continue;
    final child = int.tryParse(match.group(1)!);
    final parent = int.tryParse(match.group(2)!);
    if (child == null || parent == null || child <= 1 || child == self) {
      continue;
    }
    (childrenByParent[parent] ??= []).add(child);
  }
  final result = <int>[];
  final visited = <int>{rootPid};
  final queue = <int>[rootPid];
  var head = 0;
  while (head < queue.length) {
    final current = queue[head++];
    final children = childrenByParent[current];
    if (children == null) continue;
    for (final child in children) {
      if (visited.add(child)) {
        result.add(child);
        queue.add(child);
      }
    }
  }
  return result;
}

/// Synchronously finds all descendant PIDs of [rootPid] on POSIX.
List<int> descendantPidsSync(int rootPid) {
  if (Platform.isWindows || rootPid <= 1) return const [];
  try {
    final result = Process.runSync('ps', const ['-eo', 'pid=,ppid=']);
    if (result.exitCode != 0) return const [];
    return parseDescendantPids(rootPid, '${result.stdout}');
  } on Object {
    return const [];
  }
}

/// Asynchronously finds all descendant PIDs of [rootPid] on POSIX without
/// blocking the main/UI isolate.
Future<List<int>> descendantPids(int rootPid) async {
  if (Platform.isWindows || rootPid <= 1) return const [];
  try {
    final result = await runCommandOnProcessIsolate('ps', const [
      '-eo',
      'pid=,ppid=',
    ], timeout: const Duration(seconds: 3));
    if (result.exitCode != 0) return const [];
    return parseDescendantPids(rootPid, '${result.stdout}');
  } on Object {
    return const [];
  }
}

/// Whether process [targetPid] is currently alive on POSIX (always returns
/// false for invalid PIDs <= 1). Set [useIsolate] to false in headless CLI
/// daemons to avoid spawning a helper isolate during startup/shutdown.
Future<bool> isProcessAlive(int targetPid, {bool useIsolate = true}) async {
  if (targetPid <= 1) return false;
  if (Platform.isWindows) {
    try {
      final result = useIsolate
          ? await runCommandOnProcessIsolate('tasklist', [
              '/FI',
              'PID eq $targetPid',
              '/NH',
            ], timeout: const Duration(seconds: 3))
          : await Process.run('tasklist', ['/FI', 'PID eq $targetPid', '/NH']);
      return result.exitCode == 0 && '${result.stdout}'.contains('$targetPid');
    } on Object {
      return false;
    }
  }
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

/// Returns the command line of [targetPid] on POSIX, or null when not running.
Future<String?> processCommandLine(
  int targetPid, {
  bool useIsolate = true,
}) async {
  if (Platform.isWindows || targetPid <= 1) return null;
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

/// Ends process [targetPid] and every process it started: on Windows via
/// `taskkill /T /F`, on macOS/Linux by signaling [targetPid] and all its
/// descendants so helper processes (`rust-analyzer-proc-macro-srv`, `cargo`,
/// `rustc`, `tsserver`, `jdtls` JVMs) never survive as orphans.
void killProcessTree(
  int targetPid, [
  ProcessSignal signal = ProcessSignal.sigterm,
]) {
  if (targetPid <= 1 || targetPid == pid) return;
  if (Platform.isWindows) {
    try {
      Process.runSync('taskkill', ['/T', '/F', '/PID', '$targetPid']);
    } on ProcessException {
      Process.killPid(targetPid);
    }
    return;
  }
  // Snapshot descendants before signaling the parent so reparenting to PID 1
  // cannot hide children.
  final descendants = descendantPidsSync(targetPid);
  // Signal parent first (prevents respawning), then leaves bottom-up.
  Process.killPid(targetPid, signal);
  for (var i = descendants.length - 1; i >= 0; i--) {
    Process.killPid(descendants[i], signal);
  }
}

/// Asynchronously terminates [targetPid] and its entire descendant tree
/// without blocking the isolate: polite SIGTERM first (when not [force]),
/// escalating to SIGKILL after [timeout] if any process in the tree survives.
///
/// If [onSignaled] is given, it runs right after descendants are snapshotted
/// and the initial signal is sent (before waiting for exit), so callers can
/// close stdin without racing EOF-triggered self-exit against descendant
/// discovery or signal delivery.
Future<void> stopProcessTree(
  int targetPid, {
  Future<void>? exited,
  Duration timeout = const Duration(seconds: 2),
  bool force = false,
  bool useIsolate = true,
  void Function()? onSignaled,
}) async {
  if (targetPid <= 1 || targetPid == pid) return;
  if (Platform.isWindows) {
    try {
      if (useIsolate) {
        await runCommandOnProcessIsolate('taskkill', [
          '/T',
          '/F',
          '/PID',
          '$targetPid',
        ], timeout: const Duration(seconds: 5));
      } else {
        await Process.run('taskkill', ['/T', '/F', '/PID', '$targetPid']);
      }
    } on Object {
      Process.killPid(targetPid);
    }
    onSignaled?.call();
    if (exited != null) {
      await exited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  final initialDescendants = useIsolate
      ? await descendantPids(targetPid)
      : descendantPidsSync(targetPid);
  final signal = force ? ProcessSignal.sigkill : ProcessSignal.sigterm;
  Process.killPid(targetPid, signal);
  for (var i = initialDescendants.length - 1; i >= 0; i--) {
    Process.killPid(initialDescendants[i], signal);
  }
  onSignaled?.call();

  if (force) {
    if (exited != null) {
      await exited.timeout(timeout, onTimeout: () {});
    }
    return;
  }

  var rootExited = false;
  if (exited != null) {
    try {
      await exited.timeout(timeout);
      rootExited = true;
    } on TimeoutException {
      rootExited = false;
    }
  } else {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (!await isProcessAlive(targetPid, useIsolate: useIsolate)) {
        rootExited = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  // Re-check any surviving descendants (including ones spawned right before
  // SIGTERM) and escalate to SIGKILL if needed.
  final remaining = useIsolate
      ? await descendantPids(targetPid)
      : descendantPidsSync(targetPid);
  final survivors = <int>{...initialDescendants, ...remaining};
  if (!rootExited) {
    Process.killPid(targetPid, ProcessSignal.sigkill);
  }
  for (final child in survivors) {
    if (child > 1 && child != pid) {
      Process.killPid(child, ProcessSignal.sigkill);
    }
  }
  if (!rootExited && exited != null) {
    await exited.timeout(timeout, onTimeout: () {});
  }
}
