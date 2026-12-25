import 'workspace.dart';

/// Resolved configuration for spawning an orchestrator worker via `session_new`.
class OrchestratorSpawnPlan {
  const OrchestratorSpawnPlan({
    required this.assignedName,
    required this.roleName,
    required this.agentId,
    required this.parentSessionId,
    this.model,
    this.effort,
    this.worktreeBranch,
    this.workerSystemNote = '',
    this.filesOwned = const [],
  });

  /// Unique human-readable short name allocated for this worker instance
  /// (e.g. `"后端"`, `"前端-2"`).
  final String assignedName;

  /// Role name defined in the `.scheduler` file.
  final String roleName;

  /// Canonical kernel/agent id (e.g. `"claude-code"`, `"codex"`, `"antigravity"`).
  final String agentId;

  /// Optional model id to select on the spawned worker session.
  final String? model;

  /// Optional effort level id to select on the spawned worker session.
  final String? effort;

  /// Optional git worktree branch to create for isolated execution.
  final String? worktreeBranch;

  /// System-reminder note injected into the worker's initial message
  /// (identity, peer roster, consensus board rules, unattended full permissions).
  final String workerSystemNote;

  /// Coordinator session id that owns this worker (for usage roll-up and scope).
  final String parentSessionId;

  /// Exclusive file/directory ownership globs or paths assigned to this worker.
  final List<String> filesOwned;

  @override
  String toString() =>
      'OrchestratorSpawnPlan(assignedName: $assignedName, roleName: $roleName, '
      'agentId: $agentId, model: $model, effort: $effort, '
      'worktreeBranch: $worktreeBranch, parentSessionId: $parentSessionId, '
      'filesOwned: $filesOwned)';
}

/// Decoupled bridge between `SessionTools` / `Workspace` and the Orchestrator
/// runtime (`lib/orchestrator/`), keeping `lib/workspace/` free of direct
/// runtime dependencies.
abstract class OrchestratorSessionBridge {
  /// Resolves a readable short name (e.g. `"后端"`, `"前端-2"`, `"指挥官"`) or
  /// id within [callerSessionId]'s orchestration scope to a session id
  /// (`thread.id` or `SessionTools.idOf(thread)`).
  ///
  /// Returns `null` if [query] does not resolve to an orchestrator member.
  String? resolveMemberSessionId(String? callerSessionId, String query);

  /// Returns a human-readable short name for [targetSessionId] as seen by
  /// [callerSessionId] (used in `Started:`, `session_list`, and `_Reports`).
  ///
  /// Returns `null` if no orchestrator short name applies.
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  );

  /// Whether [sessionId] participates in any active orchestration (either as
  /// the coordinator or as a worker).
  bool isOrchestratorMember(String? sessionId);

  /// Whether [sessionId] is the coordinator of an orchestration.
  bool isOrchestratorCoordinator(String? sessionId);

  /// Whether [sessionA] and [sessionB] belong to the same orchestration.
  bool isSameOrchestration(String? sessionA, String? sessionB);

  /// Validates orchestrator spawn gates (`phase == running`, disjoint
  /// `files_owned`, role count cap) and resolves inherited role configuration.
  ///
  /// Returns `null` if the caller is not in orchestrator mode and no [roleName]
  /// is requested (allowing plain `session_new` behavior to proceed).
  /// Throws an actionable [StateError] or [ArgumentError] when a gate fails.
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? roleName,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
  });

  /// Called immediately after `session_new` starts the worker [thread] for
  /// [plan] (before the initial prompt is handed to the worker).
  void onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  });

  /// Validates whether [callerSessionId] may send a message to
  /// [targetSessionId] (e.g. blocks sending to a worker whose `rejectCount`
  /// reached `maxRejects` unless user approved continuing).
  ///
  /// Throws an actionable [StateError] or [ArgumentError] when blocked.
  void validateSend({
    required String callerSessionId,
    required String targetSessionId,
  });

  /// Optional system-reminder note attached to follow-up messages sent from
  /// [callerSessionId] to [targetSessionId] (e.g. updated peer roster or
  /// refreshed coordinator status).
  String? followUpNote({
    required String callerSessionId,
    required String targetSessionId,
  });

  /// Validates whether [callerSessionId] may merge [targetSessionId]'s branch
  /// (e.g. blocks merge when `review_gate == true` and worker `reviewStatus`
  /// is not `passed`, unless [force] is `true`).
  ///
  /// Throws an actionable [StateError] or [ArgumentError] when blocked.
  void validateMerge({
    required String callerSessionId,
    required String targetSessionId,
    required bool force,
  });

  /// Called after `session_merge` successfully merges [targetSessionId]'s
  /// branch into the repository's current branch.
  void onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
  });

  /// Optional hook invoked when the user sends a direct 1-on-1 message inside
  /// a worker's native conversation view.
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {}

  /// Optional lookup returning the known git worktree branch and path for
  /// [targetSessionId] within [callerSessionId]'s orchestration (useful for
  /// `session_merge` after cold-start restoration).
  ({String branch, String? path})? worktreeForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  /// Optional lookup returning the coordinator's `parentSessionId` for a
  /// worker [sessionId] (used for usage roll-up when not already cached on
  /// [Workspace]).
  String? parentSessionIdOf(String? sessionId) => null;

  /// Optional cold-start descriptor for restoring a persisted orchestrator
  /// worker thread when clicked from `SessionLinks` or the runtime dock before
  /// it is loaded in `Workspace.threads`.
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? cwd,
    String? parentSessionId,
  })?
  workerDescriptor(String sessionIdOrName) => null;
}
