import 'package:flutter/foundation.dart' show immutable, listEquals;

import '../chat/chat_session.dart';
import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/plugins/plugin_model_ref.dart'
    show
        parsePluginGroupId,
        parsePluginModelRef,
        pluginDefaultModelId,
        pluginModelRef;
import '../models/model_provider.dart' show parseModelRef;
import '../orchestrator/orchestrator_board.dart'
    show canonicalOrchestratorAgentId, formatOrchestratorShortModel;
import 'workspace.dart';

/// One selectable model entry returned by [OrchestratorSessionBridge.discoverModels].
@immutable
class OrchestratorModelEntry {
  const OrchestratorModelEntry({
    required this.id,
    required this.label,
    this.efforts = const [],
    this.groupId = '',
    this.groupLabel = '',
    this.isSelected = false,
    this.isDefaultForNew = false,
  });

  final String id;
  final String label;
  final List<String> efforts;
  final String groupId;
  final String groupLabel;
  final bool isSelected;
  final bool isDefaultForNew;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorModelEntry &&
      other.id == id &&
      other.label == label &&
      listEquals(other.efforts, efforts) &&
      other.groupId == groupId &&
      other.groupLabel == groupLabel &&
      other.isSelected == isSelected &&
      other.isDefaultForNew == isDefaultForNew;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    Object.hashAll(efforts),
    groupId,
    groupLabel,
    isSelected,
    isDefaultForNew,
  );
}

/// Discovered models grouped by agent/plugin (e.g. `claude-code`, `codex`,
/// `antigravity`).
@immutable
class OrchestratorAgentModels {
  const OrchestratorAgentModels({
    required this.agentId,
    required this.agentLabel,
    this.available = true,
    this.source = 'builtin',
    this.models = const [],
  });

  final String agentId;
  final String agentLabel;
  final bool available;
  final String source;
  final List<OrchestratorModelEntry> models;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorAgentModels &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.available == available &&
      other.source == source &&
      listEquals(other.models, models);

  @override
  int get hashCode => Object.hash(
    agentId,
    agentLabel,
    available,
    source,
    Object.hashAll(models),
  );
}

/// Resolved configuration for spawning an orchestrator worker via `session_new`.
class OrchestratorSpawnPlan {
  const OrchestratorSpawnPlan({
    required this.assignedName,
    required this.agentId,
    required this.parentSessionId,
    this.model,
    this.effort,
    this.worktreeBranch,
    this.fork = false,
    this.workerSystemNote = '',
    this.filesOwned = const [],
    this.brief = '',
  });

  /// Unique human-readable short name allocated for this worker instance
  /// (e.g. `"后端"`, `"前端-2"`).
  final String assignedName;

  /// Canonical kernel/agent id (e.g. `"claude-code"`, `"codex"`, `"antigravity"`).
  final String agentId;

  /// Coordinator session id that owns this worker (for usage roll-up and scope).
  final String parentSessionId;

  /// Optional model id to select on the spawned worker session (inherited from
  /// coordinator when omitted).
  final String? model;

  /// Optional effort level id to select on the spawned worker session
  /// (inherited from coordinator when omitted).
  final String? effort;

  /// Optional git worktree branch to create when explicitly requested by the
  /// caller (`null` = inherit coordinator's working directory).
  final String? worktreeBranch;

  /// Whether to fork from the coordinator conversation when supported.
  final bool fork;

  /// System-reminder note injected into the worker's initial message
  /// (identity, board tools, `@mention`/`[done]` rules, unattended permissions).
  final String workerSystemNote;

  /// Exclusive file/directory ownership globs or paths assigned to this worker.
  final List<String> filesOwned;

  /// Initial task assignment recorded as the worker's `#seq` brief on the board.
  final String brief;

  @override
  String toString() =>
      'OrchestratorSpawnPlan(assignedName: $assignedName, agentId: $agentId, '
      'model: $model, effort: $effort, worktreeBranch: $worktreeBranch, '
      'fork: $fork, parentSessionId: $parentSessionId, '
      'filesOwned: $filesOwned)';
}

/// Decoupled bridge between `SessionTools` / `Workspace` / `ClaudeCodeKernel`
/// and the Orchestrator v3 runtime (`lib/orchestrator/`), keeping
/// `lib/workspace/` free of direct runtime dependencies.
abstract class OrchestratorSessionBridge {
  /// Resolves a readable short name (e.g. `"后端"`, `"前端-2"`, `"指挥官"`) or
  /// id within [callerSessionId]'s orchestration scope to a session id.
  String? resolveMemberSessionId(String? callerSessionId, String query);

  /// Returns a human-readable short name for [targetSessionId] as seen by
  /// [callerSessionId].
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  );

  /// Whether [sessionId] participates in any active orchestration (either as
  /// the coordinator or as a worker).
  bool isOrchestratorMember(String? sessionId);

  /// Whether [sessionId] is the coordinator of an orchestration.
  bool isOrchestratorCoordinator(String? sessionId);

  /// Whether [sessionId] is the coordinator of a plain-mode session whose
  /// shared board was activated implicitly by `session_new` (keeping mode as
  /// non-orchestrator and retaining access to sidebar conversations).
  bool isImplicitCoordinator(String? sessionId) => false;

  /// Whether [sessionA] and [sessionB] belong to the same orchestration.
  bool isSameOrchestration(String? sessionA, String? sessionB);

  /// Whether [cwd] (a coordinator project directory or one of its worker
  /// worktrees) currently participates in an active Orchestrator Mode session.
  ///
  /// Used so `SessionTools` remains offered to orchestrator sessions even when
  /// the user's global `chat.sessionTools` setting is turned off.
  bool isOrchestratorActiveInCwd(String cwd) => false;

  /// Validates orchestrator spawn constraints (coordinator-only, disjoint
  /// active `files_owned` locks) and resolves inherited model/effort defaults.
  ///
  /// Returns `null` if the caller is not in orchestrator mode (allowing plain
  /// `session_new` behavior to proceed).
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? requestedName,
    String? brief,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
    bool fork = false,
    bool activateImplicit = false,
  });

  /// Called immediately after `session_new` starts the worker [thread] for
  /// [plan] (records the `spawn` event on the board and attaches live probes).
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  });

  /// Whether `SessionTools` should suppress `_Reports` auto-report follow-ups
  /// for a dispatch from [callerSessionId] to [targetSessionId].
  ///
  /// Returns `true` for orchestrator runs so all inter-agent communication
  /// flows cleanly through `board_post` + the 0-token stall watchdog without
  /// duplicate `_Reports` echoes.
  bool shouldSuppressAutoReport(
    String? callerSessionId,
    String targetSessionId,
  ) => false;

  /// Runtime `files_owned` edit boundary check invoked from
  /// `ClaudeCodeKernel._hookCallback` before an edit executes.
  ///
  /// Returns an actionable denial reason when [filePath] overlaps another
  /// active worker's `filesOwned` lock, or `null` when the edit is permitted.
  String? validateFileEdit({
    required String workerSessionId,
    required String filePath,
  }) => null;

  /// Checks whether claiming or editing [filesOwned] under [cwd] conflicts
  /// with any active orchestrator worker's `files_owned` lock.
  ///
  /// Returns an actionable conflict message when blocked, or `null` when
  /// permitted. Never exposes worker transcripts or private orchestration data.
  String? validateOwnershipClaim({
    required String cwd,
    required List<String> filesOwned,
    bool isEditCheck = false,
  }) => null;

  /// Called after `session_merge` successfully merges [targetSessionId]'s
  /// worktree branch into the repository's current branch.
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  });

  /// Optional hook invoked when the user sends a direct 1-on-1 message inside
  /// a worker's native conversation view (automatically clears paused state).
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {}

  /// Optional hook invoked when the user sends a direct message in the main
  /// coordinator conversation (automatically clears coordinator paused state).
  void onUserDirectMessageInCoordinator({
    required String coordinatorSessionId,
  }) {}

  /// Returns the known git worktree branch and path for [targetSessionId]
  /// within [callerSessionId]'s orchestration (useful for `session_merge`
  /// after cold-start restoration).
  ({String branch, String? path})? worktreeForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  /// Returns the coordinator's `parentSessionId` for a worker [sessionId]
  /// (used for usage roll-up when not already cached on [Workspace]).
  String? parentSessionIdOf(String? sessionId) => null;

  /// Returns all known worker session ids belonging to coordinator
  /// [parentSessionId] (used to back-fill legacy rows missing `psid`).
  Set<String> childSessionIdsOf(String parentSessionId) => const {};

  /// Cold-start descriptor for restoring a persisted orchestrator worker
  /// thread when clicked from `SessionLinks` or `OrchestratorSidePanel` before
  /// it is loaded in `Workspace.threads`.
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? model,
    String? effort,
    String? cwd,
    String? parentSessionId,
    bool adopted,
  })?
  workerDescriptor(String sessionIdOrName) => null;

  /// Discovers available models and efforts across all local agents, plugins,
  /// and custom providers for `session_models`.
  List<OrchestratorAgentModels> discoverModels({
    String? callerSessionId,
    String? callerCwd,
  }) => const [];

  /// Infers the canonical agent/kernel id owning [rawModel] from [catalog],
  /// preferring [preferredAgentId] when it owns a matching option and checking
  /// exact id matches before loose short-id/label matches.
  String inferAgentIdForModel(
    String rawModel, {
    required List<OrchestratorAgentModels> catalog,
    String? preferredAgentId,
  }) => resolveAgentIdForModel(
    rawModel,
    catalog: catalog,
    preferredAgentId: preferredAgentId,
  );

  /// Shared pure helper behind [inferAgentIdForModel].
  static String resolveAgentIdForModel(
    String rawModel, {
    required List<OrchestratorAgentModels> catalog,
    String? preferredAgentId,
  }) {
    final lower = rawModel.trim().toLowerCase();
    final preferred =
        (preferredAgentId != null && preferredAgentId.trim().isNotEmpty)
        ? canonicalOrchestratorAgentId(preferredAgentId)
        : 'claude-code';

    bool ownsExact(OrchestratorAgentModels agent) =>
        agent.models.any((m) => m.id.toLowerCase() == lower);

    bool ownsLoose(OrchestratorAgentModels agent) => agent.models.any((m) {
      final idLower = m.id.toLowerCase();
      final shortLower = formatOrchestratorShortModel(m.id).toLowerCase();
      final labelLower = m.label.toLowerCase();
      final providerModelLower = parseModelRef(m.id)?.model.toLowerCase();
      return idLower == lower ||
          shortLower == lower ||
          labelLower == lower ||
          providerModelLower == lower;
    });

    final preferredAgent = catalog
        .where(
          (a) =>
              a.available &&
              canonicalOrchestratorAgentId(a.agentId) == preferred,
        )
        .firstOrNull;
    if (preferredAgent != null &&
        (ownsExact(preferredAgent) || ownsLoose(preferredAgent))) {
      return canonicalOrchestratorAgentId(preferredAgent.agentId);
    }

    // Prefer exact model id matches across the catalog before loose matches.
    for (final agent in catalog) {
      if (!agent.available) continue;
      if (ownsExact(agent)) {
        return canonicalOrchestratorAgentId(agent.agentId);
      }
    }
    for (final agent in catalog) {
      if (!agent.available) continue;
      if (ownsLoose(agent)) {
        return canonicalOrchestratorAgentId(agent.agentId);
      }
    }

    // Explicit `@provider/<model>` refs (excluding `@plugin:`) belong to claude-code.
    final trimmed = rawModel.trim();
    if (parsePluginModelRef(trimmed) case final pluginRef?) {
      return canonicalOrchestratorAgentId(pluginRef.pluginId);
    }
    if (parseModelRef(trimmed) != null) {
      return 'claude-code';
    }
    return preferred;
  }

  /// Resolves the exact [KernelOption] that [selectModelForAgent] will choose,
  /// reusing the orchestrator's plugin-scoped matcher (preserving
  /// `parsePluginGroupId` and `pluginDefaultModelId` precedence).
  KernelOption? resolveModelOption(
    List<KernelOption> options, {
    required String agentId,
    String? modelId,
    String? sessionKernelId,
  }) {
    if (options.isEmpty) return null;
    final rawModel = modelId?.trim() ?? '';
    final explicitPlugin = parsePluginModelRef(rawModel);
    final canonicalAgent = explicitPlugin != null
        ? canonicalOrchestratorAgentId(explicitPlugin.pluginId)
        : (agentId.trim().isNotEmpty
              ? canonicalOrchestratorAgentId(agentId)
              : '');
    final effectiveModel = explicitPlugin?.modelId.trim() ?? rawModel;
    final wanted = effectiveModel.toLowerCase();
    final kernelId = (sessionKernelId == null || sessionKernelId.trim().isEmpty)
        ? ''
        : canonicalOrchestratorAgentId(sessionKernelId);

    if (canonicalAgent.isNotEmpty && canonicalAgent != 'claude-code') {
      final pluginOpts = [
        for (final o in options)
          if (parsePluginModelRef(o.id)?.pluginId.toLowerCase() ==
                  canonicalAgent ||
              parsePluginGroupId(o.group?.id)?.toLowerCase() == canonicalAgent)
            o,
      ];
      if (pluginOpts.isNotEmpty) {
        if (wanted.isNotEmpty) {
          final exactRef = pluginModelRef(
            canonicalAgent,
            effectiveModel,
          ).toLowerCase();
          final direct =
              pluginOpts
                  .where((o) => o.id.toLowerCase() == exactRef)
                  .firstOrNull ??
              pluginOpts
                  .where(
                    (o) =>
                        parsePluginModelRef(o.id)?.modelId.toLowerCase() ==
                        wanted,
                  )
                  .firstOrNull ??
              pluginOpts
                  .where((o) => o.id.toLowerCase() == wanted)
                  .firstOrNull ??
              pluginOpts
                  .where((o) => o.label.toLowerCase() == wanted)
                  .firstOrNull;
          if (direct != null) return direct;
        }
        final defaultRef = pluginModelRef(canonicalAgent).toLowerCase();
        return pluginOpts
                .where((o) => o.id.toLowerCase() == defaultRef)
                .firstOrNull ??
            pluginOpts
                .where(
                  (o) =>
                      parsePluginModelRef(o.id)?.modelId.toLowerCase() ==
                      pluginDefaultModelId,
                )
                .firstOrNull ??
            pluginOpts.first;
      }

      if (wanted.isNotEmpty) {
        final providerOpts = [
          for (final o in options)
            if (parsePluginModelRef(o.id) == null &&
                (parseModelRef(o.id)?.provider.toLowerCase() ==
                        canonicalAgent ||
                    o.group?.id.toLowerCase() == canonicalAgent ||
                    o.group?.label.toLowerCase() == canonicalAgent))
              o,
        ];
        if (providerOpts.isNotEmpty) {
          final rawLower = rawModel.toLowerCase();
          return providerOpts
                  .where((o) => o.id.toLowerCase() == rawLower)
                  .firstOrNull ??
              providerOpts
                  .where((o) => o.id.toLowerCase() == wanted)
                  .firstOrNull ??
              providerOpts
                  .where(
                    (o) => parseModelRef(o.id)?.model.toLowerCase() == wanted,
                  )
                  .firstOrNull ??
              providerOpts
                  .where((o) => o.label.toLowerCase() == wanted)
                  .firstOrNull;
        }
      }

      if (wanted.isNotEmpty &&
          (kernelId == canonicalAgent ||
              !options.any((o) => parsePluginModelRef(o.id) != null))) {
        return options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
            options.where((o) => o.label.toLowerCase() == wanted).firstOrNull;
      }
      return null;
    }

    if (wanted.isEmpty) return null;
    final pool = canonicalAgent == 'claude-code'
        ? [
            for (final o in options)
              if (parsePluginModelRef(o.id) == null) o,
          ]
        : options;
    final rawLower = rawModel.toLowerCase();
    return pool.where((o) => o.id.toLowerCase() == rawLower).firstOrNull ??
        pool.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        pool.where((o) => o.label.toLowerCase() == wanted).firstOrNull ??
        pool
            .where((o) => parseModelRef(o.id)?.model.toLowerCase() == wanted)
            .firstOrNull;
  }

  /// Suggests a distinct fallback model/agent when [errorText] looks like a
  /// rate-limit or quota failure (reusing orchestrator catalog logic).
  /// Returns `null` when [errorText] is not a rate-limit error or no
  /// alternative is available.
  String? rateLimitSuggestionFor(
    String errorText, {
    String? failedAgentId,
    String? failedModel,
    String? callerSessionId,
    String? callerCwd,
  }) => null;

  /// Selects [agentId] + [modelId] (+ optional [effort]) on [session], strictly
  /// preferring `@plugin:<agentId>/<modelId>` when [agentId] targets a plugin
  /// so same-named `@provider/` models never hijack plugin workers.
  void selectModelForAgent(
    ChatSession session,
    String agentId,
    String? modelId, {
    String? effort,
  }) {
    session.selectModelAndEffort(
      agentId: agentId,
      modelId: modelId,
      effortId: effort,
    );
  }
}
