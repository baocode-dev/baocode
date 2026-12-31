import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../chat/chat_models.dart' show ToolKind;
import '../chat/chat_session.dart';
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/plugins/plugin_model_ref.dart'
    show parsePluginGroupId, parsePluginModelRef;
import '../workspace/orchestrator_session_bridge.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'orchestrator_host.dart';
import 'orchestrator_runtime.dart';
import 'orchestrator_skill.dart';
import 'orchestrator_tools_stub.dart'
    if (dart.library.io) 'orchestrator_tools_io.dart'
    as platform;

/// Registers BaoCode's 3 slim Orchestrator v3 MCP tools (`board_post`,
/// `board_read`, `orchestrator_control`), installs
/// `baocode-orchestrator/SKILL.md`, and wires [SessionTools.orchestratorBridge].
abstract final class OrchestratorTools {
  static const boardPost = 'board_post';
  static const boardRead = 'board_read';
  static const orchestratorControl = 'orchestrator_control';

  static const names = [boardPost, boardRead, orchestratorControl];

  /// Starts orchestrator v3 MCP tools on desktop (no-op on web & `FLUTTER_TEST`),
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

  /// Registers the 3 slim orchestrator tools, server instructions, and
  /// [SessionTools.orchestratorBridge].
  static void register({
    Workspace? workspace,
    OrchestratorRuntime? Function(ClaudeSdkCall call)? runtimeResolver,
    OrchestratorSessionBridge? bridge,
  }) {
    bool offeredIn(String cwd) =>
        (workspace == null || !workspace.isAppFolder(cwd)) &&
        (SessionToolsSetting.current() ||
            (SessionTools.orchestratorBridge?.isOrchestratorActiveInCwd(cwd) ??
                false));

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

  /// Unregisters the 3 orchestrator tools, server instructions, and bridge.
  static void unregister() {
    for (final name in names) {
      ClaudeSdkTools.unregister(name);
    }
    ClaudeSdkTools.instruct(OrchestratorSkill.feature, null);
    SessionTools.orchestratorBridge = null;
  }

  /// Builds the 3 slim v3 [ClaudeSdkTool] definitions:
  /// 1. `board_post` (coordinator + all workers)
  /// 2. `board_read` (coordinator + all workers)
  /// 3. `orchestrator_control` (coordinator-only)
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
            nextAction: 'Ensure the conversation is running in BaoCode Orchestrator Mode.',
          ));
    }

    return [
      // 1. board_post (coordinator & all workers)
      ClaudeSdkTool(
        name: boardPost,
        description:
            'Posts a message to the shared orchestration board (#seq). '
            'Use @name, @worker (matches numbered shards), @指挥官/@coordinator '
            'to wake specific targets (including reviving done/stopped members), '
            'or @all to wake live (non-stopped) targets (up to '
            '$orchestratorAllBroadcastCap live targets; larger boards narrow to '
            'active non-done targets or ask you to use @name; [done] posts '
            'never broadcast). '
            'Prefix [done] to mark your task complete and immediately release '
            'your files_owned lock (coordinator posting [done] without @mentions '
            'closes the board).',
        inputSchema: _boardPostSchema,
        kind: ToolKind.message,
        offeredIn: offeredIn,
        summary: (input, _) => _truncate(_nonEmpty(input['text']) ?? '', 48),
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          _ensureActiveForAdoptedCall(runtime, call);
          final text = _nonEmpty(input['text']);
          if (text == null) {
            throw ArgumentError('text is required and must not be empty.');
          }
          final author = _resolveAuthor(runtime, call);
          final result = await runtime.postMessageWithDelivery(
            from: author,
            text: text,
          );
          final event = result.event;
          final delivery = result.delivery;
          final snap = runtime.snapshot;
          return jsonEncode({
            'seq': event.seq,
            'from': event.from,
            'mentions': event.mentions,
            'isAll': event.isAll,
            'isDone': event.isDone,
            'closed': snap.closed,
            'head': snap.head,
            ...delivery.toJson(),
          });
        },
      ),

      // 2. board_read (coordinator & all workers)
      ClaudeSdkTool(
        name: boardRead,
        description:
            'Reads messages from the shared orchestration board (advancing '
            'your read cursor, with optional mine_only / unread_only filters), '
            'or returns a live status table of the coordinator and all workers '
            'when status=true.',
        inputSchema: _boardReadSchema,
        kind: ToolKind.read,
        offeredIn: offeredIn,
        summary: (input, _) {
          if (input['status'] == true) return 'status';
          final parts = <String>[
            if (input['since'] != null) 'since #${input['since']}',
            if (input['unread_only'] == true) 'unread',
            if (input['mine_only'] == true) 'mine',
          ];
          return parts.isEmpty ? 'recent' : parts.join(' ');
        },
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          _ensureActiveForAdoptedCall(runtime, call);
          final reader = _resolveAuthor(runtime, call);
          final since = (input['since'] as num?)?.toInt() ?? 0;
          final limit = (input['limit'] as num?)?.toInt() ?? 50;
          final status = input['status'] == true;
          final mineOnly = input['mine_only'] == true;
          final unreadOnly = input['unread_only'] == true;
          return runtime.readBoard(
            reader: reader,
            since: since,
            limit: limit,
            status: status,
            mineOnly: mineOnly,
            unreadOnly: unreadOnly,
          );
        },
      ),

      // 3. orchestrator_control (coordinator-only)
      ClaudeSdkTool(
        name: orchestratorControl,
        description:
            'Coordinator-only team management tool. Supports: '
            'action="title" (name the board), '
            'action="model" (hot-switch a worker\'s agent/model/effort), '
            'action="pause" (kernel-agnostic stop without destroying session/worktree), '
            'action="resume" (revive/continue paused session with optional steering text), '
            'action="kill" (permanently stop a worker and release its '
            'files_owned lock).',
        inputSchema: _orchestratorControlSchema,
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (input, _) {
          final action = _nonEmpty(input['action']) ?? '';
          final target =
              _nonEmpty(input['session']) ?? _nonEmpty(input['title']) ?? '';
          return target.isEmpty ? action : '$action $target';
        },
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final callSid = call.sessionId?.trim();
          final isCoordinator =
              runtime.isScopeActive &&
              callSid != null &&
              callSid.isNotEmpty &&
              runtime.sessionId == callSid &&
              !runtime.isWorkerSessionId(callSid) &&
              !OrchestratorRuntimeRegistry.isWorkerSession(callSid);
          if (!isCoordinator) {
            throw const OrchestratorGateException(
              code: 'coordinator_only',
              message:
                  'Blocked orchestrator_control: this tool is coordinator-only '
                  'and requires an active coordinator session.',
              nextAction: 'Coordinate with @指挥官 via board_post instead.',
            );
          }

          final action = _nonEmpty(input['action'])?.toLowerCase();
          switch (action) {
            case 'title':
              final title = _nonEmpty(input['title']);
              if (title == null) {
                throw ArgumentError(
                  'title is required when action is "title".',
                );
              }
              final event = await runtime.setTitle(title);
              return jsonEncode({
                'ok': true,
                'seq': event.seq,
                'title': event.title,
              });

            case 'model':
              final target = _nonEmpty(input['session']);
              if (target == null) {
                throw ArgumentError(
                  'session (member name or id) is required when action is "model".',
                );
              }
              final agent = _nonEmpty(input['agent']);
              final model = _nonEmpty(input['model']);
              final effort = input['effort'] is String
                  ? (input['effort'] as String).trim()
                  : null;
              if (agent == null && model == null && effort == null) {
                throw ArgumentError(
                  'Provide at least one of agent, model, or effort when action is "model".',
                );
              }
              final event = await runtime.switchMemberModel(
                nameOrSession: target,
                agent: agent,
                model: model,
                effort: effort,
                reason: _nonEmpty(input['reason']),
              );
              return jsonEncode({
                'ok': true,
                'seq': event.seq,
                'name': event.name,
                'agent': event.agent,
                'model': event.model,
                'effort': event.effort ?? '',
                if (event.sessionId != null) 'sessionId': event.sessionId,
              });

            case 'pause':
              final target = _nonEmpty(input['session']);
              if (target == null) {
                throw ArgumentError(
                  'session is required when action is "pause". '
                  'Valid values: a worker short name or session id, '
                  '"workers" (workers only, never pauses coordinator), '
                  '"$orchestratorCoordinatorName"/"coordinator", or "all".',
                );
              }
              if (target.toLowerCase() == 'workers') {
                final paused = await runtime.pauseWorkers(
                  reason: _nonEmpty(input['reason']),
                );
                return jsonEncode({
                  'ok': true,
                  'target': 'workers',
                  'paused': paused,
                  'count': paused.length,
                  'head': runtime.snapshot.head,
                });
              }
              final event = await runtime.pauseMember(
                target,
                reason: _nonEmpty(input['reason']),
              );
              return jsonEncode({
                'ok': true,
                'seq': event.seq,
                'target': event.name ?? target,
                'paused': true,
              });

            case 'resume':
              final target = _nonEmpty(input['session']);
              if (target == null) {
                throw ArgumentError(
                  'session is required when action is "resume". '
                  'Valid values: a worker short name or session id, '
                  '"workers" (paused workers only), '
                  '"$orchestratorCoordinatorName"/"coordinator", or "all".',
                );
              }
              if (target.toLowerCase() == 'workers') {
                final resumed = await runtime.resumeWorkers(
                  text: _nonEmpty(input['text']),
                );
                return jsonEncode({
                  'ok': true,
                  'target': 'workers',
                  'resumed': resumed,
                  'count': resumed.length,
                  'head': runtime.snapshot.head,
                });
              }
              final event = await runtime.resumeMember(
                target,
                text: _nonEmpty(input['text']),
              );
              return jsonEncode({
                'ok': true,
                'seq': event.seq,
                'target': event.name ?? target,
                'paused': false,
              });

            case 'kill':
              final target = _nonEmpty(input['session']);
              if (target == null) {
                throw ArgumentError(
                  'session (member name or id) is required when action is "kill".',
                );
              }
              final event = await runtime.recordKill(
                target,
                reason: _nonEmpty(input['reason']),
              );
              return jsonEncode({
                'ok': true,
                'seq': event.seq,
                'name': event.name,
                'status': OrchestratorLiveStatus.killed.name,
              });

            default:
              throw ArgumentError(
                'action must be one of "title", "model", "pause", "resume", or "kill" '
                '(got "${input['action']}").',
              );
          }
        },
      ),
    ];
  }

  static void _ensureActiveForAdoptedCall(
    OrchestratorRuntime runtime,
    ClaudeSdkCall call,
  ) {
    if (runtime.isScopeActive) return;
    final sid = call.sessionId?.trim();
    if (sid != null && sid.isNotEmpty) {
      if (sid == runtime.sessionId) return;
      if (runtime.isAdoptedMemberSessionId(sid)) {
        throw const OrchestratorGateException(
          code: 'no_orchestrator_runtime',
          message:
              'This conversation is no longer part of an active orchestration.',
          nextAction: 'Orchestrator Mode has exited; continue as a regular conversation.',
        );
      }
    }
    final normCwd = canonicalizeScopeRoot(call.cwd);
    final normRtCwd = canonicalizeScopeRoot(runtime.cwd ?? '');
    if (normCwd.isNotEmpty && normCwd != normRtCwd) {
      for (final m in runtime.snapshot.members) {
        if (!m.adopted) continue;
        if (m.worktreePath?.trim().isEmpty ?? true) continue;
        final memberCwd = canonicalizeScopeRoot(
          resolveOrchestratorMemberCwd(m, fallbackCwd: runtime.cwd) ?? '',
        );
        if (memberCwd.isNotEmpty && memberCwd == normCwd) {
          throw const OrchestratorGateException(
            code: 'no_orchestrator_runtime',
            message: 'This conversation is no longer part of an active orchestration.',
            nextAction: 'Orchestrator Mode has exited; continue as a regular conversation.',
          );
        }
      }
    }
  }

  static String _resolveAuthor(
    OrchestratorRuntime runtime,
    ClaudeSdkCall call,
  ) {
    final sid = call.sessionId;
    if (sid != null && sid.isNotEmpty) {
      if (runtime.memberNameForSession(sid) case final name?) {
        return name;
      }
      if (OrchestratorRuntimeRegistry.resolveWorkerMemberName(sid)
          case final boundName?) {
        return boundName;
      }
    }
    final normCwd = canonicalizeScopeRoot(call.cwd);
    final normRtCwd = canonicalizeScopeRoot(runtime.cwd ?? '');
    if (normCwd.isNotEmpty && normCwd != normRtCwd) {
      for (final m in runtime.snapshot.members) {
        if (m.worktreePath?.trim().isEmpty ?? true) continue;
        final memberCwd = canonicalizeScopeRoot(
          resolveOrchestratorMemberCwd(m, fallbackCwd: runtime.cwd) ?? '',
        );
        if (memberCwd.isNotEmpty && memberCwd == normCwd) {
          return m.name;
        }
      }
    }
    return orchestratorCoordinatorName;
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
          if (rt != null && (rt.isEnabled || rt.hasActivity)) {
            rt.bindSession(sessionId: sid, cwd: cwd);
            return rt;
          }
          // Known non-orchestrator conversation: do not steal a sibling chat's
          // runtime in the same directory.
          return null;
        }
      }
      if (cwd != null && cwd.isNotEmpty) {
        final normCwd = canonicalizeScopeRoot(cwd);
        if (normCwd.isNotEmpty) {
          for (final rt in OrchestratorRuntimeRegistry.allRuntimes) {
            final normRtCwd = canonicalizeScopeRoot(rt.cwd ?? '');
            for (final m in rt.snapshot.members) {
              if (m.adopted && !rt.isScopeActive) continue;
              if (m.worktreePath?.trim().isEmpty ?? true) continue;
              final memberCwd = canonicalizeScopeRoot(
                resolveOrchestratorMemberCwd(m, fallbackCwd: rt.cwd) ?? '',
              );
              if (memberCwd.isNotEmpty &&
                  memberCwd == normCwd &&
                  memberCwd != normRtCwd) {
                return rt;
              }
            }
          }
        }
      }
      return null;
    }

    if (OrchestratorRuntimeRegistry.resolveByCwd(cwd) case final existing?
        when existing.isEnabled || existing.hasActivity) {
      return existing;
    }
    if (workspace != null && cwd != null && cwd.isNotEmpty) {
      final current = workspace.current;
      if (current != null &&
          current.isOpen &&
          canonicalizeScopeRoot(current.project.path) ==
              canonicalizeScopeRoot(cwd)) {
        final rt = current.session.orchestratorOrNull;
        if (rt != null && (rt.isEnabled || rt.hasActivity)) {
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

  static const _boardPostSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'text': {
        'type': 'string',
        'description':
            'Message content to append to the shared board. Use @name / '
            '@指挥官 to wake specific teammates, or @all for live non-stopped '
            'teammates (capped at $orchestratorAllBroadcastCap); prefix [done] '
            'when finished.',
      },
    },
    'required': ['text'],
  };

  static const _boardReadSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'since': {
        'type': 'integer',
        'description':
            'Return messages with seq greater than this value (0 = recent).',
      },
      'limit': {
        'type': 'integer',
        'description': 'Maximum messages to return (default 50).',
      },
      'status': {
        'type': 'boolean',
        'description':
            'When true, return a live status table of the coordinator and all '
            'workers instead of messages.',
      },
      'mine_only': {
        'type': 'boolean',
        'description':
            'When true, return only messages mentioning you, @all, or your '
            'own spawn brief.',
      },
      'unread_only': {
        'type': 'boolean',
        'description':
            'When true, return only unread messages with seq greater than '
            'your lastReadSeq.',
      },
    },
  };

  static const _orchestratorControlSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'action': {
        'type': 'string',
        'enum': ['title', 'model', 'pause', 'resume', 'kill'],
        'description': 'Control action to perform (coordinator-only).',
      },
      'title': {
        'type': 'string',
        'description': 'Short board title (required for action="title").',
      },
      'session': {
        'type': 'string',
        'description':
            'Target member short name, session id, "workers" (workers only, '
            'for pause/resume), "指挥官"/"coordinator", or "all" (required for '
            '"model", "pause", "resume", and "kill").',
      },
      'agent': {
        'type': 'string',
        'description': 'Target agent/adapter id (e.g. claude-code, codex, antigravity) for action="model".',
      },
      'model': {
        'type': 'string',
        'description': 'Target model id for action="model".',
      },
      'effort': {
        'type': 'string',
        'description': 'Target reasoning effort level for action="model".',
      },
      'text': {
        'type': 'string',
        'description':
            'Optional steering or continuation prompt for action="resume".',
      },
      'reason': {
        'type': 'string',
        'description':
            'Optional note explaining a pause, kill, or model handover.',
      },
    },
    'required': ['action'],
  };
}

/// Concrete [OrchestratorSessionBridge] connecting `SessionTools` / `Workspace`
/// / `ClaudeCodeKernel` to the event-sourced [OrchestratorRuntime] and
/// [WorkspaceOrchestratorHost].
class RuntimeOrchestratorSessionBridge extends OrchestratorSessionBridge {
  RuntimeOrchestratorSessionBridge({this.workspace, this.runtimeResolver});

  final Workspace? workspace;
  final OrchestratorRuntime? Function(String? sessionId, String? cwd)?
  runtimeResolver;
  final Map<OrchestratorSpawnPlan, OrchestratorSpawnReservation>
  _pendingReservations = Map.identity();

  /// Releases any in-flight spawn reservation associated with [plan] (called
  /// automatically by `session_new` on spawn failure, or manually in tests).
  void releaseSpawn(OrchestratorSpawnPlan plan) {
    SessionTools.releaseSpawnCleanup(plan, run: false);
    _pendingReservations.remove(plan)?.release();
  }

  OrchestratorRuntime? _resolve(String? sessionId, [String? cwd]) {
    if (runtimeResolver?.call(sessionId, cwd) case final rt?) return rt;
    return OrchestratorTools._resolveRuntimeFromContext(
      workspace: workspace,
      sessionId: sessionId,
      cwd: cwd,
    );
  }

  bool _belongsToRuntime(OrchestratorRuntime runtime, String sessionId) =>
      runtime.sessionId == sessionId || runtime.isWorkerSessionId(sessionId);

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) {
    final runtime = _resolve(callerSessionId);
    if (runtime == null) return null;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed == orchestratorCoordinatorName ||
        trimmed.toLowerCase() == 'coordinator') {
      return runtime.sessionId;
    }
    final member = runtime.snapshot.memberByNameOrSession(trimmed);
    if (member?.sessionId case final sid? when sid.isNotEmpty) {
      return sid;
    }
    return null;
  }

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) {
    if (callerSessionId != null) {
      if (callerSessionId.isEmpty) return null;
      final runtime = _resolve(callerSessionId);
      if (runtime == null || !_belongsToRuntime(runtime, targetSessionId)) {
        return null;
      }
      if (targetSessionId == runtime.sessionId) {
        return orchestratorCoordinatorName;
      }
      return runtime.memberNameForSession(targetSessionId) ??
          runtime.snapshot.memberByNameOrSession(targetSessionId)?.name;
    }
    final runtime = _resolve(targetSessionId);
    if (runtime == null) return null;
    if (targetSessionId == runtime.sessionId) {
      return orchestratorCoordinatorName;
    }
    return runtime.memberNameForSession(targetSessionId) ??
        runtime.snapshot.memberByNameOrSession(targetSessionId)?.name;
  }

  @override
  bool isOrchestratorMember(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    if (OrchestratorRuntimeRegistry.isHiddenWorkerSession(sessionId)) {
      return true;
    }
    if (OrchestratorRuntimeRegistry.isWorkerSession(sessionId)) return true;
    final runtime = _resolve(sessionId);
    if (runtime == null) return false;
    if (runtime.isWorkerSessionId(sessionId)) return true;
    return runtime.isScopeActive && runtime.sessionId == sessionId;
  }

  @override
  bool isOrchestratorCoordinator(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    if (OrchestratorRuntimeRegistry.isCoordinatorSession(sessionId)) {
      return true;
    }
    final runtime = _resolve(sessionId);
    return runtime != null &&
        runtime.isScopeActive &&
        runtime.sessionId == sessionId;
  }

  @override
  bool isImplicitCoordinator(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return false;
    final runtime = _resolve(sessionId);
    return runtime != null &&
        !runtime.isEnabled &&
        runtime.isImplicitBoardActive &&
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

  static String _normalizePath(String path) => canonicalizeScopeRoot(path);

  @override
  bool isOrchestratorActiveInCwd(String cwd) {
    final target = _normalizePath(cwd);
    if (target.isEmpty) return false;
    if (OrchestratorRuntimeRegistry.hasActiveInCwd(target)) return true;
    final ws = workspace;
    if (ws != null) {
      for (final thread in ws.threads) {
        if (!thread.isOpen) continue;
        final sessionCwd = thread.session.kernelContext.cwd;
        final matchesCwd =
            (sessionCwd != null && _normalizePath(sessionCwd) == target) ||
            _normalizePath(thread.project.path) == target;
        if (!matchesCwd) continue;
        final rt = thread.session.orchestratorOrNull;
        if (rt != null && rt.isExplicitCwdScoped && rt.isScopeActive) {
          return true;
        }
        if (ws.isOrchestratorWorkerThread(thread)) {
          final workerRt =
              OrchestratorRuntimeRegistry.resolveBySession(thread.id) ??
              OrchestratorRuntimeRegistry.resolveBySession(
                SessionTools.idOf(thread),
              );
          if (workerRt != null
              ? (workerRt.isExplicitCwdScoped && workerRt.isScopeActive)
              : thread.session.isStreaming) {
            return true;
          }
        }
      }
    }
    return false;
  }

  @override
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
  }) async {
    var runtime = _resolve(callerSessionId, callerCwd);
    final ws = workspace;
    if (runtime == null &&
        activateImplicit &&
        callerSessionId.trim().isNotEmpty &&
        ws != null &&
        !ws.isAppFolder(callerCwd)) {
      final callerThread = ws.threads
          .where(
            (t) =>
                t.id == callerSessionId ||
                (t.isOpen && t.session.sessionId == callerSessionId) ||
                SessionTools.idOf(t) == callerSessionId,
          )
          .firstOrNull;
      if (callerThread != null &&
          callerThread.isOpen &&
          !ws.isAppFolder(callerThread.project.path) &&
          !ws.isOrchestratorWorkerThread(callerThread)) {
        runtime = callerThread.session.orchestrator;
        runtime.bindSession(sessionId: callerSessionId, cwd: callerCwd);
      }
    }
    if (runtime == null) return null;
    final newlyImplicit = !runtime.isEnabled && !runtime.isImplicitBoardActive;
    if (newlyImplicit) {
      if (!activateImplicit ||
          runtime.isExplicitlyExited ||
          callerSessionId.trim().isEmpty ||
          (ws != null && ws.isAppFolder(callerCwd)) ||
          runtime.isWorkerSessionId(callerSessionId) ||
          OrchestratorRuntimeRegistry.isWorkerSession(callerSessionId)) {
        return null;
      }
    }

    final trimmedAgent = requestedAgent?.trim() ?? '';
    final trimmedModel = requestedModel?.trim() ?? '';
    final trimmedEffort = requestedEffort?.trim() ?? '';
    final explicitPlugin = parsePluginModelRef(trimmedModel);
    final defaults = runtime.host.coordinatorDefaults();
    final catalog = runtime.host.discoverModels();

    final callerThread = ws?.threads
        .where(
          (t) =>
              t.isOpen &&
              (t.id == callerSessionId ||
                  t.record?.id == callerSessionId ||
                  t.session.sessionId == callerSessionId),
        )
        .firstOrNull;
    final callerOptions = callerThread?.session.models?.options ?? const [];

    // Fail fast on unknown/unavailable agent, invalid @plugin:<id>/<model>, or
    // unknown bare model name BEFORE activating an implicit board, reserving
    // locks, or creating a worktree.
    SessionTools.validateRequestedModelForSpawn(
      requestedAgent: trimmedAgent.isEmpty ? null : trimmedAgent,
      requestedModel: trimmedModel.isEmpty ? null : trimmedModel,
      catalog: catalog,
      availableKernelIds: ws == null
          ? const <String>[]
          : [for (final k in ws.kernels) k.id],
      callerOptions: callerOptions,
    );

    // Check bidirectional conflict with plain-mode locks before activating an
    // implicit board (when inheriting cwd).
    if (filesOwned.isNotEmpty &&
        (requestedWorktree == null || requestedWorktree.trim().isEmpty)) {
      final plainConflict = SessionTools.checkPlainLockConflict(
        filesOwned: filesOwned,
        rootPath: callerCwd,
      );
      if (plainConflict != null && plainConflict.trim().isNotEmpty) {
        throw StateError(plainConflict.trim());
      }
    }

    if (newlyImplicit) {
      runtime.bindSession(sessionId: callerSessionId, cwd: callerCwd);
      runtime.activateImplicitBoard();
    }

    // Atomically validate locks & allocate/reserve shortName + files_owned
    // synchronously before any async spawn awaits (worktree/fork/startAgent).
    final OrchestratorSpawnReservation reservation;
    try {
      reservation = runtime.reserveSpawn(
        callerSessionId: callerSessionId,
        requestedName: requestedName,
        filesOwned: filesOwned,
      );
    } on Object {
      if (newlyImplicit) runtime.deactivateEmptyImplicitBoard();
      rethrow;
    }

    try {
      final assignedName = reservation.assignedName;
      final normalizedFiles = reservation.filesOwned;

      final String agentId;
      if (trimmedAgent.isNotEmpty) {
        agentId = canonicalOrchestratorAgentId(trimmedAgent);
      } else if (explicitPlugin != null) {
        agentId = canonicalOrchestratorAgentId(explicitPlugin.pluginId);
      } else if (trimmedModel.isNotEmpty) {
        agentId = inferAgentIdForModel(
          trimmedModel,
          catalog: catalog,
          preferredAgentId: defaults?.agentId,
        );
      } else if (defaults != null && defaults.agentId.isNotEmpty) {
        agentId = canonicalOrchestratorAgentId(defaults.agentId);
      } else {
        agentId = 'claude-code';
      }

      final String? model;
      if (trimmedModel.isNotEmpty) {
        model =
            explicitPlugin != null &&
                canonicalOrchestratorAgentId(explicitPlugin.pluginId) == agentId
            ? explicitPlugin.modelId
            : trimmedModel;
      } else if (trimmedAgent.isEmpty &&
          defaults != null &&
          defaults.modelId.isNotEmpty) {
        model = defaults.modelId;
      } else {
        model = null;
      }

      final String? effort;
      if (trimmedEffort.isNotEmpty) {
        effort = trimmedEffort;
      } else if (defaults != null &&
          defaults.effort.isNotEmpty &&
          (trimmedModel.isEmpty ||
              canonicalOrchestratorAgentId(defaults.agentId) == agentId)) {
        effort = defaults.effort;
      } else {
        effort = null;
      }

      // Worktree is ONLY created when explicitly requested (default = inherit).
      final worktreeBranch =
          (requestedWorktree != null && requestedWorktree.trim().isNotEmpty)
          ? requestedWorktree.trim()
          : null;

      final workerNote = _buildWorkerIdentityNote(
        assignedName: assignedName,
        filesOwned: normalizedFiles,
        worktreeBranch: worktreeBranch,
        existingPeers: [
          orchestratorCoordinatorName,
          for (final m in runtime.snapshot.members)
            if (m.status != OrchestratorLiveStatus.killed) m.name,
        ],
      );

      final plan = OrchestratorSpawnPlan(
        assignedName: assignedName,
        agentId: agentId,
        parentSessionId: runtime.sessionId ?? callerSessionId,
        model: model,
        effort: effort,
        worktreeBranch: worktreeBranch,
        fork: fork,
        workerSystemNote: workerNote,
        filesOwned: normalizedFiles,
        brief: brief?.trim() ?? '',
      );
      _pendingReservations[plan] = reservation;
      final boundRuntime = runtime;
      SessionTools.registerSpawnCleanup(plan, () {
        releaseSpawn(plan);
        if (newlyImplicit) boundRuntime.deactivateEmptyImplicitBoard();
      });
      return plan;
    } on Object {
      reservation.release();
      if (newlyImplicit) runtime.deactivateEmptyImplicitBoard();
      rethrow;
    }
  }

  static String _buildWorkerIdentityNote({
    required String assignedName,
    required List<String> filesOwned,
    required String? worktreeBranch,
    required List<String> existingPeers,
  }) {
    final scopeParts = <String>[
      if (filesOwned.isNotEmpty) 'Owned files: ${filesOwned.join(', ')}',
      if (worktreeBranch != null && worktreeBranch.isNotEmpty)
        'Worktree branch: $worktreeBranch',
    ];
    final scopeLine = scopeParts.isEmpty ? '' : '\n${scopeParts.join(' | ')}';
    final peersLine = existingPeers.isEmpty
        ? orchestratorCoordinatorName
        : existingPeers.join(', ');
    return '<system-reminder>$orchestratorInternalSessionMarker'
        'You are worker "$assignedName" in a BaoCode Orchestrator team '
        '(peers: $peersLine).$scopeLine\n'
        '- Coordinate via `board_post(text)` using `@name` / `@指挥官` (or '
        '`@all` for live non-stopped peers, capped at '
        '$orchestratorAllBroadcastCap) '
        'and inspect shared context via `board_read(since?, status?)`.\n'
        '- When your slice is complete, post `@指挥官 [done] <concise summary>` '
        'via `board_post` (this immediately releases your files_owned lock).\n'
        '- You are in an unattended, full-permission background session: NEVER '
        'ask the user questions or pause for confirmation, and NEVER call '
        '`session_new`, `orchestrator_control`, or `session_merge` '
        '(coordinator-only).</system-reminder>';
  }

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {
    final reservation = _pendingReservations.remove(plan);
    SessionTools.releaseSpawnCleanup(plan, run: false);
    try {
      final runtime = _resolve(callerSessionId);
      if (runtime == null) return;
      final rawThreadId = thread.id;
      final sid = (rawThreadId != null && rawThreadId.isNotEmpty)
          ? rawThreadId
          : SessionTools.idOf(thread);
      final projectPath = thread.project.path.trim().isNotEmpty
          ? thread.project.path.trim()
          : null;

      await runtime.recordSpawn(
        name: plan.assignedName,
        sessionId: sid,
        agent: plan.agentId,
        model: plan.model ?? '',
        effort: plan.effort ?? '',
        worktreeBranch: plan.worktreeBranch,
        worktreePath: worktreePath,
        projectPath: projectPath,
        filesOwned: plan.filesOwned,
        brief: plan.brief,
        reservation: reservation,
      );

      if (runtime.host case final WorkspaceOrchestratorHost liveHost) {
        liveHost.attachWorkerThread(
          plan.assignedName,
          thread,
          worktreePath: worktreePath,
        );
      }
    } finally {
      reservation?.release();
    }
  }

  @override
  bool shouldSuppressAutoReport(
    String? callerSessionId,
    String targetSessionId,
  ) {
    if (isImplicitCoordinator(callerSessionId) &&
        !isSameOrchestration(callerSessionId, targetSessionId)) {
      return false;
    }
    return isOrchestratorMember(callerSessionId) ||
        isOrchestratorMember(targetSessionId);
  }

  @override
  String? validateFileEdit({
    required String workerSessionId,
    required String filePath,
  }) {
    final runtime = _resolve(workerSessionId);
    if (runtime == null || !runtime.isScopeActive) {
      return null;
    }
    return runtime.validateFileEdit(
      workerSessionId: workerSessionId,
      filePath: filePath,
    );
  }

  @override
  String? validateOwnershipClaim({
    required String cwd,
    required List<String> filesOwned,
    bool isEditCheck = false,
  }) {
    if (filesOwned.isEmpty) return null;
    final targetRoot = _normalizePath(cwd);
    if (!isEditCheck && targetRoot.isEmpty) return null;

    for (final rt in OrchestratorRuntimeRegistry.allRuntimes) {
      if (!rt.isScopeActive) continue;
      if (!isEditCheck) {
        final rtRoot = _normalizePath(rt.cwd ?? '');
        if (rtRoot.isNotEmpty && rtRoot == targetRoot) {
          for (final pending in rt.pendingSpawnLocks) {
            for (final reqRaw in filesOwned) {
              final relReq =
                  resolveScopePathAgainstRoot(
                    reqRaw,
                    rootPath: targetRoot,
                    cwd: targetRoot,
                  ) ??
                  normalizeOrchestratorScopePath(reqRaw);
              if (relReq.isEmpty) continue;
              for (final owned in pending.filesOwned) {
                final normOwned =
                    resolveScopePathAgainstRoot(
                      owned,
                      rootPath: rtRoot,
                      cwd: rtRoot,
                    ) ??
                    normalizeOrchestratorScopePath(owned);
                if (orchestratorPathsOverlap(relReq, normOwned)) {
                  return 'Cannot claim files_owned "$relReq": overlaps '
                      'pending lock reserved by orchestrator worker '
                      '"${pending.assignedName}" (files_owned: "$owned").';
                }
              }
            }
          }
        }
      }
      for (final member in rt.snapshot.members) {
        if (!member.holdsWriteLock) continue;
        final memberRoot = _normalizePath(
          resolveOrchestratorMemberCwd(member, fallbackCwd: rt.cwd) ?? '',
        );
        if (!isEditCheck && memberRoot.isNotEmpty && memberRoot != targetRoot) {
          continue;
        }
        if (memberRoot.isEmpty) continue;
        for (final reqRaw in filesOwned) {
          if (reqRaw.trim().isEmpty) continue;
          final displayReq = isEditCheck
              ? (resolveScopePathAgainstRoot(
                      reqRaw,
                      rootPath: memberRoot,
                      cwd: cwd,
                    ) ??
                    normalizeOrchestratorScopePath(reqRaw))
              : (resolveScopePathAgainstRoot(
                      reqRaw,
                      rootPath: targetRoot,
                      cwd: targetRoot,
                    ) ??
                    normalizeOrchestratorScopePath(reqRaw));
          if (displayReq.isEmpty) continue;
          for (final owned in member.filesOwned) {
            final bool overlaps;
            if (isEditCheck) {
              overlaps = scopeEditOverlapsOwned(
                reqRaw,
                owned,
                ownedRoot: memberRoot,
                editCwd: cwd,
              );
            } else {
              final normOwned =
                  resolveScopePathAgainstRoot(
                    owned,
                    rootPath: memberRoot,
                    cwd: memberRoot,
                  ) ??
                  normalizeOrchestratorScopePath(owned);
              overlaps = orchestratorPathsOverlap(displayReq, normOwned);
            }
            if (overlaps) {
              if (isEditCheck) {
                return 'Blocked edit to "$displayReq" (Claude Code edit hook): '
                    'locked by active orchestrator worker "${member.name}" '
                    '(files_owned: "$owned"). Wait until it completes or '
                    'choose a non-overlapping path.';
              }
              return 'Cannot claim files_owned "$displayReq": overlaps lock '
                  'held by active orchestrator worker "${member.name}" '
                  '(files_owned: "$owned"). Wait until it completes or use a '
                  'separate git worktree.';
            }
          }
        }
      }
    }
    return null;
  }

  @override
  KernelOption? resolveModelOption(
    List<KernelOption> options, {
    required String agentId,
    String? modelId,
    String? sessionKernelId,
  }) => WorkspaceOrchestratorHost.resolveModelSelection(
    options,
    agentId: agentId,
    modelId: modelId,
    sessionKernelId: sessionKernelId,
  );

  @override
  String? rateLimitSuggestionFor(
    String errorText, {
    String? failedAgentId,
    String? failedModel,
    String? callerSessionId,
    String? callerCwd,
  }) {
    if (!WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(errorText)) {
      return null;
    }
    final catalog = discoverModels(
      callerSessionId: callerSessionId,
      callerCwd: callerCwd,
    );
    if (catalog.isEmpty) return null;
    final parsedFailed = failedModel == null
        ? null
        : parsePluginModelRef(failedModel.trim());
    final effectiveFailedAgent = parsedFailed != null
        ? canonicalOrchestratorAgentId(parsedFailed.pluginId)
        : canonicalOrchestratorAgentId(failedAgentId ?? 'claude-code');
    final target = WorkspaceOrchestratorHost.selectAutoFallbackTarget(
      failedAgentId: effectiveFailedAgent,
      failedModel: parsedFailed?.modelId ?? (failedModel ?? ''),
      catalog: catalog,
    );
    if (target == null) return null;
    final parsedTarget = parsePluginModelRef(target.modelId);
    final cleanAgent = canonicalOrchestratorAgentId(target.agentId);
    final cleanModel =
        (parsedTarget != null &&
            canonicalOrchestratorAgentId(parsedTarget.pluginId) == cleanAgent)
        ? parsedTarget.modelId
        : target.modelId;
    final hostSupportsPlugin =
        parsedTarget != null &&
        catalog.any(
          (g) =>
              g.available &&
              canonicalOrchestratorAgentId(g.agentId) == cleanAgent &&
              g.models.any(
                (m) =>
                    parsePluginModelRef(m.id)?.pluginId.toLowerCase() ==
                        cleanAgent ||
                    parsePluginGroupId(m.groupId)?.toLowerCase() == cleanAgent,
              ),
        );
    final canSwitchInPlace =
        cleanAgent == effectiveFailedAgent ||
        (effectiveFailedAgent == 'claude-code' && hostSupportsPlugin);
    final toolHint = canSwitchInPlace
        ? 'session_send or session_new'
        : 'session_new';
    return 'agent: "$cleanAgent", model: "$cleanModel" (via $toolHint)';
  }

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    if (runtime == null) return;
    final resolvedBranch = (branch != null && branch.trim().isNotEmpty)
        ? branch.trim()
        : (runtime.snapshot
                  .memberByNameOrSession(targetSessionId)
                  ?.worktreeBranch ??
              '');
    await runtime.recordMerge(targetSessionId, resolvedBranch);
  }

  @override
  void onUserDirectMessageInWorker({
    required String workerSessionId,
    required String text,
  }) {
    final runtime = _resolve(workerSessionId);
    runtime?.onUserDirectMessage(workerSessionId: workerSessionId);
  }

  @override
  void onUserDirectMessageInCoordinator({
    required String coordinatorSessionId,
  }) {
    final runtime = _resolve(coordinatorSessionId);
    runtime?.onUserDirectMessage();
  }

  @override
  ({String branch, String? path})? worktreeForSession(
    String? callerSessionId,
    String targetSessionId,
  ) {
    final runtime = _resolve(callerSessionId) ?? _resolve(targetSessionId);
    final member = runtime?.snapshot.memberByNameOrSession(targetSessionId);
    if (member == null) return null;
    final branch = member.worktreeBranch?.trim() ?? '';
    if (branch.isEmpty) return null;
    return (branch: branch, path: member.worktreePath);
  }

  @override
  String? parentSessionIdOf(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return null;
    return OrchestratorRuntimeRegistry.coordinatorSessionIdForWorker(sessionId);
  }

  @override
  Set<String> childSessionIdsOf(String parentSessionId) =>
      OrchestratorRuntimeRegistry.workerSessionIdsForCoordinator(
        parentSessionId,
      );

  @override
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
  workerDescriptor(String sessionIdOrName) {
    final query = sessionIdOrName.trim();
    if (query.isEmpty) return null;
    final runtimes = OrchestratorRuntimeRegistry.allRuntimes.toList().reversed;
    for (final rt in runtimes) {
      final member = rt.snapshot.memberByNameOrSession(query);
      if (member != null &&
          member.sessionId != null &&
          member.sessionId!.isNotEmpty) {
        final effectiveProjectPath =
            (member.projectPath != null && member.projectPath!.isNotEmpty)
            ? member.projectPath
            : rt.cwd;
        return (
          sessionId: member.sessionId!,
          title: member.name,
          projectPath: effectiveProjectPath,
          agentId: member.agent,
          model: member.model.isEmpty ? null : member.model,
          effort: member.effort.isEmpty ? null : member.effort,
          cwd: resolveOrchestratorMemberCwd(member, fallbackCwd: rt.cwd),
          parentSessionId: rt.sessionId,
          adopted: member.adopted,
        );
      }
    }
    return null;
  }

  @override
  List<OrchestratorAgentModels> discoverModels({
    String? callerSessionId,
    String? callerCwd,
  }) {
    final runtime = _resolve(callerSessionId, callerCwd);
    if (runtime != null) {
      final discovered = runtime.host.discoverModels();
      if (discovered.isNotEmpty) return discovered;
    }
    return OrchestratorAgentCatalog.discover(workspace: workspace);
  }

  @override
  void selectModelForAgent(
    ChatSession session,
    String agentId,
    String? modelId, {
    String? effort,
  }) {
    WorkspaceOrchestratorHost.applyModelSelection(
      session,
      agentId: agentId,
      modelId: modelId,
      effort: effort,
    );
  }
}
