import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../chat/chat_models.dart' show ToolKind;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../workspace/orchestrator_session_bridge.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'orchestrator_events.dart';
import 'orchestrator_host.dart';
import 'orchestrator_mode.dart';
import 'orchestrator_runtime.dart';
import 'orchestrator_skill.dart';
import 'orchestrator_tools_stub.dart'
    if (dart.library.io) 'orchestrator_tools_io.dart'
    as platform;

/// Registers BaoCode's slim Orchestrator v2 MCP tools (`board_write`,
/// `orchestrator_mark`), installs `baocode-orchestrator/SKILL.md`, and wires
/// [SessionTools.orchestratorBridge].
abstract final class OrchestratorTools {
  static const boardWrite = 'board_write';
  static const orchestratorMark = 'orchestrator_mark';

  static const names = [boardWrite, orchestratorMark];

  /// Starts orchestrator v2 MCP tools on desktop (no-op on web & `FLUTTER_TEST`),
  /// wires [OrchestratorRuntime.defaultHostBuilder], and installs
  /// [SessionTools.orchestratorBridge].
  static void start({Workspace? workspace}) {
    if (workspace != null) {
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
          WorkspaceOrchestratorHost(
            workspace: workspace,
            coordinatorSessionId: sessionId,
            cwd: cwd,
          );
    }
    SessionTools.orchestratorBridge = RuntimeOrchestratorSessionBridge(
      workspace: workspace,
    );
    platform.startOrchestratorTools(() {
      register(workspace: workspace);
    });
  }

  /// Installs or updates `<configDir>/skills/baocode-orchestrator/SKILL.md`.
  @visibleForTesting
  static Future<void> installSkill({String? configDir}) =>
      platform.installOrchestratorSkill(configDir: configDir);

  /// Directly registers the 2 slim orchestrator tools (`board_write`,
  /// `orchestrator_mark`), server instructions, and [SessionTools.orchestratorBridge].
  static void register({
    Workspace? workspace,
    OrchestratorRuntime? Function(ClaudeSdkCall call)? runtimeResolver,
    OrchestratorSessionBridge? bridge,
  }) {
    bool offeredIn(String cwd) =>
        workspace == null || !workspace.isAppFolder(cwd);

    for (final tool in buildTools(
      workspace: workspace,
      runtimeResolver: runtimeResolver,
      offeredIn: offeredIn,
    )) {
      ClaudeSdkTools.register(tool);
    }
    ClaudeSdkTools.instructFor(
      OrchestratorSkill.feature,
      (cwd) => offeredIn(cwd) ? OrchestratorSkill.serverInstructions : null,
    );
    SessionTools.orchestratorBridge =
        bridge ??
        RuntimeOrchestratorSessionBridge(
          workspace: workspace,
          runtimeResolver: runtimeResolver == null
              ? null
              : (sessionId, cwd) => runtimeResolver(
                  ClaudeSdkCall(cwd: cwd ?? '', sessionId: sessionId),
                ),
        );
  }

  /// Unregisters the 2 orchestrator tools, server instructions, and bridge.
  static void unregister() {
    for (final name in names) {
      ClaudeSdkTools.unregister(name);
    }
    ClaudeSdkTools.instruct(OrchestratorSkill.feature, null);
    SessionTools.orchestratorBridge = null;
  }

  /// Builds the 2 slim v2 [ClaudeSdkTool] definitions:
  /// 1. `board_write` (coordinator + all workers)
  /// 2. `orchestrator_mark` (coordinator-only)
  @visibleForTesting
  static List<ClaudeSdkTool> buildTools({
    Workspace? workspace,
    OrchestratorRuntime? Function(ClaudeSdkCall call)? runtimeResolver,
    bool Function(String cwd)? offeredIn,
  }) {
    OrchestratorRuntime resolveRuntime(ClaudeSdkCall call) {
      if (runtimeResolver?.call(call) case final rt?) return rt;
      return _resolveRuntimeFromContext(
        workspace: workspace,
        sessionId: call.sessionId,
        cwd: call.cwd,
      ) ??
          (throw const OrchestratorGateException(
            code: 'no_orchestrator_runtime',
            message: 'No active orchestrator session found for this call.',
            nextAction:
                'Ensure the conversation is running in BaoCode Orchestrator Mode.',
          ));
    }

    return [
      // 1. board_write (coordinator & all workers)
      ClaudeSdkTool(
        name: boardWrite,
        description:
            'Appends a timestamped, mutex-protected consensus entry to the '
            'shared orchestration board (<rand>.board.md). Available to the '
            'coordinator and every worker to record interface agreements, '
            'progress milestones, review findings, or risks.',
        inputSchema: _boardWriteSchema,
        kind: ToolKind.edit,
        offeredIn: offeredIn,
        summary: (input, _) =>
            '${_nonEmpty(input['section']) ?? '共识'}: '
            '${_truncate(_nonEmpty(input['content']) ?? '', 40)}',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final content = _nonEmpty(input['content']);
          if (content == null) {
            throw ArgumentError('content is required and must not be empty.');
          }
          final section = _nonEmpty(input['section']) ?? '共识';

          final author = _resolveAuthor(runtime, call);
          final entry = await runtime.writeBoardEntry(
            authorShortName: author.shortName,
            content: content,
            section: section,
            authorNodeName: author.nodeName,
          );
          return jsonEncode({
            'seq': entry.seq,
            'boardPath': runtime.boardPath,
            'author': entry.author,
            'section': entry.section,
          });
        },
      ),

      // 2. orchestrator_mark (coordinator-only)
      ClaudeSdkTool(
        name: orchestratorMark,
        description:
            'Coordinator-only orchestration state & gate tool. Updates worker '
            'review statuses (`passed` | `rejected`) and/or finalizes the run '
            '(`complete: true`) after verifying all open gates (running nodes, '
            'review gate, unmerged branches, max-reject escalations).',
        inputSchema: _orchestratorMarkSchema,
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (input, _) =>
            input['complete'] == true ? 'complete run' : 'mark review',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final isWorker =
              runtime.isWorkerSessionId(call.sessionId) ||
              OrchestratorRuntimeRegistry.isWorkerSession(call.sessionId);
          if (isWorker) {
            throw const OrchestratorGateException(
              code: 'coordinator_only',
              message:
                  'Blocked orchestrator_mark: this tool is coordinator-only '
                  'and cannot be called by worker nodes.',
              nextAction:
                  'Report your findings or completion status to 指挥官 via '
                  'session_send and record key conclusions via board_write.',
            );
          }

          final rawUpdates = input['review_updates'];
          final wantsComplete = input['complete'] == true;
          final hasUpdates = rawUpdates is List && rawUpdates.isNotEmpty;
          if (!hasUpdates && !wantsComplete) {
            throw ArgumentError(
              'Provide non-empty review_updates and/or complete: true.',
            );
          }

          var updatedNodes = const <OrchestratorNodeState>[];
          if (hasUpdates) {
            final parsedUpdates =
                <
                  ({
                    String target,
                    OrchestratorReviewStatus status,
                    String? note,
                  })
                >[];
            for (var i = 0; i < rawUpdates.length; i++) {
              final raw = rawUpdates[i];
              if (raw is! Map) {
                throw ArgumentError(
                  'review_updates[$i] must be an object with target and status.',
                );
              }
              final target = _nonEmpty(raw['target']);
              if (target == null) {
                throw ArgumentError('review_updates[$i].target is required.');
              }
              final rawStatus = _nonEmpty(raw['status'])?.toLowerCase();
              if (rawStatus != 'passed' && rawStatus != 'rejected') {
                throw ArgumentError(
                  'review_updates[$i].status must be "passed" or "rejected" '
                  '(got "${raw['status']}").',
                );
              }
              parsedUpdates.add((
                target: target,
                status: rawStatus == 'passed'
                    ? OrchestratorReviewStatus.passed
                    : OrchestratorReviewStatus.rejected,
                note: _nonEmpty(raw['note']),
              ));
            }
            updatedNodes = runtime.applyReviewUpdates(parsedUpdates);
          }

          OrchestratorDeliverySummary? delivery;
          if (wantsComplete) {
            final dRaw = input['delivery'];
            final dMap = dRaw is Map ? dRaw.cast<Object?, Object?>() : null;
            delivery = runtime.completeRunV2(
              headline: _nonEmpty(dMap?['headline']),
              highlights: [
                for (final h in dMap?['highlights'] as List? ?? const [])
                  if (h is String && h.trim().isNotEmpty) h.trim(),
              ],
              testsPassed: (dMap?['tests_passed'] as num?)?.toInt(),
              testsTotal: (dMap?['tests_total'] as num?)?.toInt(),
            );
          }

          return jsonEncode({
            'ok': true,
            'phase': runtime.phase.name,
            if (updatedNodes.isNotEmpty)
              'updated': [
                for (final n in updatedNodes)
                  {
                    'name': n.name,
                    'reviewStatus': n.reviewStatus.id,
                    'rejectCount': n.rejectCount,
                    if (n.reviewNote != null && n.reviewNote!.isNotEmpty)
                      'note': n.reviewNote,
                  },
              ],
            'openGates': runtime.computeOpenGates(),
            if (delivery != null) 'delivery': delivery.toJson(),
          });
        },
      ),
    ];
  }

  static ({String shortName, String? nodeName}) _resolveAuthor(
    OrchestratorRuntime runtime,
    ClaudeSdkCall call,
  ) {
    final sid = call.sessionId;
    if (sid != null && sid.isNotEmpty) {
      if (runtime.nodeBySessionId(sid) case final node?) {
        return (shortName: node.name, nodeName: node.name);
      }
      final boundId = OrchestratorRuntimeRegistry.resolveWorkerMemberId(sid);
      if (boundId != null) {
        if (runtime.nodeByNameOrSession(boundId) case final node?) {
          return (shortName: node.name, nodeName: node.name);
        }
        return (shortName: boundId, nodeName: boundId);
      }
    }
    if (call.cwd.isNotEmpty && call.cwd != runtime.cwd) {
      for (final node in runtime.nodes) {
        if (node.worktreePath == call.cwd) {
          return (shortName: node.name, nodeName: node.name);
        }
      }
    }
    return (shortName: '指挥官', nodeName: null);
  }

  static OrchestratorRuntime? _resolveRuntimeFromContext({
    Workspace? workspace,
    String? sessionId,
    String? cwd,
  }) {
    final sid = sessionId?.trim();
    if (sid != null && sid.isNotEmpty) {
      if (OrchestratorRuntimeRegistry.resolveBySession(sid)
          case final existing?) {
        return existing;
      }
      if (workspace != null) {
        for (final thread in workspace.threads) {
          final matches =
              thread.id == sid ||
              (thread.isOpen && thread.session.sessionId == sid) ||
              SessionTools.idOf(thread) == sid;
          if (!matches) continue;
          if (!thread.isOpen) return null;
          final rt = thread.session.orchestratorOrNull;
          if (rt != null && rt.isOrchestratorEnabled) {
            rt.bindSession(sessionId: sid, cwd: cwd);
            return rt;
          }
          // Known non-orchestrator conversation: never fall back to a sibling
          // orchestrator session in the same folder.
          return null;
        }
      }
      // Allow fallback ONLY when `cwd` matches a registered worker's isolated
      // worktree path (never the shared main repository root of a sibling chat).
      if (cwd != null && cwd.isNotEmpty) {
        for (final rt in OrchestratorRuntimeRegistry.allRuntimes) {
          for (final node in rt.nodes) {
            if (node.worktreePath != null &&
                node.worktreePath == cwd &&
                node.worktreePath != rt.cwd) {
              return rt;
            }
          }
        }
      }
      return null;
    }

    if (OrchestratorRuntimeRegistry.resolveByCwd(cwd) case final existing?
        when existing.isOrchestratorEnabled) {
      return existing;
    }
    if (workspace != null && cwd != null && cwd.isNotEmpty) {
      final current = workspace.current;
      if (current != null && current.isOpen && current.project.path == cwd) {
        final rt = current.session.orchestratorOrNull;
        if (rt != null && rt.isOrchestratorEnabled) {
          return rt;
        }
      }
    }
    return null;
  }

  static String? _nonEmpty(Object? raw) => switch (raw) {
    final String s when s.trim().isNotEmpty => s.trim(),
    _ => null,
  };

  static String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  static const _boardWriteSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'content': {
        'type': 'string',
        'description':
            'Concise consensus, interface contract, progress milestone, '
            'verification finding, or risk to append to the shared board.',
      },
      'section': {
        'type': 'string',
        'description':
            'Optional category tag such as 共识, 进度, 接口约定, or 风险 '
            '(defaults to 共识).',
      },
    },
    'required': ['content'],
  };

  static const _orchestratorMarkSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'review_updates': {
        'type': 'array',
        'description': 'Review gate outcomes for build nodes.',
        'items': {
          'type': 'object',
          'properties': {
            'target': {
              'type': 'string',
              'description': 'Node readable short name (e.g. "后端", "前端-2").',
            },
            'status': {
              'type': 'string',
              'enum': ['passed', 'rejected'],
            },
            'note': {
              'type': 'string',
              'description': 'Concise review summary or rejection reason.',
            },
          },
          'required': ['target', 'status'],
        },
      },
      'complete': {
        'type': 'boolean',
        'description':
            'Set true to validate all open gates and archive/complete the run.',
      },
      'delivery': {
        'type': 'object',
        'description': 'Optional final delivery metadata when complete=true.',
        'properties': {
          'headline': {'type': 'string'},
          'highlights': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'tests_passed': {'type': 'integer'},
          'tests_total': {'type': 'integer'},
        },
      },
    },
  };
}

/// Concrete [OrchestratorSessionBridge] connecting `SessionTools` / `Workspace`
/// to [OrchestratorRuntime], [OrchestratorGatekeeper], [ContextReminderBuilder],
/// and [WorkspaceOrchestratorHost].
class RuntimeOrchestratorSessionBridge extends OrchestratorSessionBridge {
  RuntimeOrchestratorSessionBridge({
    this.workspace,
    this.runtimeResolver,
  });

  final Workspace? workspace;
  final OrchestratorRuntime? Function(String? sessionId, String? cwd)?
  runtimeResolver;

  OrchestratorRuntime? _resolve(String? sessionId, [String? cwd]) {
    if (runtimeResolver?.call(sessionId, cwd) case final rt?) return rt;
    return OrchestratorTools._resolveRuntimeFromContext(
      workspace: workspace,
      sessionId: sessionId,
      cwd: cwd,
    );
  }

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) {
    final runtime = _resolve(callerSessionId);
    if (runtime == null) return null;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed == '指挥官' || trimmed.toLowerCase() == 'coordinator') {
      return runtime.sessionId;
    }
    if (runtime.nodeByNameOrSession(trimmed) case final node?) {
      if (node.sessionId != null && node.sessionId!.isNotEmpty) {
        return node.sessionId;
      }
    }
    if (runtime.memberByIdOrName(trimmed) case final member?) {
      if (member.threadId != null && member.threadId!.isNotEmpty) {
        return member.threadId;
      }
    }
    return null;
  }

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    if (runtime == null) return null;
    if (targetSessionId == runtime.sessionId) return '指挥官';
    if (runtime.nodeBySessionId(targetSessionId) case final node?) {
      return node.name;
    }
    if (runtime.nodeByNameOrSession(targetSessionId) case final node?) {
      return node.name;
    }
    for (final m in runtime.members) {
      if (m.threadId == targetSessionId || m.id == targetSessionId) {
        return m.name;
      }
    }
    return null;
  }

  bool _belongsToRuntime(OrchestratorRuntime runtime, String sessionId) =>
      runtime.sessionId == sessionId || runtime.isWorkerSessionId(sessionId);

  @override
  bool isOrchestratorMember(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    if (OrchestratorRuntimeRegistry.isWorkerSession(sessionId)) return true;
    final runtime = _resolve(sessionId);
    return runtime != null &&
        runtime.isOrchestratorEnabled &&
        _belongsToRuntime(runtime, sessionId);
  }

  @override
  bool isOrchestratorCoordinator(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    if (OrchestratorRuntimeRegistry.isCoordinatorSession(sessionId)) {
      return true;
    }
    final runtime = _resolve(sessionId);
    return runtime != null &&
        runtime.isOrchestratorEnabled &&
        runtime.sessionId == sessionId;
  }

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) {
    if (sessionA == null ||
        sessionA.isEmpty ||
        sessionB == null ||
        sessionB.isEmpty) {
      return false;
    }
    final rtA = _resolve(sessionA);
    final rtB = _resolve(sessionB);
    return rtA != null &&
        identical(rtA, rtB) &&
        _belongsToRuntime(rtA, sessionA) &&
        _belongsToRuntime(rtA, sessionB);
  }

  @override
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? roleName,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
  }) async {
    final runtime = _resolve(callerSessionId, callerCwd);
    final hasRole = roleName != null && roleName.trim().isNotEmpty;

    if (runtime == null || !runtime.isV2Enabled) {
      if (hasRole) {
        throw OrchestratorGateException(
          code: 'not_in_orchestrator',
          message:
              'Cannot spawn orchestrator role "$roleName": this conversation '
              'is not in Orchestrator Mode.',
          nextAction:
              'Switch to Orchestrator Mode and confirm a .scheduler plan first.',
        );
      }
      return null;
    }

    OrchestratorGatekeeper.validateSpawn(
      runtime,
      callerSessionId: callerSessionId,
      roleName: roleName,
      filesOwned: filesOwned,
    );

    final frame = runtime.frame;
    OrchestratorRole resolvedRole;
    if (frame != null && hasRole) {
      resolvedRole = frame.roleByNameOrId(roleName)!;
    } else if (frame != null && frame.roles.isNotEmpty) {
      resolvedRole = frame.buildRoles.firstOrNull ?? frame.roles.first;
      // Enforce count cap on the resolved default role as well.
      OrchestratorGatekeeper.validateSpawn(
        runtime,
        callerSessionId: callerSessionId,
        roleName: resolvedRole.name,
        filesOwned: filesOwned,
      );
    } else {
      final agent = canonicalOrchestratorAgentId(
        requestedAgent ?? 'claude-code',
      );
      resolvedRole = OrchestratorRole(
        id: generateOrchestratorRoleId(roleName ?? 'worker'),
        stage: OrchestratorRoleStage.build,
        name: hasRole ? roleName.trim() : '成员',
        duty: '',
        agentId: agent,
        agentLabel: defaultOrchestratorAgentLabel(agent),
        model: requestedModel?.trim() ?? '',
        effort: requestedEffort?.trim() ?? '',
      );
    }

    final assignedName = runtime.allocateNodeShortName(resolvedRole.name);
    final agentId =
        (requestedAgent != null && requestedAgent.trim().isNotEmpty)
        ? canonicalOrchestratorAgentId(requestedAgent)
        : resolvedRole.agentId;
    final model = (requestedModel != null && requestedModel.trim().isNotEmpty)
        ? requestedModel.trim()
        : (resolvedRole.model.isNotEmpty ? resolvedRole.model : null);
    final effort =
        (requestedEffort != null && requestedEffort.trim().isNotEmpty)
        ? requestedEffort.trim()
        : (resolvedRole.effort.isNotEmpty ? resolvedRole.effort : null);

    String? worktreeBranch;
    if (requestedWorktree != null && requestedWorktree.trim().isNotEmpty) {
      worktreeBranch = requestedWorktree.trim();
    } else if (runtime.rules.isolateBranch &&
        resolvedRole.stage == OrchestratorRoleStage.build) {
      final takenBranches = {
        for (final n in runtime.nodes)
          if (n.worktreeBranch != null && n.worktreeBranch!.isNotEmpty)
            n.worktreeBranch!,
      };
      final branchSlug = _asciiBranchSlug(
        resolvedRole.id.isNotEmpty ? resolvedRole.id : assignedName,
        fallbackIndex: runtime.nodes.length + 1,
      );
      var candidate = 'orch/$branchSlug';
      var suffix = 2;
      while (takenBranches.contains(candidate)) {
        candidate = 'orch/$branchSlug-$suffix';
        suffix++;
      }
      worktreeBranch = candidate;
    }

    final normalizedFiles = [
      for (final f in filesOwned)
        if (OrchestratorRuntime.normalizeScopePath(f).isNotEmpty)
          OrchestratorRuntime.normalizeScopePath(f),
    ];

    final boardPath = runtime.boardPath ?? '';
    final peerRoster = runtime.peerRosterNames(includeName: assignedName);
    final workerNote = ContextReminderBuilder.workerIdentityNote(
      assignedName: assignedName,
      role: resolvedRole,
      boardPath: boardPath,
      peerRoster: peerRoster,
      filesOwned: normalizedFiles,
      worktreeBranch: worktreeBranch,
    );

    return OrchestratorSpawnPlan(
      assignedName: assignedName,
      roleName: resolvedRole.name,
      agentId: agentId,
      model: model,
      effort: effort,
      worktreeBranch: worktreeBranch,
      workerSystemNote: workerNote,
      parentSessionId: runtime.sessionId ?? callerSessionId,
      filesOwned: normalizedFiles,
    );
  }

  @override
  void onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) {
    final runtime = _resolve(callerSessionId);
    if (runtime == null) return;
    final role = runtime.frame?.roleByNameOrId(plan.roleName);
    final rawThreadId = thread.id;
    final sid = (rawThreadId != null && rawThreadId.isNotEmpty)
        ? rawThreadId
        : SessionTools.idOf(thread);

    runtime.registerSpawnedNode(
      OrchestratorNodeState(
        name: plan.assignedName,
        roleName: plan.roleName,
        roleId: role?.id ?? '',
        stage: role?.stage ?? OrchestratorRoleStage.build,
        agentId: plan.agentId,
        agentLabel: defaultOrchestratorAgentLabel(plan.agentId),
        model: plan.model ?? '',
        effort: plan.effort ?? '',
        sessionId: sid,
        status: OrchestratorMemberStatus.working,
        worktreeBranch: plan.worktreeBranch,
        worktreePath: worktreePath,
        filesOwned: plan.filesOwned,
      ),
    );

    if (runtime.host case final WorkspaceOrchestratorHost liveHost) {
      liveHost.attachWorkerThread(
        plan.assignedName,
        thread,
        worktreePath: worktreePath,
      );
    }
  }

  @override
  void validateSend({
    required String callerSessionId,
    required String targetSessionId,
  }) {
    final runtime = _resolve(callerSessionId);
    if (runtime == null || !runtime.isV2Enabled) return;
    OrchestratorGatekeeper.validateSend(
      runtime,
      callerSessionId: callerSessionId,
      targetSessionId: targetSessionId,
    );
  }

  @override
  String? followUpNote({
    required String callerSessionId,
    required String targetSessionId,
  }) {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    if (runtime == null || !runtime.isV2Enabled) return null;

    if (targetSessionId == runtime.sessionId) {
      return runtime.buildCoordinatorReminder(consumeEvents: true);
    }
    final targetNode = runtime.nodeBySessionId(targetSessionId);
    if (targetNode != null) {
      return ContextReminderBuilder.workerFollowUpNote(
        assignedName: targetNode.name,
        boardPath: runtime.boardPath ?? '',
        peerRoster: runtime.peerRosterNames(),
        hasWroteBoard: targetNode.hasWroteBoard,
        isVerify: targetNode.stage == OrchestratorRoleStage.verify,
      );
    }
    return null;
  }

  @override
  void validateMerge({
    required String callerSessionId,
    required String targetSessionId,
    required bool force,
  }) {
    final runtime = _resolve(callerSessionId);
    if (runtime == null || !runtime.isV2Enabled) return;
    OrchestratorGatekeeper.validateMerge(
      runtime,
      target: targetSessionId,
      force: force,
    );
  }

  @override
  void onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
  }) {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    runtime?.markNodeMerged(targetSessionId);
  }

  @override
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {
    final runtime = _resolve(workerSessionId);
    runtime?.recordHumanInterventionV2(
      nodeNameOrSession: workerSessionId,
      text: text,
    );
  }

  @override
  ({String branch, String? path})? worktreeForSession(
    String? callerSessionId,
    String targetSessionId,
  ) {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    final node = runtime?.nodeByNameOrSession(targetSessionId);
    if (node == null) return null;
    final branch = node.worktreeBranch?.trim() ?? '';
    if (branch.isEmpty) return null;
    return (branch: branch, path: node.worktreePath);
  }

  @override
  String? parentSessionIdOf(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return null;
    return OrchestratorRuntimeRegistry.coordinatorSessionIdForWorker(sessionId);
  }

  @override
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? cwd,
    String? parentSessionId,
  })?
  workerDescriptor(String sessionIdOrName) {
    final query = sessionIdOrName.trim();
    if (query.isEmpty) return null;
    final runtimes = OrchestratorRuntimeRegistry.allRuntimes.toList().reversed;
    for (final rt in runtimes) {
      final node = rt.nodeByNameOrSession(query);
      if (node != null &&
          node.sessionId != null &&
          node.sessionId!.isNotEmpty) {
        return (
          sessionId: node.sessionId!,
          title: node.name,
          projectPath: rt.cwd,
          agentId: node.agentId,
          cwd: node.worktreePath ?? rt.cwd,
          parentSessionId: rt.sessionId,
        );
      }
    }
    return null;
  }

  static String _asciiBranchSlug(String raw, {required int fallbackIndex}) {
    final ascii = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (ascii.isEmpty) return 'worker-$fallbackIndex';
    return ascii;
  }
}
