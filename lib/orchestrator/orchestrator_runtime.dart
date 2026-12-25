import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'orchestrator_events.dart';
import 'orchestrator_mode.dart';
import 'orchestrator_session_store.dart';
import 'scheduler_file.dart';

/// 4-phase lifecycle of an [OrchestratorRuntime] attached to a chat session:
/// `idle` -> `drafting` -> `running` -> `completed`.
enum OrchestratorPhase {
  /// Orchestrator mode standby / no `.scheduler` written yet.
  idle,

  /// `.scheduler` file exists on disk; editable incrementally by agent `Edit`
  /// or interactively on the canvas until confirmed (or `autoConfirm`).
  drafting,

  /// `.scheduler` is locked and live multi-agent execution is in progress.
  running,

  /// All open gates passed and coordinator finalized the run.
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

/// Actionable gatekeeper error thrown when an orchestration constraint blocks
/// `session_new`, `session_send`, `session_merge`, or `orchestrator_mark`.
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

/// Thrown when spawning a parallel writer whose `files_owned` overlaps another
/// active writer's owned scope.
class OrchestratorOwnershipConflictException
    implements OrchestratorGateException {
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
  String get code => 'files_owned_overlap';

  @override
  String get message =>
      'Ownership conflict on "$requestedPath": overlaps "$conflictingPath" '
      'already owned by $conflictingOwnerName ($conflictingOwnerId).';

  @override
  String get nextAction =>
      'Assign non-overlapping files_owned paths or wait until '
      '$conflictingOwnerName finishes.';

  @override
  String toString() => '$message $nextAction';
}

/// Hard execution gatekeeper for Orchestrator v2 (`session_new`, `session_send`,
/// `session_merge`, and `orchestrator_mark(complete: true)`). Every failure
/// raises an actionable [OrchestratorGateException] telling the agent the exact
/// next step.
abstract final class OrchestratorGatekeeper {
  /// Guards `session_new` inside an orchestrator session:
  /// 1. Phase MUST be `running` (`.scheduler` confirmed/locked).
  /// 2. Role active count MUST NOT exceed `countPolicy.maxCount`.
  /// 3. `files_owned` MUST NOT overlap any active writer's `files_owned`.
  static void validateSpawn(
    OrchestratorRuntime runtime, {
    String? callerSessionId,
    String? roleName,
    List<String> filesOwned = const [],
  }) {
    if (callerSessionId != null &&
        callerSessionId.isNotEmpty &&
        (runtime.isWorkerSessionId(callerSessionId) ||
            OrchestratorRuntimeRegistry.isWorkerSession(callerSessionId))) {
      throw const OrchestratorGateException(
        code: 'coordinator_only',
        message:
            'Blocked session_new: only the main coordinator may spawn '
            'orchestrator workers.',
        nextAction:
            'Send a request to 指挥官 via session_send if additional help or '
            'another role instance is needed.',
      );
    }

    if (runtime.phase != OrchestratorPhase.running) {
      final pathHint = runtime.schedulerPath ?? '<schedulerPath>';
      final detail = switch (runtime.phase) {
        OrchestratorPhase.idle =>
          'Blocked session_new: orchestrator is in idle phase (no confirmed '
              '.scheduler yet).',
        OrchestratorPhase.drafting =>
          'Blocked session_new: orchestrator is still in drafting phase '
              '(scheduler not yet confirmed by the user).',
        OrchestratorPhase.completed =>
          'Blocked session_new: current orchestration run is already completed.',
        _ =>
          'Blocked session_new: orchestrator phase is ${runtime.phase.name}, '
              'not running.',
      };
      final next = switch (runtime.phase) {
        OrchestratorPhase.idle =>
          'Use native Write to create $pathHint and wait for user confirmation '
              'before spawning workers.',
        OrchestratorPhase.drafting =>
          'Wait for the user to confirm $pathHint (or apply requested tweaks '
              'with Edit); do NOT call session_new before confirmation.',
        _ =>
          'Confirm a fresh or updated .scheduler plan before calling session_new.',
      };
      throw OrchestratorGateException(
        code: 'phase_not_running',
        message: detail,
        nextAction: next,
      );
    }

    final frame = runtime.frame;
    if (frame != null && roleName != null && roleName.trim().isNotEmpty) {
      final role = frame.roleByNameOrId(roleName);
      if (role == null) {
        final available = frame.roles.map((r) => r.name).join(', ');
        throw OrchestratorGateException(
          code: 'unknown_role',
          message:
              'Blocked session_new: role "$roleName" is not defined in the '
              'locked .scheduler.',
          nextAction: 'Use one of the configured roles: $available.',
        );
      }
      final activeCount = runtime.activeCountForRole(role);
      if (activeCount >= role.countPolicy.maxCount) {
        final activeNames = runtime.nodes
            .where(
              (n) =>
                  !n.status.isTerminal &&
                  (n.roleName == role.name || n.roleId == role.id),
            )
            .map((n) => n.name)
            .join(', ');
        throw OrchestratorGateException(
          code: 'role_count_limit',
          message:
              'Blocked session_new: role "${role.name}" has reached its active '
              'instance cap (${role.countPolicy.maxCount}; active: $activeNames).',
          nextAction:
              'Continue working with an existing node via session_send instead '
              'of spawning a duplicate, or wait for an active instance to finish.',
        );
      }
    }

    final normalizedFiles = [
      for (final f in filesOwned)
        if (OrchestratorRuntime.normalizeScopePath(f).isNotEmpty)
          OrchestratorRuntime.normalizeScopePath(f),
    ];
    if (normalizedFiles.isNotEmpty) {
      for (final active in runtime.nodes) {
        if (!active.holdsWriteLock) continue;
        for (final req in normalizedFiles) {
          for (final owned in active.filesOwned) {
            if (OrchestratorRuntime.pathsOverlap(req, owned)) {
              throw OrchestratorOwnershipConflictException(
                requestedPath: req,
                conflictingOwnerId: active.name,
                conflictingOwnerName: active.name,
                conflictingPath: owned,
              );
            }
          }
        }
      }
      for (final active in runtime.members) {
        if (!active.holdsWriteLock) continue;
        // Skip mirrored entries already checked in runtime.nodes.
        if (runtime.nodeByNameOrSession(active.id) != null) continue;
        for (final req in normalizedFiles) {
          for (final owned in active.filesOwned) {
            if (OrchestratorRuntime.pathsOverlap(req, owned)) {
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
  }

  /// Guards coordinator `session_send` calls against retrying a worker that
  /// already hit `rules.maxRejects` without user approval.
  static void validateSend(
    OrchestratorRuntime runtime, {
    required String callerSessionId,
    required String targetSessionId,
  }) {
    if (runtime.isWorkerSessionId(callerSessionId)) return;
    final target = runtime.nodeByNameOrSession(targetSessionId);
    if (target == null) return;
    final maxRejects = runtime.rules.maxRejects;
    if (target.rejectCount >= maxRejects && !target.rejectOverrideApproved) {
      throw OrchestratorGateException(
        code: 'max_rejects_reached',
        message:
            'Blocked session_send to "${target.name}": review rejection count '
            'reached limit (${target.rejectCount}/$maxRejects).',
        nextAction:
            'Escalate the deadlock to the user in the main conversation and '
            'wait for user approval before sending another revision turn to '
            '"${target.name}".',
      );
    }
  }

  /// Guards `session_merge` when `review_gate == true` and the node has not
  /// passed review yet (unless `force == true`).
  static void validateMerge(
    OrchestratorRuntime runtime, {
    required String target,
    required bool force,
  }) {
    if (force || !runtime.rules.reviewGate) return;
    final node = runtime.nodeByNameOrSession(target);
    if (node == null) return;
    if (node.stage == OrchestratorRoleStage.build &&
        node.reviewStatus != OrchestratorReviewStatus.passed) {
      throw OrchestratorGateException(
        code: 'review_gate_blocked',
        message:
            'Blocked session_merge for "${node.name}": review_gate is enabled '
            'and current reviewStatus is "${node.reviewStatus.id}" (not passed).',
        nextAction:
            'Have a verify role review "${node.name}", record '
            'orchestrator_mark(review_updates: [{target: "${node.name}", '
            'status: "passed"}]), and then retry session_merge (or pass '
            'force: true to override).',
      );
    }
  }

  /// Guards `orchestrator_mark(complete: true)` against completing while any
  /// open gates remain.
  static void validateComplete(OrchestratorRuntime runtime) {
    final gates = runtime.computeOpenGates();
    if (gates.isEmpty) return;
    final list = gates.map((g) => '- $g').join('\n');
    throw OrchestratorGateException(
      code: 'open_gates_remaining',
      message:
          'Blocked orchestrator_mark(complete: true): ${gates.length} open '
          'gate(s) remain:\n$list',
      nextAction:
          'Resolve every open gate listed above and call '
          'orchestrator_mark(complete: true) again.',
    );
  }
}

/// Context Constraint Engine producing compact (~150-220 token)
/// `<system-reminder>` notes across all Orchestrator v2 phases and worker
/// sessions.
abstract final class ContextReminderBuilder {
  /// Compact `idle` phase reminder: gives allocated `<schedulerPath>`, locally
  /// available `agent / model(efforts)`, exact minimal `.scheduler` schema, and
  /// tells the coordinator to inspect the repo and use native `Write` only.
  static String idleNote({
    required String schedulerPath,
    required List<OrchestratorAgentOption> availableAgents,
  }) {
    final agentLines = _formatAgentCatalog(availableAgents);
    return '<system-reminder>BaoCode Orchestrator Mode (phase: idle).\n'
        'Scheduler path: $schedulerPath\n'
        'Local agents & models:\n$agentLines\n'
        'Minimal .scheduler JSON schema (top-level fallback="auto"; NO "permission" field):\n'
        '{"version":1,"title":"...","leader":{"strategy":"inherit"},"fallback":"auto",'
        '"roles":[{"id":"...","name":"...","stage":"build|verify","agent":"...",'
        '"model":"...","effort":"...","count":"fixed_1|up_to_2|up_to_3|up_to_4","duty":"..."}],'
        '"rules":{"review_gate":true,"isolate_branch":true,"max_rejects":3}}\n'
        'Rules: Inspect the repo as needed, then use native Write to create '
        '$schedulerPath using only agents/models listed above. Keep prose brief '
        'and wait for user confirmation. Do NOT call session_new or edit repo '
        'source files yet.</system-reminder>';
  }

  /// Compact `drafting` phase reminder: summarizes current `.scheduler` roles,
  /// includes any canvas manual diffs from [pendingEvents], and instructs the
  /// coordinator to use native `Edit` for incremental changes.
  static String draftingNote({
    required String schedulerPath,
    required SchedulerFrame frame,
    List<String> pendingEvents = const [],
  }) {
    final rolesLine = frame.roles
        .map(
          (r) =>
              '${r.name}[${r.stage.id}] ${r.agentId}/${r.model.isEmpty ? 'default' : r.model}'
              '${r.effort.isNotEmpty ? '(${r.effort})' : ''}(${r.countPolicy.compactLabel})',
        )
        .join('; ');
    final eventsBlock = pendingEvents.isEmpty
        ? ''
        : '\nEvents Since Last Turn:\n${pendingEvents.map((e) => '- $e').join('\n')}';
    return '<system-reminder>BaoCode Orchestrator Mode (phase: drafting).\n'
        'Scheduler file: $schedulerPath\n'
        'Current plan "${frame.title}": $rolesLine | rules: '
        'review_gate=${frame.rules.reviewGate}, '
        'isolate_branch=${frame.rules.isolateBranch}, '
        'max_rejects=${frame.rules.maxRejects}$eventsBlock\n'
        'Rules: Use native Edit on $schedulerPath for incremental edits '
        '(avoid rewriting the whole file). Do NOT call session_new or edit '
        'repo source files until the user confirms the scheduler.</system-reminder>';
  }

  /// One-shot `started` unlock reminder (mirroring `planStartedNote`): locks
  /// `.scheduler`, unlocks `session_new`, dynamically builds ONE live minimal
  /// `session_new` example from `frame.roles.first` (never hardcoded!), names
  /// `<boardPath>` and `board_write`, and enforces coordinator-only wrap-up.
  static String startedNote({
    required String schedulerPath,
    required String boardPath,
    required SchedulerFrame frame,
  }) {
    final roleSummary = frame.roles
        .map(
          (r) =>
              '${r.name}[${r.stage.id}]: ${r.agentId}/${r.model.isEmpty ? 'default' : r.model}'
              '${r.effort.isNotEmpty ? '(${r.effort})' : ''} (${r.countPolicy.id})',
        )
        .join('; ');
    final exampleSection = frame.roles.isEmpty
        ? 'Use session_new with the configured roles (其余参数以工具 schema 为准).'
        : _buildDynamicSpawnExample(frame);
    return '<system-reminder>The user confirmed the orchestrator scheduler '
        '($schedulerPath): drafting is over, the scheduler is locked, and '
        'session_new is now unlocked. Earlier drafting restrictions no longer apply.\n'
        'Locked roles: $roleSummary\n'
        '$exampleSection\n'
        'Consensus board: $boardPath — use board_write for shared decisions & progress.\n'
        'Coordinator-only wrap-up: ONLY you may merge branches (session_merge) '
        'and mark reviews/completion (orchestrator_mark). Dispatch workers now.</system-reminder>';
  }

  /// Refreshed every turn / `_Reports` wakeup during `running` phase:
  /// Todo-style progress board using ONLY readable short names (ZERO UUIDs!),
  /// consensus board count & highlights, `Events Since Last Turn`, and
  /// `Open Gates Before Complete`.
  static String runningNote({
    required String boardPath,
    required SchedulerFrame frame,
    required List<OrchestratorNodeState> nodes,
    required int boardEntryCount,
    required String recentBoardSummary,
    List<String> pendingEvents = const [],
    List<String> openGates = const [],
  }) {
    final todoLines = nodes.isEmpty
        ? '- [ ] 尚未派发任何节点（可调用 session_new 启动角色）'
        : nodes.map((n) {
            final box = switch (n.status) {
              OrchestratorMemberStatus.done => '[x]',
              OrchestratorMemberStatus.killed => '[-]',
              OrchestratorMemberStatus.working ||
              OrchestratorMemberStatus.rateLimited => '[~]',
              _ => '[ ]',
            };
            final modelDesc = formatOrchestratorModelAndEffort(
              n.model,
              n.effort,
            );
            final branchPart = n.merged
                ? 'merged'
                : (n.worktreeBranch != null && n.worktreeBranch!.isNotEmpty
                      ? 'branch:${n.worktreeBranch}'
                      : 'no-branch');
            final reviewPart = n.stage == OrchestratorRoleStage.build
                ? 'review:${n.reviewStatus.id}'
                      '${n.rejectCount > 0 ? '(rej:${n.rejectCount})' : ''}'
                : 'verify';
            final boardPart = n.hasWroteBoard ? 'board:yes' : 'board:no';
            return '- $box ${n.name} (${n.agentId}${modelDesc.isEmpty ? '' : '/$modelDesc'}) | '
                '${n.status.id} | $reviewPart | $branchPart | $boardPart';
          }).join('\n');

    final eventsBlock = pendingEvents.isEmpty
        ? ''
        : '\nEvents Since Last Turn:\n${pendingEvents.map((e) => '- $e').join('\n')}';

    final gatesBlock = openGates.isEmpty
        ? '- None (ready for orchestrator_mark(complete: true))'
        : openGates.map((g) => '- $g').join('\n');

    return '<system-reminder>BaoCode Orchestrator Progress (phase: running · ${frame.title}):\n'
        '$todoLines\n'
        'Consensus Board ($boardPath, $boardEntryCount entries):\n'
        '$recentBoardSummary$eventsBlock\n'
        'Open Gates Before Complete:\n$gatesBlock\n'
        'Address teammates by short name via session_send; update review '
        'results and finalize via orchestrator_mark (coordinator-only).</system-reminder>';
  }

  /// Worker identity & environment reminder injected into spawned child
  /// sessions.
  static String workerIdentityNote({
    required String assignedName,
    required OrchestratorRole role,
    required String boardPath,
    required List<String> peerRoster,
    List<String> filesOwned = const [],
    String? worktreePath,
    String? worktreeBranch,
  }) {
    final roster = peerRoster.isEmpty ? '指挥官' : peerRoster.join('、');
    final scopeParts = <String>[
      if (filesOwned.isNotEmpty) 'Owned files: ${filesOwned.join(', ')}',
      if (worktreePath != null && worktreePath.isNotEmpty)
        'Worktree: $worktreePath${worktreeBranch != null ? ' ($worktreeBranch)' : ''}',
    ];
    final scopeLine = scopeParts.isEmpty ? '' : '\n${scopeParts.join(' | ')}';
    final verifyConstraint = role.stage == OrchestratorRoleStage.verify
        ? '\n只读审查约束（verify）：严禁修改业务源码，仅读取代码与运行测试/检查命令，发现问题请给出精确 file:line 并反馈给队友/指挥官。'
        : '';
    return '<system-reminder>$orchestratorInternalSessionMarker'
        '你是协作节点「$assignedName」（角色：${role.name}，阶段：${role.stage.id}）。\n'
        '职责：${role.duty.isEmpty ? role.name : role.duty}$scopeLine\n'
        '团队花名册（均可通过 session_send 使用短名称点对点直接发消息，无需 UUID）：$roster。\n'
        '共享共识板：$boardPath —— 强制规则：关键接口约定、阶段进度、审查结论或风险必须调用 board_write 写入共识板。\n'
        '你处于无人关注、静默完全权限的后台协作环境，严禁向用户提问或等待确认，遇分歧或阻塞直接发消息给队友或指挥官并写共识板。'
        '$verifyConstraint\n'
        '严禁自行合并主分支（session_merge）或宣告整体完成（orchestrator_mark），合并与最终结案收尾仅由指挥官负责。</system-reminder>';
  }

  /// Compact follow-up reminder attached to subsequent messages routed to an
  /// existing worker session.
  static String workerFollowUpNote({
    required String assignedName,
    required String boardPath,
    required List<String> peerRoster,
    required bool hasWroteBoard,
    bool isVerify = false,
  }) {
    final roster = peerRoster.isEmpty ? '指挥官' : peerRoster.join('、');
    final boardReminder = hasWroteBoard
        ? '如有新共识或结论变化，请同步调用 board_write 更新 $boardPath。'
        : '你尚未写入共享共识板（$boardPath），完成后请务必调用 board_write 记录关键结论。';
    final verifyReminder = isVerify ? ' 保持只读审查约束，不修改业务源码。' : '';
    return '<system-reminder>节点「$assignedName」续办提醒：团队成员 [$roster] 可直接用短名称通过 session_send P2P 沟通。'
        '$boardReminder 你处于无人关注、静默完全权限的后台协作环境，严禁向用户提问或等待确认，且严禁自行合并主分支或宣告整体完成。'
        '$verifyReminder</system-reminder>';
  }

  static String _buildDynamicSpawnExample(SchedulerFrame frame) {
    final first = frame.roles.first;
    final payload = <String, Object?>{
      'role': first.name,
      'agent': first.agentId,
      if (first.model.isNotEmpty) 'model': first.model,
      if (first.effort.isNotEmpty) 'effort': first.effort,
      'text': '<明确任务与验收标准>',
    };
    return 'Live session_new example (${first.name}): '
        '${jsonEncode(payload)} （其余参数以工具 schema 为准）';
  }

  static String _formatAgentCatalog(List<OrchestratorAgentOption> agents) {
    if (agents.isEmpty) return '- (none discovered)';
    final lines = <String>[];
    for (final agent in agents) {
      if (!agent.available) continue;
      final models = agent.models.take(5).map((m) {
        final efforts = m.efforts.isEmpty
            ? ''
            : '(${m.efforts.take(4).join(',')})';
        return '${m.id}$efforts';
      }).join(', ');
      final suffix = agent.models.length > 5
          ? ' +${agent.models.length - 5} more'
          : '';
      lines.add('- ${agent.id}: ${models.isEmpty ? 'default' : models}$suffix');
    }
    return lines.isEmpty ? '- (none available)' : lines.join('\n');
  }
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
      runtime.isV2Enabled ||
      runtime.isActive ||
      runtime.isDesigning ||
      runtime.isRunning;

  /// All currently registered runtimes (newest last).
  static Iterable<OrchestratorRuntime> get allRuntimes =>
      List.unmodifiable(_all);

  /// Whether [sessionId] is registered as the coordinator of an orchestration.
  static bool isCoordinatorSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final rt = _bySession[sessionId];
    return rt != null && _isBusy(rt);
  }

  /// Returns the coordinator session id owning [workerSessionId], if known.
  static String? coordinatorSessionIdForWorker(String? workerSessionId) {
    if (workerSessionId == null || workerSessionId.isEmpty) return null;
    final rt = _byWorkerSession[workerSessionId];
    return rt?.sessionId;
  }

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
    SchedulerFile? schedulerFile,
    OrchestratorHostDelegate? host,
    String? sessionId,
    String? cwd,
    DateTime Function()? clock,
  }) : runtimeId = runtimeId ?? 'orch-${++_nextRuntimeId}',
       schedulerFile = schedulerFile ?? SchedulerFile.instance,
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
  final SchedulerFile schedulerFile;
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

  // --- Orchestrator v2 (.scheduler + .board.md) State ------------------------
  bool _v2Enabled = false;
  String? _schedulerPath;
  String? _boardPath;
  bool _autoConfirm = false;
  SchedulerFrame? _frame;
  String? _schedulerError;
  final List<OrchestratorNodeState> _nodes = [];
  final List<String> _pendingEvents = [];
  bool _pendingStartedNote = false;
  int _boardEntryCount = 0;
  List<BoardEntry> _recentBoardEntries = const [];
  VoidCallback? _cancelSchedulerWatch;
  String? _lastWrittenSchedulerJson;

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
    for (var i = 0; i < _nodes.length; i++) {
      final node = _nodes[i];
      if (node.status == OrchestratorMemberStatus.working ||
          node.status == OrchestratorMemberStatus.rateLimited) {
        _nodes[i] = node.copyWith(
          status: OrchestratorMemberStatus.waiting,
          lastActivity: '已停止，等待继续',
          elapsed: _elapsedForNode(node, now),
        );
        changed = true;
      }
    }
    if (!_v2Enabled && _phase == OrchestratorPhase.running) {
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
      _v2Enabled ||
      _schedulerPath != null ||
      _frame != null ||
      _nodes.isNotEmpty ||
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

  // --- Orchestrator v2 Public Getters & Lifecycle ----------------------------

  /// Whether Orchestrator v2 (`.scheduler` + `.board.md`) mode is active.
  bool get isV2Enabled => _v2Enabled;

  /// Whether either v2 or legacy orchestrator mode is active on this session.
  bool get isOrchestratorEnabled => _v2Enabled || isActive;

  String? get schedulerPath => _schedulerPath;
  String? get boardPath => _boardPath;
  bool get autoConfirm => _autoConfirm;
  SchedulerFrame? get frame => _frame;
  String? get schedulerError => _schedulerError;

  /// Active guardrails from the v2 `.scheduler` frame (or legacy mode).
  OrchestratorRules get rules =>
      _frame?.rules ?? _activeMode?.rules ?? const OrchestratorRules();

  /// Live v2 bound nodes spawned in the current orchestration run.
  List<OrchestratorNodeState> get nodes => List.unmodifiable(_nodes);

  /// Unconsumed event strings queued for the next coordinator reminder.
  List<String> get pendingEvents => List.unmodifiable(_pendingEvents);

  /// Cached entry count in `<rand>.board.md` for reminders & the runtime dock.
  int get boardEntryCount => _boardEntryCount;

  /// Recent parsed entries from `<rand>.board.md`.
  List<BoardEntry> get recentBoardEntries =>
      List.unmodifiable(_recentBoardEntries);

  /// Compact summary of recent consensus board entries (up to 6).
  String get recentBoardSummary =>
      SchedulerFile.formatRecentBoardSummary(_recentBoardEntries, maxEntries: 6);

  /// Whether the one-shot `started` unlock reminder is queued for the next turn.
  bool get hasPendingStartedNote => _pendingStartedNote;

  /// Number of v2 nodes currently running (`working` or `rateLimited`).
  int get runningNodeCount => _nodes
      .where(
        (n) =>
            n.status == OrchestratorMemberStatus.working ||
            n.status == OrchestratorMemberStatus.rateLimited,
      )
      .length;

  /// Enters Orchestrator v2 mode, allocating a fresh `<rand>.scheduler` and
  /// `<rand>.board.md` pair (unless already allocated in an unfinished run) and
  /// watching `<schedulerPath>` for agent native `Write`/`Edit` updates.
  ({String schedulerPath, String boardPath}) enterOrchestratorMode({
    bool? autoConfirm,
    String? existingSchedulerPath,
  }) {
    _availableAgents = List.unmodifiable(host.listAvailableAgents());
    _pendingExitNote = false;
    if (autoConfirm != null) _autoConfirm = autoConfirm;

    final reuseExisting =
        existingSchedulerPath == null &&
        _v2Enabled &&
        _schedulerPath != null &&
        _boardPath != null &&
        _phase != OrchestratorPhase.completed;

    if (!reuseExisting) {
      if (existingSchedulerPath != null &&
          existingSchedulerPath.trim().isNotEmpty) {
        _schedulerPath = existingSchedulerPath.trim();
        _boardPath = SchedulerFile.boardPathFor(_schedulerPath!);
      } else {
        final pair = schedulerFile.allocatePaths();
        _schedulerPath = pair.schedulerPath;
        _boardPath = pair.boardPath;
      }
      _frame = null;
      _schedulerError = null;
      _nodes.clear();
      _pendingEvents.clear();
      _pendingStartedNote = false;
      _boardEntryCount = 0;
      _recentBoardEntries = const [];
      _phase = OrchestratorPhase.idle;
      _syncLegacyMembersFromNodes();
    }

    _v2Enabled = true;
    _attachSchedulerWatcher();
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    return (schedulerPath: _schedulerPath!, boardPath: _boardPath!);
  }

  /// Exits Orchestrator v2 mode and returns to regular single-agent mode.
  void exitOrchestratorMode() {
    final wasActive = _v2Enabled || isActive;
    _detachSchedulerWatcher();
    _v2Enabled = false;
    _pendingStartedNote = false;
    _pendingEvents.clear();
    _phase = OrchestratorPhase.idle;
    if (wasActive) _pendingExitNote = true;
    _notify();
  }

  /// Toggles `autoConfirm`. If enabled while in `drafting` with a valid frame,
  /// immediately locks the scheduler and enters `running`.
  void setAutoConfirm(bool value) {
    if (_autoConfirm == value) return;
    _autoConfirm = value;
    if (value && _phase == OrchestratorPhase.drafting && _frame != null) {
      confirmScheduler();
      return;
    }
    _notify();
  }

  /// Reloads `<schedulerPath>` from disk, parses & validates it, and advances
  /// `idle -> drafting` (or directly to `running` when `autoConfirm == true`).
  Future<SchedulerFrame?> reloadSchedulerFromDisk() async {
    final path = _schedulerPath;
    if (path == null || path.isEmpty) return null;
    final res = await schedulerFile.tryReadScheduler(path);
    if (_disposed) return null;
    if (res.rawText == null) return _frame;
    if (_lastWrittenSchedulerJson != null &&
        res.rawText == _lastWrittenSchedulerJson) {
      _lastWrittenSchedulerJson = null;
      return _frame;
    }
    _lastWrittenSchedulerJson = null;
    if (res.error != null) {
      _schedulerError = res.error;
      _notify();
      return null;
    }
    final parsed = res.frame;
    if (parsed == null) return _frame;
    _schedulerError = null;
    _frame = parsed;
    _v2Enabled = true;

    if (_phase == OrchestratorPhase.idle ||
        _phase == OrchestratorPhase.completed) {
      if (_autoConfirm) {
        _phase = OrchestratorPhase.running;
        _pendingStartedNote = true;
      } else {
        _phase = OrchestratorPhase.drafting;
      }
    } else if (_phase == OrchestratorPhase.drafting && _autoConfirm) {
      _phase = OrchestratorPhase.running;
      _pendingStartedNote = true;
    }
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    return parsed;
  }

  /// Hook called when a kernel translator or file watcher observes a native
  /// `Write`/`Edit` on a `.scheduler` file path.
  Future<SchedulerFrame?> onSchedulerFileUpdated(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty || !SchedulerFile.isSchedulerPath(trimmed)) {
      return null;
    }
    if (_schedulerPath == null || _schedulerPath!.isEmpty) {
      _schedulerPath = trimmed;
      _boardPath = SchedulerFile.boardPathFor(trimmed);
      _v2Enabled = true;
      _attachSchedulerWatcher();
    } else if (_schedulerPath != trimmed) {
      _schedulerPath = trimmed;
      _boardPath = SchedulerFile.boardPathFor(trimmed);
      _attachSchedulerWatcher();
    }
    _lastWrittenSchedulerJson = null;
    return reloadSchedulerFromDisk();
  }

  /// Writes canvas edits atomically back to `<schedulerPath>` and records a
  /// concise `[画布修改]` event in [pendingEvents] for the next coordinator turn.
  Future<void> updateFrameFromCanvas(
    SchedulerFrame updated, {
    String? diffSummary,
  }) async {
    if (_schedulerPath == null || _schedulerPath!.isEmpty) {
      final pair = schedulerFile.allocatePaths();
      _schedulerPath = pair.schedulerPath;
      _boardPath = pair.boardPath;
      _v2Enabled = true;
      _attachSchedulerWatcher();
    }
    final previous = _frame;
    final normalized = updated.copyWith(fallback: SchedulerFrame.defaultFallback);
    final pretty = normalized.toPrettyJson();
    _lastWrittenSchedulerJson = pretty;
    await schedulerFile.writeScheduler(_schedulerPath!, normalized);
    if (_disposed) return;

    _frame = normalized;
    _schedulerError = null;
    if (_phase == OrchestratorPhase.idle) {
      _phase = _autoConfirm
          ? OrchestratorPhase.running
          : OrchestratorPhase.drafting;
      if (_phase == OrchestratorPhase.running) _pendingStartedNote = true;
    }

    final summary = (diffSummary != null && diffSummary.trim().isNotEmpty)
        ? diffSummary.trim()
        : _describeFrameDiff(previous, normalized);
    if (summary.isNotEmpty) {
      recordPendingEvent('[画布修改] $summary');
    }
    _notify();
  }

  /// Locks the drafted `.scheduler`, transitions to `running`, and queues the
  /// one-shot `started` reminder unlocking `session_new`.
  void confirmScheduler() {
    if (_frame == null) {
      throw const OrchestratorGateException(
        code: 'missing_scheduler',
        message: 'Cannot confirm orchestrator: no valid .scheduler frame loaded.',
        nextAction: 'Write a valid .scheduler file first.',
      );
    }
    if (_phase == OrchestratorPhase.running) return;
    _phase = OrchestratorPhase.running;
    _pendingStartedNote = true;
    _pendingEvents.clear();
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
  }

  /// Appends an event line (`[画布修改]`, `[限流接力]`, `[人工介入]`, etc.) to
  /// the single-consumption coordinator buffer.
  void recordPendingEvent(String event) {
    final trimmed = event.trim();
    if (trimmed.isEmpty) return;
    _pendingEvents.add(trimmed);
    _notify();
  }

  /// Consumes and clears all buffered [pendingEvents].
  List<String> consumePendingEvents() {
    if (_pendingEvents.isEmpty) return const [];
    final copy = List<String>.unmodifiable(_pendingEvents);
    _pendingEvents.clear();
    return copy;
  }

  /// Builds the phase-appropriate `<system-reminder>` for the coordinator turn.
  /// Consumes one-shot flags (`_pendingStartedNote`) and [pendingEvents] when
  /// [consumeEvents] is `true`.
  String? buildCoordinatorReminder({bool consumeEvents = true}) {
    if (!_v2Enabled) return null;
    switch (_phase) {
      case OrchestratorPhase.idle:
        final path = _schedulerPath;
        if (path == null || path.isEmpty) return null;
        return ContextReminderBuilder.idleNote(
          schedulerPath: path,
          availableAgents: _availableAgents,
        );
      case OrchestratorPhase.drafting:
        final path = _schedulerPath;
        final currentFrame = _frame;
        if (path == null || currentFrame == null) return null;
        final events = consumeEvents
            ? consumePendingEvents()
            : List<String>.unmodifiable(_pendingEvents);
        return ContextReminderBuilder.draftingNote(
          schedulerPath: path,
          frame: currentFrame,
          pendingEvents: events,
        );
      case OrchestratorPhase.running:
        final currentFrame = _frame;
        final schedPath = _schedulerPath ?? '';
        final bPath = _boardPath ?? SchedulerFile.boardPathFor(schedPath);
        if (currentFrame == null) return null;
        if (_pendingStartedNote) {
          if (consumeEvents) {
            _pendingStartedNote = false;
            _pendingEvents.clear();
          }
          return ContextReminderBuilder.startedNote(
            schedulerPath: schedPath,
            boardPath: bPath,
            frame: currentFrame,
          );
        }
        final events = consumeEvents
            ? consumePendingEvents()
            : List<String>.unmodifiable(_pendingEvents);
        return ContextReminderBuilder.runningNote(
          boardPath: bPath,
          frame: currentFrame,
          nodes: _nodes,
          boardEntryCount: _boardEntryCount,
          recentBoardSummary: recentBoardSummary,
          pendingEvents: events,
          openGates: computeOpenGates(),
        );
      case OrchestratorPhase.completed:
        return null;
    }
  }

  /// Allocates the next unique readable short name for [roleName]:
  /// first instance gets `"前端"`, second `"前端-2"`, third `"前端-3"`, etc.
  String allocateNodeShortName(String roleName) {
    final base = roleName.trim().isEmpty ? '成员' : roleName.trim();
    final existing = {for (final n in _nodes) n.name};
    if (!existing.contains(base)) return base;
    var index = 2;
    while (existing.contains('$base-$index')) {
      index++;
    }
    return '$base-$index';
  }

  /// Returns the readable team roster (`指挥官` + all active node short names
  /// and configured role names without duplicates).
  List<String> peerRosterNames({String? includeName}) {
    final names = <String>['指挥官'];
    final seen = <String>{'指挥官'};
    void addUnique(String raw) {
      final t = raw.trim();
      if (t.isNotEmpty && seen.add(t)) names.add(t);
    }

    for (final node in _nodes) {
      if (node.status != OrchestratorMemberStatus.killed) {
        addUnique(node.name);
      }
    }
    if (includeName != null) addUnique(includeName);
    if (_frame case final current?) {
      for (final role in current.roles) {
        addUnique(role.name);
      }
    }
    return List.unmodifiable(names);
  }

  /// Looks up a v2 bound node by exact short [name], exact [sessionId],
  /// case-insensitive name, or unambiguous role name.
  OrchestratorNodeState? nodeByNameOrSession(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    for (final node in _nodes) {
      if (node.name == trimmed || node.sessionId == trimmed) return node;
    }
    final lower = trimmed.toLowerCase();
    for (final node in _nodes) {
      if (node.name.toLowerCase() == lower ||
          (node.sessionId?.toLowerCase() == lower)) {
        return node;
      }
    }
    final byRole = _nodes
        .where(
          (n) =>
              n.status != OrchestratorMemberStatus.killed &&
              (n.roleName.toLowerCase() == lower ||
                  n.roleId.toLowerCase() == lower),
        )
        .toList();
    return byRole.length == 1 ? byRole.first : null;
  }

  OrchestratorNodeState? nodeBySessionId(String? sessionId) {
    if (sessionId == null || sessionId.trim().isEmpty) return null;
    final target = sessionId.trim();
    for (final node in _nodes) {
      if (node.sessionId == target) return node;
    }
    return null;
  }

  /// Whether [sessionId] belongs to a worker node of this runtime.
  bool isWorkerSessionId(String? sessionId) {
    if (sessionId == null || sessionId.trim().isEmpty) return false;
    final sid = sessionId.trim();
    if (nodeBySessionId(sid) != null) return true;
    for (final m in _members) {
      if (m.threadId == sid) return true;
    }
    return false;
  }

  /// Number of live (non-terminal) nodes spawned for [role].
  int activeCountForRole(OrchestratorRole role) => _nodes
      .where(
        (n) =>
            !n.status.isTerminal &&
            (n.roleName == role.name ||
                (role.id.isNotEmpty && n.roleId == role.id)),
      )
      .length;

  /// Computes all open gates blocking `orchestrator_mark(complete: true)`:
  /// - running nodes (`working` / `rateLimited`)
  /// - unreviewed build nodes when `review_gate == true`
  /// - unmerged worktree branches
  /// - max-reject escalations without user approval
  List<String> computeOpenGates() {
    final gates = <String>[];
    final currentRules = rules;

    final runningNames = [
      for (final n in _nodes)
        if (n.status == OrchestratorMemberStatus.working ||
            n.status == OrchestratorMemberStatus.rateLimited)
          n.name,
    ];
    if (runningNames.isNotEmpty) {
      gates.add(
        '运行中节点未结束: ${runningNames.join('、')}（请等待其完成或停止后再结案）',
      );
    }

    if (currentRules.reviewGate) {
      final unreviewed = [
        for (final n in _nodes)
          if (n.status != OrchestratorMemberStatus.killed &&
              n.stage == OrchestratorRoleStage.build &&
              n.reviewStatus != OrchestratorReviewStatus.passed)
            '${n.name}(${n.reviewStatus.id})',
      ];
      if (unreviewed.isNotEmpty) {
        gates.add(
          '未通过审查的开发节点: ${unreviewed.join('、')}（请审查后调用 orchestrator_mark 更新 review_updates 为 passed）',
        );
      }
    }

    final unmerged = [
      for (final n in _nodes)
        if (n.hasOpenWorktree)
          '${n.name}${n.worktreeBranch != null ? '(${n.worktreeBranch})' : ''}',
    ];
    if (unmerged.isNotEmpty) {
      gates.add(
        '未合并的 worktree 分支: ${unmerged.join('、')}（请先调用 session_merge 合并到主分支）',
      );
    }

    final escalated = [
      for (final n in _nodes)
        if (n.status != OrchestratorMemberStatus.killed &&
            n.rejectCount >= currentRules.maxRejects &&
            !n.rejectOverrideApproved)
          '${n.name}(${n.rejectCount}/${currentRules.maxRejects})',
    ];
    if (escalated.isNotEmpty) {
      gates.add(
        '打回次数已达上限的节点: ${escalated.join('、')}（需用户确认后再继续或结案）',
      );
    }

    return List.unmodifiable(gates);
  }

  /// Registers a newly spawned v2 worker node, binds its session in
  /// [OrchestratorRuntimeRegistry], and mirrors into [_members].
  OrchestratorNodeState registerSpawnedNode(OrchestratorNodeState node) {
    _nodes.removeWhere((n) => n.name == node.name);
    final withStart = node.startedAt == null
        ? node.copyWith(startedAt: _clock())
        : node;
    _nodes.add(withStart);
    if (withStart.sessionId case final sid? when sid.isNotEmpty) {
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        sid,
        memberId: withStart.name,
        worktreePath: withStart.worktreePath,
      );
    }
    _syncLegacyMembersFromNodes();
    OrchestratorRuntimeRegistry.promote(this);
    _notify();
    return withStart;
  }

  /// Updates a bound v2 node's real kernel [sessionId] once known.
  void bindNodeSessionId(String nodeName, String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return;
    final idx = _nodes.indexWhere((n) => n.name == nodeName);
    if (idx < 0) return;
    final node = _nodes[idx];
    if (node.sessionId == trimmed) return;
    _nodes[idx] = node.copyWith(sessionId: trimmed);
    OrchestratorRuntimeRegistry.bindWorkerSession(
      this,
      trimmed,
      memberId: node.name,
      worktreePath: node.worktreePath,
    );
    _syncLegacyMembersFromNodes();
    _notify();
  }

  /// Updates live progress fields on a v2 node (resolved by short name or
  /// session id).
  void updateNodeActivity(
    String nodeNameOrSession, {
    OrchestratorMemberStatus? status,
    String? lastActivity,
    int? editedFilesCount,
    bool? hasUnmergedCommits,
    Duration? elapsed,
    String? brief,
    OrchestratorTraceEntry? trace,
  }) {
    final existing = nodeByNameOrSession(nodeNameOrSession);
    if (existing == null) return;
    final idx = _nodes.indexWhere((n) => n.name == existing.name);
    if (idx < 0) return;
    final now = _clock();
    var traces = existing.traces;
    if (trace != null) {
      final next = [...traces, trace];
      traces = next.length > _maxTracesPerMember
          ? next.sublist(next.length - _maxTracesPerMember)
          : next;
    }
    _nodes[idx] = existing.copyWith(
      status: status,
      lastActivity: lastActivity,
      editedFilesCount: editedFilesCount,
      hasUnmergedCommits: hasUnmergedCommits,
      elapsed: elapsed ?? _elapsedForNode(existing, now),
      brief: brief,
      traces: traces,
    );
    _syncLegacyMembersFromNodes();
    _notify();
  }

  /// Appends an entry to `<rand>.board.md` via the mutex-protected
  /// [SchedulerFile.appendBoardEntry], updates [boardEntryCount] &
  /// [recentBoardEntries], and marks `hasWroteBoard = true` when written by a
  /// bound node.
  Future<BoardEntry> writeBoardEntry({
    required String authorShortName,
    required String content,
    String section = '共识',
    String? authorNodeName,
  }) async {
    if (_boardPath == null || _boardPath!.isEmpty) {
      final pair = schedulerFile.allocatePaths();
      _schedulerPath ??= pair.schedulerPath;
      _boardPath = pair.boardPath;
    }
    final entry = await schedulerFile.appendBoardEntry(
      boardPath: _boardPath!,
      authorShortName: authorShortName,
      content: content,
      section: section,
    );
    if (_disposed) return entry;

    final entries = await schedulerFile.readBoardEntries(_boardPath!);
    _boardEntryCount = entries.length;
    _recentBoardEntries = entries.length > 6
        ? List.unmodifiable(entries.sublist(entries.length - 6))
        : entries;

    final lookupKey = authorNodeName ?? authorShortName;
    final node = nodeByNameOrSession(lookupKey);
    if (node != null) {
      final idx = _nodes.indexWhere((n) => n.name == node.name);
      if (idx >= 0) {
        _nodes[idx] = _nodes[idx].copyWith(hasWroteBoard: true);
        _syncLegacyMembersFromNodes();
      }
    }
    _notify();
    return entry;
  }

  /// Reloads consensus board entry count & recent summary from `<boardPath>`
  /// when the file exists on disk.
  Future<void> syncBoardFromDisk() async {
    final path = _boardPath;
    if (path == null || path.isEmpty) return;
    if (!await schedulerFile.storage.exists(path)) return;
    final entries = await schedulerFile.readBoardEntries(path);
    if (_disposed) return;
    _boardEntryCount = entries.length;
    _recentBoardEntries = entries.length > 6
        ? List.unmodifiable(entries.sublist(entries.length - 6))
        : entries;
    _notify();
  }

  /// Marks a v2 node's worktree branch as merged.
  void markNodeMerged(String nodeNameOrSession) {
    final node = nodeByNameOrSession(nodeNameOrSession);
    if (node == null) return;
    final idx = _nodes.indexWhere((n) => n.name == node.name);
    if (idx < 0) return;
    final now = _clock();
    _nodes[idx] = _nodes[idx].copyWith(
      merged: true,
      hasUnmergedCommits: false,
      status: _nodes[idx].status == OrchestratorMemberStatus.killed
          ? OrchestratorMemberStatus.killed
          : OrchestratorMemberStatus.done,
      elapsed: _elapsedForNode(_nodes[idx], now),
    );
    _syncLegacyMembersFromNodes();
    _notify();
  }

  /// Records a direct user message sent inside a worker's native conversation
  /// into [pendingEvents] (`[人工介入] ...`).
  void recordHumanInterventionV2({
    required String nodeNameOrSession,
    required String text,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final node = nodeByNameOrSession(nodeNameOrSession);
    final label = node?.name ?? nodeNameOrSession.trim();
    final excerpt = trimmed.length > 140
        ? '${trimmed.substring(0, 140)}…'
        : trimmed;
    if (node != null) {
      final idx = _nodes.indexWhere((n) => n.name == node.name);
      if (idx >= 0) {
        _nodes[idx] = _nodes[idx].copyWith(
          status: _nodes[idx].status == OrchestratorMemberStatus.killed
              ? OrchestratorMemberStatus.killed
              : OrchestratorMemberStatus.working,
          lastActivity: '处理用户介入：$excerpt',
        );
        _syncLegacyMembersFromNodes();
      }
    }
    recordPendingEvent('[人工介入] 用户在「$label」独立对话中直接发送：$excerpt');
  }

  /// Records a `fallback: "auto"` rate-limit handover on a v2 node while
  /// preserving its exact short name and worktree.
  void recordNodeRateLimitHandover({
    required String nodeName,
    required String fromAgentLabel,
    required String fromModel,
    required String toAgentId,
    required String toAgentLabel,
    required String toModel,
    required String reason,
    String? newSessionId,
  }) {
    final idx = _nodes.indexWhere((n) => n.name == nodeName);
    if (idx < 0) return;
    final current = _nodes[idx];
    final now = _clock();
    final updated = current.copyWith(
      agentId: canonicalOrchestratorAgentId(toAgentId),
      agentLabel: toAgentLabel,
      model: toModel,
      sessionId: newSessionId ?? current.sessionId,
      status: OrchestratorMemberStatus.working,
      fallbackCount: current.fallbackCount + 1,
      failedOverFrom: current.failedOverFrom ?? fromModel,
      lastActivity: '限流自动接力：$toAgentLabel/$toModel',
      elapsed: _elapsedForNode(current, now),
    );
    _nodes[idx] = updated;
    if (newSessionId != null && newSessionId.isNotEmpty) {
      OrchestratorRuntimeRegistry.bindWorkerSession(
        this,
        newSessionId,
        memberId: updated.name,
        worktreePath: updated.worktreePath,
      );
    }
    _syncLegacyMembersFromNodes();
    recordPendingEvent(
      '[限流接力] 「$nodeName」因限流（$reason）已自动从 '
      '$fromAgentLabel/$fromModel 切换至 $toAgentLabel/$toModel（保持原工作树与短名称）',
    );
  }

  /// Approves continuing work on a node that reached `maxRejects`.
  void approveRejectOverride(String nodeNameOrSession) {
    final node = nodeByNameOrSession(nodeNameOrSession);
    if (node == null) return;
    final idx = _nodes.indexWhere((n) => n.name == node.name);
    if (idx < 0) return;
    _nodes[idx] = _nodes[idx].copyWith(rejectOverrideApproved: true);
    _syncLegacyMembersFromNodes();
    recordPendingEvent('[人工介入] 用户批准继续修改「${node.name}」（已放行打回上限）');
  }

  /// Applies review status updates from `orchestrator_mark(review_updates: ...)`.
  List<OrchestratorNodeState> applyReviewUpdates(
    List<({String target, OrchestratorReviewStatus status, String? note})>
    updates,
  ) {
    final touched = <OrchestratorNodeState>[];
    final maxRejects = rules.maxRejects;
    for (final update in updates) {
      final node = nodeByNameOrSession(update.target);
      if (node == null) {
        final known = _nodes.map((n) => n.name).join(', ');
        throw OrchestratorGateException(
          code: 'unknown_node',
          message: 'Unknown review target "${update.target}".',
          nextAction: known.isEmpty
              ? 'No nodes have been spawned yet.'
              : 'Use one of the active node short names: $known.',
        );
      }
      final idx = _nodes.indexWhere((n) => n.name == node.name);
      if (idx < 0) continue;
      final isReject = update.status == OrchestratorReviewStatus.rejected;
      final nextRejects = isReject ? node.rejectCount + 1 : node.rejectCount;
      final updated = node.copyWith(
        reviewStatus: update.status,
        reviewNote: update.note?.trim(),
        rejectCount: nextRejects,
        rejectOverrideApproved: isReject ? false : node.rejectOverrideApproved,
      );
      _nodes[idx] = updated;
      touched.add(updated);
      if (isReject && nextRejects >= maxRejects) {
        _pendingEvents.add(
          '[审查升级] 「${updated.name}」已被打回 $nextRejects/$maxRejects 次，需用户拍板后方可继续派发修改',
        );
      }
    }
    if (touched.isNotEmpty) {
      _syncLegacyMembersFromNodes();
      _notify();
    }
    return List.unmodifiable(touched);
  }

  /// Validates all open gates via [OrchestratorGatekeeper.validateComplete],
  /// archives the v2 run, and transitions phase to `completed`.
  OrchestratorDeliverySummary completeRunV2({
    String? headline,
    List<String> highlights = const [],
    List<OrchestratorFileRef> files = const [],
    int? testsPassed,
    int? testsTotal,
    bool branchesCleaned = true,
  }) {
    OrchestratorGatekeeper.validateComplete(this);
    final now = _clock();
    for (var i = 0; i < _nodes.length; i++) {
      final node = _nodes[i];
      if (!node.status.isTerminal) {
        _nodes[i] = node.copyWith(
          status: OrchestratorMemberStatus.done,
          elapsed: node.elapsed > Duration.zero
              ? node.elapsed
              : _elapsedForNode(node, now),
        );
      }
    }
    _syncLegacyMembersFromNodes();
    final ledger = [
      for (final node in _nodes)
        OrchestratorRoleLedgerEntry(
          memberName: node.name,
          modelSummary: node.failedOverFrom != null
              ? '${node.failedOverFrom}→${node.model}'
              : node.model,
          duration: node.elapsed > Duration.zero
              ? node.elapsed
              : _elapsedForNode(node, now),
        ),
    ];
    final summary = OrchestratorDeliverySummary(
      id: _nextItemId('delivery'),
      headline: (headline != null && headline.trim().isNotEmpty)
          ? headline.trim()
          : '${_frame?.title ?? '编排任务'} 已完成',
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
    _pendingStartedNote = false;
    _archivedRuns[summary.id] = OrchestratorRunArchive(
      id: summary.id,
      modeName: _frame?.title ?? _activeMode?.name ?? '编排任务',
      mode: _frame?.toOrchestratorMode() ?? _activeMode,
      headline: summary.headline,
      contract: _contract,
      members: List.unmodifiable([for (final n in _nodes) n.toMemberState()]),
      board: List.unmodifiable(_board),
      completedAt: now,
    );
    _notify();
    return summary;
  }

  /// Builds a typed v2 cold-start snapshot for [OrchestratorSessionStore].
  OrchestratorSessionSnapshot toV2Snapshot() => OrchestratorSessionSnapshot(
    version: 2,
    v2Enabled: _v2Enabled,
    schedulerPath: _schedulerPath,
    boardPath: _boardPath,
    phase: _phase.name,
    autoConfirm: _autoConfirm,
    frame: _frame,
    nodes: List.unmodifiable(_nodes),
    boardEntryCount: _boardEntryCount,
    delivery: _delivery,
    archivedRuns: List.unmodifiable(_archivedRuns.values),
  );

  /// Restores v2 state from an [OrchestratorSessionSnapshot] on cold start.
  bool restoreV2Snapshot(OrchestratorSessionSnapshot snapshot) =>
      restoreSnapshotJson(snapshot.toJson());

  void _attachSchedulerWatcher() {
    _detachSchedulerWatcher();
    final path = _schedulerPath;
    if (path == null || path.isEmpty) return;
    _cancelSchedulerWatch = schedulerFile.watchScheduler(path, () {
      if (!_disposed) {
        unawaited(reloadSchedulerFromDisk());
      }
    });
  }

  void _detachSchedulerWatcher() {
    _cancelSchedulerWatch?.call();
    _cancelSchedulerWatch = null;
  }

  void _syncLegacyMembersFromNodes() {
    if (!_v2Enabled && _nodes.isEmpty) return;
    _members
      ..clear()
      ..addAll(_nodes.map((n) => n.toMemberState()));
  }

  Duration _elapsedForNode(OrchestratorNodeState node, DateTime now) {
    final started = node.startedAt;
    if (started == null) return node.elapsed;
    final diff = now.difference(started);
    return diff.isNegative ? node.elapsed : diff;
  }

  static String _describeFrameDiff(
    SchedulerFrame? previous,
    SchedulerFrame next,
  ) {
    if (previous == null) {
      return '初始化方案「${next.title}」（${next.roles.length} 个角色）';
    }
    final parts = <String>[];
    if (previous.title != next.title) {
      parts.add('标题改为「${next.title}」');
    }
    final prevById = {for (final r in previous.roles) r.id: r};
    final nextById = {for (final r in next.roles) r.id: r};
    for (final role in next.roles) {
      final old = prevById[role.id];
      if (old == null) {
        parts.add(
          '新增角色「${role.name}」(${role.agentId}/${role.model.isEmpty ? 'default' : role.model})',
        );
        continue;
      }
      final roleChanges = <String>[];
      if (old.name != role.name) roleChanges.add('改名「${role.name}」');
      if (old.agentId != role.agentId || old.model != role.model) {
        roleChanges.add(
          '模型 ${old.agentId}/${old.model}→${role.agentId}/${role.model}',
        );
      }
      if (old.effort != role.effort) {
        roleChanges.add('思考强度→${role.effort.isEmpty ? '默认' : role.effort}');
      }
      if (old.countPolicy != role.countPolicy) {
        roleChanges.add('并发→${role.countPolicy.id}');
      }
      if (old.stage != role.stage) {
        roleChanges.add('阶段→${role.stage.id}');
      }
      if (old.duty != role.duty) {
        roleChanges.add('更新职责');
      }
      if (roleChanges.isNotEmpty) {
        parts.add('角色「${role.name}」${roleChanges.join('、')}');
      }
    }
    for (final old in previous.roles) {
      if (!nextById.containsKey(old.id)) {
        parts.add('移除角色「${old.name}」');
      }
    }
    if (previous.rules.reviewGate != next.rules.reviewGate) {
      parts.add('review_gate=${next.rules.reviewGate}');
    }
    if (previous.rules.isolateBranch != next.rules.isolateBranch) {
      parts.add('isolate_branch=${next.rules.isolateBranch}');
    }
    if (previous.rules.maxRejects != next.rules.maxRejects) {
      parts.add('max_rejects=${next.rules.maxRejects}');
    }
    return parts.isEmpty ? '更新了编排画布配置' : parts.join('；');
  }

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

  bool get isDesigning => _phase == OrchestratorPhase.drafting;
  bool get isActive => _activeMode != null || isDesigning;
  bool get isRunning => _phase == OrchestratorPhase.running;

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
      if (_phase == OrchestratorPhase.drafting ||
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
    if (!_pendingExitNote || _v2Enabled || _activeMode != null || isDesigning) {
      return null;
    }
    _pendingExitNote = false;
    return '<system-reminder>The user exited BaoCode Orchestrator Mode and '
        'returned to regular single-agent mode. Answer directly without '
        'calling orchestrator tools unless the user re-enters Orchestrator Mode.'
        '</system-reminder>';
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

  void startDesign({OrchestratorMode? existingMode, String? initialPrompt}) {
    _availableAgents = List.unmodifiable(host.listAvailableAgents());
    _pendingExitNote = false;
    _pendingDesignName = '';
    _phase = OrchestratorPhase.drafting;
    _activeDesignBlueprintId = null;
    _designMessages.clear();
    OrchestratorRuntimeRegistry.promote(this);

    if (existingMode case final existing?) {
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

    _draft = null;
    _notify();

    if (initialPrompt != null && initialPrompt.trim().isNotEmpty) {
      refineDraftFromPrompt(initialPrompt);
    }
  }

  /// Exits conversational mode design without saving.
  void cancelDesign() {
    if (_phase != OrchestratorPhase.drafting) return;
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

  /// Publishes or updates the live interactive Blueprint Card from [mode].
  OrchestratorDraft applyDraft(
    OrchestratorMode mode, {
    String? commentary,
    String? highlightedNodeId,
  }) {
    _availableAgents = List.unmodifiable(host.listAvailableAgents());
    _phase = OrchestratorPhase.drafting;
    OrchestratorRuntimeRegistry.promote(this);
    final effectiveMode =
        (_draft == null && _pendingDesignName.trim().isNotEmpty)
        ? mode.copyWith(name: _pendingDesignName.trim())
        : mode;
    final nextDraft = OrchestratorDraft(
      mode: effectiveMode,
      isSaved: false,
      isEditingExisting: _draft?.isEditingExisting ?? false,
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
        _phase = OrchestratorPhase.drafting;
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
    if (_v2Enabled) {
      return buildCoordinatorReminder();
    }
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
    final saved = current.mode.copyWith(
      description: current.mode.autoDescription,
    );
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
        _phase == OrchestratorPhase.drafting) {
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
        _phase == OrchestratorPhase.drafting) {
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

    if (pendingDecision == null && _phase == OrchestratorPhase.idle) {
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
    'version': _v2Enabled || _schedulerPath != null || _frame != null || _nodes.isNotEmpty
        ? 2
        : 1,
    'phase': _phase.name,
    if (_v2Enabled ||
        _schedulerPath != null ||
        _boardPath != null ||
        _frame != null ||
        _nodes.isNotEmpty)
      'v2Enabled': _v2Enabled,
    if (_schedulerPath != null) 'schedulerPath': _schedulerPath,
    if (_boardPath != null) 'boardPath': _boardPath,
    if (_autoConfirm) 'autoConfirm': true,
    if (_frame != null) 'frame': _frame!.toJson(),
    if (_nodes.isNotEmpty) 'nodes': [for (final node in _nodes) node.toJson()],
    if (_boardEntryCount > 0 || _v2Enabled) 'boardEntryCount': _boardEntryCount,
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
  /// (or `waiting` for v2 bound nodes) because their old background processes
  /// are no longer live.
  bool restoreSnapshotJson(Map<Object?, Object?> json) {
    final restoredSchedulerPath = json['schedulerPath'] as String?;
    final restoredBoardPath =
        (json['boardPath'] as String?) ??
        (restoredSchedulerPath != null
            ? SchedulerFile.boardPathFor(restoredSchedulerPath)
            : null);
    final restoredAutoConfirm = json['autoConfirm'] == true;
    SchedulerFrame? restoredFrame;
    if (json['frame'] is Map) {
      try {
        restoredFrame = SchedulerFrame.fromJson(
          json['frame'] as Map<Object?, Object?>,
        );
      } on FormatException {
        restoredFrame = null;
      }
    }
    final restoredNodes = <OrchestratorNodeState>[];
    if (json['nodes'] is List) {
      for (final raw in json['nodes'] as List) {
        if (raw is Map) {
          final node = OrchestratorNodeState.fromJson(raw);
          restoredNodes.add(
            node.status == OrchestratorMemberStatus.working ||
                    node.status == OrchestratorMemberStatus.rateLimited
                ? node.copyWith(status: OrchestratorMemberStatus.waiting)
                : node,
          );
        }
      }
    }
    final restoredBoardEntryCount =
        (json['boardEntryCount'] as num?)?.toInt() ?? 0;
    final hasV2State =
        json['v2Enabled'] == true ||
        restoredSchedulerPath != null ||
        restoredBoardPath != null ||
        restoredFrame != null ||
        restoredNodes.isNotEmpty;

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
      restoredActiveMode = OrchestratorMode.fromJson(
        json['activeMode'] as Map,
      );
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
            restoredNodes.isNotEmpty ||
            restoredActiveMode != null ||
            restoredFrame != null ||
            restoredContract != null ||
            restoredBoard.isNotEmpty)) {
      restoredArchives[restoredDelivery.id] = OrchestratorRunArchive(
        id: restoredDelivery.id,
        modeName:
            restoredFrame?.title ??
            restoredActiveMode?.name ??
            restoredContract?.modeName ??
            '编排模式',
        mode: restoredFrame?.toOrchestratorMode() ?? restoredActiveMode,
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
    if (rawPhase == 'designing') {
      restoredPhase = hasV2State && restoredFrame != null
          ? OrchestratorPhase.drafting
          : OrchestratorPhase.idle;
    } else if (rawPhase == 'awaitingDecision') {
      restoredPhase = OrchestratorPhase.running;
    } else {
      for (final candidate in OrchestratorPhase.values) {
        if (candidate.name == rawPhase) {
          restoredPhase = candidate;
          break;
        }
      }
    }
    if (!hasV2State) {
      // Legacy v1 behavior: never resume a dead running loop or abandoned draft
      // after app restart.
      if (restoredPhase == OrchestratorPhase.running ||
          restoredPhase == OrchestratorPhase.drafting) {
        restoredPhase = OrchestratorPhase.idle;
      }
    }

    final hasAnything =
        hasV2State ||
        restoredActiveMode != null ||
        restoredDraft != null ||
        restoredTimeline.isNotEmpty ||
        restoredArchives.isNotEmpty ||
        restoredMembers.isNotEmpty ||
        restoredContract != null ||
        restoredBoard.isNotEmpty ||
        restoredDecisions.isNotEmpty ||
        restoredDelivery != null ||
        restoredPhase == OrchestratorPhase.drafting;
    if (!hasAnything) return false;

    final restoredV2Enabled = json.containsKey('v2Enabled')
        ? json['v2Enabled'] == true
        : hasV2State;

    _v2Enabled = restoredV2Enabled;
    _schedulerPath = restoredSchedulerPath;
    _boardPath = restoredBoardPath;
    _autoConfirm = restoredAutoConfirm;
    _frame = restoredFrame;
    _boardEntryCount = restoredBoardEntryCount;
    _nodes
      ..clear()
      ..addAll(restoredNodes);
    for (final node in _nodes) {
      final sid = node.sessionId?.trim() ?? '';
      if (sid.isNotEmpty) {
        OrchestratorRuntimeRegistry.bindWorkerSession(
          this,
          sid,
          memberId: node.name,
          worktreePath: node.worktreePath,
        );
      }
    }
    if (_v2Enabled &&
        _schedulerPath != null &&
        (restoredPhase == OrchestratorPhase.idle ||
            restoredPhase == OrchestratorPhase.drafting)) {
      _attachSchedulerWatcher();
    }
    if (_v2Enabled && _boardPath != null) {
      unawaited(syncBoardFromDisk());
    }

    _phase = restoredPhase;
    _activeMode = restoredActiveMode;
    _draft = restoredDraft;
    _activeDesignBlueprintId = json['activeDesignBlueprintId'] as String?;
    _contract = restoredContract;
    _board
      ..clear()
      ..addAll(restoredBoard);
    if (restoredNodes.isNotEmpty) {
      _syncLegacyMembersFromNodes();
    } else {
      _members
        ..clear()
        ..addAll(restoredMembers);
    }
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

    if (isV2Enabled || isActive || isDesigning) {
      OrchestratorRuntimeRegistry.promote(this);
    }
    _notify();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _detachSchedulerWatcher();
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
    _phase = OrchestratorPhase.running;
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

  static String normalizeScopePath(String raw) {
    var s = raw.trim().replaceAll('\\', '/');
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    while (s.endsWith('/') && s.length > 1) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static String _normalizeScopePath(String raw) => normalizeScopePath(raw);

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
