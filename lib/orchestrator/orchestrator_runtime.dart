import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../workspace/orchestrator_session_bridge.dart'
    show OrchestratorAgentModels, OrchestratorModelEntry;
import 'orchestrator_board.dart';

export 'orchestrator_board.dart';

/// Actionable error thrown when an orchestration constraint blocks spawning,
/// board posting, or member control.
class OrchestratorGateException implements Exception {
  const OrchestratorGateException({
    required this.code,
    required this.message,
    this.nextAction = '',
  });

  final String code;
  final String message;
  final String nextAction;

  @override
  String toString() =>
      nextAction.isEmpty ? message : '$message Next step: $nextAction';
}

/// Thrown when spawning a worker whose `files_owned` overlaps another active
/// worker's locked scope (`m.holdsWriteLock == true`).
class OrchestratorOwnershipConflictException
    implements OrchestratorGateException {
  const OrchestratorOwnershipConflictException({
    required this.requestedPath,
    required this.conflictingOwnerName,
    required this.conflictingPath,
  });

  final String requestedPath;
  final String conflictingOwnerName;
  final String conflictingPath;

  @override
  String get code => 'files_owned_overlap';

  @override
  String get message =>
      'Ownership conflict on "$requestedPath": overlaps "$conflictingPath" '
      'already locked by active worker "$conflictingOwnerName".';

  @override
  String get nextAction =>
      'Assign non-overlapping files_owned paths or wait until '
      '"$conflictingOwnerName" posts [done].';

  @override
  String toString() => '$message $nextAction';
}

/// Host bridge injected into [OrchestratorRuntime] connecting the stateless
/// board engine to live `Workspace` threads, model discovery, wake delivery,
/// in-place model switching / rate-limit handover, and the 0-token stall
/// watchdog.
abstract interface class OrchestratorHostDelegate {
  void attachRuntime(OrchestratorRuntime runtime);
  void detachRuntime();

  /// Samples the live execution state of member [name] / [sessionId] directly
  /// from its active thread without mirroring mutable status.
  OrchestratorLiveProbe probeMember(String name, String? sessionId);

  /// Returns the live coordinator session's `(agentId, modelId, effort)` for
  /// automatic inheritance when `session_new` omits them.
  ({String agentId, String modelId, String effort})? coordinatorDefaults();

  /// Discovers available agents, plugins, custom providers, models, and effort
  /// options for `session_models`.
  List<OrchestratorAgentModels> discoverModels();

  /// Wakes a `waiting` or `stopped` member with a new `#seq` board post.
  /// Must NOT interrupt a `working` member.
  Future<void> wakeMember({
    required OrchestratorMemberView member,
    required OrchestratorBoardMessage message,
  });

  /// Wakes the coordinator with an inbound board mention or stall alert.
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  });

  /// Switches [member] to another agent/model/effort (in-place when same
  /// upstream/kernel, or via seamless handover when cross-kernel restart is
  /// required).
  Future<({String agentId, String modelId, String effort, String? newSessionId})>
  switchMemberModel({
    required OrchestratorMemberView member,
    String? agentId,
    String? modelId,
    String? effort,
    String? reason,
  });

  /// Pauses [member] using kernel-agnostic `stop()` + cancel queued turns
  /// WITHOUT destroying the session or worktree.
  Future<void> pauseMember(OrchestratorMemberView member);

  /// Pauses the main coordinator conversation using kernel-agnostic `stop()` +
  /// cancel queued turns WITHOUT destroying the session.
  Future<void> pauseCoordinator();

  /// Resumes [member] (reviving if `stopped`) and delivers an optional
  /// steering [text] or concise continuation prompt via kernel-agnostic `send()`.
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  });

  /// Resumes the main coordinator conversation with an optional steering [text]
  /// or concise continuation prompt via kernel-agnostic `send()`.
  Future<void> resumeCoordinator({String? text});

  /// Stops [member]'s live worker session (used on `kill`).
  Future<void> stopMember(OrchestratorMemberView member);

  /// Immediately stops all running worker sessions without discarding history.
  void stopAllMembers();

  /// Notifies the host that the board event log changed (resets / schedules
  /// the 0-token stall watchdog).
  void notifyBoardChanged();
}

/// Default offline/test host delegate used when no live workspace is attached.
class NoopOrchestratorHostDelegate implements OrchestratorHostDelegate {
  NoopOrchestratorHostDelegate({
    this.defaults,
    this.models,
    this.probes = const {},
  });

  final ({String agentId, String modelId, String effort})? defaults;
  final List<OrchestratorAgentModels>? models;
  final Map<String, OrchestratorLiveProbe> probes;

  static List<OrchestratorAgentModels> defaultModels() => const [
    OrchestratorAgentModels(
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      source: 'builtin',
      models: [
        OrchestratorModelEntry(
          id: 'claude-opus-4-6',
          label: 'claude-opus-4-6',
          efforts: ['low', 'medium', 'high', 'max'],
        ),
        OrchestratorModelEntry(
          id: 'claude-sonnet-4-6',
          label: 'claude-sonnet-4-6',
          efforts: ['low', 'medium', 'high'],
        ),
      ],
    ),
    OrchestratorAgentModels(
      agentId: 'codex',
      agentLabel: 'Codex',
      source: 'plugin',
      models: [
        OrchestratorModelEntry(
          id: 'gpt-5.4-codex',
          label: 'gpt-5.4-codex',
          efforts: ['low', 'medium', 'high', 'xhigh'],
        ),
        OrchestratorModelEntry(
          id: 'gpt-5.4-mini',
          label: 'gpt-5.4-mini',
          efforts: ['low', 'medium', 'high'],
        ),
      ],
    ),
    OrchestratorAgentModels(
      agentId: 'antigravity',
      agentLabel: 'Antigravity',
      source: 'plugin',
      models: [
        OrchestratorModelEntry(
          id: 'gemini-4-neon',
          label: 'gemini-4-neon',
          efforts: ['low', 'medium', 'high'],
        ),
      ],
    ),
  ];

  @override
  void attachRuntime(OrchestratorRuntime runtime) {}

  @override
  void detachRuntime() {}

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      probes[name] ??
      (sessionId != null ? probes[sessionId] : null) ??
      OrchestratorLiveProbe.empty;

  @override
  ({String agentId, String modelId, String effort})? coordinatorDefaults() =>
      defaults;

  @override
  List<OrchestratorAgentModels> discoverModels() => models ?? defaultModels();

  @override
  Future<void> wakeMember({
    required OrchestratorMemberView member,
    required OrchestratorBoardMessage message,
  }) async {}

  @override
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  }) async {}

  @override
  Future<({String agentId, String modelId, String effort, String? newSessionId})>
  switchMemberModel({
    required OrchestratorMemberView member,
    String? agentId,
    String? modelId,
    String? effort,
    String? reason,
  }) async {
    final resolvedAgent =
        (agentId != null && agentId.trim().isNotEmpty)
        ? canonicalOrchestratorAgentId(agentId)
        : member.agent;
    final resolvedModel =
        (modelId != null && modelId.trim().isNotEmpty)
        ? modelId.trim()
        : member.model;
    final resolvedEffort = effort != null ? effort.trim() : member.effort;
    return (
      agentId: resolvedAgent,
      modelId: resolvedModel,
      effort: resolvedEffort,
      newSessionId: null,
    );
  }

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {}

  @override
  Future<void> pauseCoordinator() async {}

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {}

  @override
  Future<void> resumeCoordinator({String? text}) async {}

  @override
  Future<void> stopMember(OrchestratorMemberView member) async {}

  @override
  void stopAllMembers() {}

  @override
  void notifyBoardChanged() {}
}

/// Process-wide registry mapping coordinator sessions, worker sessions, and
/// active project/worktree directories to their [OrchestratorRuntime].
abstract final class OrchestratorRuntimeRegistry {
  static final Map<String, OrchestratorRuntime> _byCoordinatorSession = {};
  static final Map<String, ({OrchestratorRuntime runtime, String? memberName})>
  _byWorkerSession = {};
  static final Map<String, OrchestratorRuntime> _byCwd = {};
  static final List<OrchestratorRuntime> _all = [];

  static bool _isActive(OrchestratorRuntime runtime) =>
      runtime.isEnabled || runtime.hasActivity;

  static String _normDir(String path) =>
      path.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');

  /// All registered runtimes (most recently promoted last).
  static Iterable<OrchestratorRuntime> get allRuntimes =>
      List.unmodifiable(_all);

  /// Whether [sessionId] is registered as an orchestration coordinator.
  static bool isCoordinatorSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final rt = _byCoordinatorSession[sessionId];
    return rt != null && _isActive(rt);
  }

  /// Whether [sessionId] is registered as an orchestration worker session.
  static bool isWorkerSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    return _byWorkerSession.containsKey(sessionId);
  }

  /// Returns the coordinator session id owning [workerSessionId], if known.
  static String? coordinatorSessionIdForWorker(String? workerSessionId) {
    if (workerSessionId == null || workerSessionId.isEmpty) return null;
    return _byWorkerSession[workerSessionId]?.runtime.sessionId;
  }

  /// Returns the worker short name bound to [workerSessionId], if known.
  static String? resolveWorkerMemberName(String? workerSessionId) {
    if (workerSessionId == null || workerSessionId.isEmpty) return null;
    return _byWorkerSession[workerSessionId]?.memberName;
  }

  static void register(
    OrchestratorRuntime runtime, {
    String? sessionId,
    String? cwd,
  }) {
    if (!_all.contains(runtime)) _all.add(runtime);
    if (sessionId != null && sessionId.isNotEmpty) {
      _byCoordinatorSession[sessionId] = runtime;
    }
    if (cwd != null && cwd.trim().isNotEmpty) {
      final norm = _normDir(cwd);
      final existing = _byCwd[norm];
      if (existing == null ||
          identical(existing, runtime) ||
          _isActive(runtime) ||
          !_isActive(existing)) {
        _byCwd[norm] = runtime;
      }
    }
  }

  static void promote(OrchestratorRuntime runtime) {
    _all.remove(runtime);
    _all.add(runtime);
    if (runtime.sessionId case final sid? when sid.isNotEmpty) {
      _byCoordinatorSession[sid] = runtime;
    }
    if (runtime.cwd case final dir? when dir.trim().isNotEmpty) {
      _byCwd[_normDir(dir)] = runtime;
    }
  }

  static void bindWorkerSession(
    OrchestratorRuntime runtime,
    String workerSessionId, {
    String? memberName,
    String? worktreePath,
  }) {
    if (!_all.contains(runtime)) _all.add(runtime);
    final trimmedSid = workerSessionId.trim();
    if (trimmedSid.isNotEmpty) {
      final existing = _byWorkerSession[trimmedSid];
      _byWorkerSession[trimmedSid] = (
        runtime: runtime,
        memberName: (memberName != null && memberName.trim().isNotEmpty)
            ? memberName.trim()
            : existing?.memberName,
      );
    }
    if (worktreePath != null && worktreePath.trim().isNotEmpty) {
      _byCwd[_normDir(worktreePath)] = runtime;
    }
  }

  static void unregister(OrchestratorRuntime runtime) {
    _all.remove(runtime);
    _byCoordinatorSession.removeWhere((_, r) => identical(r, runtime));
    _byWorkerSession.removeWhere((_, entry) => identical(entry.runtime, runtime));
    _byCwd.removeWhere((_, r) => identical(r, runtime));
  }

  static OrchestratorRuntime? resolveBySession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return null;
    if (_byCoordinatorSession[sessionId] case final rt?) return rt;
    if (_byWorkerSession[sessionId] case final entry?) return entry.runtime;
    return null;
  }

  static OrchestratorRuntime? resolveByCwd(String? cwd) {
    if (cwd == null || cwd.trim().isEmpty) return null;
    final norm = _normDir(cwd);
    final mapped = _byCwd[norm];
    if (mapped != null && _isActive(mapped)) return mapped;
    for (var i = _all.length - 1; i >= 0; i--) {
      final candidate = _all[i];
      if (candidate.cwd != null &&
          _normDir(candidate.cwd!) == norm &&
          _isActive(candidate)) {
        return candidate;
      }
    }
    return mapped;
  }

  static bool hasActiveInCwd(String cwd) {
    final norm = _normDir(cwd);
    if (norm.isEmpty) return false;
    final mapped = _byCwd[norm];
    if (mapped != null && _isActive(mapped)) return true;
    for (final rt in _all) {
      if (!_isActive(rt)) continue;
      if (rt.cwd != null && _normDir(rt.cwd!) == norm) return true;
      for (final m in rt.snapshot.members) {
        if (m.status == OrchestratorLiveStatus.killed) continue;
        final wt = m.worktreePath;
        if (wt != null && wt.isNotEmpty && _normDir(wt) == norm) {
          return true;
        }
      }
    }
    return false;
  }

  @visibleForTesting
  static void clear() {
    _byCoordinatorSession.clear();
    _byWorkerSession.clear();
    _byCwd.clear();
    _all.clear();
  }
}

/// Thin, stateless-machine event-sourced Orchestrator v3 runtime.
///
/// Holds ONLY enablement, session/cwd binding, the append-only board event log,
/// per-reader `lastReadSeq` cursors, live session-id overrides, and the current
/// stall alert. Every member view, message feed, and communication graph is
/// derived purely on demand via [foldOrchestratorBoard].
class OrchestratorRuntime extends ChangeNotifier {
  OrchestratorRuntime({
    String? runtimeId,
    OrchestratorHostDelegate? host,
    OrchestratorBoardStore? boardStore,
    String? sessionId,
    String? cwd,
    DateTime Function()? clock,
  }) : runtimeId = runtimeId ?? 'orch-${++_nextRuntimeId}',
       _sessionId = _nonEmpty(sessionId),
       _cwd = _nonEmpty(cwd),
       _boardKey = _nonEmpty(sessionId) ?? (runtimeId ?? 'orch-$_nextRuntimeId'),
       host =
           host ??
           defaultHostBuilder?.call(sessionId: sessionId, cwd: cwd) ??
           NoopOrchestratorHostDelegate(),
       boardStore = boardStore ?? OrchestratorBoardStore.instance,
       _clock = clock ?? DateTime.now {
    this.host.attachRuntime(this);
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
  }

  static int _nextRuntimeId = 0;

  /// Optional builder set at app startup to attach [WorkspaceOrchestratorHost]
  /// automatically to new [OrchestratorRuntime] instances.
  static OrchestratorHostDelegate Function({String? sessionId, String? cwd})?
  defaultHostBuilder;

  final String runtimeId;
  final OrchestratorHostDelegate host;
  final OrchestratorBoardStore boardStore;
  final DateTime Function() _clock;

  bool _enabled = false;
  String? _sessionId;
  String? _cwd;
  String _boardKey;
  final List<OrchestratorEvent> _events = [];
  final Map<String, int> _lastReadSeq = {};
  final Map<String, String> _liveSessionIds = {};
  final Set<String> _persistedSessionUpgrades = {};
  final List<Future<void>> _pendingBackgroundWrites = [];
  OrchestratorStallAlert? _stallAlert;
  bool _pendingExitNote = false;
  bool _disposed = false;

  String? get sessionId => _sessionId;
  String? get cwd => _cwd;
  String get boardKey => _boardKey;
  String? get boardPath => boardStore.boardPathFor(_boardKey);
  bool get isEnabled => _enabled;
  List<OrchestratorEvent> get events => List.unmodifiable(_events);
  OrchestratorStallAlert? get stallAlert => _stallAlert;

  /// Purely derived board snapshot combining [_events], live thread probes,
  /// reader cursors, and the current stall alert.
  OrchestratorSnapshot get snapshot => foldOrchestratorBoard(
    _events,
    probeMember: host.probeMember,
    lastReadSeq: _lastReadSeq,
    liveSessionIds: _liveSessionIds,
    stallAlert: _stallAlert,
  );

  /// Live count of members currently streaming.
  int get runningMemberCount => snapshot.runningCount;

  /// Whether at least one worker is currently streaming.
  bool get hasRunningMembers => runningMemberCount > 0;

  /// Whether this session has any recorded board events or live running workers.
  bool get hasActivity => _events.isNotEmpty || runningMemberCount > 0;

  /// Enables Orchestrator Mode on this conversation (zero confirmation gate).
  void enter() {
    if (_disposed) return;
    _enabled = true;
    _pendingExitNote = false;
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
  }

  /// Exits Orchestrator Mode and schedules a one-shot exit reminder note.
  void exit() {
    if (_disposed || !_enabled) return;
    _enabled = false;
    _pendingExitNote = true;
    _notify();
  }

  /// Updates the bound coordinator [sessionId] and/or [cwd].
  void bindSession({String? sessionId, String? cwd}) {
    if (_disposed) return;
    var changed = false;
    final cleanSid = _nonEmpty(sessionId);
    final cleanCwd = _nonEmpty(cwd);
    if (cleanSid != null && cleanSid != _sessionId) {
      _sessionId = cleanSid;
      if (_boardKey != cleanSid) {
        _boardKey = cleanSid;
        // Mirror any pre-session events to the real session's JSONL log so
        // cold-start restore always finds them under `<sessionId>.board.jsonl`.
        if (_events.isNotEmpty) {
          final buffered = List<OrchestratorEvent>.of(_events);
          unawaited(_migrateEventsToKey(cleanSid, buffered));
        }
      }
      changed = true;
    }
    if (cleanCwd != null && cleanCwd != _cwd) {
      _cwd = cleanCwd;
      changed = true;
    }
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    if (_enabled || _events.isNotEmpty) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    if (changed) _notify();
  }

  Future<void> _migrateEventsToKey(
    String key,
    List<OrchestratorEvent> buffered,
  ) async {
    final existing = await boardStore.readEvents(key);
    final existingSeqs = {for (final e in existing) e.seq};
    for (final event in buffered) {
      if (!existingSeqs.contains(event.seq)) {
        await boardStore.appendRawEvent(key, event);
      }
    }
  }

  /// Replays `<sessionId>.board.jsonl` from disk and rebinds all worker
  /// sessions in [OrchestratorRuntimeRegistry]. Returns `true` when at least
  /// one event was loaded.
  Future<bool> loadFromDisk(String sessionId) async {
    final cleanSid = _nonEmpty(sessionId);
    if (cleanSid == null || _disposed) return false;
    final loaded = await boardStore.readEvents(cleanSid);
    if (loaded.isEmpty || _disposed) return false;

    _sessionId = cleanSid;
    _boardKey = cleanSid;
    _events
      ..clear()
      ..addAll(loaded);
    _liveSessionIds.clear();
    _persistedSessionUpgrades.clear();
    _stallAlert = null;

    final snap = snapshot;
    if (!snap.closed) {
      _enabled = true;
    }

    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    for (final m in snap.members) {
      if (m.sessionId case final sid? when sid.isNotEmpty) {
        OrchestratorRuntimeRegistry.bindWorkerSession(
          this,
          sid,
          memberName: m.name,
          worktreePath: m.worktreePath,
        );
      }
    }
    if (_enabled) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
    return true;
  }

  /// Appends a `title` event naming the orchestration board.
  Future<OrchestratorEvent> setTitle(String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Title must not be empty');
    }
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.title,
        title: trimmed,
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Records a newly spawned worker on the board, binds its session id, and
  /// publishes its initial `#seq` brief message.
  Future<OrchestratorEvent> recordSpawn({
    required String name,
    required String sessionId,
    required String agent,
    required String model,
    String effort = '',
    String? worktreeBranch,
    String? worktreePath,
    List<String> filesOwned = const [],
    required String brief,
  }) async {
    final trimmedName = name.trim();
    final trimmedSid = sessionId.trim();
    final canonicalAgent = canonicalOrchestratorAgentId(agent);
    final normalizedFiles = [
      for (final f in filesOwned)
        if (normalizeOrchestratorScopePath(f).isNotEmpty)
          normalizeOrchestratorScopePath(f),
    ];

    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.spawn,
        name: trimmedName,
        sessionId: trimmedSid,
        agent: canonicalAgent,
        model: model.trim(),
        effort: effort.trim(),
        worktreeBranch: _nonEmpty(worktreeBranch),
        worktreePath: _nonEmpty(worktreePath),
        filesOwned: normalizedFiles,
        brief: brief.trim(),
        from: orchestratorCoordinatorName,
      ),
    );
    _lastReadSeq[trimmedName] = event.seq;
    if (trimmedSid.isNotEmpty) {
      _liveSessionIds[trimmedName] = trimmedSid;
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        trimmedSid,
        memberName: trimmedName,
        worktreePath: _nonEmpty(worktreePath),
      );
      unawaited(boardStore.recordWorkerId(trimmedSid));
    }
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Updates the live session id for [memberName] when a kernel assigns its
  /// real persisted session UUID asynchronously after spawn.
  ///
  /// If the persisted board event currently holds only a temporary synthetic
  /// thread id (e.g. `new-*`) and [sessionId] is a real session UUID, persists
  /// the upgraded `sessionId` to `<boardKey>.board.jsonl` via a silent `model`
  /// event (zero `fallbackCount` bump, zero board message) so cold-start
  /// `loadFromDisk` restores the real resumable session UUID.
  void updateMemberSessionId(
    String memberName,
    String sessionId, {
    String? worktreePath,
  }) {
    final trimmedName = memberName.trim();
    final trimmedSid = sessionId.trim();
    if (trimmedName.isEmpty || trimmedSid.isEmpty || _disposed) return;
    final prev = _liveSessionIds[trimmedName];
    _liveSessionIds[trimmedName] = trimmedSid;
    OrchestratorRuntimeRegistry.bindWorkerSession(
      this,
      trimmedSid,
      memberName: trimmedName,
      worktreePath:
          _nonEmpty(worktreePath) ??
          snapshot.memberByNameOrSession(trimmedName)?.worktreePath,
    );
    unawaited(boardStore.recordWorkerId(trimmedSid));

    if (!_isSyntheticSessionId(trimmedSid)) {
      final persistedSid = _persistedSessionIdOf(trimmedName);
      final upgradeKey = '$trimmedName::$trimmedSid';
      if (persistedSid != trimmedSid &&
          _isSyntheticSessionId(persistedSid) &&
          _hasMemberInEvents(trimmedName) &&
          _persistedSessionUpgrades.add(upgradeKey)) {
        final write = _persistUpgradedSessionId(trimmedName, trimmedSid);
        _pendingBackgroundWrites.add(write);
        unawaited(write.whenComplete(() => _pendingBackgroundWrites.remove(write)));
      }
    }
    if (prev != trimmedSid) _notify();
  }

  /// Waits for any background session-id upgrade writes to settle (for tests).
  @visibleForTesting
  Future<void> flushPendingWrites() async {
    while (_pendingBackgroundWrites.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_pendingBackgroundWrites));
    }
  }

  Future<void> _persistUpgradedSessionId(
    String memberName,
    String realSessionId,
  ) async {
    if (_disposed) return;
    await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.model,
        name: memberName,
        sessionId: realSessionId,
      ),
    );
    _notify();
  }

  bool _hasMemberInEvents(String memberName) {
    final lower = memberName.toLowerCase();
    for (final e in _events) {
      if (e.type == OrchestratorEventType.spawn &&
          e.name?.toLowerCase() == lower) {
        return true;
      }
    }
    return false;
  }

  String? _persistedSessionIdOf(String memberName) {
    final lower = memberName.toLowerCase();
    String? latest;
    for (final e in _events) {
      if ((e.type == OrchestratorEventType.spawn ||
              e.type == OrchestratorEventType.model) &&
          e.name?.toLowerCase() == lower &&
          e.sessionId != null &&
          e.sessionId!.trim().isNotEmpty) {
        latest = e.sessionId!.trim();
      }
    }
    return latest;
  }

  static bool _isSyntheticSessionId(String? id) {
    final s = id?.trim() ?? '';
    if (s.isEmpty) return true;
    return s.startsWith('new-') ||
        s.startsWith('orch-worker-') ||
        s.startsWith('detached-') ||
        s.startsWith('sim-') ||
        RegExp(r'^t\d+$').hasMatch(s);
  }

  /// Appends a `post` event to the board, advances the sender's read cursor,
  /// closes the board if the coordinator posts `[done]` without `@mentions`,
  /// and wakes mentioned targets (skipping sender and killed members).
  Future<OrchestratorEvent> postMessage({
    required String from,
    required String text,
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty) {
      throw ArgumentError.value(text, 'text', 'Board post text is empty');
    }
    final canonicalFrom = _canonicalParticipant(from);
    final preSnap = snapshot;
    final rosterNames = [
      for (final m in preSnap.members)
        if (m.status != OrchestratorLiveStatus.killed) m.name,
    ];
    final parsed = OrchestratorMentions.parse(trimmedText, rosterNames);
    final isDone = OrchestratorMentions.isDoneMessage(trimmedText);

    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.post,
        from: canonicalFrom,
        text: trimmedText,
        mentions: parsed.mentions,
        isAll: parsed.isAll,
        isDone: isDone,
      ),
    );
    _lastReadSeq[canonicalFrom] = math.max(
      _lastReadSeq[canonicalFrom] ?? 0,
      event.seq,
    );

    if (canonicalFrom == orchestratorCoordinatorName &&
        isDone &&
        parsed.mentions.isEmpty &&
        !parsed.isAll) {
      await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.close,
          from: canonicalFrom,
        ),
      );
    }

    final postSnap = snapshot;
    _notify();
    host.notifyBoardChanged();

    final projected = OrchestratorBoardMessage(
      seq: event.seq,
      ts: event.ts,
      from: canonicalFrom,
      text: trimmedText,
      mentions: parsed.mentions,
      isAll: parsed.isAll,
      isDone: isDone,
    );

    var wakeCoord = false;
    final targetsToWake = <OrchestratorMemberView>[];
    final addedTargets = <String>{};

    if (parsed.isAll) {
      if (canonicalFrom != orchestratorCoordinatorName &&
          !postSnap.coordinatorPaused) {
        wakeCoord = true;
      }
      for (final m in postSnap.members) {
        if (m.status == OrchestratorLiveStatus.killed ||
            m.paused ||
            m.name == canonicalFrom) {
          continue;
        }
        if (addedTargets.add(m.name)) {
          targetsToWake.add(m);
        }
      }
    } else {
      for (final mention in parsed.mentions) {
        if (mention == canonicalFrom) continue;
        if (mention == orchestratorCoordinatorName) {
          if (!postSnap.coordinatorPaused) {
            wakeCoord = true;
          }
          continue;
        }
        final member = postSnap.memberByNameOrSession(mention);
        if (member != null &&
            member.status != OrchestratorLiveStatus.killed &&
            !member.paused &&
            addedTargets.add(member.name)) {
          targetsToWake.add(member);
        }
      }
    }

    if (wakeCoord) {
      try {
        await host.wakeCoordinator(
          from: canonicalFrom,
          message: trimmedText,
          seq: event.seq,
        );
      } on Object catch (error) {
        debugPrint('Orchestrator wakeCoordinator failed: $error');
      }
    }
    for (final member in targetsToWake) {
      try {
        await host.wakeMember(member: member, message: projected);
      } on Object catch (error) {
        debugPrint('Orchestrator wakeMember(${member.name}) failed: $error');
      }
    }

    return event;
  }

  /// Reads recent board posts (updating [reader]'s `lastReadSeq`) or returns a
  /// live member status table when [status] is `true`.
  String readBoard({
    required String reader,
    int since = 0,
    int limit = 50,
    bool status = false,
  }) {
    final canonicalReader = _canonicalParticipant(reader);
    final snap = snapshot;

    if (status) {
      final buf = StringBuffer()
        ..writeln(
          'Board: ${snap.title.isEmpty ? '(untitled)' : snap.title} | '
          'head: #${snap.head} | closed: ${snap.closed}'
          '${snap.coordinatorPaused ? ' | coordinator: paused' : ''} | '
          'working: ${snap.runningCount}, waiting: ${snap.waitingCount}, '
          'paused: ${snap.pausedCount}, active: ${snap.activeMemberCount}',
        );
      if (snap.stallAlert case final alert?) {
        buf.writeln(
          'Stall alert (#${alert.seq}): ${alert.reason}'
          '${alert.targetName != null ? ' (target: ${alert.targetName})' : ''}',
        );
      }
      if (snap.members.isEmpty) {
        buf.write('No workers spawned yet.');
        return buf.toString().trimRight();
      }
      buf.writeln(
        'name | status | model | done | lastRead | lastPost | unread | worktree | files_owned',
      );
      for (final m in snap.members) {
        final modelLabel = formatOrchestratorModelAndEffort(m.model, m.effort);
        final modelCol = modelLabel.isEmpty ? m.agent : '${m.agent}/$modelLabel';
        final statusCol = m.paused ? '${m.status.name}(paused)' : m.status.name;
        final wtCol = m.worktreeBranch == null
            ? '-'
            : '${m.worktreeBranch}${m.merged ? '(merged)' : ''}';
        final filesCol = m.filesOwned.isEmpty ? '-' : m.filesOwned.join(',');
        final failPart = m.failure != null && m.failure!.isNotEmpty
            ? ' | error: ${m.failure}'
            : '';
        buf.writeln(
          '${m.name} | $statusCol | $modelCol | ${m.taskDone} | '
          '#${m.lastReadSeq} | #${m.lastPostSeq} | ${m.unreadCount} | '
          '$wtCol | $filesCol$failPart',
        );
      }
      return buf.toString().trimRight();
    }

    final cappedLimit = limit.clamp(1, 200);
    final after = [
      for (final m in snap.messages)
        if (m.seq > since) m,
    ];
    if (after.isEmpty) {
      return 'No new messages (head: #${snap.head}).';
    }

    final List<OrchestratorBoardMessage> selected;
    final int omitted;
    if (since > 0) {
      selected = after.take(cappedLimit).toList();
      omitted = after.length - selected.length;
    } else if (after.length > cappedLimit) {
      selected = after.sublist(after.length - cappedLimit);
      omitted = 0;
    } else {
      selected = after;
      omitted = 0;
    }

    final latestReturned = selected.last.seq;
    final prevRead = _lastReadSeq[canonicalReader] ?? 0;
    if (latestReturned > prevRead) {
      _lastReadSeq[canonicalReader] = latestReturned;
      _notify();
    }

    final buf = StringBuffer();
    for (final m in selected) {
      final hh = m.ts.hour.toString().padLeft(2, '0');
      final mm = m.ts.minute.toString().padLeft(2, '0');
      final ss = m.ts.second.toString().padLeft(2, '0');
      final targetPart = m.isAll
          ? ' -> @all'
          : (m.mentions.isNotEmpty
                ? ' -> ${m.mentions.map((t) => '@$t').join(' ')}'
                : '');
      final tags = [
        if (m.isBrief) 'brief',
        if (m.isClose) 'close',
        if (m.isDone && !m.isClose) 'done',
      ];
      final tagPart = tags.isEmpty ? '' : ' [${tags.join(',')}]';
      buf.writeln('#${m.seq} [$hh:$mm:$ss] ${m.from}$targetPart$tagPart: ${m.text}');
    }
    buf.write(
      'head: #${snap.head}'
      '${omitted > 0 ? ' ($omitted more after #${selected.last.seq})' : ''}',
    );
    return buf.toString();
  }

  /// Appends a `model` event recording an in-place model switch or rate-limit
  /// handover for [nameOrSession].
  Future<OrchestratorEvent> recordModelSwitch({
    required String nameOrSession,
    required String agent,
    required String model,
    String effort = '',
    String? sessionId,
    String? reason,
  }) async {
    final member = _requireMember(nameOrSession);
    final canonicalAgent = canonicalOrchestratorAgentId(agent);
    final cleanSid = _nonEmpty(sessionId);

    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.model,
        name: member.name,
        sessionId: cleanSid,
        agent: canonicalAgent,
        model: model.trim(),
        effort: effort.trim(),
        reason: _nonEmpty(reason),
      ),
    );

    if (cleanSid != null) {
      _liveSessionIds[member.name] = cleanSid;
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        cleanSid,
        memberName: member.name,
        worktreePath: member.worktreePath,
      );
      unawaited(boardStore.recordWorkerId(cleanSid));
    }
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Coordinator action switching [nameOrSession] to a new [agent]/[model]/
  /// [effort] through [host] and logging the resulting `model` event.
  Future<OrchestratorEvent> switchMemberModel({
    required String nameOrSession,
    String? agent,
    String? model,
    String? effort,
    String? reason,
  }) async {
    final member = _requireMember(nameOrSession);
    if (member.status == OrchestratorLiveStatus.killed) {
      throw OrchestratorGateException(
        code: 'member_killed',
        message: 'Cannot switch model for killed worker "${member.name}".',
        nextAction: 'Spawn a new worker via session_new instead.',
      );
    }
    final result = await host.switchMemberModel(
      member: member,
      agentId: agent,
      modelId: model,
      effort: effort,
      reason: reason,
    );
    return recordModelSwitch(
      nameOrSession: member.name,
      agent: result.agentId,
      model: result.modelId,
      effort: result.effort,
      sessionId: result.newSessionId,
      reason: reason,
    );
  }

  /// Pauses [nameOrSession] (`指挥官`/`coordinator`, a worker name/sessionId,
  /// or `"all"`) via kernel-agnostic `stop()` + cancel queued turns without
  /// destroying its session or worktree, and appends a `pause` event.
  Future<OrchestratorEvent> pauseMember(
    String nameOrSession, {
    String? reason,
  }) async {
    final trimmed = nameOrSession.trim();
    final lower = trimmed.toLowerCase();
    if (trimmed.isEmpty || lower == 'all') {
      return pauseAll(reason: reason);
    }
    if (trimmed == orchestratorCoordinatorName || lower == 'coordinator') {
      await host.pauseCoordinator();
      _stallAlert = null;
      final event = await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.pause,
          name: orchestratorCoordinatorName,
          reason: _nonEmpty(reason),
        ),
      );
      _notify();
      host.notifyBoardChanged();
      return event;
    }

    final member = _requireMember(trimmed);
    if (member.status == OrchestratorLiveStatus.killed) {
      throw OrchestratorGateException(
        code: 'member_killed',
        message: 'Cannot pause killed worker "${member.name}".',
      );
    }
    await host.pauseMember(member);
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.pause,
        name: member.name,
        reason: _nonEmpty(reason),
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Resumes [nameOrSession] (`指挥官`/`coordinator`, a worker name/sessionId,
  /// or `"all"`) via kernel-agnostic `send()` (reviving if `stopped`), with an
  /// optional steering [text], and appends a `resume` event.
  Future<OrchestratorEvent> resumeMember(
    String nameOrSession, {
    String? text,
  }) async {
    final trimmed = nameOrSession.trim();
    final lower = trimmed.toLowerCase();
    if (trimmed.isEmpty || lower == 'all') {
      return resumeAll(text: text);
    }
    final cleanText = _nonEmpty(text);
    if (trimmed == orchestratorCoordinatorName || lower == 'coordinator') {
      _stallAlert = null;
      final event = await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.resume,
          name: orchestratorCoordinatorName,
          text: cleanText,
        ),
      );
      _notify();
      await host.resumeCoordinator(text: cleanText);
      host.notifyBoardChanged();
      return event;
    }

    final member = _requireMember(trimmed);
    if (member.status == OrchestratorLiveStatus.killed) {
      throw OrchestratorGateException(
        code: 'member_killed',
        message: 'Cannot resume killed worker "${member.name}".',
        nextAction: 'Spawn a new worker via session_new instead.',
      );
    }
    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.resume,
        name: member.name,
        text: cleanText,
      ),
    );
    _notify();
    final updated = snapshot.memberByNameOrSession(member.name) ?? member;
    await host.resumeMember(member: updated, text: cleanText);
    host.notifyBoardChanged();
    return event;
  }

  /// Pauses the coordinator and every non-killed worker without destroying any
  /// thread or worktree, appending a `pause(name: "all")` event.
  Future<OrchestratorEvent> pauseAll({String? reason}) async {
    final snap = snapshot;
    await host.pauseCoordinator();
    for (final m in snap.members) {
      if (m.status == OrchestratorLiveStatus.killed) continue;
      await host.pauseMember(m);
    }
    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.pause,
        name: 'all',
        reason: _nonEmpty(reason),
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Resumes all paused participants (or all non-killed unfinished workers if
  /// none were explicitly paused), appending a `resume(name: "all")` event.
  Future<OrchestratorEvent> resumeAll({String? text}) async {
    final preSnap = snapshot;
    final cleanText = _nonEmpty(text);
    final resumeCoord = preSnap.coordinatorPaused;
    final pausedWorkers = [
      for (final m in preSnap.members)
        if (m.status != OrchestratorLiveStatus.killed && m.paused) m.name,
    ];
    final targetWorkerNames = pausedWorkers.isNotEmpty
        ? pausedWorkers
        : [
            for (final m in preSnap.members)
              if (m.status != OrchestratorLiveStatus.killed && !m.taskDone)
                m.name,
          ];

    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.resume,
        name: 'all',
        text: cleanText,
      ),
    );
    _notify();

    final postSnap = snapshot;
    if (resumeCoord) {
      await host.resumeCoordinator(text: cleanText);
    }
    for (final name in targetWorkerNames) {
      final member = postSnap.memberByNameOrSession(name);
      if (member != null && member.status != OrchestratorLiveStatus.killed) {
        await host.resumeMember(member: member, text: cleanText);
      }
    }
    host.notifyBoardChanged();
    return event;
  }

  /// Clears paused state automatically when the user sends a direct 1-on-1
  /// message to a paused worker (pass [workerSessionId]) or directly in the
  /// paused coordinator conversation (omit [workerSessionId]).
  Future<void> clearPausedOnUserMessage({String? workerSessionId}) async {
    if (_disposed) return;
    final snap = snapshot;
    final cleanWorkerSid = _nonEmpty(workerSessionId);
    if (cleanWorkerSid == null) {
      if (!snap.coordinatorPaused) return;
      _stallAlert = null;
      await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.resume,
          name: orchestratorCoordinatorName,
        ),
      );
      _notify();
      host.notifyBoardChanged();
      return;
    }

    final memberName = memberNameForSession(cleanWorkerSid) ?? cleanWorkerSid;
    final member = snap.memberByNameOrSession(memberName);
    if (member == null || !member.paused) return;
    _stallAlert = null;
    await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.resume,
        name: member.name,
      ),
    );
    _notify();
    host.notifyBoardChanged();
  }

  /// Fire-and-forget helper called from synchronous UI/session send paths when
  /// the user messages a worker or the coordinator directly.
  void onUserDirectMessage({String? workerSessionId}) {
    if (_disposed) return;
    unawaited(clearPausedOnUserMessage(workerSessionId: workerSessionId));
    _notify();
  }

  /// Appends a `merge` event after a worker's worktree branch is merged.
  Future<OrchestratorEvent> recordMerge(
    String nameOrSession,
    String branch,
  ) async {
    final member = snapshot.memberByNameOrSession(nameOrSession);
    final targetName = member?.name ?? nameOrSession.trim();
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.merge,
        name: targetName,
        worktreeBranch: branch.trim(),
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Stops [nameOrSession] via [host] and appends a terminal `kill` event
  /// (immediately releasing any `filesOwned` lock).
  Future<OrchestratorEvent> recordKill(
    String nameOrSession, {
    String? reason,
  }) async {
    final member = _requireMember(nameOrSession);
    if (member.status != OrchestratorLiveStatus.killed) {
      await host.stopMember(member);
    }
    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.kill,
        name: member.name,
        reason: _nonEmpty(reason),
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Validates that [callerSessionId] is allowed to spawn a worker and that
  /// [filesOwned] does not overlap any active member holding a write lock.
  void validateSpawn({
    String? callerSessionId,
    List<String> filesOwned = const [],
  }) {
    final caller = _nonEmpty(callerSessionId);
    if (caller != null &&
        (isWorkerSessionId(caller) ||
            OrchestratorRuntimeRegistry.isWorkerSession(caller))) {
      throw const OrchestratorGateException(
        code: 'coordinator_only',
        message:
            'Blocked session_new: only the main coordinator may spawn '
            'orchestrator workers.',
        nextAction:
            'Post a request to @指挥官 via board_post if additional help is '
            'needed.',
      );
    }

    final normalizedFiles = [
      for (final f in filesOwned)
        if (normalizeOrchestratorScopePath(f).isNotEmpty)
          normalizeOrchestratorScopePath(f),
    ];
    if (normalizedFiles.isEmpty) return;

    for (final active in snapshot.members) {
      if (!active.holdsWriteLock) continue;
      for (final req in normalizedFiles) {
        for (final owned in active.filesOwned) {
          if (orchestratorPathsOverlap(req, owned)) {
            throw OrchestratorOwnershipConflictException(
              requestedPath: req,
              conflictingOwnerName: active.name,
              conflictingPath: owned,
            );
          }
        }
      }
    }
  }

  /// Checks whether [workerSessionId] editing [filePath] conflicts with
  /// another active member's `filesOwned` lock (`m.holdsWriteLock`).
  ///
  /// Returns an actionable conflict message if blocked, or `null` if allowed.
  String? validateFileEdit({
    required String workerSessionId,
    required String filePath,
  }) {
    final trimmedPath = filePath.trim();
    if (trimmedPath.isEmpty) return null;

    final snap = snapshot;
    final editorName = memberNameForSession(workerSessionId);
    final editor = editorName != null
        ? snap.memberByNameOrSession(editorName)
        : snap.memberByNameOrSession(workerSessionId);

    final relPath = _relativizePath(
      trimmedPath,
      roots: [?editor?.worktreePath, ?_cwd],
    );
    if (relPath.isEmpty) return null;

    for (final other in snap.members) {
      if (!other.holdsWriteLock) continue;
      if (editor != null && other.name == editor.name) continue;
      for (final owned in other.filesOwned) {
        final normOwned = _relativizePath(
          owned,
          roots: [?other.worktreePath, ?_cwd],
        );
        if (orchestratorPathsOverlap(relPath, normOwned)) {
          return 'Blocked edit to "$relPath": locked by active worker '
              '"${other.name}" (files_owned: "$owned"). Coordinate via '
              'board_post("@${other.name} ...") or wait until "${other.name}" '
              'posts [done].';
        }
      }
    }
    return null;
  }

  /// Allocates a unique readable short name (e.g. `前端`, `前端-2`) derived from
  /// [rawName].
  String allocateShortName(String rawName) {
    var base = rawName.trim().replaceAll(RegExp(r'\s+'), '-');
    final lowerBase = base.toLowerCase();
    if (base.isEmpty ||
        base == orchestratorCoordinatorName ||
        lowerBase == 'coordinator' ||
        lowerBase == 'all') {
      base = '成员';
    }
    final taken = {
      for (final m in snapshot.members) m.name.toLowerCase(),
    };
    if (!taken.contains(base.toLowerCase())) return base;
    var suffix = 2;
    while (taken.contains('${base.toLowerCase()}-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  /// Slim ~120-token coordinator reminder injected on turns while [_enabled]
  /// is true (NO plan/confirm gate, NO truncated model catalog).
  String? buildCoordinatorReminder() {
    if (!_enabled) return null;
    final snap = snapshot;
    final liveLine = snap.members.isEmpty
        ? ''
        : '\nBoard "${snap.title.isEmpty ? '编排协作' : snap.title}" '
              '(head #${snap.head}${snap.closed ? ', closed' : ''}): '
              '${snap.members.map((m) => '${m.name}[${m.status.name}${m.paused ? '/paused' : ''}${m.taskDone ? '/done' : ''}]').join(', ')}.';
    return '<system-reminder>BaoCode Orchestrator Mode active (event-sourced board, no plan/confirm gate).\n'
        '- Answer simple or sequential tasks directly; split genuinely independent parallel work via `session_new(name, text, files_owned?, worktree?, agent?, model?, effort?, fork?)`.\n'
        '- Model/effort/adapter: omit to inherit your current main conversation model & effort automatically; if the user specifies another model/effort/adapter in chat, call `session_models` to look up exact ids.\n'
        '- Coordinate via `board_post` (`@name` / `@all` wakes targets, `[done]` finishes), inspect via `board_read(since?, status?)`, manage via `orchestrator_control(title|model|pause|resume|kill)`, merge branches via `session_merge`.$liveLine</system-reminder>';
  }

  /// Consumes the one-shot note telling the coordinator that Orchestrator Mode
  /// was turned off.
  String? takeExitNote() {
    if (!_pendingExitNote) return null;
    _pendingExitNote = false;
    return '<system-reminder>The user exited BaoCode Orchestrator Mode and '
        'returned to regular single-agent conversation. Handle requests '
        'directly unless the user asks to coordinate other sessions.'
        '</system-reminder>';
  }

  /// Immediately stops all running worker sessions.
  void stopAllMembers() {
    host.stopAllMembers();
    _notify();
  }

  /// Called by [host] whenever a live worker thread changes streaming state or
  /// activity so UI listeners (`OrchestratorBoardDock`) refresh immediately.
  void notifyLiveChanged() {
    _notify();
  }

  /// Records a stall watchdog alert on this runtime for UI display.
  void recordStallAlert(OrchestratorStallAlert alert) {
    if (_disposed) return;
    _stallAlert = alert;
    _notify();
  }

  /// Clears any active stall watchdog alert.
  void clearStallAlert() {
    if (_disposed || _stallAlert == null) return;
    _stallAlert = null;
    _notify();
  }

  /// Whether [sessionId] belongs to a worker in this runtime.
  bool isWorkerSessionId(String? sessionId) {
    final clean = _nonEmpty(sessionId);
    if (clean == null) return false;
    if (clean == _sessionId) return false;
    if (_liveSessionIds.values.contains(clean)) return true;
    for (final e in _events) {
      if ((e.type == OrchestratorEventType.spawn ||
              e.type == OrchestratorEventType.model) &&
          e.sessionId == clean) {
        return true;
      }
    }
    return identical(OrchestratorRuntimeRegistry.resolveBySession(clean), this) &&
        OrchestratorRuntimeRegistry.isWorkerSession(clean);
  }

  /// Resolves the worker short name for [sessionId] within this runtime.
  String? memberNameForSession(String? sessionId) {
    final clean = _nonEmpty(sessionId);
    if (clean == null) return null;
    for (final MapEntry(:key, :value) in _liveSessionIds.entries) {
      if (value == clean) return key;
    }
    for (final m in snapshot.members) {
      if (m.sessionId == clean) return m.name;
    }
    if (identical(OrchestratorRuntimeRegistry.resolveBySession(clean), this)) {
      return OrchestratorRuntimeRegistry.resolveWorkerMemberName(clean);
    }
    return null;
  }

  /// Returns `lastReadSeq` currently recorded for [participant] (`指挥官` or
  /// worker short name).
  int lastReadSeqFor(String participant) =>
      _lastReadSeq[_canonicalParticipant(participant)] ?? 0;

  OrchestratorMemberView _requireMember(String nameOrSession) {
    final snap = snapshot;
    final member = snap.memberByNameOrSession(nameOrSession);
    if (member != null) return member;
    final known = snap.members.map((m) => m.name).join(', ');
    throw OrchestratorGateException(
      code: 'unknown_member',
      message: 'Unknown orchestrator member "$nameOrSession".',
      nextAction: known.isEmpty
          ? 'No workers have been spawned yet.'
          : 'Use one of the known member names: $known.',
    );
  }

  Future<OrchestratorEvent> _append(
    OrchestratorEvent Function(int nextSeq) builder,
  ) async {
    final event = await boardStore.appendEvent(_boardKey, (storeSeq) {
      final localHead = _events.isEmpty ? 0 : _events.last.seq;
      final seq = math.max(storeSeq, localHead + 1);
      return builder(seq);
    });
    _events.add(event);
    return event;
  }

  String _canonicalParticipant(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.toLowerCase() == 'coordinator' ||
        trimmed == orchestratorCoordinatorName) {
      return orchestratorCoordinatorName;
    }
    final member = snapshot.memberByNameOrSession(trimmed);
    return member?.name ?? trimmed;
  }

  static String _relativizePath(
    String rawPath, {
    required List<String> roots,
  }) {
    var normalized = rawPath.trim().replaceAll('\\', '/');
    for (final root in roots) {
      var cleanRoot = root.trim().replaceAll('\\', '/');
      while (cleanRoot.endsWith('/') && cleanRoot.length > 1) {
        cleanRoot = cleanRoot.substring(0, cleanRoot.length - 1);
      }
      if (cleanRoot.isEmpty) continue;
      if (normalized == cleanRoot) return '.';
      if (normalized.startsWith('$cleanRoot/')) {
        normalized = normalized.substring(cleanRoot.length + 1);
        break;
      }
    }
    return normalizeOrchestratorScopePath(normalized);
  }

  static String? _nonEmpty(String? raw) {
    final trimmed = raw?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    host.detachRuntime();
    OrchestratorRuntimeRegistry.unregister(this);
    super.dispose();
  }
}
