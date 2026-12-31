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

/// Synchronous in-flight spawn reservation held between `prepareSpawn` and
/// `recordSpawn` (or released on abort) to eliminate concurrent `session_new`
/// TOCTOU races on short-name deduplication and `files_owned` write locks.
class OrchestratorSpawnReservation {
  OrchestratorSpawnReservation._({
    required this.id,
    required this.assignedName,
    required List<String> filesOwned,
    required void Function() onRelease,
  }) : filesOwned = List.unmodifiable(filesOwned),
       _releaseCallback = onRelease;

  final int id;
  final String assignedName;
  final List<String> filesOwned;
  final void Function() _releaseCallback;
  bool _released = false;

  bool get isReleased => _released;

  void release() {
    if (_released) return;
    _released = true;
    _releaseCallback();
  }
}

/// Explicit delivery breakdown returned by `board_post` so the poster sees
/// exactly which targets were woken, deferred, skipped, or unknown.
@immutable
class OrchestratorPostDelivery {
  OrchestratorPostDelivery({
    List<String> woken = const [],
    List<String> deferred = const [],
    List<String> skippedPaused = const [],
    List<String> skippedKilled = const [],
    List<String> skippedDone = const [],
    List<String> skippedStopped = const [],
    List<String> skippedOverCap = const [],
    List<String> unknownMentions = const [],
    this.broadcastNarrowed = false,
    this.broadcastRejected = false,
    this.broadcastNote,
  }) : woken = List.unmodifiable(woken),
       deferred = List.unmodifiable(deferred),
       skippedPaused = List.unmodifiable(skippedPaused),
       skippedKilled = List.unmodifiable(skippedKilled),
       skippedDone = List.unmodifiable(skippedDone),
       skippedStopped = List.unmodifiable(skippedStopped),
       skippedOverCap = List.unmodifiable(skippedOverCap),
       unknownMentions = List.unmodifiable(unknownMentions);

  final List<String> woken;
  final List<String> deferred;
  final List<String> skippedPaused;
  final List<String> skippedKilled;
  final List<String> skippedDone;
  final List<String> skippedStopped;
  final List<String> skippedOverCap;
  final List<String> unknownMentions;
  final bool broadcastNarrowed;
  final bool broadcastRejected;
  final String? broadcastNote;

  Map<String, Object?> toJson() => {
    'woken': woken,
    'deferred': deferred,
    'skipped_paused': skippedPaused,
    'skipped_killed': skippedKilled,
    if (skippedDone.isNotEmpty) 'skipped_done': skippedDone,
    if (skippedStopped.isNotEmpty) 'skipped_stopped': skippedStopped,
    if (skippedOverCap.isNotEmpty) 'skipped_over_cap': skippedOverCap,
    if (unknownMentions.isNotEmpty) 'unknown_mentions': unknownMentions,
    if (broadcastNarrowed) 'broadcast_narrowed': true,
    if (broadcastRejected) 'broadcast_rejected': true,
    if (broadcastNote != null && broadcastNote!.isNotEmpty)
      'note': broadcastNote,
  };
}

/// Combined board event and delivery outcome returned by
/// [OrchestratorRuntime.postMessageWithDelivery].
@immutable
class OrchestratorPostResult {
  const OrchestratorPostResult({required this.event, required this.delivery});

  final OrchestratorEvent event;
  final OrchestratorPostDelivery delivery;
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

  /// Whether the live coordinator session is currently streaming/working.
  bool isCoordinatorWorking();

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

  /// Whether the coordinator has queued inbound board wakes waiting for the
  /// next flush microtask (or an idle turn window).
  bool get hasPendingCoordinatorWakes;

  /// Wakes the coordinator with an inbound board mention or stall alert.
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  });

  /// Switches [member] to another agent/model/effort (in-place when same
  /// upstream/kernel, or via seamless handover when cross-kernel restart is
  /// required).
  Future<
    ({String agentId, String modelId, String effort, String? newSessionId})
  >
  switchMemberModel({
    required OrchestratorMemberView member,
    String? agentId,
    String? modelId,
    String? effort,
    String? reason,
    bool forceRestart = false,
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

  /// Notifies the host that Orchestrator Mode exited so it can detach
  /// adopted member listeners and clear their pending queues once the
  /// orchestration scope becomes inactive.
  void onScopeExited();

  /// Adopts active handed child conversations from the coordinator into this
  /// orchestration board without interrupting running turns.
  ///
  /// Returns the allocated short names of newly adopted members.
  Future<List<String>> adoptHandedMembers();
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
  bool isCoordinatorWorking() => false;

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
  bool get hasPendingCoordinatorWakes => false;

  @override
  Future<void> wakeCoordinator({
    required String from,
    required String message,
    int? seq,
  }) async {}

  @override
  Future<
    ({String agentId, String modelId, String effort, String? newSessionId})
  >
  switchMemberModel({
    required OrchestratorMemberView member,
    String? agentId,
    String? modelId,
    String? effort,
    String? reason,
    bool forceRestart = false,
  }) async {
    final resolvedAgent = (agentId != null && agentId.trim().isNotEmpty)
        ? canonicalOrchestratorAgentId(agentId)
        : member.agent;
    final resolvedModel = (modelId != null && modelId.trim().isNotEmpty)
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

  @override
  void onScopeExited() {}

  @override
  Future<List<String>> adoptHandedMembers() async => const [];
}

/// Process-wide registry mapping coordinator sessions, worker sessions, and
/// active project/worktree directories to their [OrchestratorRuntime].
abstract final class OrchestratorRuntimeRegistry {
  static final Map<String, OrchestratorRuntime> _byCoordinatorSession = {};
  static final Map<
    String,
    ({OrchestratorRuntime runtime, String? memberName, bool adopted})
  >
  _byWorkerSession = {};
  static final Map<String, OrchestratorRuntime> _byCwd = {};
  static final List<OrchestratorRuntime> _all = [];

  static bool _isActive(OrchestratorRuntime runtime) => runtime.isScopeActive;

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

  /// Whether [sessionId] is currently registered as an active orchestration
  /// worker session. Adopted user conversations stop acting as workers as soon
  /// as their orchestration scope becomes inactive.
  static bool isWorkerSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final entry = _byWorkerSession[sessionId];
    if (entry == null) return false;
    return !entry.adopted || _isActive(entry.runtime);
  }

  /// Whether [sessionId] is a sidebar-hidden internal orchestrator worker
  /// session (excludes adopted pre-existing user conversations).
  static bool isHiddenWorkerSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final entry = _byWorkerSession[sessionId];
    return entry != null && !entry.adopted;
  }

  /// Whether [sessionId] is registered as an adopted (non-hidden) member.
  static bool isAdoptedWorkerSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final entry = _byWorkerSession[sessionId];
    return entry != null && entry.adopted;
  }

  /// Returns the coordinator session id owning [workerSessionId], if known.
  static String? coordinatorSessionIdForWorker(String? workerSessionId) {
    if (workerSessionId == null || workerSessionId.isEmpty) return null;
    return _byWorkerSession[workerSessionId]?.runtime.sessionId;
  }

  /// Returns all known worker session ids belonging to [coordinatorSessionId].
  static Set<String> workerSessionIdsForCoordinator(
    String coordinatorSessionId,
  ) {
    final coord = coordinatorSessionId.trim();
    if (coord.isEmpty) return const {};
    final ids = <String>{
      for (final entry in _byWorkerSession.entries)
        if (entry.value.runtime.sessionId == coord && entry.key != coord)
          entry.key,
    };
    final rt = _byCoordinatorSession[coord];
    if (rt != null) {
      for (final member in rt.snapshot.members) {
        final sid = member.sessionId?.trim();
        if (sid != null && sid.isNotEmpty && sid != coord) ids.add(sid);
      }
    }
    return ids;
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
    // Implicit boards (activated transparently by plain-mode `session_new`)
    // bind strictly by coordinator/worker session id so sibling plain chats
    // in the same folder never inherit or hijack another chat's board.
    if (runtime.isExplicitCwdScoped && cwd != null && cwd.trim().isNotEmpty) {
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
    if (runtime.isExplicitCwdScoped) {
      if (runtime.cwd case final dir? when dir.trim().isNotEmpty) {
        _byCwd[_normDir(dir)] = runtime;
      }
    }
  }

  static void bindWorkerSession(
    OrchestratorRuntime runtime,
    String workerSessionId, {
    String? memberName,
    String? worktreePath,
    bool adopted = false,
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
        adopted: adopted,
      );
    }
    if (runtime.isExplicitCwdScoped &&
        worktreePath != null &&
        worktreePath.trim().isNotEmpty) {
      _byCwd[_normDir(worktreePath)] = runtime;
    }
  }

  static void unregister(OrchestratorRuntime runtime) {
    _all.remove(runtime);
    _byCoordinatorSession.removeWhere((_, r) => identical(r, runtime));
    _byWorkerSession.removeWhere(
      (_, entry) => identical(entry.runtime, runtime),
    );
    _byCwd.removeWhere((_, r) => identical(r, runtime));
  }

  static OrchestratorRuntime? resolveBySession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return null;
    if (_byCoordinatorSession[sessionId] case final rt?) return rt;
    if (_byWorkerSession[sessionId] case final entry?) {
      if (entry.adopted && !_isActive(entry.runtime)) return null;
      return entry.runtime;
    }
    return null;
  }

  static OrchestratorRuntime? resolveByCwd(String? cwd) {
    if (cwd == null || cwd.trim().isEmpty) return null;
    final norm = _normDir(cwd);
    final mapped = _byCwd[norm];
    if (mapped != null && mapped.isExplicitCwdScoped && _isActive(mapped)) {
      return mapped;
    }
    for (var i = _all.length - 1; i >= 0; i--) {
      final candidate = _all[i];
      if (candidate.isExplicitCwdScoped &&
          candidate.cwd != null &&
          _normDir(candidate.cwd!) == norm &&
          _isActive(candidate)) {
        return candidate;
      }
    }
    return (mapped != null && mapped.isExplicitCwdScoped) ? mapped : null;
  }

  static bool hasActiveInCwd(String cwd) {
    final norm = _normDir(cwd);
    if (norm.isEmpty) return false;
    final mapped = _byCwd[norm];
    if (mapped != null && mapped.isExplicitCwdScoped && _isActive(mapped)) {
      return true;
    }
    for (final rt in _all) {
      if (!rt.isExplicitCwdScoped || !_isActive(rt)) continue;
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
       _boardKey =
           _nonEmpty(sessionId) ?? (runtimeId ?? 'orch-$_nextRuntimeId'),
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
  bool _modeExplicitlySet = false;
  bool? _restoredModeHint;
  String? _persistedSessionMode;
  String? _restoredSessionMode;
  String? _sessionId;
  String? _cwd;
  String _boardKey;
  final List<OrchestratorEvent> _events = [];
  final OrchestratorEventFolder _eventFolder = OrchestratorEventFolder();
  final Map<String, int> _lastReadSeq = {};
  final Map<String, String> _liveSessionIds = {};
  final Set<String> _persistedSessionUpgrades = {};
  final List<Future<void>> _pendingBackgroundWrites = [];
  final Map<int, OrchestratorSpawnReservation> _pendingSpawns = {};
  int _nextReservationId = 0;
  OrchestratorStallAlert? _stallAlert;
  OrchestratorCoordinatorBlock? _coordinatorBlock;
  OrchestratorSnapshot? _cachedSnapshot;
  int _structureRevision = 0;
  String _lastLiveStructuralSignature = '';
  bool _implicitBoardActive = false;
  bool _everEnabled = false;
  bool _restoredExplicitExit = false;
  bool _pendingExitNote = false;
  bool _disposed = false;

  String? get sessionId => _sessionId;
  String? get cwd => _cwd;
  String get boardKey => _boardKey;
  String? get boardPath => boardStore.boardPathFor(_boardKey);
  bool get isEnabled => _enabled;

  /// Whether this runtime explicitly owns cwd scoping (either currently in
  /// Orchestrator Mode, or exited while an explicit worker is still streaming).
  /// Implicit plain-mode boards NEVER claim cwd scoping.
  bool get isExplicitCwdScoped =>
      _enabled || (_everEnabled && runningMemberCount > 0);

  /// Whether the user explicitly exited Orchestrator Mode on this session.
  /// Prevents `session_new` from silently re-activating an implicit board.
  bool get isExplicitlyExited =>
      !_enabled &&
      !_implicitBoardActive &&
      (_everEnabled || _modeExplicitlySet || _restoredExplicitExit);

  /// Whether a plain-mode conversation has implicitly activated the shared
  /// board engine via `session_new` without flipping [isEnabled] or switching
  /// the session's mode selector to Orchestrator Mode.
  bool get isImplicitBoardActive => _implicitBoardActive;

  /// The last non-orchestrator mode id loaded from `<sessionId>.board.mode.json`
  /// (e.g. `agent`, `ask`, `plan`), or [orchestratorModeId] when enabled.
  String? get restoredSessionMode => _restoredSessionMode;
  List<OrchestratorEvent> get events => List.unmodifiable(_events);
  OrchestratorStallAlert? get stallAlert => _stallAlert;
  OrchestratorCoordinatorBlock? get coordinatorBlock => _coordinatorBlock;

  /// Monotonic structural revision incremented when board events, mode state,
  /// session binding, stall alerts, or live worker running/idle/error states
  /// change — NOT on pure streaming activity-text or step-count ticks.
  int get structureRevision => _structureRevision;

  /// Purely derived board snapshot combining [_events], live thread probes,
  /// reader cursors, and the current stall alert. Memoized until invalidated
  /// by board event appends, cursor updates, or live state changes.
  OrchestratorSnapshot get snapshot => _cachedSnapshot ??= _eventFolder.project(
    probeMember: host.probeMember,
    lastReadSeq: _lastReadSeq,
    liveSessionIds: _liveSessionIds,
    stallAlert: _stallAlert,
    coordinatorBlock: _coordinatorBlock,
  );

  /// Live count of stoppable (non-adopted) members currently streaming.
  /// Excludes adopted user conversations so stop buttons and confirmations
  /// strictly match what `stopAllMembers()` actually stops.
  int get runningMemberCount => snapshot.stoppableRunningCount;

  /// Whether the coordinator has queued board wakes waiting to be delivered.
  bool get hasPendingCoordinatorWakes => host.hasPendingCoordinatorWakes;

  /// Whether at least one member (including adopted user conversations) is
  /// currently streaming — used for UI live state indicators.
  bool get hasRunningMembers => snapshot.runningCount > 0;

  /// Whether this session has any recorded board events, live running
  /// members, or an implicitly activated board.
  bool get hasActivity =>
      _events.isNotEmpty || snapshot.runningCount > 0 || _implicitBoardActive;

  /// Whether the board has been explicitly closed (e.g. coordinator posted
  /// `[done]` without `@mentions`).
  bool get isClosed => snapshot.closed;

  /// Whether this orchestration currently isolates its coordinator session and
  /// members from ordinary conversations. Releases immediately once the user
  /// turns Orchestrator Mode off with no non-adopted running workers, while
  /// board history remains readable via [hasActivity]. Implicit boards scope
  /// only by session id.
  bool get isScopeActive =>
      _enabled ||
      _implicitBoardActive ||
      snapshot.members.any(
        (m) => !m.adopted && m.status == OrchestratorLiveStatus.working,
      );

  /// Activates the shared board engine implicitly for a plain-mode
  /// conversation that dispatches delegated work via `session_new`.
  ///
  /// Keeps [_enabled] `false`, NEVER writes `.board.mode.json`, and stores
  /// the implicit flag in `<sessionId>.board.implicit.json` so user mode
  /// preferences (`plan`, `ask`, `agent`) are preserved untouched on restart.
  void activateImplicitBoard() {
    if (_disposed) return;
    if (_enabled) return;
    final wasActive = _implicitBoardActive;
    _implicitBoardActive = true;
    _schedulePersistImplicit(true);
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    OrchestratorRuntimeRegistry.promote(this);
    if (!wasActive) {
      _bumpStructure();
      _notify();
    }
  }

  /// Rolls back an implicit board activation if its triggering `session_new`
  /// fails before appending any board events.
  void deactivateEmptyImplicitBoard() {
    if (_disposed || _enabled || !_implicitBoardActive || _events.isNotEmpty) {
      return;
    }
    _implicitBoardActive = false;
    _schedulePersistImplicit(false);
    OrchestratorRuntimeRegistry.unregister(this);
    _bumpStructure();
    _notify();
  }

  void _schedulePersistImplicit(bool implicit) {
    final key = _sessionId?.trim() ?? '';
    if (_disposed || key.isEmpty) return;
    final write = boardStore.writeImplicitBoard(key, implicit);
    _pendingBackgroundWrites.add(write);
    unawaited(write.whenComplete(() => _pendingBackgroundWrites.remove(write)));
  }

  /// Snapshot of in-flight spawn reservations (assigned name and owned files)
  /// used by cross-boundary write-lock conflict checks.
  Iterable<({String assignedName, List<String> filesOwned})>
  get pendingSpawnLocks => [
    for (final p in _pendingSpawns.values)
      if (p.filesOwned.isNotEmpty)
        (assignedName: p.assignedName, filesOwned: p.filesOwned),
  ];

  /// Enables Orchestrator Mode on this conversation (zero confirmation gate).
  void enter() {
    if (_disposed) return;
    _enabled = true;
    _everEnabled = true;
    _restoredExplicitExit = false;
    _implicitBoardActive = false;
    _modeExplicitlySet = true;
    _restoredModeHint = true;
    _persistedSessionMode = orchestratorModeId;
    _restoredSessionMode = orchestratorModeId;
    _pendingExitNote = false;
    _schedulePersistMode(orchestratorModeId);
    _schedulePersistImplicit(false);
    _bumpStructure();
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    unawaited(_adoptHandedSafely());
  }

  Future<List<String>>? _adoptInFlight;

  /// Adopts active handed child conversations from the coordinator into this
  /// orchestration board without interrupting running turns.
  Future<List<String>> adoptHandedMembers() => _adoptHandedSafely();

  Future<List<String>> _adoptHandedSafely() {
    if (_disposed || !_enabled) return Future<List<String>>.value(const []);
    final inFlight = _adoptInFlight;
    if (inFlight != null) return inFlight;
    var done = false;
    Future<List<String>>? run;
    final future = () async {
      try {
        if (_disposed || !_enabled) return const <String>[];
        return await host.adoptHandedMembers();
      } on Object catch (error) {
        debugPrint('Orchestrator adoptHandedMembers failed: $error');
        return const <String>[];
      } finally {
        done = true;
        if (run != null && identical(_adoptInFlight, run)) {
          _adoptInFlight = null;
        }
      }
    }();
    run = future;
    if (!done) {
      _adoptInFlight = future;
    }
    return future;
  }

  /// Exits Orchestrator Mode and schedules a one-shot exit reminder note.
  ///
  /// When [nextMode] is provided (e.g. `plan`, `ask`, `agent`), it is persisted
  /// alongside the disabled state so cold starts restore the exact mode chosen.
  void exit({String? nextMode}) {
    if (_disposed) return;
    final cleanNext = _nonEmpty(nextMode) ?? 'agent';
    final wasEnabled = _enabled;
    _modeExplicitlySet = true;
    _restoredModeHint = false;
    _persistedSessionMode = cleanNext;
    _restoredSessionMode = cleanNext;
    _schedulePersistMode(cleanNext);
    if (!wasEnabled) return;
    _enabled = false;
    _pendingExitNote = true;
    _bumpStructure();
    host.onScopeExited();
    _notify();
  }

  /// Applies a synchronously restored per-session mode flag (e.g. from
  /// `Workspace` preferences) without overwriting an explicit user toggle or
  /// triggering a redundant disk write.
  void restoreEnabled(bool enabled) {
    if (_disposed || _modeExplicitlySet) return;
    _restoredModeHint = enabled;
    if (_enabled == enabled) return;
    _enabled = enabled;
    _bumpStructure();
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
    if (_enabled) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
  }

  void _schedulePersistMode(String mode) {
    final key = _sessionId?.trim() ?? '';
    if (_disposed || key.isEmpty) return;
    final write = boardStore.writeSessionMode(key, mode);
    _pendingBackgroundWrites.add(write);
    unawaited(write.whenComplete(() => _pendingBackgroundWrites.remove(write)));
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
        if (_lastReadSeq.isNotEmpty) {
          _schedulePersistReadCursors();
        }
      }
      if (_modeExplicitlySet) {
        _schedulePersistMode(
          _enabled ? orchestratorModeId : (_persistedSessionMode ?? 'agent'),
        );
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
    if (changed) {
      _bumpStructure();
      _notify();
    }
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

  /// Replays `<sessionId>.board.jsonl` and `<sessionId>.board.mode.json` from
  /// disk and rebinds all worker sessions in [OrchestratorRuntimeRegistry].
  /// Returns `true` when events or an explicit persisted mode were loaded.
  Future<bool> loadFromDisk(String sessionId) async {
    final cleanSid = _nonEmpty(sessionId);
    if (cleanSid == null || _disposed) return false;
    final loaded = await boardStore.readEvents(cleanSid);
    if (_disposed) return false;
    final persistedMode = await boardStore.readSessionMode(cleanSid);
    if (_disposed) return false;
    final isImplicit = await boardStore.readImplicitBoard(cleanSid);
    if (_disposed) return false;
    if (loaded.isEmpty && persistedMode == null && !isImplicit) return false;

    if (loaded.isEmpty) {
      _sessionId = cleanSid;
      _boardKey = cleanSid;
      if (!_modeExplicitlySet && persistedMode != null) {
        _restoredSessionMode = persistedMode;
        _enabled = persistedMode == orchestratorModeId;
        _restoredModeHint = _enabled;
        if (!_enabled && !isImplicit) {
          _restoredExplicitExit = true;
        }
      }
      _bumpStructure();
      OrchestratorRuntimeRegistry.register(
        this,
        sessionId: _sessionId,
        cwd: _cwd,
      );
      if (_enabled) {
        OrchestratorRuntimeRegistry.promote(this);
      }
      _notify();
      return true;
    }

    final loadedCursors = await boardStore.readReadCursors(cleanSid);
    if (_disposed) return false;

    _sessionId = cleanSid;
    _boardKey = cleanSid;
    _events
      ..clear()
      ..addAll(loaded);
    _eventFolder
      ..clear()
      ..applyAll(loaded);
    _lastReadSeq
      ..clear()
      ..addAll(loadedCursors);
    _liveSessionIds.clear();
    _persistedSessionUpgrades.clear();
    _stallAlert = null;
    _coordinatorBlock = null;
    _bumpStructure();

    final snap = snapshot;
    if (snap.closed &&
        !_lastReadSeq.containsKey(orchestratorCoordinatorName) &&
        snap.head > 0) {
      // Legacy closed boards written before cursor persistence should not
      // resurface historical worker posts as unread for the coordinator.
      _lastReadSeq[orchestratorCoordinatorName] = snap.head;
      _invalidateSnapshot();
    }
    if (!_modeExplicitlySet) {
      if (persistedMode != null) {
        _restoredSessionMode = persistedMode;
        _enabled = persistedMode == orchestratorModeId;
        _restoredModeHint = _enabled;
        if (!_enabled && !isImplicit) {
          _restoredExplicitExit = true;
        }
      } else if (_restoredModeHint != null) {
        _enabled = _restoredModeHint!;
      } else if (isImplicit) {
        _enabled = false;
      } else if (!snap.closed) {
        _enabled = true;
      }
      if (_enabled) {
        _everEnabled = true;
        _implicitBoardActive = false;
      } else if (isImplicit && loaded.isNotEmpty && !snap.closed) {
        // Only boards explicitly marked implicit (never closed boards or
        // explicitly exited explicit boards) restore as active implicit boards.
        _implicitBoardActive = true;
      }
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
          adopted: m.adopted,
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

  /// Atomically validates [callerSessionId] and [filesOwned] against both
  /// current active members and active in-flight spawn reservations, allocates
  /// a unique short name from [requestedName], and reserves both until consumed
  /// by [recordSpawn] or explicitly released via `reservation.release()`.
  OrchestratorSpawnReservation reserveSpawn({
    String? callerSessionId,
    String? requestedName,
    List<String> filesOwned = const [],
  }) {
    validateSpawn(callerSessionId: callerSessionId, filesOwned: filesOwned);
    final assignedName = allocateShortName(requestedName ?? '');
    final normalizedFiles = [
      for (final f in filesOwned)
        if (normalizeOrchestratorScopePath(f).isNotEmpty)
          normalizeOrchestratorScopePath(f),
    ];
    final id = ++_nextReservationId;
    late final OrchestratorSpawnReservation reservation;
    reservation = OrchestratorSpawnReservation._(
      id: id,
      assignedName: assignedName,
      filesOwned: normalizedFiles,
      onRelease: () => _pendingSpawns.remove(id),
    );
    _pendingSpawns[id] = reservation;
    return reservation;
  }

  /// Records a newly spawned worker on the board, binds its session id, and
  /// publishes its initial `#seq` brief message.
  ///
  /// Re-verifies duplicate active name and `files_owned` lock conflicts as
  /// defense-in-depth, consuming [reservation] when supplied (or holding an
  /// ephemeral in-flight reservation across the async append otherwise).
  Future<OrchestratorEvent> recordSpawn({
    required String name,
    required String sessionId,
    required String agent,
    required String model,
    String effort = '',
    String? worktreeBranch,
    String? worktreePath,
    String? projectPath,
    List<String> filesOwned = const [],
    required String brief,
    bool adopted = false,
    OrchestratorSpawnReservation? reservation,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Worker name must not be empty');
    }
    if (_isReservedMemberName(trimmedName)) {
      throw OrchestratorGateException(
        code: 'reserved_member_name',
        message: 'Cannot spawn worker with reserved name "$trimmedName".',
        nextAction: 'Allocate a unique short name via allocateShortName().',
      );
    }
    final lowerName = trimmedName.toLowerCase();
    final trimmedSid = sessionId.trim();
    final canonicalAgent = canonicalOrchestratorAgentId(agent);
    final normalizedFiles = [
      for (final f in filesOwned)
        if (normalizeOrchestratorScopePath(f).isNotEmpty)
          normalizeOrchestratorScopePath(f),
    ];

    // Defense-in-depth: re-verify duplicate active name & files_owned overlap
    // against both snapshot members and other in-flight reservations.
    for (final active in snapshot.members) {
      if (active.status != OrchestratorLiveStatus.killed &&
          active.name.toLowerCase() == lowerName) {
        throw OrchestratorGateException(
          code: 'duplicate_member_name',
          message: 'Cannot spawn duplicate active worker name "$trimmedName".',
          nextAction: 'Allocate a unique short name via allocateShortName().',
        );
      }
    }
    for (final pending in _pendingSpawns.values) {
      if (reservation != null && pending.id == reservation.id) continue;
      if (pending.assignedName.toLowerCase() == lowerName) {
        throw OrchestratorGateException(
          code: 'duplicate_member_name',
          message:
              'Cannot spawn worker "$trimmedName": name is already reserved '
              'by another in-flight spawn.',
          nextAction: 'Allocate a unique short name via allocateShortName().',
        );
      }
    }
    validateSpawn(
      filesOwned: normalizedFiles,
      rootPath: resolveOrchestratorLocationCwd(
        worktreePath: worktreePath,
        projectPath: projectPath,
        fallbackCwd: _cwd,
      ),
      excludingReservation: reservation,
    );

    // Hold a synchronous reservation across the async `_append` when the
    // caller invoked `recordSpawn` directly without `reserveSpawn`.
    OrchestratorSpawnReservation? ephemeral;
    if (reservation == null) {
      final id = ++_nextReservationId;
      ephemeral = OrchestratorSpawnReservation._(
        id: id,
        assignedName: trimmedName,
        filesOwned: normalizedFiles,
        onRelease: () => _pendingSpawns.remove(id),
      );
      _pendingSpawns[id] = ephemeral;
    }

    try {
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
          projectPath: _nonEmpty(projectPath),
          filesOwned: normalizedFiles,
          brief: brief.trim(),
          adopted: adopted,
          from: orchestratorCoordinatorName,
        ),
      );
      if (_disposed) return event;
      _lastReadSeq[trimmedName] = event.seq;
      if (trimmedSid.isNotEmpty) {
        _liveSessionIds[trimmedName] = trimmedSid;
        OrchestratorRuntimeRegistry.bindWorkerSession(
          this,
          trimmedSid,
          memberName: trimmedName,
          worktreePath: _nonEmpty(worktreePath),
          adopted: adopted,
        );
        if (!adopted) {
          unawaited(boardStore.recordWorkerId(trimmedSid));
        }
      }
      _invalidateSnapshot();
      // Release reservation ONLY after the spawn event is folded into `_events`.
      reservation?.release();
      ephemeral?.release();
      OrchestratorRuntimeRegistry.promote(this);
      _notify();
      host.notifyBoardChanged();
      return event;
    } finally {
      ephemeral?.release();
    }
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
    final member = snapshot.memberByNameOrSession(trimmedName);
    final isAdopted = member?.adopted ?? false;
    OrchestratorRuntimeRegistry.bindWorkerSession(
      this,
      trimmedSid,
      memberName: trimmedName,
      worktreePath: _nonEmpty(worktreePath) ?? member?.worktreePath,
      adopted: isAdopted,
    );
    if (!isAdopted) {
      unawaited(boardStore.recordWorkerId(trimmedSid));
    }

    if (!_isSyntheticSessionId(trimmedSid)) {
      final persistedSid = _persistedSessionIdOf(trimmedName);
      final upgradeKey = '$trimmedName::$trimmedSid';
      if (persistedSid != trimmedSid &&
          _isSyntheticSessionId(persistedSid) &&
          _hasMemberInEvents(trimmedName) &&
          _persistedSessionUpgrades.add(upgradeKey)) {
        final write = _persistUpgradedSessionId(trimmedName, trimmedSid);
        _pendingBackgroundWrites.add(write);
        unawaited(
          write.whenComplete(() => _pendingBackgroundWrites.remove(write)),
        );
      }
    }
    if (prev != trimmedSid) {
      _bumpStructure();
      _notify();
    }
  }

  void _schedulePersistReadCursors() {
    final key = _boardKey.trim();
    if (_disposed || key.isEmpty || _lastReadSeq.isEmpty) return;
    final write = boardStore.writeReadCursors(
      key,
      Map<String, int>.of(_lastReadSeq),
    );
    _pendingBackgroundWrites.add(write);
    unawaited(write.whenComplete(() => _pendingBackgroundWrites.remove(write)));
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

  /// Appends a `post` event to the board and returns only the persisted
  /// [OrchestratorEvent]. See [postMessageWithDelivery] for the full delivery
  /// breakdown (`woken`, `deferred`, `skipped_paused`, `skipped_killed`,
  /// `unknown_mentions`).
  Future<OrchestratorEvent> postMessage({
    required String from,
    required String text,
  }) async => (await postMessageWithDelivery(from: from, text: text)).event;

  /// Appends a `post` event to the board without swallowing earlier unread peer
  /// messages, closes the board if the coordinator posts `[done]` without
  /// `@mentions`, wakes mentioned targets (skipping sender, paused, and killed
  /// members), and returns both the event and explicit delivery outcome.
  Future<OrchestratorPostResult> postMessageWithDelivery({
    required String from,
    required String text,
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty) {
      throw ArgumentError.value(text, 'text', 'Board post text is empty');
    }
    final canonicalFrom = _canonicalParticipant(from);
    final preSnap = snapshot;
    final allMemberNames = [for (final m in preSnap.members) m.name];
    final parsed = OrchestratorMentions.parseDetailed(
      trimmedText,
      allMemberNames,
    );
    final isDone = OrchestratorMentions.isDoneMessage(trimmedText);

    // Partition parsed mentions into active mentions (recorded on the event)
    // vs killed members (reported under `skipped_killed`).
    final activeMentions = <String>[];
    final skippedKilled = <String>[];
    final skippedKilledSet = <String>{};
    for (final mention in parsed.mentions) {
      if (mention == orchestratorCoordinatorName) {
        activeMentions.add(mention);
        continue;
      }
      final member = preSnap.memberByNameOrSession(mention);
      if (member != null && member.status == OrchestratorLiveStatus.killed) {
        if (skippedKilledSet.add(member.name)) {
          skippedKilled.add(member.name);
        }
      } else {
        activeMentions.add(mention);
      }
    }

    // Compute the exact broadcast fan-out from preSnap BEFORE appending so
    // the persisted `broadcastTargets` list makes replay 100% deterministic.
    // `[done]` posts never trigger full-board broadcasts.
    final effectiveIsAll = parsed.isAll && !isDone;
    final broadcastPlan = effectiveIsAll
        ? planOrchestratorBroadcast(
            members: preSnap.members,
            from: canonicalFrom,
            isDone: false,
            explicitMentions: activeMentions.toSet(),
          )
        : null;
    final persistedBroadcastTargets = parsed.isAll
        ? (isDone ? const <String>[] : broadcastPlan!.targetNames)
        : null;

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
        broadcastTargets: persistedBroadcastTargets,
      ),
    );

    // Do NOT advance the sender's read cursor across earlier unread peer
    // messages — only advance when no unread messages exist between prevRead
    // and this newly appended seq.
    if (!isOrchestratorSystemName(canonicalFrom)) {
      final killedBefore = {
        for (final m in preSnap.members)
          if (m.status == OrchestratorLiveStatus.killed) m.name,
      };
      final senderBefore = preSnap.memberByNameOrSession(canonicalFrom);
      final prevRead = lastReadSeqFor(canonicalFrom);
      final hasEarlierUnread = preSnap.messages.any(
        (m) =>
            m.seq > prevRead &&
            m.seq < event.seq &&
            isOrchestratorMessageUnreadFor(
              m,
              canonicalFrom,
              killedMembers: killedBefore,
              recipientTaskDone: senderBefore?.taskDone ?? false,
              recipientStopped:
                  senderBefore?.status == OrchestratorLiveStatus.stopped,
            ),
      );
      if (!hasEarlierUnread) {
        _lastReadSeq[canonicalFrom] = math.max(prevRead, event.seq);
        _invalidateSnapshot();
        _schedulePersistReadCursors();
      }
    }

    // Coordinator closing `[done]` without explicit `@name` closes the board
    // even if prose mentions a broadcast token (since `isDone` suppresses it).
    if (canonicalFrom == orchestratorCoordinatorName &&
        isDone &&
        parsed.mentions.isEmpty) {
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
      mentions: activeMentions,
      isAll: parsed.isAll,
      isDone: isDone,
      broadcastTargets: persistedBroadcastTargets,
    );

    var wakeCoord = false;
    final targetsToWake = <OrchestratorMemberView>[];
    final addedTargets = <String>{};
    final skippedPaused = <String>[];
    final skippedPausedSet = <String>{};
    final skippedDone = <String>[];
    final skippedDoneSet = <String>{};
    final skippedStopped = <String>[];
    final skippedStoppedSet = <String>{};
    final skippedOverCap = <String>[];
    var broadcastNarrowed = false;
    var broadcastRejected = false;
    String? broadcastNote;

    void recordSkippedPaused(String name) {
      if (skippedPausedSet.add(name)) skippedPaused.add(name);
    }

    void recordSkippedKilled(String name) {
      if (skippedKilledSet.add(name)) skippedKilled.add(name);
    }

    void recordSkippedDone(String name) {
      if (skippedDoneSet.add(name)) skippedDone.add(name);
    }

    void recordSkippedStopped(String name) {
      if (skippedStoppedSet.add(name)) skippedStopped.add(name);
    }

    if (broadcastPlan != null) {
      if (canonicalFrom != orchestratorCoordinatorName) {
        if (postSnap.coordinatorPaused) {
          recordSkippedPaused(orchestratorCoordinatorName);
        } else {
          wakeCoord = true;
        }
      }
      for (final m in preSnap.members) {
        if (m.name == canonicalFrom) continue;
        if (m.status == OrchestratorLiveStatus.killed) {
          recordSkippedKilled(m.name);
        } else if (m.paused) {
          recordSkippedPaused(m.name);
        }
      }
      for (final name in broadcastPlan.skippedStopped) {
        recordSkippedStopped(name);
      }
      for (final name in broadcastPlan.skippedDone) {
        recordSkippedDone(name);
      }
      skippedOverCap.addAll(broadcastPlan.skippedOverCap);
      broadcastNarrowed = broadcastPlan.narrowedToActive;
      broadcastRejected = broadcastPlan.rejectedOverCap;
      if (broadcastPlan.rejectedOverCap) {
        broadcastNote =
            'Broadcast skipped: ${broadcastPlan.activeCandidateCount} active '
            'workers exceed the @all cap ($orchestratorAllBroadcastCap). '
            'Address specific @name targets instead.';
      } else if (broadcastPlan.narrowedToActive) {
        broadcastNote =
            'Broadcast narrowed from ${broadcastPlan.liveCandidateCount} live '
            'workers to ${broadcastPlan.activeCandidateCount} active workers '
            '(skipped ${broadcastPlan.skippedDone.length} [done] worker(s)); '
            'use @name to wake specific [done] members.';
      }
      for (final name in broadcastPlan.targetNames) {
        final member = postSnap.memberByNameOrSession(name);
        if (member != null &&
            member.status != OrchestratorLiveStatus.killed &&
            !member.paused &&
            addedTargets.add(member.name)) {
          targetsToWake.add(member);
        }
      }
    }
    // Always deliver explicit `@name` mentions (even when paired with a
    // narrowed/rejected broadcast or a `[done]` post).
    for (final mention in activeMentions) {
      if (mention == canonicalFrom) continue;
      if (mention == orchestratorCoordinatorName) {
        if (postSnap.coordinatorPaused) {
          recordSkippedPaused(orchestratorCoordinatorName);
        } else {
          wakeCoord = true;
        }
        continue;
      }
      final member = postSnap.memberByNameOrSession(mention);
      if (member == null) continue;
      if (member.status == OrchestratorLiveStatus.killed) {
        recordSkippedKilled(member.name);
        continue;
      }
      if (member.paused) {
        recordSkippedPaused(member.name);
        continue;
      }
      if (addedTargets.add(member.name)) {
        targetsToWake.add(member);
      }
    }

    final woken = <String>[];
    final deferred = <String>[];

    if (wakeCoord) {
      final coordBusy = host.isCoordinatorWorking();
      try {
        await host.wakeCoordinator(
          from: canonicalFrom,
          message: trimmedText,
          seq: event.seq,
        );
        if (coordBusy) {
          deferred.add(orchestratorCoordinatorName);
        } else {
          woken.add(orchestratorCoordinatorName);
        }
      } on Object catch (error) {
        debugPrint('Orchestrator wakeCoordinator failed: $error');
      }
    }
    for (final member in targetsToWake) {
      final isWorking = member.status == OrchestratorLiveStatus.working;
      try {
        await host.wakeMember(member: member, message: projected);
        if (isWorking) {
          deferred.add(member.name);
        } else {
          woken.add(member.name);
        }
      } on Object catch (error) {
        debugPrint('Orchestrator wakeMember(${member.name}) failed: $error');
      }
    }

    return OrchestratorPostResult(
      event: event,
      delivery: OrchestratorPostDelivery(
        woken: woken,
        deferred: deferred,
        skippedPaused: skippedPaused,
        skippedKilled: skippedKilled,
        skippedDone: skippedDone,
        skippedStopped: skippedStopped,
        skippedOverCap: skippedOverCap,
        unknownMentions: parsed.unknown,
        broadcastNarrowed: broadcastNarrowed,
        broadcastRejected: broadcastRejected,
        broadcastNote: broadcastNote,
      ),
    );
  }

  /// Reads recent board posts (updating [reader]'s `lastReadSeq`) or returns a
  /// live member status table (including the coordinator row) when [status] is
  /// `true`.
  ///
  /// Optional filters:
  /// - [mineOnly]: only messages mentioning [reader], `@all`, or [reader]'s
  ///   own spawn brief.
  /// - [unreadOnly]: only unread messages with `seq > callerLastReadSeq`
  ///   (excluding [reader]'s own posts and unrelated peers' spawn briefs).
  String readBoard({
    required String reader,
    int since = 0,
    int limit = 50,
    bool status = false,
    bool mineOnly = false,
    bool unreadOnly = false,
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
      buf.writeln(
        'name | role | status | model | done | lastRead | lastPost | unread | worktree | files_owned',
      );

      // Always include the coordinator row so workers can discover `@指挥官`
      // purely from `board_read(status: true)`.
      final coordDefaults = host.coordinatorDefaults();
      final coordModelLabel = coordDefaults == null
          ? ''
          : formatOrchestratorModelAndEffort(
              coordDefaults.modelId,
              coordDefaults.effort,
            );
      final coordModelCol = coordDefaults == null
          ? '-'
          : (coordModelLabel.isEmpty
                ? coordDefaults.agentId
                : '${coordDefaults.agentId}/$coordModelLabel');
      final coordBaseStatus = host.isCoordinatorWorking()
          ? OrchestratorLiveStatus.working.name
          : OrchestratorLiveStatus.waiting.name;
      final coordStatusCol = snap.coordinatorPaused
          ? '$coordBaseStatus(paused)'
          : coordBaseStatus;
      final coordReadSeq = lastReadSeqFor(orchestratorCoordinatorName);
      final killedNames = {
        for (final m in snap.members)
          if (m.status == OrchestratorLiveStatus.killed) m.name,
      };
      var coordLastPostSeq = 0;
      var coordUnread = 0;
      for (final msg in snap.messages) {
        if (msg.from == orchestratorCoordinatorName) {
          if (msg.seq > coordLastPostSeq) coordLastPostSeq = msg.seq;
        } else if (msg.seq > coordReadSeq &&
            isOrchestratorMessageUnreadFor(
              msg,
              orchestratorCoordinatorName,
              killedMembers: killedNames,
            )) {
          coordUnread++;
        }
      }
      buf.writeln(
        '$orchestratorCoordinatorName | coordinator | $coordStatusCol | '
        '$coordModelCol | ${snap.closed} | #$coordReadSeq | '
        '#$coordLastPostSeq | $coordUnread | - | -',
      );

      if (snap.members.isEmpty) {
        buf.write('No workers spawned yet.');
        return buf.toString().trimRight();
      }
      for (final m in snap.members) {
        final modelLabel = formatOrchestratorModelAndEffort(m.model, m.effort);
        final modelCol = modelLabel.isEmpty
            ? m.agent
            : '${m.agent}/$modelLabel';
        final statusCol = m.paused ? '${m.status.name}(paused)' : m.status.name;
        final wtCol = m.worktreeBranch == null
            ? '-'
            : '${m.worktreeBranch}${m.merged ? '(merged)' : ''}';
        final filesCol = m.filesOwned.isEmpty ? '-' : m.filesOwned.join(',');
        final failPart = m.failure != null && m.failure!.isNotEmpty
            ? ' | error: ${m.failure}'
            : '';
        buf.writeln(
          '${m.name} | worker | $statusCol | $modelCol | ${m.taskDone} | '
          '#${m.lastReadSeq} | #${m.lastPostSeq} | ${m.unreadCount} | '
          '$wtCol | $filesCol$failPart',
        );
      }
      return buf.toString().trimRight();
    }

    final cappedLimit = limit.clamp(1, 200);
    final callerReadSeq = lastReadSeqFor(canonicalReader);
    final readerMember = snap.memberByNameOrSession(canonicalReader);
    final readerTaskDone = readerMember?.taskDone ?? false;
    final readerStopped =
        readerMember?.status == OrchestratorLiveStatus.stopped;
    final readerLower = canonicalReader.toLowerCase();
    final killedNames = {
      for (final m in snap.members)
        if (m.status == OrchestratorLiveStatus.killed) m.name,
    };

    final filtered = <OrchestratorBoardMessage>[];
    for (final m in snap.messages) {
      if (m.seq <= since) continue;
      if (unreadOnly &&
          (m.seq <= callerReadSeq ||
              !isOrchestratorMessageUnreadFor(
                m,
                canonicalReader,
                killedMembers: killedNames,
                recipientTaskDone: readerTaskDone,
                recipientStopped: readerStopped,
              ))) {
        continue;
      }
      if (mineOnly) {
        final mentionsCaller = m.mentions.any(
          (target) => target.toLowerCase() == readerLower,
        );
        final hitsBroadcast =
            m.isAll &&
            !m.isDone &&
            (canonicalReader == orchestratorCoordinatorName
                ? m.from != orchestratorCoordinatorName
                : (m.broadcastTargets == null
                      ? !readerTaskDone && !readerStopped
                      : m.broadcastTargets!.any(
                          (target) => target.toLowerCase() == readerLower,
                        )));
        if (!mentionsCaller && !hitsBroadcast) continue;
      }
      filtered.add(m);
    }

    if (filtered.isEmpty) {
      return 'No new messages (head: #${snap.head}).';
    }

    final List<OrchestratorBoardMessage> selected;
    final int omittedEarlier;
    final int omittedLater;
    if (since > 0 || unreadOnly) {
      selected = filtered.take(cappedLimit).toList();
      omittedEarlier = 0;
      omittedLater = filtered.length - selected.length;
    } else if (filtered.length > cappedLimit) {
      omittedEarlier = filtered.length - cappedLimit;
      selected = filtered.sublist(omittedEarlier);
      omittedLater = 0;
    } else {
      selected = filtered;
      omittedEarlier = 0;
      omittedLater = 0;
    }

    final latestReturned = selected.last.seq;
    final prevRead = callerReadSeq;
    final int nextReadSeq;
    if (mineOnly) {
      final returnedSeqs = {for (final m in selected) m.seq};
      int? firstSkippedUnread;
      for (final m in snap.messages) {
        if (m.seq <= prevRead || m.seq >= latestReturned) continue;
        if (returnedSeqs.contains(m.seq)) continue;
        if (isOrchestratorMessageUnreadFor(
          m,
          canonicalReader,
          killedMembers: killedNames,
          recipientTaskDone: readerTaskDone,
          recipientStopped: readerStopped,
        )) {
          firstSkippedUnread = firstSkippedUnread == null
              ? m.seq
              : math.min(firstSkippedUnread, m.seq);
        }
      }
      if (firstSkippedUnread == null) {
        nextReadSeq = latestReturned;
      } else {
        var contiguous = prevRead;
        for (final m in selected) {
          if (m.seq < firstSkippedUnread && m.seq > contiguous) {
            contiguous = m.seq;
          }
        }
        nextReadSeq = contiguous;
      }
    } else {
      nextReadSeq = latestReturned;
    }
    if (nextReadSeq > (_lastReadSeq[canonicalReader] ?? 0)) {
      _lastReadSeq[canonicalReader] = nextReadSeq;
      _invalidateSnapshot();
      _schedulePersistReadCursors();
      _notify();
    }

    final todayLocal = _clock().toLocal();
    final buf = StringBuffer();
    if (omittedEarlier > 0) {
      buf.writeln(
        'omitted_earlier: $omittedEarlier '
        '(showing latest ${selected.length} of ${filtered.length} messages)',
      );
    }
    for (final m in selected) {
      final tsLabel = _formatLocalTimestamp(m.ts, todayLocal);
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
      buf.writeln(
        '#${m.seq} [$tsLabel] ${m.from}$targetPart$tagPart: ${m.text}',
      );
    }

    final footerParts = <String>[
      'head: #${snap.head}',
      'next_since: ${selected.last.seq}',
      if (omittedEarlier > 0) 'omitted_earlier: $omittedEarlier',
      if (omittedLater > 0) '$omittedLater more after #${selected.last.seq}',
    ];
    buf.write(footerParts.join(' | '));

    // Explain internal non-message events (title/model/pause/resume/merge/kill/
    // close) when they occupy sequence numbers around or between visible posts.
    final gapStartSeq = omittedEarlier > 0
        ? selected.first.seq
        : (since > 0 ? since + 1 : 1);
    final hasSeqGap =
        selected.first.seq > gapStartSeq ||
        snap.head > selected.last.seq ||
        _hasInternalSeqJump(selected);
    if (hasSeqGap) {
      final msgSeqs = {for (final m in snap.messages) m.seq};
      final internalTypes = <String>{};
      for (final e in _events) {
        if (e.seq >= gapStartSeq && !msgSeqs.contains(e.seq)) {
          internalTypes.add(e.type.name);
        }
      }
      if (internalTypes.isNotEmpty) {
        buf.write(
          '\nnote: sequence gaps correspond to internal non-message events '
          '(${internalTypes.join('/')}), not missing posts.',
        );
      }
    }

    return buf.toString();
  }

  static String _formatLocalTimestamp(DateTime utcTs, DateTime todayLocal) {
    final local = utcTs.toLocal();
    final sameDay =
        local.year == todayLocal.year &&
        local.month == todayLocal.month &&
        local.day == todayLocal.day;
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    if (sameDay) return '$hh:$mm:$ss';
    final mon = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '$mon-$day $hh:$mm:$ss';
  }

  static bool _hasInternalSeqJump(List<OrchestratorBoardMessage> selected) {
    for (var i = 1; i < selected.length; i++) {
      if (selected[i].seq - selected[i - 1].seq > 1) return true;
    }
    return false;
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
        adopted: member.adopted,
      );
      if (!member.adopted) {
        unawaited(boardStore.recordWorkerId(cleanSid));
      }
      _invalidateSnapshot();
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
    bool forceRestart = false,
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
      forceRestart: forceRestart,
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
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        nameOrSession,
        'nameOrSession',
        'Target session is required for pause.',
      );
    }
    if (lower == 'all') {
      return pauseAll(reason: reason);
    }
    if (trimmed == orchestratorCoordinatorName || lower == 'coordinator') {
      // Persist the pause event BEFORE stopping the coordinator's active turn
      // so cancelling the active tool-call turn can never drop the board event.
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
      await host.pauseCoordinator();
      return event;
    }

    final member = _requireMember(trimmed);
    if (member.status == OrchestratorLiveStatus.killed) {
      throw OrchestratorGateException(
        code: 'member_killed',
        message: 'Cannot pause killed worker "${member.name}".',
      );
    }
    _stallAlert = null;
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
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        nameOrSession,
        'nameOrSession',
        'Target session is required for resume.',
      );
    }
    if (lower == 'all') {
      return resumeAll(text: text);
    }
    final cleanText = _nonEmpty(text);
    if (trimmed == orchestratorCoordinatorName || lower == 'coordinator') {
      _stallAlert = null;
      _coordinatorBlock = null;
      final event = await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.resume,
          name: orchestratorCoordinatorName,
          text: cleanText,
        ),
      );
      try {
        await host.resumeCoordinator(text: cleanText);
      } finally {
        _notify();
      }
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

  /// Pauses ONLY non-killed, currently unpaused workers, persists their `pause`
  /// events, and NEVER stops the main coordinator. Returns the paused worker
  /// names.
  Future<List<String>> pauseWorkers({String? reason}) async {
    final snap = snapshot;
    final targets = [
      for (final m in snap.members)
        if (m.status != OrchestratorLiveStatus.killed && !m.paused) m,
    ];
    if (targets.isEmpty) return const [];

    _stallAlert = null;
    final cleanReason = _nonEmpty(reason);
    final pausedNames = <String>[];
    for (final m in targets) {
      await host.pauseMember(m);
      await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.pause,
          name: m.name,
          reason: cleanReason,
        ),
      );
      pausedNames.add(m.name);
    }
    _notify();
    host.notifyBoardChanged();
    return List.unmodifiable(pausedNames);
  }

  /// Resumes ONLY currently `paused` (non-killed) workers. NEVER wakes idle or
  /// waiting unpaused workers, and NEVER touches the main coordinator. Returns
  /// the resumed worker names.
  Future<List<String>> resumeWorkers({String? text}) async {
    final preSnap = snapshot;
    final pausedTargets = [
      for (final m in preSnap.members)
        if (m.status != OrchestratorLiveStatus.killed && m.paused) m.name,
    ];
    if (pausedTargets.isEmpty) return const [];

    final cleanText = _nonEmpty(text);
    _stallAlert = null;
    for (final name in pausedTargets) {
      await _append(
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: _clock(),
          type: OrchestratorEventType.resume,
          name: name,
          text: cleanText,
        ),
      );
    }
    _notify();

    final postSnap = snapshot;
    for (final name in pausedTargets) {
      final member = postSnap.memberByNameOrSession(name);
      if (member != null && member.status != OrchestratorLiveStatus.killed) {
        await host.resumeMember(member: member, text: cleanText);
      }
    }
    host.notifyBoardChanged();
    return List.unmodifiable(pausedTargets);
  }

  /// Pauses every non-killed worker FIRST, persists `pause(name: "all")` to the
  /// board, and ONLY THEN pauses the coordinator so stopping the coordinator's
  /// active turn can never drop the board event.
  Future<OrchestratorEvent> pauseAll({String? reason}) async {
    final snap = snapshot;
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
    await host.pauseCoordinator();
    return event;
  }

  /// Resumes ONLY actually `paused` participants (paused non-killed workers,
  /// and coordinator only if `coordinatorPaused`). NEVER falls back to waking
  /// unpaused idle/waiting workers.
  Future<OrchestratorEvent> resumeAll({String? text}) async {
    final preSnap = snapshot;
    final cleanText = _nonEmpty(text);
    final resumeCoord = preSnap.coordinatorPaused;
    final targetWorkerNames = [
      for (final m in preSnap.members)
        if (m.status != OrchestratorLiveStatus.killed && m.paused) m.name,
    ];

    if (resumeCoord) {
      _coordinatorBlock = null;
    }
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
    try {
      if (resumeCoord) {
        await host.resumeCoordinator(text: cleanText);
      }
    } finally {
      _notify();
    }

    final postSnap = snapshot;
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
  /// [filesOwned] does not overlap any active member holding a write lock OR
  /// any in-flight spawn reservation.
  void validateSpawn({
    String? callerSessionId,
    List<String> filesOwned = const [],
    String? rootPath,
    OrchestratorSpawnReservation? excludingReservation,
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

    final reqRoot = (rootPath != null && rootPath.trim().isNotEmpty)
        ? canonicalizeScopeRoot(rootPath)
        : '';

    for (final active in snapshot.members) {
      if (!active.holdsWriteLock) continue;
      final activeRoot = canonicalizeScopeRoot(
        resolveOrchestratorMemberCwd(active, fallbackCwd: _cwd) ?? '',
      );
      final distinctRoots =
          reqRoot.isNotEmpty && activeRoot.isNotEmpty && reqRoot != activeRoot;
      for (final req in normalizedFiles) {
        for (final owned in active.filesOwned) {
          if (distinctRoots &&
              !isAbsoluteScopePath(req) &&
              !isAbsoluteScopePath(owned)) {
            continue;
          }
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

    for (final pending in _pendingSpawns.values) {
      if (excludingReservation != null &&
          pending.id == excludingReservation.id) {
        continue;
      }
      if (pending.filesOwned.isEmpty) continue;
      for (final req in normalizedFiles) {
        for (final owned in pending.filesOwned) {
          if (orchestratorPathsOverlap(req, owned)) {
            throw OrchestratorOwnershipConflictException(
              requestedPath: req,
              conflictingOwnerName: pending.assignedName,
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

    final editorRoot = editor != null
        ? resolveOrchestratorMemberCwd(editor, fallbackCwd: _cwd)
        : _cwd;

    for (final other in snap.members) {
      if (!other.holdsWriteLock) continue;
      if (editor != null && other.name == editor.name) continue;
      final ownedRoot =
          resolveOrchestratorMemberCwd(other, fallbackCwd: _cwd) ?? '';
      for (final owned in other.filesOwned) {
        if (!scopeEditOverlapsOwned(
          trimmedPath,
          owned,
          ownedRoot: ownedRoot,
          editCwd: editorRoot,
        )) {
          continue;
        }
        final displayPath = isAbsoluteScopePath(owned)
            ? normalizeOrchestratorScopePath(trimmedPath)
            : (ownedRoot.trim().isNotEmpty
                  ? (resolveScopePathAgainstRoot(
                          trimmedPath,
                          rootPath: ownedRoot,
                          cwd: editorRoot,
                        ) ??
                        normalizeOrchestratorScopePath(trimmedPath))
                  : normalizeOrchestratorScopePath(trimmedPath));
        return 'Blocked edit to "$displayPath" (Claude Code edit hook): locked '
            'by active worker "${other.name}" (files_owned: "$owned"). '
            'Coordinate via board_post("@${other.name} ...") or wait until '
            '"${other.name}" posts [done].';
      }
    }
    return null;
  }

  /// Allocates a unique readable short name (e.g. `前端`, `前端-2`) derived from
  /// [rawName], accounting for both current board members and active in-flight
  /// spawn reservations.
  static bool _isReservedMemberName(String name) {
    final trimmed = name.trim();
    final lower = trimmed.toLowerCase();
    return trimmed == orchestratorCoordinatorName ||
        lower == 'coordinator' ||
        lower == 'all' ||
        trimmed == '所有人' ||
        trimmed == '全体' ||
        isOrchestratorSystemName(trimmed);
  }

  static final RegExp _adoptedNameBadChars = RegExp(
    r'[^\p{L}\p{N}_-]+',
    unicode: true,
  );
  static final RegExp _adoptedNameTrimEdges = RegExp(r'^[-_]+|[-_]+$');

  static final RegExp _adoptedTitleControls = RegExp(
    r'[\u0000-\u001F\u007F\u202A-\u202E\u2066-\u2069]+',
  );
  static final RegExp _adoptedTitleWhitespace = RegExp(r'\s+');
  static final RegExp _adoptedTitleReminderTag = RegExp(
    r'<\s*/?\s*(?:system-reminder|agent-message)\b[^>]*>',
    caseSensitive: false,
  );

  /// Sanitizes an untrusted conversation title before embedding it in a board
  /// `spawn.brief` or `<agent-message>`, neutralizing control/Bidi chars,
  /// newlines, `@mentions`, and prompt-framing tags.
  static String sanitizeAdoptedTitle(String rawTitle, {int maxLength = 120}) {
    var cleaned = rawTitle
        .replaceAll(_adoptedTitleControls, ' ')
        .replaceAll(_adoptedTitleReminderTag, ' ')
        .replaceAll(_adoptedTitleWhitespace, ' ')
        .trim()
        .replaceAll('@', '＠')
        .replaceAll('<', '‹')
        .replaceAll('>', '›');
    if (cleaned.length > maxLength && maxLength > 0) {
      var cut = maxLength - 1;
      if (cut > 0 && cut < cleaned.length) {
        final lastUnit = cleaned.codeUnitAt(cut - 1);
        if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
          cut--;
        }
      }
      cleaned = '${cleaned.substring(0, cut).trimRight()}…';
    }
    return cleaned;
  }

  /// Sanitizes an existing conversation title into a concise, `@mention`-safe
  /// base short name for adopting it onto the board.
  static String sanitizeAdoptedName(String rawTitle, {int maxLength = 24}) {
    var cleaned = rawTitle
        .trim()
        .replaceAll(_adoptedNameBadChars, '-')
        .replaceAll(_adoptedNameTrimEdges, '');
    if (cleaned.length > maxLength && maxLength > 0) {
      var cut = maxLength;
      final lastUnit = cleaned.codeUnitAt(cut - 1);
      if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
        cut--;
      }
      cleaned = cleaned.substring(0, cut).replaceAll(_adoptedNameTrimEdges, '');
    }
    if (cleaned.isEmpty || _isReservedMemberName(cleaned)) {
      return '成员';
    }
    return cleaned;
  }

  String allocateShortName(String rawName) {
    var base = rawName.trim().replaceAll(RegExp(r'\s+'), '-');
    if (base.isEmpty || _isReservedMemberName(base)) {
      base = '成员';
    }
    final taken = {
      for (final m in snapshot.members) m.name.toLowerCase(),
      for (final r in _pendingSpawns.values) r.assignedName.toLowerCase(),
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
    return '<system-reminder>BaoCode Orchestrator Mode active (Swarm coordinator, event-sourced board, no plan/confirm gate).\n'
        '- Delegate substantive tasks (even a single task) via `session_new(name, text, files_owned?, worktree?, agent?, model?, effort?, fork?)` so the main chat stays unblocked; handle directly only for quick Q&A, tiny edits, or when the user asks you to do it yourself.\n'
        '- After spawning workers, END your turn and wait for `@指挥官` wakeups — do NOT poll `board_read`.\n'
        '- Omit model/effort/agent to inherit current model & effort; call `session_models` only if another model/adapter is requested.\n'
        '- Board: `board_post` (`@name`/`@all`; `[done]` closes), `board_read(since?, mine_only?, unread_only?, status?)`, `orchestrator_control(title|model|pause|resume|kill)`, `session_merge`.$liveLine</system-reminder>';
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
    _bumpStructure();
    _notify();
  }

  /// Invalidates the memoized [snapshot] without notifying listeners (used by
  /// [host] to keep synchronous snapshot reads fresh during throttled activity
  /// bursts while coalescing UI rebuild notifications).
  void invalidateLiveSnapshot() {
    if (_disposed) return;
    _cachedSnapshot = null;
  }

  /// Called by [host] whenever a live worker thread changes streaming state or
  /// activity so UI listeners (`OrchestratorSidePanel`, `OrchestratorRunningBar`) refresh.
  ///
  /// Pass [structural] `true` for status/error transitions, `false` for pure
  /// activity-text / step-count ticks, or omit (`null`) to auto-detect live
  /// structural status/failure transitions.
  void notifyLiveChanged({bool? structural}) {
    if (_disposed) return;
    final prevSnap = _cachedSnapshot;
    final prevSig = prevSnap != null
        ? _liveStructuralSignatureOf(prevSnap)
        : _lastLiveStructuralSignature;
    _cachedSnapshot = null;
    if (structural == true) {
      _structureRevision++;
      _lastLiveStructuralSignature = '';
    } else if (structural == null) {
      final nextSig = _liveStructuralSignatureOf(snapshot);
      _lastLiveStructuralSignature = nextSig;
      if (nextSig != prevSig) {
        _structureRevision++;
      }
    }
    _notify();
  }

  /// Records a stall watchdog alert on this runtime for UI display.
  void recordStallAlert(OrchestratorStallAlert alert) {
    if (_disposed) return;
    _stallAlert = alert;
    _bumpStructure();
    _notify();
  }

  /// Clears any active stall watchdog alert.
  void clearStallAlert() {
    if (_disposed || _stallAlert == null) return;
    _stallAlert = null;
    _bumpStructure();
    _notify();
  }

  /// Records that the coordinator stopped due to a quota or auth/login failure.
  void setCoordinatorBlock(OrchestratorCoordinatorBlock block) {
    if (_disposed || _coordinatorBlock == block) return;
    _coordinatorBlock = block;
    _bumpStructure();
    _notify();
  }

  /// Clears any active coordinator quota/auth block.
  void clearCoordinatorBlock() {
    if (_disposed || _coordinatorBlock == null) return;
    _coordinatorBlock = null;
    _bumpStructure();
    _notify();
  }

  /// Marks board post sequence numbers delivered inline to the coordinator via
  /// `<agent-message>` as read, advancing `_lastReadSeq[指挥官]` only across a
  /// contiguous prefix so earlier unread peer posts are never swallowed.
  void markCoordinatorDelivered(Iterable<int> seqs) {
    if (_disposed) return;
    final delivered = {
      for (final s in seqs)
        if (s > 0) s,
    };
    if (delivered.isEmpty) return;
    final snap = snapshot;
    final killedNames = {
      for (final m in snap.members)
        if (m.status == OrchestratorLiveStatus.killed) m.name,
    };
    final prevRead = lastReadSeqFor(orchestratorCoordinatorName);
    final maxDelivered = delivered.reduce(math.max);
    if (maxDelivered <= prevRead) return;
    int? firstUnreadGap;
    for (final m in snap.messages) {
      if (m.seq <= prevRead || m.seq >= maxDelivered) continue;
      if (delivered.contains(m.seq)) continue;
      if (isOrchestratorMessageUnreadFor(
        m,
        orchestratorCoordinatorName,
        killedMembers: killedNames,
      )) {
        firstUnreadGap = firstUnreadGap == null
            ? m.seq
            : math.min(firstUnreadGap, m.seq);
      }
    }
    final int nextRead;
    if (firstUnreadGap == null) {
      nextRead = maxDelivered;
    } else {
      var contiguous = prevRead;
      for (final s in delivered) {
        if (s < firstUnreadGap && s > contiguous) contiguous = s;
      }
      nextRead = contiguous;
    }
    if (nextRead > (_lastReadSeq[orchestratorCoordinatorName] ?? 0)) {
      _lastReadSeq[orchestratorCoordinatorName] = nextRead;
      _invalidateSnapshot();
      _schedulePersistReadCursors();
    }
  }

  /// Silently closes a board whose active workers have all posted `[done]` and
  /// been reviewed by the coordinator, avoiding a noisy extra watchdog turn.
  Future<OrchestratorEvent?> closeCompletedBoardSilently() async {
    if (_disposed) return null;
    final snap = snapshot;
    if (snap.closed) return null;
    _stallAlert = null;
    final event = await _append(
      (seq) => OrchestratorEvent(
        seq: seq,
        ts: _clock(),
        type: OrchestratorEventType.close,
        from: orchestratorCoordinatorName,
      ),
    );
    _notify();
    host.notifyBoardChanged();
    return event;
  }

  /// Whether [sessionId] matches an adopted member of this runtime (including
  /// live bindings and historical spawn/model session ids).
  bool isAdoptedMemberSessionId(String? sessionId) {
    final clean = _nonEmpty(sessionId);
    if (clean == null || clean == _sessionId) return false;
    for (final m in snapshot.members) {
      if (m.sessionId == clean && m.adopted) return true;
    }
    final memberByLower = {
      for (final m in snapshot.members) m.name.toLowerCase(): m,
    };
    for (final MapEntry(:key, :value) in _liveSessionIds.entries) {
      if (value == clean &&
          (memberByLower[key.toLowerCase()]?.adopted ?? false)) {
        return true;
      }
    }
    final adoptedByName = <String, bool>{};
    for (final e in _events) {
      final lowerName = e.name?.trim().toLowerCase();
      if (e.type == OrchestratorEventType.spawn &&
          lowerName != null &&
          lowerName.isNotEmpty) {
        adoptedByName[lowerName] = e.adopted;
      }
      if ((e.type == OrchestratorEventType.spawn ||
              e.type == OrchestratorEventType.model) &&
          e.sessionId == clean) {
        final isAdopted =
            e.adopted ||
            (lowerName != null
                ? (adoptedByName[lowerName] ??
                      memberByLower[lowerName]?.adopted ??
                      false)
                : false);
        if (isAdopted) return true;
      }
    }
    return false;
  }

  /// Whether [sessionId] belongs to a worker in this runtime.
  bool isWorkerSessionId(String? sessionId) {
    final clean = _nonEmpty(sessionId);
    if (clean == null) return false;
    if (clean == _sessionId) return false;
    for (final m in snapshot.members) {
      if (m.sessionId == clean) {
        return !m.adopted || isScopeActive;
      }
    }
    final memberByLower = {
      for (final m in snapshot.members) m.name.toLowerCase(): m,
    };
    for (final MapEntry(:key, :value) in _liveSessionIds.entries) {
      if (value == clean) {
        final member = memberByLower[key.toLowerCase()];
        return member == null || !member.adopted || isScopeActive;
      }
    }
    final adoptedByName = <String, bool>{};
    var matchedAdopted = false;
    for (final e in _events) {
      final lowerName = e.name?.trim().toLowerCase();
      if (e.type == OrchestratorEventType.spawn &&
          lowerName != null &&
          lowerName.isNotEmpty) {
        adoptedByName[lowerName] = e.adopted;
      }
      if ((e.type == OrchestratorEventType.spawn ||
              e.type == OrchestratorEventType.model) &&
          e.sessionId == clean) {
        final isAdopted =
            e.adopted ||
            (lowerName != null
                ? (adoptedByName[lowerName] ??
                      memberByLower[lowerName]?.adopted ??
                      false)
                : false);
        if (!isAdopted) return true;
        matchedAdopted = true;
      }
    }
    if (matchedAdopted) {
      return isScopeActive;
    }
    return identical(
          OrchestratorRuntimeRegistry.resolveBySession(clean),
          this,
        ) &&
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
  int lastReadSeqFor(String participant) {
    final canonical = _canonicalParticipant(participant);
    final explicit = _lastReadSeq[canonical] ?? 0;
    if (canonical == orchestratorCoordinatorName) return explicit;
    final member = snapshot.memberByNameOrSession(canonical);
    return member == null ? explicit : math.max(explicit, member.lastReadSeq);
  }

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
    _eventFolder.apply(event);
    _bumpStructure();
    return event;
  }

  void _invalidateSnapshot() {
    _cachedSnapshot = null;
  }

  void _bumpStructure() {
    _cachedSnapshot = null;
    _lastLiveStructuralSignature = '';
    _structureRevision++;
  }

  static String _liveStructuralSignatureOf(OrchestratorSnapshot snap) {
    final buf = StringBuffer()
      ..write(snap.head)
      ..write('|')
      ..write(snap.closed)
      ..write('|')
      ..write(snap.coordinatorPaused)
      ..write('|')
      ..write(snap.stallAlert?.seq ?? -1)
      ..write('|')
      ..write(snap.coordinatorBlock?.kind.index ?? -1)
      ..write(':')
      ..write(snap.coordinatorBlock?.reason ?? '')
      ..write(':')
      ..write(snap.coordinatorBlock?.resetsAt?.millisecondsSinceEpoch ?? -1);
    for (final m in snap.members) {
      buf
        ..write(';')
        ..write(m.name)
        ..write(':')
        ..write(m.status.index)
        ..write(':')
        ..write(m.paused)
        ..write(':')
        ..write(m.taskDone)
        ..write(':')
        ..write(m.waitingOnUser)
        ..write(':')
        ..write(m.failure ?? '')
        ..write(':')
        ..write(m.failureIsQuota);
    }
    return buf.toString();
  }

  String _canonicalParticipant(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.toLowerCase() == 'coordinator' ||
        trimmed == orchestratorCoordinatorName) {
      return orchestratorCoordinatorName;
    }
    if (isOrchestratorSystemName(trimmed)) {
      return orchestratorSystemName;
    }
    final member = snapshot.memberByNameOrSession(trimmed);
    return member?.name ?? trimmed;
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
    _adoptInFlight = null;
    _pendingSpawns.clear();
    // Detach host while `_eventFolder` / `snapshot` are still intact so
    // `detachRuntime()` can accurately distinguish adopted user conversations
    // from internal workers and never force-release them.
    host.detachRuntime();
    _eventFolder.clear();
    _cachedSnapshot = null;
    OrchestratorRuntimeRegistry.unregister(this);
    super.dispose();
  }
}
