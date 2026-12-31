import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../platform/process_tree.dart';

/// Cross-session registry of remote language server processes kept in
/// `<dataDir>/lsp-processes.json`.
///
/// Prevents the classic reconnect explosion where an older `baocode-server`
/// daemon stays alive during its 3-hour session grace (holding multi-GB
/// `rust-analyzer` / `jdtls` / `tsserver` processes) while a new BaoCode
/// session connects and spawns another LSP for the exact same workspace.
///
/// Reaping rules:
/// 1. Any entry whose owning `daemonPid` is no longer alive is an orphan and
///    is reaped immediately (with its entire process tree).
/// 2. Before spawning an LSP for `(serverId, cwd)`, any entry from another
///    session matching the same `(serverId, cwd)` whose session is currently
///    unlinked (`linked == false`) is terminated with its entire process tree
///    so the new server starts cleanly with zero memory/lock contention.
/// 3. Before signaling any PID from disk, its live identity is verified
///    (Win32 `creationTime` on Windows; command line on POSIX) so a reused
///    OS PID is never signaled by mistake. Legacy Windows entries without a
///    recorded `creationTime` are left untouched while alive and pruned once
///    the PID exits.
class RemoteLspRegistry {
  RemoteLspRegistry({
    required this.file,
    required this.sessionId,
    int? daemonPid,
    void Function(String message)? log,
    Future<bool> Function(int pid)? isAlive,
    Future<String?> Function(int pid)? commandOf,
    int? Function(int pid)? creationTimeOf,
    Future<void> Function(int pid, {int? creationTime})? stopTree,
    bool? windows,
  }) : daemonPid = daemonPid ?? pid,
       _log = log ?? ((_) {}),
       _windows = windows ?? Platform.isWindows,
       _isAlive =
           isAlive ??
           ((targetPid) => isProcessAlive(targetPid, useIsolate: false)),
       _commandOf =
           commandOf ??
           ((targetPid) => processCommandLine(targetPid, useIsolate: false)),
       _creationTimeOf =
           creationTimeOf ??
           ((targetPid) => windowsProcessIdentity(targetPid)?.creationTime),
       _stopTree =
           stopTree ??
           ((targetPid, {int? creationTime}) => stopProcessTree(
             targetPid,
             creationTime: creationTime,
             windows: windows,
             timeout: const Duration(milliseconds: 1500),
             useIsolate: false,
           ));

  final File file;
  final String sessionId;
  final int daemonPid;
  final void Function(String message) _log;
  final bool _windows;
  final Future<bool> Function(int pid) _isAlive;
  final Future<String?> Function(int pid) _commandOf;
  final int? Function(int pid) _creationTimeOf;
  final Future<void> Function(int pid, {int? creationTime}) _stopTree;

  bool _linked = true;
  bool _hasWritten = false;
  final Set<int> _ownPids = {};

  /// Serializes read-modify-write operations inside this daemon.
  Future<void> _serial = Future.value();

  Future<T> _run<T>(Future<T> Function() action) {
    final next = _serial.then((_) => action());
    _serial = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// Marks this daemon's link status (`linked: true` when an app client is
  /// attached, `false` while disconnected). Skips disk writes when this
  /// session has never registered any LSP process.
  Future<void> setLinked(bool linked) {
    _linked = linked;
    if (!_hasWritten && _ownPids.isEmpty) return Future.value();
    return _run(() async {
      if (!_hasWritten && _ownPids.isEmpty) return;
      final state = await _read();
      state.sessions[sessionId] = {
        'daemonPid': daemonPid,
        'linked': _linked,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
      _hasWritten = true;
      await _write(state);
    });
  }

  /// Records a newly started LSP process for this session.
  Future<void> register({
    required int processPid,
    required String serverId,
    required String cwd,
    required String executable,
  }) {
    _ownPids.add(processPid);
    final creationTime = _windows ? _creationTimeOf(processPid) : null;
    return _run(() async {
      final state = await _read();
      final command = await _commandOf(processPid) ?? executable;
      state.processes.removeWhere((e) => e['pid'] == processPid);
      state.processes.add({
        'pid': processPid,
        'daemonPid': daemonPid,
        'sessionId': sessionId,
        'serverId': serverId,
        'cwd': _normalizePath(cwd),
        'executable': p.basename(executable),
        'command': command,
        if (creationTime != null && creationTime > 0)
          'creationTime': creationTime,
        'startedAt': DateTime.now().millisecondsSinceEpoch,
      });
      state.sessions[sessionId] = {
        'daemonPid': daemonPid,
        'linked': _linked,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      };
      _hasWritten = true;
      await _write(state);
    });
  }

  /// Removes an exited LSP process from the registry.
  Future<void> unregister(int processPid) {
    _ownPids.remove(processPid);
    if (!_hasWritten) return Future.value();
    return _run(() async {
      final state = await _read();
      final before = state.processes.length;
      state.processes.removeWhere(
        (e) => e['pid'] == processPid && e['sessionId'] == sessionId,
      );
      if (state.processes.length != before) {
        await _write(state);
      }
    });
  }

  /// Removes this session and its process records on clean shutdown.
  Future<void> clearSession() {
    _ownPids.clear();
    if (!_hasWritten) return Future.value();
    return _run(() async {
      final state = await _read();
      final changed =
          state.sessions.remove(sessionId) != null ||
          state.processes.any((e) => e['sessionId'] == sessionId);
      if (!changed) return;
      state.processes.removeWhere((e) => e['sessionId'] == sessionId);
      await _write(state);
    });
  }

  /// Reaps LSP processes left behind by dead daemons (crashed or SIGKILLed).
  Future<int> reapDeadOrphans() {
    if (!file.existsSync()) return Future.value(0);
    return _run(() async {
      if (!file.existsSync()) return 0;
      final state = await _read();
      final reaped = await _pruneAndReap(state);
      if (reaped > 0 || state.dirty) {
        await _write(state);
      }
      return reaped;
    });
  }

  /// Reaps any dead-daemon orphans AND any LSP process matching
  /// `(serverId, cwd)` owned by another currently-unlinked session.
  Future<int> reapConflicting({required String serverId, required String cwd}) {
    if (!file.existsSync()) return Future.value(0);
    return _run(() async {
      if (!file.existsSync()) return 0;
      final state = await _read();
      final normalizedCwd = _normalizePath(cwd);
      final reaped = await _pruneAndReap(
        state,
        conflictServerId: serverId,
        conflictCwd: normalizedCwd,
      );
      if (reaped > 0 || state.dirty) {
        await _write(state);
      }
      return reaped;
    });
  }

  Future<int> _pruneAndReap(
    _RegistryState state, {
    String? conflictServerId,
    String? conflictCwd,
  }) async {
    var reaped = 0;
    final aliveCache = <int, bool>{daemonPid: true};

    Future<bool> daemonAlive(int pidToCheck) async {
      if (aliveCache.containsKey(pidToCheck)) return aliveCache[pidToCheck]!;
      return aliveCache[pidToCheck] = await _isAlive(pidToCheck);
    }

    // Prune dead sessions first.
    final deadSessions = <String>[];
    for (final MapEntry(:key, :value) in state.sessions.entries) {
      if (key == sessionId) continue;
      final otherPid = value['daemonPid'];
      if (otherPid is! int || !await daemonAlive(otherPid)) {
        deadSessions.add(key);
      }
    }
    for (final dead in deadSessions) {
      state.sessions.remove(dead);
      state.dirty = true;
    }

    final kept = <Map<String, Object?>>[];
    final toStop = <Map<String, Object?>>[];
    for (final entry in state.processes) {
      final entryPid = entry['pid'];
      final entryDaemon = entry['daemonPid'];
      final entrySession = entry['sessionId'];
      if (entryPid is! int || entryDaemon is! int || entrySession is! String) {
        state.dirty = true;
        continue;
      }
      if (entrySession == sessionId && entryDaemon == daemonPid) {
        kept.add(entry);
        continue;
      }
      final ownerAlive = await daemonAlive(entryDaemon);
      if (!ownerAlive) {
        toStop.add(entry);
        continue;
      }
      final sessionInfo = state.sessions[entrySession];
      final ownerLinked = sessionInfo?['linked'] == true;
      final sameTarget =
          conflictServerId != null &&
          conflictCwd != null &&
          entry['serverId'] == conflictServerId &&
          entry['cwd'] == conflictCwd;
      if (sameTarget && !ownerLinked) {
        toStop.add(entry);
        continue;
      }
      kept.add(entry);
    }

    for (final entry in toStop) {
      final targetPid = entry['pid']! as int;
      int? creationTime;
      if (_windows) {
        final raw = entry['creationTime'];
        creationTime = raw is int && raw > 0 ? raw : null;
        if (creationTime == null) {
          if (await _isAlive(targetPid)) {
            _log(
              'skipping legacy Windows LSP ${entry['serverId']} '
              '(pid=$targetPid) without creationTime',
            );
            kept.add(entry);
            continue;
          }
          state.dirty = true;
          continue;
        }
        state.dirty = true;
        if (!await _isAlive(targetPid) ||
            _creationTimeOf(targetPid) != creationTime) {
          continue;
        }
      } else {
        state.dirty = true;
        if (!await _matchesRecordedProcess(entry, targetPid)) continue;
      }
      _log(
        'reaping stale LSP ${entry['serverId']} (pid=$targetPid, '
        'session=${entry['sessionId']}, cwd=${entry['cwd']})',
      );
      await _stopTree(targetPid, creationTime: creationTime);
      reaped++;
    }
    state.processes
      ..clear()
      ..addAll(kept);
    return reaped;
  }

  Future<bool> _matchesRecordedProcess(
    Map<String, Object?> entry,
    int targetPid,
  ) async {
    if (!await _isAlive(targetPid)) return false;
    final liveCommand = await _commandOf(targetPid);
    if (liveCommand == null || liveCommand.isEmpty) return false;
    final recordedCommand = entry['command'];
    if (recordedCommand is String && recordedCommand.isNotEmpty) {
      if (liveCommand == recordedCommand) return true;
    }
    final recordedExec = entry['executable'];
    if (recordedExec is String && recordedExec.isNotEmpty) {
      return liveCommand.contains(recordedExec);
    }
    return false;
  }

  static String _normalizePath(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  Future<_RegistryState> _read() async {
    try {
      if (!await file.exists()) return _RegistryState();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return _RegistryState();
      final sessions = <String, Map<String, Object?>>{};
      if (decoded['sessions'] case final Map rawSessions) {
        for (final MapEntry(:key, :value) in rawSessions.entries) {
          if (key is String && value is Map) {
            sessions[key] = value.cast<String, Object?>();
          }
        }
      }
      final processes = <Map<String, Object?>>[];
      if (decoded['processes'] case final List rawProcesses) {
        for (final item in rawProcesses) {
          if (item is Map) processes.add(item.cast<String, Object?>());
        }
      }
      return _RegistryState(sessions: sessions, processes: processes);
    } on Object {
      return _RegistryState();
    }
  }

  Future<void> _write(_RegistryState state) async {
    try {
      await file.parent.create(recursive: true);
      final temp = File(
        '${file.path}.$daemonPid.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      await temp.writeAsString(
        jsonEncode({'sessions': state.sessions, 'processes': state.processes}),
        flush: true,
      );
      if (Platform.isWindows && await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    } on FileSystemException {
      // Best-effort persistence.
    }
  }
}

class _RegistryState {
  _RegistryState({
    Map<String, Map<String, Object?>>? sessions,
    List<Map<String, Object?>>? processes,
  }) : sessions = sessions ?? {},
       processes = processes ?? [];

  final Map<String, Map<String, Object?>> sessions;
  final List<Map<String, Object?>> processes;
  bool dirty = false;
}
