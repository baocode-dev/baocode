import 'dart:async';

import 'package:flutter/foundation.dart';

import 'orchestrator_events.dart';
import 'orchestrator_mode.dart';
import 'orchestrator_store.dart';

/// Lifecycle phase of an [OrchestratorRuntime] attached to a chat session.
enum OrchestratorPhase {
  /// No orchestration run or mode design is active.
  idle,

  /// Conversational mode design with a live interactive Blueprint Card.
  designing,

  /// Live war-room team execution in progress.
  running,

  /// Execution paused/blocked on an unresolved [OrchestratorDecisionRequest].
  awaitingDecision,

  /// Team delivered and merged its work; [OrchestratorRuntime.delivery] is set.
  completed,
}

/// Control actions supported by [OrchestratorRuntime.controlMember].
enum OrchestratorControlAction {
  /// Hot-swap a member onto another agent/model with handover context.
  switchTarget('switch_target'),

  /// Merge a member's isolated worktree branch into the base branch.
  merge('merge'),

  /// Terminate a member (guarded against unmerged worktree commits unless forced).
  kill('kill');

  const OrchestratorControlAction(this.id);

  final String id;

  static OrchestratorControlAction? parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final action in values) {
      if (action.id == value || action.name.toLowerCase() == value) {
        return action;
      }
    }
    return null;
  }
}

/// Thrown when spawning a parallel writer whose `files_owned` overlaps another
/// active writer's owned scope.
class OrchestratorOwnershipConflictException implements Exception {
  const OrchestratorOwnershipConflictException({
    required this.requestedPath,
    required this.conflictingOwnerId,
    required this.conflictingOwnerName,
    required this.conflictingPath,
  });

  final String requestedPath;
  final String conflictingOwnerId;
  final String conflictingOwnerName;
  final String conflictingPath;

  @override
  String toString() =>
      'Ownership conflict on "$requestedPath": overlaps "$conflictingPath" '
      'already owned by $conflictingOwnerName ($conflictingOwnerId). '
      'Assign non-overlapping files_owned paths or wait until '
      '$conflictingOwnerName finishes.';
}

/// Thrown when killing a member whose worktree still has unmerged commits
/// without `force: true`.
class OrchestratorUnmergedWorkException implements Exception {
  const OrchestratorUnmergedWorkException({
    required this.memberId,
    required this.memberName,
    required this.branch,
    required this.aheadCommits,
  });

  final String memberId;
  final String memberName;
  final String branch;
  final int aheadCommits;

  @override
  String toString() =>
      'Refused to kill $memberName ($memberId): branch "$branch" still has '
      '$aheadCommits unmerged commit(s). Merge first via '
      'orchestrator_control(action: "merge") or pass force: true to discard.';
}

/// Result returned by [OrchestratorHostDelegate.spawnWorker].
class OrchestratorSpawnResult {
  const OrchestratorSpawnResult({
    this.threadId,
    this.worktreePath,
    this.worktreeBranch,
  });

  final String? threadId;
  final String? worktreePath;
  final String? worktreeBranch;
}

/// Host bridge injected into [OrchestratorRuntime] so the core engine can
/// discover real agents/models, create child sessions/worktrees, route
/// messages, inspect unmerged commits, and merge branches without coupling
/// unit tests to real CLIs or Git processes.
abstract interface class OrchestratorHostDelegate {
  /// Optional lifecycle hook called when an [OrchestratorRuntime] binds this host.
  void attachRuntime(OrchestratorRuntime runtime);

  /// Optional lifecycle hook called when the owning [OrchestratorRuntime] disposes.
  void detachRuntime();

  /// Returns currently available agents/kernels and their known models.
  List<OrchestratorAgentOption> listAvailableAgents();

  /// Spawns a real child worker session (and optional worktree) for [member].
  Future<OrchestratorSpawnResult> spawnWorker({
    required OrchestratorMemberState member,
    required String brief,
    required bool isolateBranch,
  });

  /// Wakes or queues a message directly into [targetMember]'s session.
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  });

  /// Wakes or queues a message to the coordinator session.
  Future<void> dispatchToCoordinator({
    required String from,
    required String message,
  });

  /// Switches [member] to a new target agent/model (e.g. during auto-heal or
  /// manual `switch_target`), returning the new session/thread id if replaced.
  Future<String?> handoverMember({
    required OrchestratorMemberState member,
    required String newAgentId,
    required String newAgentLabel,
    required String newModel,
    required String handoverBrief,
  });

  /// Returns how many commits [member]'s worktree branch is ahead of HEAD
  /// (0 when merged or when no worktree exists).
  Future<int> unmergedCommitCount(OrchestratorMemberState member);

  /// Merges [member]'s worktree branch into the repository's current branch
  /// and cleans up the temporary worktree/branch if possible.
  Future<String> mergeMemberWorktree(OrchestratorMemberState member);

  /// Stops [member]'s running session (and cleans up its worktree when forced).
  Future<void> stopMember(OrchestratorMemberState member, {bool force = false});

  /// Immediately stops every running worker session and clears pending
  /// inter-agent dispatches without disposing the worker sessions, so the user
  /// can still inspect and continue them later.
  void stopAllMembers();

  /// Returns the live isolated session object (e.g. `ChatSession`) for
  /// [memberId] when running on a live workspace host, or `null` otherwise.
  Object? sessionForMember(String memberId);

  /// Returns the live isolated session for [member], lazily resuming its
  /// persisted session when available (e.g. after app restart).
  Object? ensureMemberSession(OrchestratorMemberState member);
}

/// Optional host capability for opening an isolated, sidebar-invisible design
/// assistant session so conversational mode design never pollutes the user's
/// business conversation.
abstract interface class OrchestratorDesignSessionHost {
  /// Creates an ephemeral design session bound to the owning runtime.
  Object? createDesignSession({String? cwd});

  /// Stops and disposes a design session previously created by
  /// [createDesignSession].
  void disposeDesignSession(Object session);
}

/// Default no-op host delegate used when no live workspace is attached (e.g.
/// standalone widget tests or offline design sessions).
class NoopOrchestratorHostDelegate implements OrchestratorHostDelegate {
  const NoopOrchestratorHostDelegate({this.agents});

  final List<OrchestratorAgentOption>? agents;

  static List<OrchestratorAgentOption> defaultAgents() => const [
    OrchestratorAgentOption(
      id: 'claude-code',
      label: 'Claude Code',
      source: 'builtin',
      models: [
        OrchestratorModelOption(
          id: 'claude-opus-4-6',
          label: 'claude-opus-4-6',
        ),
        OrchestratorModelOption(
          id: 'claude-sonnet-4-6',
          label: 'claude-sonnet-4-6',
        ),
      ],
    ),
    OrchestratorAgentOption(
      id: 'codex',
      label: 'Codex',
      source: 'plugin',
      models: [
        OrchestratorModelOption(id: 'gpt-5.4-codex', label: 'gpt-5.4-codex'),
        OrchestratorModelOption(id: 'gpt-5.4-mini', label: 'gpt-5.4-mini'),
      ],
    ),
    OrchestratorAgentOption(
      id: 'antigravity',
      label: 'Antigravity',
      source: 'plugin',
      models: [
        OrchestratorModelOption(
          id: 'gemini-4-neon-high',
          label: 'gemini-4-neon-high',
        ),
        OrchestratorModelOption(
          id: 'gemini-4-carbon',
          label: 'gemini-4-carbon',
        ),
        OrchestratorModelOption(
          id: 'gemini-4-hydrogen',
          label: 'gemini-4-hydrogen',
        ),
      ],
    ),
  ];

  @override
  void attachRuntime(OrchestratorRuntime runtime) {}

  @override
  void detachRuntime() {}

  @override
  List<OrchestratorAgentOption> listAvailableAgents() =>
      agents ?? defaultAgents();

  @override
  Future<OrchestratorSpawnResult> spawnWorker({
    required OrchestratorMemberState member,
    required String brief,
    required bool isolateBranch,
  }) async => OrchestratorSpawnResult(
    threadId: 'sim-${member.id}',
    worktreeBranch: isolateBranch ? 'orch/${member.id}' : null,
  );

  @override
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  }) async {}

  @override
  Future<void> dispatchToCoordinator({
    required String from,
    required String message,
  }) async {}

  @override
  Future<String?> handoverMember({
    required OrchestratorMemberState member,
    required String newAgentId,
    required String newAgentLabel,
    required String newModel,
    required String handoverBrief,
  }) async => 'sim-${member.id}-$newModel';

  @override
  Future<int> unmergedCommitCount(OrchestratorMemberState member) async =>
      member.hasUnmergedCommits ? 1 : 0;

  @override
  Future<String> mergeMemberWorktree(OrchestratorMemberState member) async =>
      'Merged ${member.worktreeBranch ?? member.name}.';

  @override
  Future<void> stopMember(
    OrchestratorMemberState member, {
    bool force = false,
  }) async {}

  @override
  void stopAllMembers() {}

  @override
  Object? sessionForMember(String memberId) => null;

  @override
  Object? ensureMemberSession(OrchestratorMemberState member) => null;
}

/// Process-wide registry mapping active coordinator/worker sessions and folders
/// to their [OrchestratorRuntime] so `mcp__baocode__orchestrator_*` tools route
/// calls cleanly to the owning conversation.
abstract final class OrchestratorRuntimeRegistry {
  static final Map<String, OrchestratorRuntime> _bySession = {};
  static final Map<String, OrchestratorRuntime> _byWorkerSession = {};
  static final Map<String, String> _workerMemberBySession = {};
  static final Map<String, OrchestratorRuntime> _byCwd = {};
  static final List<OrchestratorRuntime> _all = [];

  static bool _isBusy(OrchestratorRuntime runtime) =>
      runtime.isActive || runtime.isDesigning || runtime.isRunning;

  static void register(
    OrchestratorRuntime runtime, {
    String? sessionId,
    String? cwd,
  }) {
    if (!_all.contains(runtime)) _all.add(runtime);
    if (sessionId != null && sessionId.isNotEmpty) {
      _bySession[sessionId] = runtime;
    }
    if (cwd != null && cwd.isNotEmpty) {
      final existing = _byCwd[cwd];
      if (existing == null ||
          identical(existing, runtime) ||
          _isBusy(runtime) ||
          !_isBusy(existing)) {
        _byCwd[cwd] = runtime;
      }
    }
  }

  /// Promotes [runtime] as the active owner for its [cwd] and session when it
  /// enters design or execution so idle sibling conversations never steal MCP
  /// tool calls.
  static void promote(OrchestratorRuntime runtime) {
    _all.remove(runtime);
    _all.add(runtime);
    if (runtime.sessionId case final sid? when sid.isNotEmpty) {
      _bySession[sid] = runtime;
    }
    if (runtime.cwd case final dir? when dir.isNotEmpty) {
      _byCwd[dir] = runtime;
    }
  }

  static void bindWorkerSession(
    OrchestratorRuntime runtime,
    String workerSessionId, {
    String? memberId,
    String? worktreePath,
  }) {
    if (workerSessionId.isNotEmpty) {
      _byWorkerSession[workerSessionId] = runtime;
      if (memberId != null && memberId.isNotEmpty) {
        _workerMemberBySession[workerSessionId] = memberId;
      }
    }
    if (worktreePath != null && worktreePath.isNotEmpty) {
      _byCwd[worktreePath] = runtime;
    }
  }

  /// Returns the orchestrator member id bound to [workerSessionId], if known.
  static String? resolveWorkerMemberId(String? workerSessionId) {
    if (workerSessionId == null || workerSessionId.isEmpty) return null;
    return _workerMemberBySession[workerSessionId];
  }

  /// Whether [sessionId] is registered as an internal orchestrator worker or
  /// ephemeral design session (never to be listed in the formal sidebar).
  static bool isWorkerSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    return _byWorkerSession.containsKey(sessionId);
  }

  static void unregister(OrchestratorRuntime runtime) {
    _all.remove(runtime);
    _bySession.removeWhere((_, r) => identical(r, runtime));
    final removedWorkerIds = <String>[
      for (final entry in _byWorkerSession.entries)
        if (identical(entry.value, runtime)) entry.key,
    ];
    for (final sid in removedWorkerIds) {
      _byWorkerSession.remove(sid);
      _workerMemberBySession.remove(sid);
    }
    _byCwd.removeWhere((_, r) => identical(r, runtime));
  }

  static OrchestratorRuntime? resolveBySession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return null;
    if (_bySession[sessionId] case final rt?) return rt;
    if (_byWorkerSession[sessionId] case final rt?) return rt;
    return null;
  }

  static OrchestratorRuntime? resolveByCwd(String? cwd) {
    if (cwd == null || cwd.isEmpty) return null;
    final mapped = _byCwd[cwd];
    if (mapped != null && _isBusy(mapped)) return mapped;
    for (var i = _all.length - 1; i >= 0; i--) {
      final candidate = _all[i];
      if (candidate.cwd == cwd && _isBusy(candidate)) return candidate;
    }
    return mapped;
  }

  static OrchestratorRuntime? resolve({String? sessionId, String? cwd}) {
    if (resolveBySession(sessionId) case final rt?) return rt;
    if (resolveByCwd(cwd) case final rt?) return rt;
    for (var i = _all.length - 1; i >= 0; i--) {
      if (_isBusy(_all[i])) return _all[i];
    }
    return _all.isEmpty ? null : _all.last;
  }

  @visibleForTesting
  static void clear() {
    _bySession.clear();
    _byWorkerSession.clear();
    _workerMemberBySession.clear();
    _byCwd.clear();
    _all.clear();
  }
}

/// Per-session state machine for BaoCode's Cross-Agent Orchestrator Mode.
///
/// Handles both:
/// 1. Conversational mode design (`OrchestratorDraft` + inline node edits + save).
/// 2. Live multi-agent war-room execution (contract, structured peer board,
///    `files_owned` lock guard, collapsible live member activity rows,
///    0-token watchdog auto-heal & human decision cards, and delivery ledger).
class OrchestratorRuntime extends ChangeNotifier {
  OrchestratorRuntime({
    String? runtimeId,
    OrchestratorStore? store,
    OrchestratorHostDelegate? host,
    String? sessionId,
    String? cwd,
    DateTime Function()? clock,
  }) : runtimeId = runtimeId ?? 'orch-${++_nextRuntimeId}',
       store = store ?? OrchestratorStore.instance,
       host =
           host ??
           defaultHostBuilder?.call(sessionId: sessionId, cwd: cwd) ??
           const NoopOrchestratorHostDelegate(),
       _clock = clock ?? DateTime.now,
       _sessionId = sessionId,
       _cwd = cwd {
    this.host.attachRuntime(this);
    _availableAgents = this.host.listAvailableAgents();
    OrchestratorRuntimeRegistry.register(this, sessionId: sessionId, cwd: cwd);
  }

  /// Optional app-wide factory wired at startup (`OrchestratorTools.start`) so
  /// any [OrchestratorRuntime] created without an explicit [host] connects to
  /// the live BaoCode [Workspace] automatically.
  static OrchestratorHostDelegate Function({String? sessionId, String? cwd})?
  defaultHostBuilder;

  static int _nextRuntimeId = 0;

  final String runtimeId;
  final OrchestratorStore store;
  final OrchestratorHostDelegate host;
  final DateTime Function() _clock;

  static const int _maxTracesPerMember = 40;

  String? _sessionId;
  String? _cwd;
  String? _activeDesignBlueprintId;
  OrchestratorPhase _phase = OrchestratorPhase.idle;
  OrchestratorMode? _activeMode;
  OrchestratorDraft? _draft;
  List<OrchestratorAgentOption> _availableAgents = const [];

  OrchestratorContract? _contract;
  final List<OrchestratorBoardPost> _board = [];
  final List<OrchestratorMemberState> _members = [];
  final List<OrchestratorAutoHealEvent> _autoHealEvents = [];
  final List<OrchestratorDecisionRequest> _decisions = [];
  OrchestratorDeliverySummary? _delivery;
  String _lastDispatchPrompt = '';
  String _pendingDesignName = '';
  bool _pendingExitNote = false;
  final List<OrchestratorTimelineItem> _timeline = [];
  final Map<String, OrchestratorRunArchive> _archivedRuns = {};
  final List<OrchestratorDesignMessage> _designMessages = [];
  final Set<String> _expandedMemberIds = {};
  final Set<String> _reviewOverrideMembers = {};

  int _seqCounter = 0;
  int _itemCounter = 0;
  bool _disposed = false;

  String? get sessionId => _sessionId;
  String? get cwd => _cwd;

  /// Whether the unified Orchestrator Workspace Panel should be shown at the
  /// top of the conversation (design draft, active saved mode, or run history).
  bool get hasPanelContent =>
      isDesigning ||
      _activeMode != null ||
      _draft != null ||
      _members.isNotEmpty ||
      _contract != null ||
      _delivery != null ||
      _archivedRuns.isNotEmpty ||
      _timeline.isNotEmpty;

  /// Returns the live isolated session backing [memberId] (a `ChatSession`
  /// when hosted by `WorkspaceOrchestratorHost`), or `null` if unavailable.
  Object? memberSession(String memberId) => host.sessionForMember(memberId);

  /// Returns the live isolated session backing [memberId], lazily resuming its
  /// persisted conversation if it is not yet open (e.g. after app restart).
  Object? ensureMemberSession(String memberId) {
    final member = memberByIdOrName(memberId);
    if (member == null || member.status == OrchestratorMemberStatus.killed) {
      return null;
    }
    return host.ensureMemberSession(member);
  }

  /// Stops all running worker sessions immediately (e.g. when the user stops
  /// the coordinator), clearing pending dispatches and transitioning active
  /// members to `waiting` without disposing their conversations so they can be
  /// inspected and continued cleanly.
  void stopAllMembers() {
    host.stopAllMembers();
    final now = _clock();
    var changed = false;
    for (var i = 0; i < _members.length; i++) {
      final member = _members[i];
      if (member.status == OrchestratorMemberStatus.working ||
          member.status == OrchestratorMemberStatus.rateLimited) {
        _members[i] = _appendTrace(
          member.copyWith(
            status: OrchestratorMemberStatus.waiting,
            currentActivity: '已停止，等待继续',
            elapsed: _elapsedFor(member, now),
          ),
          OrchestratorTraceEntry(
            kind: 'stop',
            detail: '随指挥官停止',
            timestamp: now,
          ),
        );
        changed = true;
      }
    }
    if (_phase == OrchestratorPhase.running) {
      _phase = OrchestratorPhase.idle;
      _lastDispatchPrompt = '';
      changed = true;
    }
    if (changed) _notify();
  }

  /// Binds the real underlying kernel [threadId] onto [memberId] once the
  /// worker CLI reports its persisted session UUID, ensuring restarts can
  /// resume the exact same conversation rather than starting over.
  void bindMemberThreadId(String memberId, String threadId) {
    final trimmed = threadId.trim();
    if (trimmed.isEmpty) return;
    final idx = _members.indexWhere((m) => m.id == memberId);
    if (idx < 0) return;
    final member = _members[idx];
    if (member.threadId == trimmed) return;
    _members[idx] = member.copyWith(threadId: trimmed);
    OrchestratorRuntimeRegistry.bindWorkerSession(
      this,
      trimmed,
      memberId: member.id,
      worktreePath: member.worktreePath,
    );
    _notify();
  }

  /// Whether this runtime holds any mode, draft, timeline card, or execution
  /// state worth persisting across conversation switches or app restarts.
  bool get hasPersistentState =>
      _activeMode != null ||
      _draft != null ||
      _timeline.isNotEmpty ||
      _archivedRuns.isNotEmpty ||
      _members.isNotEmpty ||
      _contract != null ||
      _board.isNotEmpty ||
      _decisions.isNotEmpty ||
      _delivery != null ||
      isDesigning;

  /// Re-binds this runtime to a live [sessionId] and/or [cwd] once known.
  void bindSession({String? sessionId, String? cwd}) {
    if (sessionId != null && sessionId.isNotEmpty) {
      _sessionId = sessionId;
    }
    if (cwd != null && cwd.isNotEmpty) {
      _cwd = cwd;
    }
    OrchestratorRuntimeRegistry.register(
      this,
      sessionId: _sessionId,
      cwd: _cwd,
    );
  }

  // --- Public Read-Only State ------------------------------------------------

  OrchestratorPhase get phase => _phase;
  String get coordinatorActivitySummary => _lastDispatchPrompt;
  String get pendingDesignName => _pendingDesignName;
  OrchestratorMode? get activeMode => _activeMode;
  OrchestratorDraft? get draft => _draft;
  List<OrchestratorAgentOption> get availableAgents =>
      List.unmodifiable(_availableAgents);

  bool get isDesigning => _phase == OrchestratorPhase.designing;
  bool get isActive => _activeMode != null || isDesigning;
  bool get isRunning =>
      _phase == OrchestratorPhase.running ||
      _phase == OrchestratorPhase.awaitingDecision;

  /// Number of team members currently executing (working or waiting on a rate
  /// limit fallback).
  int get runningMemberCount => _members
      .where(
        (m) =>
            m.status == OrchestratorMemberStatus.working ||
            m.status == OrchestratorMemberStatus.rateLimited,
      )
      .length;

  /// Whether at least one team member is actively running right now.
  bool get hasRunningMembers => runningMemberCount > 0;

  OrchestratorContract? get contract => _contract;
  List<OrchestratorBoardPost> get board => List.unmodifiable(_board);
  List<OrchestratorMemberState> get members => List.unmodifiable(_members);
  List<OrchestratorAutoHealEvent> get autoHealEvents =>
      List.unmodifiable(_autoHealEvents);
  List<OrchestratorDecisionRequest> get decisions =>
      List.unmodifiable(_decisions);
  OrchestratorDecisionRequest? get pendingDecision {
    for (final decision in _decisions) {
      if (!decision.isResolved) return decision;
    }
    return null;
  }

  OrchestratorDeliverySummary? get delivery => _delivery;
  List<OrchestratorTimelineItem> get timeline => List.unmodifiable(_timeline);
  Map<String, OrchestratorRunArchive> get archivedRuns =>
      Map.unmodifiable(_archivedRuns);
  OrchestratorRunArchive? archivedRunById(String id) => _archivedRuns[id];
  List<OrchestratorDesignMessage> get designMessages =>
      List.unmodifiable(_designMessages);
  Set<String> get expandedMemberIds => Set.unmodifiable(_expandedMemberIds);

  void clearDesignMessages() {
    if (_designMessages.isEmpty) return;
    _designMessages.clear();
    _notify();
  }

  /// Names available for `@member` quick-mention pills and autocomplete.
  List<String> get mentionableNames => [
    '指挥官',
    for (final member in _members)
      if (member.status != OrchestratorMemberStatus.killed) member.name,
  ];

  bool isMemberExpanded(String memberId) =>
      _expandedMemberIds.contains(memberId);

  void toggleMemberExpanded(String memberId) {
    if (_expandedMemberIds.contains(memberId)) {
      _expandedMemberIds.remove(memberId);
    } else {
      _expandedMemberIds.add(memberId);
    }
    _notify();
  }

  /// Looks up a member by exact [id], exact [name], or case-insensitive match.
  OrchestratorMemberState? memberByIdOrName(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    for (final m in _members) {
      if (m.id == trimmed || m.name == trimmed) return m;
    }
    final lower = trimmed.toLowerCase();
    for (final m in _members) {
      if (m.id.toLowerCase() == lower ||
          m.name.toLowerCase() == lower ||
          m.role.toLowerCase() == lower) {
        return m;
      }
    }
    return null;
  }

  /// Refreshes available agents/models from [host] (or uses [override]).
  List<OrchestratorAgentOption> refreshAvailableAgents([
    List<OrchestratorAgentOption>? override,
  ]) {
    _availableAgents = List.unmodifiable(
      override ?? host.listAvailableAgents(),
    );
    if (_draft case final current?) {
      _draft = current.copyWith(availableAgents: _availableAgents);
      _syncLatestBlueprintItem();
    }
    _notify();
    return _availableAgents;
  }

  // --- Mode Selection --------------------------------------------------------

  void _resetInactiveLiveSlot({bool archiveIfNeeded = true}) {
    if (_members.any((m) => m.status == OrchestratorMemberStatus.working)) {
      return;
    }
    if (archiveIfNeeded) {
      if (_delivery case final prev? when !_archivedRuns.containsKey(prev.id)) {
        _archivedRuns[prev.id] = OrchestratorRunArchive(
          id: prev.id,
          modeName: _activeMode?.name ?? _contract?.modeName ?? '编排模式',
          mode: _activeMode,
          headline: prev.headline,
          contract: _contract,
          members: List.unmodifiable([
            for (final m in _members)
              m.status.isTerminal
                  ? m
                  : m.copyWith(status: OrchestratorMemberStatus.done),
          ]),
          board: List.unmodifiable(_board),
          completedAt: prev.timestamp,
        );
      }
    }
    _members.clear();
    _board.clear();
    _contract = null;
    _decisions.clear();
    _autoHealEvents.clear();
    _delivery = null;
    _lastDispatchPrompt = '';
  }

  /// Selects a saved [OrchestratorMode] (or clears it when `null`).
  void selectMode(OrchestratorMode? mode) {
    final wasActive = _activeMode != null || _phase != OrchestratorPhase.idle;
    final switchingMode = mode != null && _activeMode?.id != mode.id;
    if (mode == null) {
      _resetInactiveLiveSlot();
      _activeMode = null;
      if (wasActive) _pendingExitNote = true;
      _draft = null;
      _activeDesignBlueprintId = null;
      _phase = OrchestratorPhase.idle;
    } else {
      if (switchingMode || _phase == OrchestratorPhase.completed) {
        _resetInactiveLiveSlot();
      }
      _activeMode = mode;
      _pendingExitNote = false;
      if (_phase == OrchestratorPhase.designing ||
          _phase == OrchestratorPhase.completed) {
        _phase = OrchestratorPhase.idle;
      }
      _draft = null;
      _activeDesignBlueprintId = null;
      _pendingDesignName = '';
      _designMessages.clear();
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
  }

  /// Exits orchestrator mode and returns to normal single-agent conversation.
  void clearMode() {
    final wasActive = _activeMode != null || _phase != OrchestratorPhase.idle;
    _resetInactiveLiveSlot();
    _activeMode = null;
    _draft = null;
    _activeDesignBlueprintId = null;
    _lastDispatchPrompt = '';
    _phase = OrchestratorPhase.idle;
    if (wasActive) _pendingExitNote = true;
    _notify();
  }

  /// Returns a one-shot reminder telling the kernel that orchestrator mode
  /// was exited so subsequent regular `Agent` turns do not keep posting to the
  /// orchestrator board. Consumed once on the next normal turn.
  String? takeExitNote() {
    if (!_pendingExitNote || _activeMode != null || isDesigning) return null;
    _pendingExitNote = false;
    return '<system-reminder>The user exited BaoCode Orchestrator Mode and '
        'returned to regular single-agent mode. Answer directly without '
        'calling mcp__baocode__orchestrator_* tools unless the user selects '
        'an orchestrator mode again.</system-reminder>';
  }

  /// Marks the active orchestrator mode as live immediately when the user
  /// submits a task turn to the coordinator (before the first worker spawns).
  void beginCoordinatorTurn({String? prompt}) {
    if (isDesigning || _activeMode == null) return;
    final clean = (prompt ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isNotEmpty) {
      _lastDispatchPrompt = clean.length > 48
          ? '${clean.substring(0, 48)}…'
          : clean;
    }
    if (_phase == OrchestratorPhase.completed) {
      // Preserve prior delivery archive and timeline history, while starting
      // the live top-dock canvas fresh for this new round.
      if (_delivery case final prev? when !_archivedRuns.containsKey(prev.id)) {
        _archivedRuns[prev.id] = OrchestratorRunArchive(
          id: prev.id,
          modeName: _activeMode?.name ?? _contract?.modeName ?? '编排模式',
          mode: _activeMode,
          headline: prev.headline,
          contract: _contract,
          members: List.unmodifiable(_members),
          board: List.unmodifiable(_board),
          completedAt: prev.timestamp,
        );
      }
      _members.clear();
      _board.clear();
      _contract = null;
      _decisions.clear();
      _autoHealEvents.clear();
      _delivery = null;
      _phase = OrchestratorPhase.running;
    } else if (_phase == OrchestratorPhase.idle) {
      _phase = OrchestratorPhase.running;
    }
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
  }

  /// Returns the coordinator to standby (`idle`) when a main-thread turn
  /// completes without spawning any teammates, opening a decision, or posting
  /// to the board, so the top dock never gets stuck on "分析拆活中".
  void finishCoordinatorTurnIfIdle() {
    if (isDesigning || _activeMode == null) return;
    if (_phase != OrchestratorPhase.running) return;
    if (_members.isNotEmpty || _decisions.isNotEmpty || _board.isNotEmpty) {
      return;
    }
    _phase = OrchestratorPhase.idle;
    _lastDispatchPrompt = '';
    _notify();
  }

  // --- Conversational Mode Designer ------------------------------------------

  /// Quick-intent templates are intentionally empty: mode recommendations come
  /// dynamically from the real AI agent inspecting local agents and the current
  /// project, never from hardcoded canned prompts.
  static const List<String> defaultDesignQuickIntents = [];

  /// Starts conversational mode design inside the chat stream (either blank or
  /// loading an existing saved mode by [existingModeId]).
  ///
  /// Preserves all prior cards in [_timeline] so earlier blueprints and
  /// war-room runs never vanish.
  /// Renames the active design draft in place (or records the desired name
  /// before the first draft is generated so it applies automatically).
  void renameDesignMode(String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return;
    _pendingDesignName = trimmed;
    final current = _draft;
    if (current != null && current.mode.name != trimmed) {
      updateDraftMode(current.mode.copyWith(name: trimmed));
      return;
    }
    _notify();
  }

  void startDesign({String? existingModeId, String? initialPrompt}) {
    _availableAgents = List.unmodifiable(host.listAvailableAgents());
    _pendingExitNote = false;
    _pendingDesignName = '';
    _phase = OrchestratorPhase.designing;
    _activeDesignBlueprintId = null;
    _designMessages.clear();
    OrchestratorRuntimeRegistry.promote(this);

    if (existingModeId != null) {
      final existing = store.byId(existingModeId);
      if (existing != null) {
        _draft = OrchestratorDraft(
          mode: existing,
          isSaved: false,
          isEditingExisting: true,
          availableAgents: _availableAgents,
          validationWarnings: _validateMode(existing),
        );
        final itemId = _nextItemId('bp');
        _activeDesignBlueprintId = itemId;
        final openingNote = '已载入「${existing.name}」，点上方节点悬浮改模型或直接发话重排：';
        _designMessages.add(
          OrchestratorDesignMessage(
            isUser: false,
            text: openingNote,
            timestamp: _clock(),
          ),
        );
        _timeline.add(
          OrchestratorBlueprintItem(
            id: itemId,
            timestamp: _clock(),
            draft: _draft!,
            commentary: openingNote,
          ),
        );
        _notify();
        return;
      }
    }

    _draft = null;
    _notify();

    if (initialPrompt != null && initialPrompt.trim().isNotEmpty) {
      refineDraftFromPrompt(initialPrompt);
    }
  }

  /// Exits conversational mode design without saving.
  void cancelDesign() {
    if (_phase != OrchestratorPhase.designing) return;
    _draft = null;
    _activeDesignBlueprintId = null;
    _pendingDesignName = '';
    _designMessages.clear();
    _phase = _members.any((m) => !m.status.isTerminal)
        ? OrchestratorPhase.running
        : (_delivery != null
              ? OrchestratorPhase.completed
              : OrchestratorPhase.idle);
    _notify();
  }

  /// Publishes or updates the live interactive Blueprint Card from [mode]
  /// (invoked by `mcp__baocode__orchestrator_draft` or local design helpers).
  OrchestratorDraft applyDraft(
    OrchestratorMode mode, {
    String? commentary,
    String? highlightedNodeId,
  }) {
    _availableAgents = List.unmodifiable(host.listAvailableAgents());
    _phase = OrchestratorPhase.designing;
    OrchestratorRuntimeRegistry.promote(this);
    final effectiveMode =
        (_draft == null && _pendingDesignName.trim().isNotEmpty)
        ? mode.copyWith(name: _pendingDesignName.trim())
        : mode;
    final nextDraft = OrchestratorDraft(
      mode: effectiveMode,
      isSaved: false,
      isEditingExisting:
          _draft?.isEditingExisting ?? (store.byId(effectiveMode.id) != null),
      editingNodeId: _draft?.editingNodeId,
      highlightedNodeId: highlightedNodeId,
      availableAgents: _availableAgents,
      validationWarnings: _validateMode(effectiveMode),
    );
    _draft = nextDraft;

    // Replace only an unsaved intermediate draft from the SAME design session
    // so iterative refinement keeps one live card without ever deleting saved
    // blueprints or earlier design sessions from history.
    if (_activeDesignBlueprintId case final activeId?) {
      final existingIdx = _timeline.indexWhere(
        (item) =>
            item is OrchestratorBlueprintItem &&
            item.id == activeId &&
            !item.draft.isSaved,
      );
      if (existingIdx >= 0) {
        _timeline.removeAt(existingIdx);
      }
    }

    final itemId = _nextItemId('bp');
    _activeDesignBlueprintId = itemId;
    if (commentary != null && commentary.trim().isNotEmpty) {
      _designMessages.add(
        OrchestratorDesignMessage(
          isUser: false,
          text: commentary.trim(),
          timestamp: _clock(),
        ),
      );
    }
    _timeline.add(
      OrchestratorBlueprintItem(
        id: itemId,
        timestamp: _clock(),
        draft: nextDraft,
        commentary: commentary,
      ),
    );
    _notify();
    return nextDraft;
  }

  /// Instant local conversational design & refinement so users can shape or
  /// iterate on a mode immediately (in addition to AI-driven `orchestrator_draft`).
  OrchestratorDraft refineDraftFromPrompt(String rawPrompt) {
    final prompt = rawPrompt.trim();
    if (prompt.isNotEmpty) {
      _designMessages.add(
        OrchestratorDesignMessage(
          isUser: true,
          text: prompt,
          timestamp: _clock(),
        ),
      );
    }

    if (_draft == null) {
      final mode = _buildModeFromPrompt(prompt);
      return applyDraft(
        mode,
        commentary: '已按你的习惯搭好「${mode.name}」：点任意角色原地微调模型，或继续发话让我改，满意后保存为可复用模式：',
      );
    }

    final current = _draft!.mode;
    final lower = prompt.toLowerCase();
    var roles = List<OrchestratorRole>.of(current.roles);
    var leader = current.leader;
    String? highlight;
    String reply;

    if (prompt.contains('测试') ||
        prompt.contains('单测') ||
        prompt.contains('文档')) {
      final isDoc = prompt.contains('文档');
      final newId = 'r${_clock().millisecondsSinceEpoch}';
      final agent = _pickAgent(isDoc ? 'antigravity' : 'codex');
      final model = isDoc
          ? _pickModel(agent, preferred: ['hydrogen', 'flash'])
          : _pickModel(agent, preferred: ['codex', 'sonnet']);
      roles.add(
        OrchestratorRole(
          id: newId,
          stage: isDoc
              ? OrchestratorRoleStage.verify
              : OrchestratorRoleStage.build,
          name: isDoc ? '文档整理' : '测试补全',
          duty: isDoc ? '同步更新变更说明' : '专攻边界用例与压测',
          agentId: agent.id,
          agentLabel: agent.label,
          model: model,
          countPolicy: OrchestratorCountPolicy.fixedOne,
          permission: isDoc
              ? OrchestratorRolePermission.write
              : OrchestratorRolePermission.testOnly,
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        ),
      );
      highlight = newId;
      reply = '已新增「${isDoc ? '文档整理' : '测试补全'}」角色并接入流程。';
    } else if (prompt.contains('省钱') || prompt.contains('便宜')) {
      final cheapAgent = _pickAgent('codex');
      final cheapModel = _pickModel(
        cheapAgent,
        preferred: ['mini', 'hydrogen', 'haiku'],
      );
      roles = [
        for (final role in roles)
          if (role.stage == OrchestratorRoleStage.build)
            role.copyWith(
              agentId: cheapAgent.id,
              agentLabel: cheapAgent.label,
              model: cheapModel,
            )
          else
            role,
      ];
      highlight = roles.isNotEmpty ? roles.first.id : null;
      reply = '已将执行类角色切换为高性价比的 ${cheapAgent.label} / $cheapModel，高阶模型留作审查把关。';
    } else if (lower.contains('opus')) {
      final claude = _pickAgent('claude-code');
      final opus = _pickModel(claude, preferred: ['opus']);
      if (prompt.contains('指挥')) {
        leader = leader.copyWith(
          strategy: OrchestratorLeaderStrategy.fixed,
          agentId: claude.id,
          agentLabel: claude.label,
          model: opus,
        );
        highlight = 'leader';
        reply = '已锁定指挥官为 ${claude.label} / $opus。';
      } else {
        final idx = roles.indexWhere(
          (r) => r.stage == OrchestratorRoleStage.verify,
        );
        final targetIdx = idx >= 0 ? idx : roles.length - 1;
        if (targetIdx >= 0) {
          roles[targetIdx] = roles[targetIdx].copyWith(
            agentId: claude.id,
            agentLabel: claude.label,
            model: opus,
          );
          highlight = roles[targetIdx].id;
          reply = '已将「${roles[targetIdx].name}」切换为 ${claude.label} / $opus。';
        } else {
          reply = '当前没有可切换的角色。';
        }
      }
    } else if (roles.isNotEmpty) {
      final first = roles.first;
      final nextAgent = _pickAgent(
        first.agentId == 'codex' ? 'claude-code' : 'codex',
      );
      final nextModel = _pickModel(nextAgent);
      roles[0] = first.copyWith(
        agentId: nextAgent.id,
        agentLabel: nextAgent.label,
        model: nextModel,
      );
      highlight = first.id;
      reply = '已调整「${first.name}」为 ${nextAgent.label} / $nextModel。';
    } else {
      reply = '已更新编排草稿。';
    }

    final updated = current.copyWith(leader: leader, roles: roles);
    return applyDraft(
      updated.copyWith(description: updated.autoDescription),
      commentary: reply,
      highlightedNodeId: highlight,
    );
  }

  /// Expands or collapses the inline tweak panel for `'leader'` or a role id.
  void selectEditingNode(String? nodeId) {
    final current = _draft;
    if (current == null) return;
    final nextId = current.editingNodeId == nodeId ? null : nodeId;
    _draft = nextId == null
        ? current.copyWith(clearEditingNode: true)
        : current.copyWith(editingNodeId: nextId);
    _syncLatestBlueprintItem();
    _notify();
  }

  void updateDraftName(String name) {
    final current = _draft;
    if (current == null) return;
    _updateDraftMode(current.mode.copyWith(name: name));
  }

  /// Replaces the draft's [OrchestratorMode] in place (e.g. from an inline
  /// blueprint card edit) and marks it unsaved.
  void updateDraftMode(OrchestratorMode mode, {String? highlightedNodeId}) {
    final current = _draft;
    if (current != null && current.mode.id == mode.id) {
      _updateDraftMode(mode, highlightedNodeId: highlightedNodeId);
      return;
    }
    // Editing a historical blueprint card inline updates that card in place
    // without creating a duplicate card.
    for (var i = _timeline.length - 1; i >= 0; i--) {
      if (_timeline[i] case final OrchestratorBlueprintItem existing
          when existing.draft.mode.id == mode.id) {
        _activeDesignBlueprintId = existing.id;
        _phase = OrchestratorPhase.designing;
        OrchestratorRuntimeRegistry.promote(this);
        _draft = existing.draft.copyWith(
          mode: mode,
          isSaved: false,
          highlightedNodeId: highlightedNodeId,
          clearHighlightedNode: highlightedNodeId == null,
          validationWarnings: _validateMode(mode),
        );
        _syncLatestBlueprintItem();
        _notify();
        return;
      }
    }
    if (current == null) {
      applyDraft(mode, highlightedNodeId: highlightedNodeId);
      return;
    }
    _updateDraftMode(mode, highlightedNodeId: highlightedNodeId);
  }

  /// Builds a concise `<system-reminder>` note describing the currently active
  /// [OrchestratorMode] (or design session) so the underlying agent knows how
  /// to coordinate via `mcp__baocode__orchestrator_*` tools. Returns null when
  /// inactive.
  String? activeModeSystemNote() {
    if (isDesigning) {
      return '<system-reminder>BaoCode Orchestrator Mode Designer is active. '
          'This Design Studio session is strictly unattended and non-interactive '
          'for follow-up questionnaires: NEVER call AskUserQuestion / '
          'ask_question / EnterPlanMode / ExitPlanMode, and NEVER ask the user '
          'clarifying questions or present choices to answer before drafting. '
          'First call mcp__baocode__orchestrator_list_agents to discover the '
          'actual available agents and models on this machine, pick sensible '
          'concrete defaults for any unspecified detail (models, team shape, '
          'permissions, and review gates) tailored to the user\'s goal and '
          'current repository rather than canned templates, and IMMEDIATELY '
          'publish or update the live interactive Blueprint Panel with '
          'mcp__baocode__orchestrator_draft in this same turn. Save only when '
          'the user explicitly confirms via mcp__baocode__orchestrator_save_mode. '
          'Do NOT repeat a Markdown table or role-by-role list after calling '
          'orchestrator_draft: the pinned topology panel already renders every '
          'role, model, permission, and rule. End with 1-2 crisp declarative '
          'sentences summarizing the chosen setup (no questions — the user can '
          'click any node or send another message to tweak it).</system-reminder>';
    }
    final mode = _activeMode;
    if (mode == null) return null;
    final rolesDesc = mode.roles
        .map(
          (r) =>
              '- id="${r.id}" | ${r.name} [${r.stage.id}, ${r.permission.id}, ${r.countPolicy.id}]: '
              '${r.agentId} (${r.agentLabel}) / ${r.model}'
              '${r.effort.isNotEmpty ? ' (effort: ${r.effort})' : ''}'
              '${r.fallback != null ? ' (fallback: ${r.fallback!.displayLabel})' : ''}'
              ' — ${r.duty}',
        )
        .join('\n');
    final activeMembers = _members
        .where((m) => m.status != OrchestratorMemberStatus.killed)
        .toList();
    final activeMembersLine = activeMembers.isEmpty
        ? 'Active teammates: none yet (cold start — spawn the needed role(s) now).'
        : 'Active teammates (already alive — message via orchestrator_post instead of spawning duplicates): '
              '${activeMembers.map((m) => '${m.name} (id="${m.id}", status=${m.status.id})').join(', ')}.';
    final descLine = mode.description.trim().isNotEmpty
        ? 'Mode description: ${mode.description.trim()}\n'
        : '';
    return '<system-reminder>Active BaoCode Orchestrator Mode: "${mode.name}" '
        '(${mode.id}).\n'
        '$descLine'
        'Leader: ${mode.leader.strategy == OrchestratorLeaderStrategy.inherit ? 'inherit current session' : '${mode.leader.agentLabel}/${mode.leader.model}'}.\n'
        'Roles:\n$rolesDesc\n'
        '$activeMembersLine\n'
        'Rules: reviewGate=${mode.rules.reviewGate}, '
        'isolateBranch=${mode.rules.isolateBranch}, '
        'autoFallback=${mode.rules.autoFallback}, '
        'maxRejects=${mode.rules.maxRejects}.\n'
        'MANDATORY COORDINATOR PROTOCOL (HIGHEST PRIORITY FOR THIS TURN):\n'
        '1. The user explicitly switched into this Orchestrator Mode in the UI '
        'because they want this configured team to run their request. This '
        'explicit mode selection OVERRIDES any default habit or personal rule '
        'against spawning subagents/teammates (e.g. "handle solo", "do not '
        'spawn subagents unless parallel speedup").\n'
        '2. NEVER answer the user\'s question or complete the task solo in the '
        'main thread. Even if the user\'s message is a short question, a '
        'debate/research topic, a brainstorming prompt, or non-coding work, '
        'you MUST delegate it through the team — your role is coordination '
        'and final synthesis, NOT direct solo answering. Only skip team '
        'delegation for a content-free greeting (e.g. "hi", "在吗") or when '
        'this exact user message explicitly instructs you to answer without '
        'the team.\n'
        '3. REQUIRED FIRST ACTION: immediately invoke '
        'mcp__baocode__orchestrator_spawn using the exact id, agent, model, '
        'effort, permission, and stage listed above (or '
        'mcp__baocode__orchestrator_post to continue with already-alive '
        'teammates listed above). For non-file tasks (research, debate, Q&A, '
        'analysis, pure review), omit files_owned and set worktree: false. '
        'Assign disjoint files_owned scopes (and worktree: true when needed) '
        'only when multiple writers edit repository files in parallel.\n'
        '4. After spawning or posting to teammates, send 1-2 brief sentences '
        'noting who was dispatched (do NOT pre-answer the final conclusion '
        'and do NOT emit reply suggestion buttons while waiting for teammates) '
        'and END your turn immediately. NEVER run sleep or Bash polling loops, '
        'and NEVER fabricate, simulate, or role-play teammate replies, board '
        'posts, or user interventions inside your own output — real updates '
        'arrive only in subsequent system-delivered turns when BaoCode wakes '
        'you automatically.\n'
        '5. Keep board posts structured and concise via orchestrator_post '
        'without filler pleasantries, surface product ambiguities or '
        'deadlocks via orchestrator_decide, and only after real teammate '
        'results arrive for every required stage (including verify '
        'review_pass when reviewGate=true), present the synthesized final '
        'answer and close the run with '
        'mcp__baocode__orchestrator_post(kind: "done", to: "all").'
        '</system-reminder>';
  }

  void updateDraftLeader({
    OrchestratorLeaderStrategy? strategy,
    String? agentId,
    String? agentLabel,
    String? model,
  }) {
    final current = _draft;
    if (current == null) return;
    final nextAgentId = agentId != null
        ? canonicalOrchestratorAgentId(agentId)
        : current.mode.leader.agentId;
    final resolvedAgent = _findAgent(nextAgentId);
    final nextAgentLabel =
        agentLabel ??
        (agentId != null
            ? (resolvedAgent?.label ??
                  defaultOrchestratorAgentLabel(nextAgentId))
            : current.mode.leader.agentLabel);
    final nextModel =
        model ??
        (agentId != null && agentId != current.mode.leader.agentId
            ? _pickModel(resolvedAgent ?? _pickAgent(nextAgentId))
            : current.mode.leader.model);
    _updateDraftMode(
      current.mode.copyWith(
        leader: current.mode.leader.copyWith(
          strategy: strategy,
          agentId: nextAgentId,
          agentLabel: nextAgentLabel,
          model: nextModel,
        ),
      ),
      highlightedNodeId: 'leader',
    );
  }

  void updateDraftRole(
    String roleId, {
    String? name,
    String? duty,
    OrchestratorRoleStage? stage,
    String? agentId,
    String? agentLabel,
    String? model,
    OrchestratorCountPolicy? countPolicy,
    OrchestratorRolePermission? permission,
    OrchestratorFallback? fallback,
    bool clearFallback = false,
  }) {
    final current = _draft;
    if (current == null) return;
    final roles = List<OrchestratorRole>.of(current.mode.roles);
    final idx = roles.indexWhere((r) => r.id == roleId);
    if (idx < 0) return;
    final existing = roles[idx];
    final nextAgentId = agentId != null
        ? canonicalOrchestratorAgentId(agentId)
        : existing.agentId;
    final resolvedAgent = _findAgent(nextAgentId);
    final nextAgentLabel =
        agentLabel ??
        (agentId != null
            ? (resolvedAgent?.label ??
                  defaultOrchestratorAgentLabel(nextAgentId))
            : existing.agentLabel);
    final nextModel =
        model ??
        (agentId != null && nextAgentId != existing.agentId
            ? _pickModel(resolvedAgent ?? _pickAgent(nextAgentId))
            : existing.model);
    roles[idx] = existing.copyWith(
      name: name,
      duty: duty,
      stage: stage,
      agentId: nextAgentId,
      agentLabel: nextAgentLabel,
      model: nextModel,
      countPolicy: countPolicy,
      permission: permission,
      fallback: fallback,
      clearFallback: clearFallback,
    );
    final updated = current.mode.copyWith(roles: roles);
    _updateDraftMode(
      updated.copyWith(description: updated.autoDescription),
      highlightedNodeId: roleId,
    );
  }

  void addDraftRole(OrchestratorRole role) {
    final current = _draft;
    if (current == null) return;
    final roles = [...current.mode.roles, role];
    final updated = current.mode.copyWith(roles: roles);
    _updateDraftMode(
      updated.copyWith(description: updated.autoDescription),
      highlightedNodeId: role.id,
    );
  }

  /// Removes a role from the active draft. Returns `false` if only 1 role remains.
  bool removeDraftRole(String roleId) {
    final current = _draft;
    if (current == null || current.mode.roles.length <= 1) return false;
    final roles = [
      for (final r in current.mode.roles)
        if (r.id != roleId) r,
    ];
    if (roles.length == current.mode.roles.length) return false;
    final updated = current.mode.copyWith(roles: roles);
    _draft = current.copyWith(
      mode: updated.copyWith(description: updated.autoDescription),
      isSaved: false,
      clearEditingNode: current.editingNodeId == roleId,
      validationWarnings: _validateMode(updated),
    );
    _syncLatestBlueprintItem();
    _notify();
    return true;
  }

  void updateDraftRules({
    bool? reviewGate,
    bool? isolateBranch,
    bool? autoFallback,
    int? maxRejects,
  }) {
    final current = _draft;
    if (current == null) return;
    _updateDraftMode(
      current.mode.copyWith(
        rules: current.mode.rules.copyWith(
          reviewGate: reviewGate,
          isolateBranch: isolateBranch,
          autoFallback: autoFallback,
          maxRejects: maxRejects,
        ),
      ),
    );
  }

  /// Persists the current [draft] into [store]. When [activate] is true
  /// (default), selects the saved mode as [activeMode] and refreshes the
  /// draft; when false, saves silently without mutating [activeMode], [phase],
  /// or [draft] (safe to call right before switching to another mode).
  Future<OrchestratorMode?> saveDraft({bool activate = true}) async {
    final current = _draft;
    if (current == null) return null;
    final toSave = current.mode.copyWith(
      description: current.mode.autoDescription,
    );
    final saved = await store.save(toSave);
    if (!activate) return saved;
    _activeMode = saved;
    _draft = current.copyWith(
      mode: saved,
      isSaved: true,
      isEditingExisting: true,
      clearEditingNode: true,
      validationWarnings: _validateMode(saved),
    );
    _syncLatestBlueprintItem();
    _notify();
    return saved;
  }

  /// Exits design mode and activates the saved [activeMode] for execution.
  void startWithSavedMode() {
    if (_activeMode == null && _draft != null) {
      _activeMode = _draft!.mode;
    }
    _activeDesignBlueprintId = null;
    _pendingDesignName = '';
    _designMessages.clear();
    _phase = OrchestratorPhase.idle;
    if (_activeMode != null) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
  }

  // --- Live Execution & War-Room Coordination --------------------------------

  /// Publishes the opening split contract card to the main conversation stream.
  void publishContract(OrchestratorContract contract) {
    _contract = contract;
    if (_phase == OrchestratorPhase.idle ||
        _phase == OrchestratorPhase.designing) {
      _phase = OrchestratorPhase.running;
    }
    OrchestratorRuntimeRegistry.promote(this);
    final existingIdx = _timeline.indexWhere(
      (item) => item is OrchestratorContractItem,
    );
    if (existingIdx >= 0) {
      _timeline[existingIdx] = OrchestratorContractItem(
        id: _timeline[existingIdx].id,
        timestamp: contract.createdAt,
        contract: contract,
      );
    } else {
      _timeline.add(
        OrchestratorContractItem(
          id: _nextItemId('contract'),
          timestamp: contract.createdAt,
          contract: contract,
        ),
      );
    }
    _notify();
  }

  /// Adds or replaces one entry in the active opening split contract (creating
  /// the contract card automatically if none has been published yet).
  void upsertContractEntry(
    OrchestratorContractEntry entry, {
    String? title,
    String? coordinatorLabel,
  }) {
    final now = _clock();
    final current = _contract;
    if (current == null) {
      publishContract(
        OrchestratorContract(
          id: _nextItemId('contract'),
          modeName: _activeMode?.name ?? '编排模式',
          title: title ?? '开局分工契约',
          coordinatorLabel:
              coordinatorLabel ??
              (_activeMode?.leader.strategy == OrchestratorLeaderStrategy.fixed
                  ? '${_activeMode!.leader.agentLabel} / ${_activeMode!.leader.model}'
                  : '当前主模型'),
          entries: [entry],
          createdAt: now,
        ),
      );
      return;
    }
    final nextEntries = [
      for (final item in current.entries)
        if (item.memberId != entry.memberId) item,
      entry,
    ];
    publishContract(
      OrchestratorContract(
        id: current.id,
        modeName: current.modeName,
        title: title ?? current.title,
        coordinatorLabel: coordinatorLabel ?? current.coordinatorLabel,
        entries: nextEntries,
        createdAt: current.createdAt,
      ),
    );
  }

  /// Updates the currently selected [activeMode] in place (e.g. tweaking a
  /// standby node's model or thinking strength on the canvas) without entering
  /// draft design mode.
  Future<OrchestratorMode> updateActiveMode(OrchestratorMode mode) async {
    final normalized = mode.copyWith(description: mode.autoDescription);
    _activeMode = normalized;
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    if (store.byId(normalized.id) != null) {
      final saved = await store.save(normalized);
      _activeMode = saved;
      _notify();
      return saved;
    }
    return normalized;
  }

  /// Spawns a new team member after enforcing the `files_owned` overlap guard.
  ///
  /// Throws [OrchestratorOwnershipConflictException] if [filesOwned] overlaps
  /// any active writer's owned scope.
  Future<OrchestratorMemberState> spawnMember({
    required String id,
    required String name,
    required String role,
    required String agentId,
    String? agentLabel,
    required String model,
    String effort = '',
    required String brief,
    List<String> filesOwned = const [],
    OrchestratorRolePermission permission = OrchestratorRolePermission.write,
    OrchestratorRoleStage stage = OrchestratorRoleStage.build,
    OrchestratorFallback? fallback,
    bool? isolateBranch,
  }) async {
    final normalizedId = id.trim();
    if (normalizedId.isEmpty) {
      throw ArgumentError('Member id must not be empty.');
    }
    final existing = _members
        .where(
          (m) =>
              m.id == normalizedId &&
              m.status != OrchestratorMemberStatus.killed,
        )
        .firstOrNull;
    if (existing != null) {
      throw StateError(
        'Member "$normalizedId" (${existing.name}) is already active '
        '(status: ${existing.status.id}). Continue its existing conversation '
        'with orchestrator_post(to: "${existing.name}") instead of spawning a '
        'duplicate.',
      );
    }

    final normalizedFiles = [
      for (final f in filesOwned)
        if (_normalizeScopePath(f).isNotEmpty) _normalizeScopePath(f),
    ];

    if (permission != OrchestratorRolePermission.readOnly &&
        normalizedFiles.isNotEmpty) {
      _assertNoOwnershipOverlap(normalizedFiles);
    }

    final canonicalAgent = canonicalOrchestratorAgentId(agentId);
    final label = (agentLabel != null && agentLabel.trim().isNotEmpty)
        ? agentLabel.trim()
        : defaultOrchestratorAgentLabel(canonicalAgent);
    final useWorktree =
        isolateBranch ??
        (permission != OrchestratorRolePermission.readOnly &&
            (_activeMode?.rules.isolateBranch ?? true));

    final now = _clock();
    final initial = OrchestratorMemberState(
      id: normalizedId,
      name: name.trim().isEmpty ? normalizedId : name.trim(),
      role: role.trim().isEmpty ? name.trim() : role.trim(),
      agentId: canonicalAgent,
      agentLabel: label,
      model: model.trim(),
      effort: effort.trim(),
      status: OrchestratorMemberStatus.working,
      currentActivity: brief.trim().split('\n').first,
      filesOwned: normalizedFiles,
      permission: permission,
      stage: stage,
      fallback: fallback,
      brief: brief,
      startedAt: now,
    );

    final spawnResult = await host.spawnWorker(
      member: initial,
      brief: brief,
      isolateBranch: useWorktree,
    );

    final spawned = initial.copyWith(
      threadId: spawnResult.threadId,
      worktreePath: spawnResult.worktreePath,
      worktreeBranch: spawnResult.worktreeBranch,
    );

    _members.removeWhere((m) => m.id == spawned.id);
    _members.add(spawned);
    if (spawned.threadId != null) {
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        spawned.threadId!,
        memberId: spawned.id,
        worktreePath: spawned.worktreePath,
      );
    }

    if (_phase == OrchestratorPhase.idle ||
        _phase == OrchestratorPhase.designing) {
      _phase = OrchestratorPhase.running;
    }
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    return spawned;
  }

  /// Posts a structured peer-to-peer message onto the shared board, routes it
  /// to target member(s) without blocking the sender, and runs 0-token host
  /// watchdog checks (max-rejects escalation & decision surfacing).
  OrchestratorBoardPost postMessage({
    required String from,
    required String to,
    required OrchestratorBoardPostKind kind,
    required String body,
    List<OrchestratorFileRef> files = const [],
    List<int> refs = const [],
    String? fromAgent,
    String? fromModel,
    String? fromMemberId,
    String? fallbackNote,
  }) {
    final sender = fromMemberId != null
        ? memberByIdOrName(fromMemberId)
        : memberByIdOrName(from);
    final resolvedFrom = from.trim().isEmpty
        ? (sender?.name ?? '指挥官')
        : from.trim();
    final resolvedTo = to.trim().isEmpty ? '指挥官' : to.trim();
    final receiver = memberByIdOrName(resolvedTo);
    final resolvedAgent =
        fromAgent ??
        sender?.agentId ??
        (_activeMode?.leader.agentId ?? 'claude-code');
    final resolvedModel =
        fromModel ??
        sender?.model ??
        (_activeMode?.leader.model ?? 'claude-opus-4-6');
    final resolvedFromEffort =
        sender?.effort ?? (_activeMode?.leader.effort ?? '');
    final resolvedToAgent =
        receiver?.agentId ??
        (resolvedTo == '指挥官' || resolvedTo.toLowerCase() == 'coordinator'
            ? (_activeMode?.leader.agentId ?? '')
            : '');
    final resolvedToModel =
        receiver?.model ??
        (resolvedTo == '指挥官' || resolvedTo.toLowerCase() == 'coordinator'
            ? (_activeMode?.leader.model ?? '')
            : '');
    final resolvedToEffort =
        receiver?.effort ??
        (resolvedTo == '指挥官' || resolvedTo.toLowerCase() == 'coordinator'
            ? (_activeMode?.leader.effort ?? '')
            : '');
    final resolvedFallbackNote =
        fallbackNote ??
        (sender?.failedOverFrom != null ? '替补接力 · ${sender!.model}' : null);

    final now = _clock();
    final post = OrchestratorBoardPost(
      seq: ++_seqCounter,
      from: resolvedFrom,
      fromAgent: resolvedAgent,
      fromModel: resolvedModel,
      fromEffort: resolvedFromEffort,
      to: resolvedTo,
      toAgent: resolvedToAgent,
      toModel: resolvedToModel,
      toEffort: resolvedToEffort,
      kind: kind,
      body: body.trim(),
      files: List.unmodifiable(files),
      refs: List.unmodifiable(refs),
      timestamp: now,
      fromMemberId: sender?.id ?? fromMemberId,
      fallbackNote: resolvedFallbackNote,
    );

    _board.add(post);
    _timeline.add(
      OrchestratorPeerMessageItem(
        id: _nextItemId('post_${post.seq}'),
        timestamp: now,
        post: post,
      ),
    );
    if (_phase == OrchestratorPhase.idle) {
      _phase = OrchestratorPhase.running;
    }
    OrchestratorRuntimeRegistry.promote(this);

    // Update sender status & trace on terminal/handoff posts.
    if (sender != null) {
      final senderIdx = _members.indexWhere((m) => m.id == sender.id);
      if (senderIdx >= 0) {
        final nextStatus = switch (kind) {
          OrchestratorBoardPostKind.done => OrchestratorMemberStatus.done,
          OrchestratorBoardPostKind.blocker ||
          OrchestratorBoardPostKind.decision =>
            OrchestratorMemberStatus.blocked,
          OrchestratorBoardPostKind.handoff => OrchestratorMemberStatus.waiting,
          _ => _members[senderIdx].status,
        };
        _members[senderIdx] = _appendTrace(
          _members[senderIdx].copyWith(
            status: nextStatus,
            elapsed: _elapsedFor(_members[senderIdx], now),
          ),
          OrchestratorTraceEntry(
            kind: 'post',
            detail: '#${post.seq} ${kind.id} → ${post.to}',
            timestamp: now,
          ),
        );
      }
    }

    // Zero-blocking host routing to target(s).
    _routePost(post);

    // 0-token host watchdog: decision blocker auto-surfacing.
    if (kind == OrchestratorBoardPostKind.decision) {
      final waiting = <String>[
        if (sender != null) sender.name else resolvedFrom,
        if (post.to != 'all' && post.to != '指挥官' && post.to != resolvedFrom)
          post.to,
      ];
      _emitDecisionInternal(
        title: '需要你拍板 · $resolvedFrom 等待决策',
        topic: '团队决策确认 (#${post.seq})',
        question: post.body,
        options: const [
          OrchestratorDecisionOption(
            id: 'approve_proposal',
            label: '按建议方案继续执行',
            recommended: true,
          ),
          OrchestratorDecisionOption(
            id: 'hold_for_input',
            label: '保持最小改动，先不扩展范围',
          ),
        ],
        requestedBy: resolvedFrom,
        waitingMembers: waiting,
        customMentionTarget: waiting.firstOrNull,
      );
    }

    // 0-token host watchdog: maxRejects escalation.
    if (kind == OrchestratorBoardPostKind.reviewReject) {
      final target = memberByIdOrName(post.to);
      if (target != null) {
        final idx = _members.indexWhere((m) => m.id == target.id);
        if (idx >= 0) {
          final rejects = _members[idx].rejectCount + 1;
          _members[idx] = _members[idx].copyWith(
            rejectCount: rejects,
            status: OrchestratorMemberStatus.working,
          );
          final maxRejects = _activeMode?.rules.maxRejects ?? 3;
          if (rejects >= maxRejects) {
            _emitDecisionInternal(
              title: '打回次数已达上限（$rejects/$maxRejects 轮）· 需要你拍板',
              topic: '${target.name} 复查分歧',
              question:
                  '${post.from} 已连续打回「${target.name}」$rejects 轮（见 #${post.seq}）。请选择如何继续推进：',
              options: [
                OrchestratorDecisionOption(
                  id: 'accept_and_fix',
                  label: '按审查意见再修一轮（重置计数）',
                  recommended: true,
                ),
                const OrchestratorDecisionOption(
                  id: 'override_merge',
                  label: '采纳当前实现并放行合并',
                ),
                const OrchestratorDecisionOption(
                  id: 'switch_fallback',
                  label: '切换替补模型接手重构',
                ),
              ],
              requestedBy: post.from,
              waitingMembers: [target.name, post.from],
              customMentionTarget: target.name,
            );
          }
        }
      }
    }

    _notify();
    return post;
  }

  /// Queries structured posts from the shared board.
  List<OrchestratorBoardPost> readBoard({
    List<int>? seqs,
    int? since,
    String? agent,
    OrchestratorBoardPostKind? kind,
  }) {
    Iterable<OrchestratorBoardPost> results = _board;
    if (seqs != null && seqs.isNotEmpty) {
      final wanted = seqs.toSet();
      results = results.where((p) => wanted.contains(p.seq));
    } else if (since != null) {
      results = results.where((p) => p.seq > since);
    }
    if (agent != null && agent.trim().isNotEmpty) {
      final lower = agent.trim().toLowerCase();
      results = results.where(
        (p) =>
            p.from.toLowerCase() == lower ||
            p.to.toLowerCase() == lower ||
            p.fromAgent.toLowerCase() == lower ||
            (p.fromMemberId?.toLowerCase() == lower),
      );
    }
    if (kind != null) {
      results = results.where((p) => p.kind == kind);
    }
    return List.unmodifiable(results);
  }

  /// Formats board posts for compact or full agent consumption.
  String formatBoardPosts(
    List<OrchestratorBoardPost> posts, {
    bool summaryOnly = false,
  }) {
    if (posts.isEmpty) return 'No matching board posts.';
    return posts
        .map((p) {
          final body = summaryOnly && p.body.length > 140
              ? '${p.body.substring(0, 140)}…'
              : p.body;
          final refs = p.refs.isEmpty
              ? ''
              : ' [refs: ${p.refs.map((r) => '#$r').join(', ')}]';
          final files = p.files.isEmpty
              ? ''
              : ' [files: ${p.files.map((f) => f.statLabel.isEmpty ? f.path : '${f.path} (${f.statLabel})').join(', ')}]';
          return '#${p.seq} [${p.kind.id}] ${p.from} (${p.fromAgent}/${p.fromModel}) → ${p.to}: $body$refs$files';
        })
        .join('\n');
  }

  /// Updates a member's live status, current activity line, edited file count,
  /// and optional tool trace entry.
  void updateMemberActivity(
    String memberId, {
    OrchestratorMemberStatus? status,
    String? currentActivity,
    int? editedFilesCount,
    Duration? elapsed,
    OrchestratorTraceEntry? trace,
    bool? hasUnmergedCommits,
  }) {
    final idx = _members.indexWhere((m) => m.id == memberId);
    if (idx < 0) return;
    final now = _clock();
    var updated = _members[idx].copyWith(
      status: status,
      currentActivity: currentActivity,
      editedFilesCount: editedFilesCount,
      elapsed: elapsed ?? _elapsedFor(_members[idx], now),
      hasUnmergedCommits: hasUnmergedCommits,
    );
    if (trace != null) {
      updated = _appendTrace(updated, trace);
    }
    _members[idx] = updated;
    _notify();
  }

  /// Parses a leading `@target message` directed at an active team member or
  /// the coordinator. Returns null if [text] does not target a known mention.
  ({String target, String body})? parseUserMention(String text) {
    final match = RegExp(r'^\s*@(\S+)\s+([\s\S]+)$').firstMatch(text);
    if (match == null) return null;
    final candidate = match.group(1)!.trim();
    final body = match.group(2)!.trim();
    if (body.isEmpty) return null;
    if (candidate == '指挥官' || candidate.toLowerCase() == 'coordinator') {
      return (target: '指挥官', body: body);
    }
    final member = memberByIdOrName(candidate);
    if (member != null) {
      return (target: member.name, body: body);
    }
    return null;
  }

  /// Objectively records a direct human intervention made inside a member's
  /// independent conversation onto the shared board, updates the member's
  /// activity trace, and notifies the coordinator (and target member if not
  /// already delivered directly to its live `ChatSession`) so the whole team
  /// stays aligned on the latest human decision.
  Future<OrchestratorBoardPost> recordHumanIntervention({
    required String memberIdOrName,
    required String message,
    bool deliveredDirectly = true,
  }) async {
    final trimmed = message.trim();
    final target = memberByIdOrName(memberIdOrName);
    final targetName = target?.name ?? memberIdOrName.trim();
    final now = _clock();

    final post = OrchestratorBoardPost(
      seq: ++_seqCounter,
      from: '你',
      fromAgent: '人工介入',
      fromModel: '',
      to: targetName,
      kind: OrchestratorBoardPostKind.humanIntervention,
      body: trimmed,
      timestamp: now,
    );
    _board.add(post);
    _timeline.add(
      OrchestratorPeerMessageItem(
        id: _nextItemId('post_${post.seq}'),
        timestamp: now,
        post: post,
      ),
    );
    OrchestratorRuntimeRegistry.promote(this);

    if (target != null) {
      final idx = _members.indexWhere((m) => m.id == target.id);
      if (idx >= 0) {
        _members[idx] = _appendTrace(
          _members[idx].copyWith(
            status: target.status == OrchestratorMemberStatus.killed
                ? target.status
                : OrchestratorMemberStatus.working,
            currentActivity: '处理用户介入：$trimmed',
          ),
          OrchestratorTraceEntry(
            kind: 'human',
            detail: trimmed,
            timestamp: now,
          ),
        );
      }
    }
    _notify();

    if (!deliveredDirectly && target != null) {
      await host.dispatchToMember(
        targetMember: target,
        from: 'user',
        message: trimmed,
        isUserDirect: true,
      );
    }

    final notice =
        '[人工介入 · #${post.seq}] 用户已在「$targetName」独立对话中直接发送消息：$trimmed\n'
        '这是客观介入记录，请同步感知并在后续调度/验收中以该最新要求为准。';
    await host.dispatchToCoordinator(from: '人工介入', message: notice);

    return post;
  }

  /// Sends a direct user instruction straight to [memberNameOrId] without
  /// routing through the coordinator.
  Future<void> sendDirectToMember(String memberNameOrId, String message) async {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;
    final target = memberByIdOrName(memberNameOrId);
    if (target == null) {
      await host.dispatchToCoordinator(from: 'user', message: trimmed);
      return;
    }
    final now = _clock();
    final idx = _members.indexWhere((m) => m.id == target.id);
    if (idx >= 0) {
      _members[idx] = _appendTrace(
        _members[idx].copyWith(
          status: OrchestratorMemberStatus.working,
          currentActivity: '处理用户补充：$trimmed',
        ),
        OrchestratorTraceEntry(kind: 'user', detail: trimmed, timestamp: now),
      );
      _notify();
    }
    await host.dispatchToMember(
      targetMember: target,
      from: 'user',
      message: trimmed,
      isUserDirect: true,
    );
  }

  /// 0-token host watchdog handler for rate-limit / quota exhaustion on a
  /// member. If `autoFallback` is enabled and the member has a configured
  /// [OrchestratorFallback], hands off its brief, key board `#seq` refs, and
  /// current diff summary to the fallback agent/model on the same worktree.
  Future<OrchestratorAutoHealEvent?> handleMemberRateLimit(
    String memberId, {
    required String reason,
    String? currentDiffSummary,
    bool forceFallback = false,
  }) async {
    final idx = _members.indexWhere((m) => m.id == memberId);
    if (idx < 0) return null;
    final member = _members[idx];
    final autoFallback =
        forceFallback || (_activeMode?.rules.autoFallback ?? true);
    final fallback = member.fallback;
    if (!autoFallback || fallback == null) {
      _members[idx] = member.copyWith(
        status: OrchestratorMemberStatus.rateLimited,
        currentActivity: '触发限流：$reason',
      );
      _notify();
      return null;
    }

    final relevantPosts = _board
        .where(
          (p) =>
              p.fromMemberId == member.id ||
              p.from == member.name ||
              p.to == member.name ||
              p.to == 'all',
        )
        .toList();
    final keyRefs = [
      for (final p in relevantPosts.reversed.take(6).toList().reversed) p.seq,
    ];
    final handoverBrief = _packHandoverBrief(
      member: member,
      reason: reason,
      keyPosts: relevantPosts.reversed.take(6).toList().reversed.toList(),
      diffSummary: currentDiffSummary,
    );

    final newThreadId = await host.handoverMember(
      member: member,
      newAgentId: fallback.agentId,
      newAgentLabel: fallback.agentLabel,
      newModel: fallback.model,
      handoverBrief: handoverBrief,
    );

    final now = _clock();
    final event = OrchestratorAutoHealEvent(
      id: _nextItemId('heal'),
      memberId: member.id,
      memberName: member.name,
      fromAgent: member.agentLabel,
      fromModel: member.model,
      toAgent: fallback.agentLabel,
      toModel: fallback.model,
      reason: reason,
      timestamp: now,
      worktreeBranch: member.worktreeBranch,
      contextRefs: keyRefs,
    );

    final healed = _appendTrace(
      member.copyWith(
        agentId: fallback.agentId,
        agentLabel: fallback.agentLabel,
        model: fallback.model,
        status: OrchestratorMemberStatus.working,
        currentActivity: '替补已接力（${fallback.model}）继续执行',
        failedOverFrom: member.failedOverFrom ?? member.model,
        threadId: newThreadId ?? member.threadId,
        elapsed: _elapsedFor(member, now),
      ),
      OrchestratorTraceEntry(
        kind: 'heal',
        detail:
            '${member.agentLabel}/${member.model} → ${fallback.agentLabel}/${fallback.model} ($reason)',
        timestamp: now,
      ),
    );
    _members[idx] = healed;
    if (newThreadId != null) {
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        newThreadId,
        memberId: healed.id,
        worktreePath: healed.worktreePath,
      );
    }

    _autoHealEvents.add(event);
    _timeline.add(
      OrchestratorAutoHealItem(id: event.id, timestamp: now, event: event),
    );
    _notify();
    return event;
  }

  /// Surfaces an interactive Human Decision Card in the chat stream.
  OrchestratorDecisionRequest requestDecision({
    required String title,
    required String topic,
    required String question,
    required List<OrchestratorDecisionOption> options,
    required String requestedBy,
    List<String> waitingMembers = const [],
    String? customMentionTarget,
  }) {
    final request = _emitDecisionInternal(
      title: title,
      topic: topic,
      question: question,
      options: options,
      requestedBy: requestedBy,
      waitingMembers: waitingMembers,
      customMentionTarget: customMentionTarget,
    );
    _notify();
    return request;
  }

  /// Records the user's decision on [decisionId] and resumes waiting members.
  Future<OrchestratorDecisionRequest?> resolveDecision(
    String decisionId, {
    String? optionId,
    required String answer,
  }) async {
    final idx = _decisions.indexWhere((d) => d.id == decisionId);
    if (idx < 0) return null;
    final now = _clock();
    final resolved = _decisions[idx].copyWith(
      resolvedOptionId: optionId,
      resolvedAnswer: answer.trim(),
      resolvedAt: now,
    );
    _decisions[idx] = resolved;

    final timelineIdx = _timeline.indexWhere(
      (item) =>
          item is OrchestratorDecisionItem && item.request.id == decisionId,
    );
    if (timelineIdx >= 0) {
      _timeline[timelineIdx] = OrchestratorDecisionItem(
        id: _timeline[timelineIdx].id,
        timestamp: _timeline[timelineIdx].timestamp,
        request: resolved,
      );
    }

    if (pendingDecision == null &&
        _phase == OrchestratorPhase.awaitingDecision) {
      _phase = OrchestratorPhase.running;
    }

    // Resume waiting members (and handle escalation actions cleanly).
    final resumeMessage =
        '用户已就「${resolved.topic}」拍板：${resolved.resolvedAnswer}。请按此决定继续推进。';
    final dispatched = <String>{};
    var notifyCoordinator =
        optionId == 'override_merge' ||
        resolved.waitingMembers.any(
          (name) =>
              name.trim() == '指挥官' ||
              name.trim().toLowerCase() == 'coordinator',
        );

    if (optionId == 'switch_fallback') {
      OrchestratorMemberState? fallbackTarget;
      for (final name in resolved.waitingMembers) {
        final member = memberByIdOrName(name);
        if (member != null && member.fallback != null) {
          fallbackTarget = member;
          break;
        }
      }
      if (fallbackTarget != null) {
        final mIdx = _members.indexWhere((m) => m.id == fallbackTarget!.id);
        if (mIdx >= 0) {
          _members[mIdx] = _members[mIdx].copyWith(rejectCount: 0);
        }
        await handleMemberRateLimit(
          fallbackTarget.id,
          reason: '用户拍板切换替补模型接手重构',
          forceFallback: true,
        );
        dispatched.add(fallbackTarget.id);
        // Inform remaining waiting peers (e.g. verifier) of the handover.
        for (final name in resolved.waitingMembers) {
          final peer = memberByIdOrName(name);
          if (peer == null || !dispatched.add(peer.id)) continue;
          final pIdx = _members.indexWhere((m) => m.id == peer.id);
          if (pIdx >= 0) {
            _members[pIdx] = _members[pIdx].copyWith(
              status: OrchestratorMemberStatus.working,
              rejectCount: 0,
            );
          }
          await host.dispatchToMember(
            targetMember: peer,
            from: 'user',
            message: resumeMessage,
            isUserDirect: true,
          );
        }
      } else {
        notifyCoordinator = true;
      }
    } else {
      for (final name in resolved.waitingMembers) {
        final member = memberByIdOrName(name);
        if (member == null || !dispatched.add(member.id)) continue;
        if (optionId == 'override_merge') {
          _reviewOverrideMembers.add(member.id);
        }
        final mIdx = _members.indexWhere((m) => m.id == member.id);
        if (mIdx >= 0) {
          _members[mIdx] = _members[mIdx].copyWith(
            status: OrchestratorMemberStatus.working,
            rejectCount: 0,
          );
        }
        await host.dispatchToMember(
          targetMember: member,
          from: 'user',
          message: resumeMessage,
          isUserDirect: true,
        );
      }
    }

    if (notifyCoordinator || dispatched.isEmpty) {
      await host.dispatchToCoordinator(from: 'user', message: resumeMessage);
    }

    _notify();
    return resolved;
  }

  /// Performs a lifecycle control action (`switch_target`, `merge`, `kill`) on
  /// an active member.
  ///
  /// Throws [OrchestratorUnmergedWorkException] when `action == kill`, the
  /// member's worktree still has unmerged commits, and `force == false`.
  Future<String> controlMember({
    required String memberId,
    required OrchestratorControlAction action,
    String? targetAgentId,
    String? targetAgentLabel,
    String? targetModel,
    bool force = false,
  }) async {
    final idx = _members.indexWhere(
      (m) => m.id == memberId || m.name == memberId,
    );
    if (idx < 0) {
      throw StateError('No orchestrator member "$memberId".');
    }
    final member = _members[idx];
    final now = _clock();

    switch (action) {
      case OrchestratorControlAction.switchTarget:
        final nextAgentId = canonicalOrchestratorAgentId(
          targetAgentId ?? member.agentId,
        );
        final nextAgentLabel =
            targetAgentLabel ?? defaultOrchestratorAgentLabel(nextAgentId);
        final nextModel = (targetModel ?? '').trim();
        if (nextModel.isEmpty) {
          throw ArgumentError('targetModel is required for switch_target.');
        }
        final recentPosts = _board.reversed.take(6).toList().reversed.toList();
        final handoverBrief = _packHandoverBrief(
          member: member,
          reason: 'Manual target switch by coordinator',
          keyPosts: recentPosts,
        );
        final newThreadId = await host.handoverMember(
          member: member,
          newAgentId: nextAgentId,
          newAgentLabel: nextAgentLabel,
          newModel: nextModel,
          handoverBrief: handoverBrief,
        );
        _members[idx] = _appendTrace(
          member.copyWith(
            agentId: nextAgentId,
            agentLabel: nextAgentLabel,
            model: nextModel,
            failedOverFrom: member.failedOverFrom ?? member.model,
            threadId: newThreadId ?? member.threadId,
            status: OrchestratorMemberStatus.working,
          ),
          OrchestratorTraceEntry(
            kind: 'switch',
            detail: 'Switched to $nextAgentLabel / $nextModel',
            timestamp: now,
          ),
        );
        if (newThreadId != null) {
          OrchestratorRuntimeRegistry.bindWorkerSession(
            this,
            newThreadId,
            memberId: member.id,
            worktreePath: member.worktreePath,
          );
        }
        _notify();
        return 'Switched ${member.name} (${member.id}) to $nextAgentLabel / $nextModel.';

      case OrchestratorControlAction.merge:
        if (_activeMode?.rules.reviewGate == true &&
            !force &&
            !_reviewOverrideMembers.contains(member.id)) {
          final hasReviewPass = _board.any(
            (p) => p.kind == OrchestratorBoardPostKind.reviewPass,
          );
          final hasVerifyRole =
              _activeMode!.verifyRoles.isNotEmpty &&
              _members.any((m) => m.stage == OrchestratorRoleStage.verify);
          if (hasVerifyRole && !hasReviewPass) {
            throw StateError(
              'Review gate enabled: cannot merge ${member.name} before a '
              'verifier posts review_pass (or pass force: true to override).',
            );
          }
        }
        final result = await host.mergeMemberWorktree(member);
        _members[idx] = _appendTrace(
          member.copyWith(
            hasUnmergedCommits: false,
            status: OrchestratorMemberStatus.done,
            elapsed: _elapsedFor(member, now),
          ),
          OrchestratorTraceEntry(kind: 'merge', detail: result, timestamp: now),
        );
        _notify();
        return result;

      case OrchestratorControlAction.kill:
        final ahead = member.worktreeBranch != null || member.hasUnmergedCommits
            ? await host.unmergedCommitCount(member)
            : 0;
        if (ahead > 0 && !force) {
          throw OrchestratorUnmergedWorkException(
            memberId: member.id,
            memberName: member.name,
            branch: member.worktreeBranch ?? member.name,
            aheadCommits: ahead,
          );
        }
        await host.stopMember(member, force: force);
        _members[idx] = _appendTrace(
          member.copyWith(
            status: OrchestratorMemberStatus.killed,
            hasUnmergedCommits: false,
            elapsed: _elapsedFor(member, now),
          ),
          OrchestratorTraceEntry(
            kind: 'kill',
            detail: force ? 'Force killed' : 'Killed cleanly',
            timestamp: now,
          ),
        );
        _notify();
        return 'Killed ${member.name} (${member.id}).';
    }
  }

  /// Finalizes the orchestration run and emits the Delivery & Change Ledger Card.
  OrchestratorDeliverySummary completeRun({
    required String headline,
    required List<String> highlights,
    List<OrchestratorFileRef> files = const [],
    int? testsPassed,
    int? testsTotal,
    bool branchesCleaned = true,
  }) {
    final now = _clock();
    // Finalize any non-terminal members so completed runs and their archived
    // topologies never leave stale "working"/"idle" members blocking auto-retire.
    for (var i = 0; i < _members.length; i++) {
      final member = _members[i];
      if (!member.status.isTerminal) {
        _members[i] = member.copyWith(
          status: OrchestratorMemberStatus.done,
          elapsed: member.elapsed > Duration.zero
              ? member.elapsed
              : _elapsedFor(member, now),
        );
      }
    }
    final ledger = [
      for (final member in _members)
        OrchestratorRoleLedgerEntry(
          memberName: member.name,
          modelSummary: member.failedOverFrom != null
              ? '${member.failedOverFrom}→${member.model}'
              : member.model,
          duration: member.elapsed > Duration.zero
              ? member.elapsed
              : _elapsedFor(member, now),
        ),
    ];
    final summary = OrchestratorDeliverySummary(
      id: _nextItemId('delivery'),
      headline: headline,
      highlights: List.unmodifiable(highlights),
      files: List.unmodifiable(files),
      ledger: List.unmodifiable(ledger),
      timestamp: now,
      testsPassed: testsPassed,
      testsTotal: testsTotal,
      branchesCleaned: branchesCleaned,
    );
    _delivery = summary;
    _phase = OrchestratorPhase.completed;
    _archivedRuns[summary.id] = OrchestratorRunArchive(
      id: summary.id,
      modeName: _activeMode?.name ?? _contract?.modeName ?? '编排模式',
      mode: _activeMode,
      headline: summary.headline,
      contract: _contract,
      members: List.unmodifiable(_members),
      board: List.unmodifiable(_board),
      completedAt: now,
    );
    _timeline.add(
      OrchestratorDeliveryItem(
        id: summary.id,
        timestamp: now,
        summary: summary,
      ),
    );
    _notify();
    return summary;
  }

  /// Structured runtime status snapshot for `orchestrator_status`.
  Map<String, Object?> statusSnapshot() => {
    'runtimeId': runtimeId,
    'phase': _phase.name,
    if (_activeMode != null)
      'mode': {'id': _activeMode!.id, 'name': _activeMode!.name},
    'boardCount': _board.length,
    'members': [for (final m in _members) m.toJson()],
    if (pendingDecision != null) 'pendingDecision': pendingDecision!.toJson(),
    if (_autoHealEvents.isNotEmpty) 'autoHealCount': _autoHealEvents.length,
    if (_delivery != null) 'delivery': _delivery!.toJson(),
  };

  /// Serializes all durable UI and runtime state so design blueprints and
  /// war-room cards survive conversation switches, reloads, and app restarts.
  Map<String, Object?> toSnapshotJson() => {
    'version': 1,
    'phase': _phase.name,
    if (_activeMode != null) 'activeMode': _activeMode!.toJson(),
    if (_draft != null) 'draft': _draft!.toJson(),
    if (_activeDesignBlueprintId != null)
      'activeDesignBlueprintId': _activeDesignBlueprintId,
    if (_contract != null) 'contract': _contract!.toJson(),
    if (_board.isNotEmpty) 'board': [for (final post in _board) post.toJson()],
    if (_members.isNotEmpty)
      'members': [for (final member in _members) member.toJson()],
    if (_autoHealEvents.isNotEmpty)
      'autoHealEvents': [for (final event in _autoHealEvents) event.toJson()],
    if (_decisions.isNotEmpty)
      'decisions': [for (final decision in _decisions) decision.toJson()],
    if (_delivery != null) 'delivery': _delivery!.toJson(),
    if (_archivedRuns.isNotEmpty)
      'archivedRuns': [
        for (final archive in _archivedRuns.values) archive.toJson(),
      ],
    if (_timeline.isNotEmpty)
      'timeline': [for (final item in _timeline) item.toJson()],
    'seqCounter': _seqCounter,
    'itemCounter': _itemCounter,
  };

  /// Restores state previously produced by [toSnapshotJson].
  ///
  /// Any members that were `working` before restart are normalized to `idle`
  /// because their old background processes are no longer live.
  bool restoreSnapshotJson(Map<Object?, Object?> json) {
    final restoredTimeline = <OrchestratorTimelineItem>[];
    if (json['timeline'] is List) {
      for (final raw in json['timeline'] as List) {
        if (raw is Map) {
          final parsed = OrchestratorTimelineItem.fromJson(raw);
          if (parsed != null) restoredTimeline.add(parsed);
        }
      }
    }

    OrchestratorMode? restoredActiveMode;
    if (json['activeMode'] is Map) {
      final parsed = OrchestratorMode.fromJson(json['activeMode'] as Map);
      restoredActiveMode = store.byId(parsed.id) ?? parsed;
    }

    OrchestratorDraft? restoredDraft;
    if (json['draft'] is Map) {
      final parsed = OrchestratorDraft.fromJson(json['draft'] as Map);
      restoredDraft = parsed.availableAgents.isEmpty
          ? parsed.copyWith(availableAgents: _availableAgents)
          : parsed;
    }

    final restoredContract = json['contract'] is Map
        ? OrchestratorContract.fromJson(json['contract'] as Map)
        : null;

    final restoredBoard = <OrchestratorBoardPost>[];
    if (json['board'] is List) {
      for (final raw in json['board'] as List) {
        if (raw is Map) {
          restoredBoard.add(OrchestratorBoardPost.fromJson(raw));
        }
      }
    }

    final restoredMembers = <OrchestratorMemberState>[];
    if (json['members'] is List) {
      for (final raw in json['members'] as List) {
        if (raw is Map) {
          final member = OrchestratorMemberState.fromJson(raw);
          restoredMembers.add(
            member.status == OrchestratorMemberStatus.working
                ? member.copyWith(status: OrchestratorMemberStatus.idle)
                : member,
          );
        }
      }
    }

    final restoredAutoHeal = <OrchestratorAutoHealEvent>[];
    if (json['autoHealEvents'] is List) {
      for (final raw in json['autoHealEvents'] as List) {
        if (raw is Map) {
          restoredAutoHeal.add(OrchestratorAutoHealEvent.fromJson(raw));
        }
      }
    }

    final restoredDecisions = <OrchestratorDecisionRequest>[];
    if (json['decisions'] is List) {
      for (final raw in json['decisions'] as List) {
        if (raw is Map) {
          restoredDecisions.add(OrchestratorDecisionRequest.fromJson(raw));
        }
      }
    }

    final restoredDelivery = json['delivery'] is Map
        ? OrchestratorDeliverySummary.fromJson(json['delivery'] as Map)
        : null;

    final restoredArchives = <String, OrchestratorRunArchive>{};
    if (json['archivedRuns'] is List) {
      for (final raw in json['archivedRuns'] as List) {
        if (raw is Map) {
          final parsed = OrchestratorRunArchive.fromJson(raw);
          if (parsed.id.isNotEmpty) {
            final normalizedMembers = [
              for (final m in parsed.members)
                m.status.isTerminal
                    ? m
                    : m.copyWith(status: OrchestratorMemberStatus.done),
            ];
            restoredArchives[parsed.id] = OrchestratorRunArchive(
              id: parsed.id,
              modeName: parsed.modeName,
              mode: parsed.mode,
              headline: parsed.headline,
              contract: parsed.contract,
              members: List.unmodifiable(normalizedMembers),
              board: parsed.board,
              completedAt: parsed.completedAt,
            );
          }
        }
      }
    }
    if (restoredDelivery != null &&
        !restoredArchives.containsKey(restoredDelivery.id) &&
        (restoredMembers.isNotEmpty ||
            restoredActiveMode != null ||
            restoredContract != null ||
            restoredBoard.isNotEmpty)) {
      restoredArchives[restoredDelivery.id] = OrchestratorRunArchive(
        id: restoredDelivery.id,
        modeName:
            restoredActiveMode?.name ?? restoredContract?.modeName ?? '编排模式',
        mode: restoredActiveMode,
        headline: restoredDelivery.headline,
        contract: restoredContract,
        members: List.unmodifiable([
          for (final m in restoredMembers)
            m.status.isTerminal
                ? m
                : m.copyWith(status: OrchestratorMemberStatus.done),
        ]),
        board: List.unmodifiable(restoredBoard),
        completedAt: restoredDelivery.timestamp,
      );
    }

    var restoredPhase = OrchestratorPhase.idle;
    final rawPhase = json['phase'] as String?;
    for (final candidate in OrchestratorPhase.values) {
      if (candidate.name == rawPhase) {
        restoredPhase = candidate;
        break;
      }
    }
    // Never resume a dead running loop or ambush a reopened business thread
    // with an abandoned Design Studio overlay after app restart.
    if (restoredPhase == OrchestratorPhase.running ||
        restoredPhase == OrchestratorPhase.designing) {
      restoredPhase = OrchestratorPhase.idle;
    }

    final hasAnything =
        restoredActiveMode != null ||
        restoredDraft != null ||
        restoredTimeline.isNotEmpty ||
        restoredArchives.isNotEmpty ||
        restoredMembers.isNotEmpty ||
        restoredContract != null ||
        restoredBoard.isNotEmpty ||
        restoredDecisions.isNotEmpty ||
        restoredDelivery != null ||
        restoredPhase == OrchestratorPhase.designing;
    if (!hasAnything) return false;

    _phase = restoredPhase;
    _activeMode = restoredActiveMode;
    _draft = restoredDraft;
    _activeDesignBlueprintId = json['activeDesignBlueprintId'] as String?;
    _contract = restoredContract;
    _board
      ..clear()
      ..addAll(restoredBoard);
    _members
      ..clear()
      ..addAll(restoredMembers);
    for (final member in _members) {
      final tid = member.threadId?.trim() ?? '';
      if (tid.isNotEmpty &&
          !tid.startsWith('orch-worker-') &&
          !tid.startsWith('detached-') &&
          !tid.startsWith('sim-')) {
        OrchestratorRuntimeRegistry.bindWorkerSession(
          this,
          tid,
          memberId: member.id,
          worktreePath: member.worktreePath,
        );
      }
    }
    _autoHealEvents
      ..clear()
      ..addAll(restoredAutoHeal);
    _decisions
      ..clear()
      ..addAll(restoredDecisions);
    _delivery = restoredDelivery;
    _archivedRuns
      ..clear()
      ..addAll(restoredArchives);
    _timeline
      ..clear()
      ..addAll(restoredTimeline);

    var maxSeq = (json['seqCounter'] as num?)?.toInt() ?? 0;
    for (final post in _board) {
      if (post.seq > maxSeq) maxSeq = post.seq;
    }
    _seqCounter = maxSeq;

    var maxItem = (json['itemCounter'] as num?)?.toInt() ?? 0;
    if (_timeline.length > maxItem) maxItem = _timeline.length;
    final suffixPattern = RegExp(r'-(\d+)$');
    void bumpFromId(String id) {
      final match = suffixPattern.firstMatch(id);
      if (match == null) return;
      final n = int.tryParse(match.group(1)!) ?? 0;
      if (n > maxItem) maxItem = n;
    }

    for (final item in _timeline) {
      bumpFromId(item.id);
    }
    for (final archiveId in _archivedRuns.keys) {
      bumpFromId(archiveId);
    }
    _itemCounter = maxItem;

    if (isActive || isDesigning) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    host.detachRuntime();
    OrchestratorRuntimeRegistry.unregister(this);
    super.dispose();
  }

  // --- Internal Helpers ------------------------------------------------------

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String _nextItemId(String prefix) => '${prefix}_${++_itemCounter}';

  Duration _elapsedFor(OrchestratorMemberState member, DateTime now) {
    final started = member.startedAt;
    if (started == null) return member.elapsed;
    final diff = now.difference(started);
    return diff.isNegative ? member.elapsed : diff;
  }

  OrchestratorMemberState _appendTrace(
    OrchestratorMemberState member,
    OrchestratorTraceEntry entry,
  ) {
    final next = [...member.traces, entry];
    final trimmed = next.length > _maxTracesPerMember
        ? next.sublist(next.length - _maxTracesPerMember)
        : next;
    return member.copyWith(traces: trimmed);
  }

  OrchestratorDecisionRequest _emitDecisionInternal({
    required String title,
    required String topic,
    required String question,
    required List<OrchestratorDecisionOption> options,
    required String requestedBy,
    List<String> waitingMembers = const [],
    String? customMentionTarget,
  }) {
    final now = _clock();
    final request = OrchestratorDecisionRequest(
      id: _nextItemId('dec'),
      title: title,
      topic: topic,
      question: question,
      options: List.unmodifiable(options),
      requestedBy: requestedBy,
      timestamp: now,
      waitingMembers: List.unmodifiable(waitingMembers),
      customMentionTarget: customMentionTarget,
    );
    _decisions.add(request);
    _phase = OrchestratorPhase.awaitingDecision;
    _timeline.add(
      OrchestratorDecisionItem(
        id: request.id,
        timestamp: now,
        request: request,
      ),
    );
    return request;
  }

  void _routePost(OrchestratorBoardPost post) {
    final formatted = formatBoardPosts([post]);
    final targetLower = post.to.toLowerCase();
    final isClosingBroadcast =
        targetLower == 'all' && post.kind == OrchestratorBoardPostKind.done;

    void wakeAndDispatch(OrchestratorMemberState member) {
      if (post.kind != OrchestratorBoardPostKind.done &&
          member.status != OrchestratorMemberStatus.working &&
          member.status != OrchestratorMemberStatus.killed) {
        final idx = _members.indexWhere((m) => m.id == member.id);
        if (idx >= 0) {
          _members[idx] = _members[idx].copyWith(
            status: OrchestratorMemberStatus.working,
          );
        }
      }
      unawaited(
        host.dispatchToMember(
          targetMember: member,
          from: post.from,
          message: formatted,
        ),
      );
    }

    if (targetLower == 'all') {
      for (final member in List.of(_members)) {
        if (member.id == post.fromMemberId ||
            member.name == post.from ||
            member.status == OrchestratorMemberStatus.killed) {
          continue;
        }
        if (isClosingBroadcast &&
            member.status == OrchestratorMemberStatus.done) {
          continue;
        }
        wakeAndDispatch(member);
      }
      return;
    }
    if (post.to == '指挥官' || targetLower == 'coordinator') {
      unawaited(
        host.dispatchToCoordinator(from: post.from, message: formatted),
      );
      return;
    }
    final target = memberByIdOrName(post.to);
    if (target != null && target.status != OrchestratorMemberStatus.killed) {
      wakeAndDispatch(target);
    }
  }

  void _assertNoOwnershipOverlap(List<String> requestedPaths) {
    for (final active in _members) {
      if (!active.holdsWriteLock) continue;
      for (final req in requestedPaths) {
        for (final owned in active.filesOwned) {
          if (pathsOverlap(req, owned)) {
            throw OrchestratorOwnershipConflictException(
              requestedPath: req,
              conflictingOwnerId: active.id,
              conflictingOwnerName: active.name,
              conflictingPath: owned,
            );
          }
        }
      }
    }
  }

  /// Checks whether two normalized repo-relative paths, directories, or glob
  /// patterns overlap.
  static bool pathsOverlap(String rawA, String rawB) {
    final a = _normalizeScopePath(rawA);
    final b = _normalizeScopePath(rawB);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    final aHasGlob = a.contains('*') || a.contains('?');
    final bHasGlob = b.contains('*') || b.contains('?');
    final aPrefix = _globBase(a);
    final bPrefix = _globBase(b);
    if (aPrefix == '.' || bPrefix == '.') return true;
    if (aHasGlob && !bHasGlob) {
      return _globMatches(a, b) || aPrefix == b || aPrefix.startsWith('$b/');
    }
    if (bHasGlob && !aHasGlob) {
      return _globMatches(b, a) || bPrefix == a || bPrefix.startsWith('$a/');
    }
    return aPrefix == bPrefix ||
        aPrefix.startsWith('$bPrefix/') ||
        bPrefix.startsWith('$aPrefix/');
  }

  static bool _globMatches(String pattern, String candidate) {
    final buf = StringBuffer('^');
    for (var i = 0; i < pattern.length; i++) {
      final ch = pattern[i];
      if (ch == '*') {
        if (i + 1 < pattern.length && pattern[i + 1] == '*') {
          buf.write('.*');
          i++;
        } else {
          buf.write('[^/]*');
        }
      } else if (ch == '?') {
        buf.write('[^/]');
      } else {
        buf.write(RegExp.escape(ch));
      }
    }
    buf.write(r'$');
    return RegExp(buf.toString()).hasMatch(candidate);
  }

  static String _normalizeScopePath(String raw) {
    var s = raw.trim().replaceAll('\\', '/');
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    while (s.endsWith('/') && s.length > 1) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static String _globBase(String path) {
    final star = path.indexOf('*');
    if (star < 0) return path;
    final prefix = path.substring(0, star);
    final cleaned = prefix.endsWith('/')
        ? prefix.substring(0, prefix.length - 1)
        : prefix;
    return cleaned.isEmpty ? '.' : cleaned;
  }

  String _packHandoverBrief({
    required OrchestratorMemberState member,
    required String reason,
    required List<OrchestratorBoardPost> keyPosts,
    String? diffSummary,
  }) {
    final buf = StringBuffer()
      ..writeln('You are taking over role "${member.name}" (${member.role}).')
      ..writeln('Reason for handover: $reason');
    if (member.worktreePath != null) {
      buf.writeln(
        'Continue directly in worktree: ${member.worktreePath} '
        '(branch ${member.worktreeBranch ?? 'current'}).',
      );
    }
    if (member.filesOwned.isNotEmpty) {
      buf.writeln('Owned files: ${member.filesOwned.join(', ')}');
    }
    if (member.brief.trim().isNotEmpty) {
      buf
        ..writeln()
        ..writeln('Original assignment:')
        ..writeln(member.brief.trim());
    }
    if (keyPosts.isNotEmpty) {
      buf
        ..writeln()
        ..writeln('Key board messages:')
        ..writeln(formatBoardPosts(keyPosts));
    }
    if (diffSummary != null && diffSummary.trim().isNotEmpty) {
      buf
        ..writeln()
        ..writeln('Current diff summary:')
        ..writeln(diffSummary.trim());
    }
    return buf.toString().trim();
  }

  void _updateDraftMode(OrchestratorMode mode, {String? highlightedNodeId}) {
    final current = _draft;
    if (current == null) return;
    _draft = current.copyWith(
      mode: mode,
      isSaved: false,
      highlightedNodeId: highlightedNodeId,
      clearHighlightedNode: highlightedNodeId == null,
      validationWarnings: _validateMode(mode),
    );
    _syncLatestBlueprintItem();
    _notify();
  }

  void _syncLatestBlueprintItem() {
    final current = _draft;
    if (current == null) return;
    if (_activeDesignBlueprintId case final targetId?) {
      for (var i = _timeline.length - 1; i >= 0; i--) {
        if (_timeline[i] case final OrchestratorBlueprintItem existing
            when existing.id == targetId) {
          _timeline[i] = OrchestratorBlueprintItem(
            id: existing.id,
            timestamp: existing.timestamp,
            draft: current,
            commentary: existing.commentary,
          );
          return;
        }
      }
    }
    for (var i = _timeline.length - 1; i >= 0; i--) {
      if (_timeline[i] case final OrchestratorBlueprintItem existing) {
        _timeline[i] = OrchestratorBlueprintItem(
          id: existing.id,
          timestamp: existing.timestamp,
          draft: current,
          commentary: existing.commentary,
        );
        return;
      }
    }
  }

  List<String> _validateMode(OrchestratorMode mode) {
    final warnings = <String>[];
    if (mode.roles.isEmpty) {
      warnings.add('至少需要配置一个执行或审查角色。');
    }
    for (final role in mode.roles) {
      if (role.model.trim().isEmpty) {
        warnings.add('角色「${role.name}」尚未指定模型。');
      }
    }
    return warnings;
  }

  OrchestratorAgentOption? _findAgent(String agentId) {
    final canonical = canonicalOrchestratorAgentId(agentId);
    for (final agent in _availableAgents) {
      if (canonicalOrchestratorAgentId(agent.id) == canonical) return agent;
    }
    return null;
  }

  OrchestratorAgentOption _pickAgent(String preferredId) {
    return _findAgent(preferredId) ??
        (_availableAgents.isNotEmpty
            ? _availableAgents.first
            : NoopOrchestratorHostDelegate.defaultAgents().first);
  }

  String _pickModel(
    OrchestratorAgentOption agent, {
    List<String> preferred = const [],
  }) {
    for (final keyword in preferred) {
      for (final model in agent.models) {
        if (model.id.toLowerCase().contains(keyword.toLowerCase()) ||
            model.label.toLowerCase().contains(keyword.toLowerCase())) {
          return model.id;
        }
      }
    }
    return agent.models.isNotEmpty ? agent.models.first.id : '';
  }

  OrchestratorMode _buildModeFromPrompt(String text) {
    final id = 'mode-${_clock().millisecondsSinceEpoch}';
    final claude = _pickAgent('claude-code');
    final codex = _pickAgent('codex');
    final agy = _pickAgent('antigravity');

    if (text.contains('省钱') || text.contains('重构')) {
      return OrchestratorMode(
        id: id,
        name: '省钱并行重构',
        description: 'Mini 多路重构 · Opus 兜底审码',
        leader: OrchestratorLeader(
          strategy: OrchestratorLeaderStrategy.inherit,
          agentId: claude.id,
          agentLabel: claude.label,
          model: _pickModel(claude, preferred: ['opus']),
        ),
        roles: [
          OrchestratorRole(
            id: 'r1',
            stage: OrchestratorRoleStage.build,
            name: '重构执行',
            duty: '按目录并行修改独立文件',
            agentId: codex.id,
            agentLabel: codex.label,
            model: _pickModel(codex, preferred: ['mini', 'codex']),
            countPolicy: OrchestratorCountPolicy.upToFour,
            permission: OrchestratorRolePermission.write,
            fallback: OrchestratorFallback(
              agentId: agy.id,
              agentLabel: agy.label,
              model: _pickModel(agy, preferred: ['hydrogen']),
            ),
          ),
          OrchestratorRole(
            id: 'r2',
            stage: OrchestratorRoleStage.verify,
            name: '兜底审查',
            duty: '只读查回归与全量测试',
            agentId: claude.id,
            agentLabel: claude.label,
            model: _pickModel(claude, preferred: ['opus']),
            countPolicy: OrchestratorCountPolicy.fixedOne,
            permission: OrchestratorRolePermission.readOnly,
            fallback: OrchestratorFallback(
              agentId: agy.id,
              agentLabel: agy.label,
              model: _pickModel(agy, preferred: ['neon']),
            ),
          ),
        ],
        rules: const OrchestratorRules(
          reviewGate: true,
          isolateBranch: true,
          autoFallback: true,
          maxRejects: 2,
        ),
      );
    }

    if (text.contains('对抗') || text.contains('挑刺')) {
      return OrchestratorMode(
        id: id,
        name: '双模型对抗',
        description: 'Codex 写实现 · Claude 专攻找茬',
        leader: OrchestratorLeader(
          strategy: OrchestratorLeaderStrategy.inherit,
          agentId: claude.id,
          agentLabel: claude.label,
          model: _pickModel(claude, preferred: ['opus']),
        ),
        roles: [
          OrchestratorRole(
            id: 'r1',
            stage: OrchestratorRoleStage.build,
            name: '功能实现',
            duty: '快速落地业务实现',
            agentId: codex.id,
            agentLabel: codex.label,
            model: _pickModel(codex, preferred: ['codex']),
            countPolicy: OrchestratorCountPolicy.fixedOne,
            permission: OrchestratorRolePermission.write,
            fallback: OrchestratorFallback(
              agentId: claude.id,
              agentLabel: claude.label,
              model: _pickModel(claude, preferred: ['sonnet']),
            ),
          ),
          OrchestratorRole(
            id: 'r2',
            stage: OrchestratorRoleStage.verify,
            name: '对抗审查',
            duty: '专找边界漏洞并补单测',
            agentId: claude.id,
            agentLabel: claude.label,
            model: _pickModel(claude, preferred: ['sonnet']),
            countPolicy: OrchestratorCountPolicy.fixedOne,
            permission: OrchestratorRolePermission.readOnly,
            fallback: OrchestratorFallback(
              agentId: agy.id,
              agentLabel: agy.label,
              model: _pickModel(agy, preferred: ['neon']),
            ),
          ),
        ],
        rules: const OrchestratorRules(
          reviewGate: true,
          isolateBranch: true,
          autoFallback: true,
          maxRejects: 3,
        ),
      );
    }

    return OrchestratorMode(
      id: id,
      name: '全栈稳健队',
      description: 'Claude 写 UI · Codex 写后端 · Gemini 严审',
      leader: OrchestratorLeader(
        strategy: OrchestratorLeaderStrategy.inherit,
        agentId: claude.id,
        agentLabel: claude.label,
        model: _pickModel(claude, preferred: ['opus']),
      ),
      roles: [
        OrchestratorRole(
          id: 'r1',
          stage: OrchestratorRoleStage.build,
          name: '前端界面',
          duty: 'Flutter 页面与状态交互',
          agentId: claude.id,
          agentLabel: claude.label,
          model: _pickModel(claude, preferred: ['sonnet']),
          countPolicy: OrchestratorCountPolicy.upToTwo,
          permission: OrchestratorRolePermission.write,
          fallback: OrchestratorFallback(
            agentId: codex.id,
            agentLabel: codex.label,
            model: _pickModel(codex, preferred: ['codex']),
          ),
        ),
        OrchestratorRole(
          id: 'r2',
          stage: OrchestratorRoleStage.build,
          name: '后端接口',
          duty: '接口逻辑、频控与单测',
          agentId: codex.id,
          agentLabel: codex.label,
          model: _pickModel(codex, preferred: ['codex']),
          countPolicy: OrchestratorCountPolicy.upToTwo,
          permission: OrchestratorRolePermission.write,
          fallback: OrchestratorFallback(
            agentId: claude.id,
            agentLabel: claude.label,
            model: _pickModel(claude, preferred: ['sonnet']),
          ),
        ),
        OrchestratorRole(
          id: 'r3',
          stage: OrchestratorRoleStage.verify,
          name: '审查验收',
          duty: '只读查 diff 与全量测试',
          agentId: agy.id,
          agentLabel: agy.label,
          model: _pickModel(agy, preferred: ['neon']),
          countPolicy: OrchestratorCountPolicy.fixedOne,
          permission: OrchestratorRolePermission.readOnly,
          fallback: OrchestratorFallback(
            agentId: claude.id,
            agentLabel: claude.label,
            model: _pickModel(claude, preferred: ['opus']),
          ),
        ),
      ],
      rules: const OrchestratorRules(
        reviewGate: true,
        isolateBranch: true,
        autoFallback: true,
        maxRejects: 3,
      ),
    );
  }
}
