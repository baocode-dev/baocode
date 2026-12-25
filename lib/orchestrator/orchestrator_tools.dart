import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../chat/chat_models.dart' show ToolKind;
import '../kernel/claude_code/claude_sdk_tools.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../models/model_providers.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'orchestrator_events.dart';
import 'orchestrator_host.dart';
import 'orchestrator_mode.dart';
import 'orchestrator_runtime.dart';
import 'orchestrator_skill.dart';
import 'orchestrator_store.dart';
import 'orchestrator_tools_stub.dart'
    if (dart.library.io) 'orchestrator_tools_io.dart'
    as platform;

/// Registers BaoCode's Cross-Agent Orchestrator MCP tools
/// (`mcp__baocode__orchestrator_*`) and built-in `baocode-orchestrator` skill.
abstract final class OrchestratorTools {
  // Design tools
  static const listAgents = 'orchestrator_list_agents';
  static const draft = 'orchestrator_draft';
  static const saveMode = 'orchestrator_save_mode';

  // Execution tools
  static const spawn = 'orchestrator_spawn';
  static const post = 'orchestrator_post';
  static const read = 'orchestrator_read';
  static const status = 'orchestrator_status';
  static const control = 'orchestrator_control';
  static const decide = 'orchestrator_decide';

  static const names = [
    listAgents,
    draft,
    saveMode,
    spawn,
    post,
    read,
    status,
    control,
    decide,
  ];

  /// Starts orchestrator MCP tools on desktop (no-op on web & `FLUTTER_TEST`)
  /// and wires [OrchestratorRuntime.defaultHostBuilder] to [workspace].
  static void start({Workspace? workspace, OrchestratorStore? store}) {
    if (workspace != null) {
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
          WorkspaceOrchestratorHost(
            workspace: workspace,
            coordinatorSessionId: sessionId,
            cwd: cwd,
          );
    }
    platform.startOrchestratorTools(() {
      register(workspace: workspace, store: store);
    });
  }

  /// Installs or updates `<configDir>/skills/baocode-orchestrator/SKILL.md`.
  @visibleForTesting
  static Future<void> installSkill({String? configDir}) =>
      platform.installOrchestratorSkill(configDir: configDir);

  /// Directly registers all 9 `orchestrator_*` tools and server instructions
  /// with [ClaudeSdkTools] (usable both in production and in tests).
  static void register({
    Workspace? workspace,
    OrchestratorStore? store,
    OrchestratorRuntime? Function(ClaudeSdkCall call)? runtimeResolver,
    List<OrchestratorAgentOption> Function()? agentsResolver,
  }) {
    bool offeredIn(String cwd) =>
        workspace == null || !workspace.isAppFolder(cwd);

    for (final tool in buildTools(
      workspace: workspace,
      store: store,
      runtimeResolver: runtimeResolver,
      agentsResolver: agentsResolver,
      offeredIn: offeredIn,
    )) {
      ClaudeSdkTools.register(tool);
    }
    ClaudeSdkTools.instructFor(
      OrchestratorSkill.feature,
      (cwd) => offeredIn(cwd) ? OrchestratorSkill.serverInstructions : null,
    );
  }

  /// Unregisters all `orchestrator_*` tools and instructions.
  static void unregister() {
    for (final name in names) {
      ClaudeSdkTools.unregister(name);
    }
    ClaudeSdkTools.instruct(OrchestratorSkill.feature, null);
  }

  /// Builds the 9 [ClaudeSdkTool] definitions for design and live execution.
  @visibleForTesting
  static List<ClaudeSdkTool> buildTools({
    Workspace? workspace,
    OrchestratorStore? store,
    OrchestratorRuntime? Function(ClaudeSdkCall call)? runtimeResolver,
    List<OrchestratorAgentOption> Function()? agentsResolver,
    bool Function(String cwd)? offeredIn,
  }) {
    OrchestratorStore resolveStore() => store ?? OrchestratorStore.instance;

    OrchestratorRuntime resolveRuntime(ClaudeSdkCall call) {
      if (runtimeResolver?.call(call) case final rt?) return rt;
      if (OrchestratorRuntimeRegistry.resolveBySession(call.sessionId)
          case final existing?) {
        return existing;
      }
      if (workspace != null &&
          call.sessionId != null &&
          call.sessionId!.isNotEmpty) {
        final thread = SessionTools.threadOf(workspace, call.sessionId!);
        if (thread != null && thread.isOpen) {
          final rt = thread.session.orchestrator;
          rt.bindSession(sessionId: call.sessionId, cwd: call.cwd);
          return rt;
        }
      }
      if (OrchestratorRuntimeRegistry.resolveByCwd(call.cwd)
          case final existing?) {
        return existing;
      }
      if (workspace != null && call.cwd.isNotEmpty) {
        final current = workspace.current;
        if (current != null &&
            current.isOpen &&
            current.project.path == call.cwd) {
          final rt = current.session.orchestrator;
          rt.bindSession(sessionId: call.sessionId, cwd: call.cwd);
          return rt;
        }
      }
      if (OrchestratorRuntimeRegistry.resolve(
            sessionId: call.sessionId,
            cwd: call.cwd,
          )
          case final existing?) {
        return existing;
      }
      final host = workspace != null
          ? WorkspaceOrchestratorHost(
              workspace: workspace,
              coordinatorSessionId: call.sessionId,
              cwd: call.cwd,
            )
          : const NoopOrchestratorHostDelegate();
      return OrchestratorRuntime(
        store: resolveStore(),
        host: host,
        sessionId: call.sessionId,
        cwd: call.cwd,
      );
    }

    List<OrchestratorAgentOption> resolveAgents(ClaudeSdkCall call) {
      if (agentsResolver != null) return agentsResolver();
      if (workspace != null || KernelPluginManager.current != null) {
        return OrchestratorAgentCatalog.discover(
          workspace: workspace,
          pluginManager: KernelPluginManager.current,
          modelProviders: ModelProviders.current,
        );
      }
      return resolveRuntime(call).availableAgents;
    }

    return [
      // 1. orchestrator_list_agents
      ClaudeSdkTool(
        name: listAgents,
        description:
            'Lists real available agents/kernels/plugins and their models '
            'configured in BaoCode, for designing or configuring an '
            'Orchestrator Mode.',
        inputSchema: const {
          'type': 'object',
          'properties': <String, Object?>{},
        },
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (_, _) => 'list agents',
        run: (_, call) async {
          final agents = resolveAgents(call);
          return jsonEncode({
            'agents': [for (final a in agents) a.toJson()],
          });
        },
      ),

      // 2. orchestrator_draft
      ClaudeSdkTool(
        name: draft,
        description:
            'Validates and publishes/updates the live interactive Blueprint '
            'Card draft inside the chat stream for designing or editing a '
            'reusable Orchestrator Mode.',
        inputSchema: _draftSchema,
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (input, _) => _nonEmpty(input['name']) ?? 'draft mode',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final existing = runtime.draft?.mode;
          final rawRoles = input['roles'];
          if (rawRoles is! List || rawRoles.isEmpty) {
            throw ArgumentError(
              'roles must be a non-empty array of role definitions.',
            );
          }
          final modeMap = <String, Object?>{
            'id': _nonEmpty(input['id']) ?? existing?.id ?? '',
            'name': _nonEmpty(input['name']) ?? existing?.name ?? '自定义编排模式',
            'description': _nonEmpty(input['description']) ?? '',
            if (input['leader'] is Map) 'leader': input['leader'],
            'roles': rawRoles,
            if (input['rules'] is Map) 'rules': input['rules'],
          };
          final parsed = OrchestratorMode.fromJson(modeMap);
          final published = runtime.applyDraft(
            parsed,
            commentary: _nonEmpty(input['commentary']),
            highlightedNodeId: _nonEmpty(input['highlighted_node']),
          );
          return jsonEncode({
            'ok': true,
            'draft': published.mode.toJson(),
            'warnings': published.validationWarnings,
          });
        },
      ),

      // 3. orchestrator_save_mode
      ClaudeSdkTool(
        name: saveMode,
        description:
            'Persists an Orchestrator Mode into BaoCode\'s OrchestratorStore '
            'so it appears in the bottom-left Mode dropdown for one-click reuse. '
            'Saves the active draft by default, or an explicit mode definition '
            'when provided.',
        inputSchema: _saveModeSchema,
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (input, _) => _nonEmpty(input['name']) ?? 'save mode',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          OrchestratorMode? saved;
          if (input['roles'] is List && (input['roles'] as List).isNotEmpty) {
            final mode = OrchestratorMode.fromJson(input);
            runtime.applyDraft(mode);
            saved = await runtime.saveDraft();
          } else if (runtime.draft != null) {
            if (_nonEmpty(input['name']) case final newName?) {
              runtime.updateDraftName(newName);
            }
            saved = await runtime.saveDraft();
          } else {
            throw StateError(
              'No active orchestrator draft to save. Call orchestrator_draft '
              'first or pass the full mode definition.',
            );
          }
          return jsonEncode({
            'saved': true,
            'mode': saved!.toJson(),
            'totalSavedModes': runtime.store.modes.length,
          });
        },
      ),

      // 4. orchestrator_spawn
      ClaudeSdkTool(
        name: spawn,
        description:
            'Spawns a team member on the specified agent/kernel and model to '
            'handle coding, review, research, or debate work. Supports '
            'optional disjoint files_owned locking and Git worktree isolation '
            'when multiple writers edit repository files in parallel (omit '
            'files_owned and worktree for non-file tasks).',
        inputSchema: _spawnSchema,
        kind: ToolKind.agent,
        offeredIn: offeredIn,
        summary: (input, _) =>
            '${_nonEmpty(input['name']) ?? _nonEmpty(input['id']) ?? 'member'} '
            '(${_nonEmpty(input['model']) ?? _nonEmpty(input['agent']) ?? ''})',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final id = _nonEmpty(input['id']) ?? _nonEmpty(input['name']);
          if (id == null) throw ArgumentError('id or name is required.');
          final name = _nonEmpty(input['name']) ?? id;
          final role = _nonEmpty(input['role']) ?? name;
          final agent = _nonEmpty(input['agent']) ?? 'claude-code';
          final model = _nonEmpty(input['model']) ?? '';
          final brief = _nonEmpty(input['brief']);
          if (brief == null) throw ArgumentError('brief must not be empty.');

          final filesOwned = [
            for (final raw in input['files_owned'] as List? ?? const [])
              if (raw is String && raw.trim().isNotEmpty) raw.trim(),
          ];
          final permission = OrchestratorRolePermission.parse(
            input['permission'],
          );
          final stage = OrchestratorRoleStage.parse(input['stage']);
          final fallback = OrchestratorFallback.parse(input['fallback']);
          final isolateBranch = input['worktree'] is bool
              ? input['worktree']! as bool
              : null;

          final member = await runtime.spawnMember(
            id: id,
            name: name,
            role: role,
            agentId: agent,
            agentLabel: _nonEmpty(input['agent_label']),
            model: model,
            effort: _nonEmpty(input['effort']) ?? '',
            brief: brief,
            filesOwned: filesOwned,
            permission: permission,
            stage: stage,
            fallback: fallback,
            isolateBranch: isolateBranch,
          );

          final scopeSummary =
              _nonEmpty(input['scope_summary']) ?? brief.split('\n').first;
          runtime.upsertContractEntry(
            OrchestratorContractEntry(
              memberId: member.id,
              roleName: member.name,
              scopeSummary: scopeSummary,
              filesOwned: member.filesOwned,
              agentLabel: member.agentLabel,
              model: member.model,
              effort: member.effort,
              stage: member.stage,
              permission: member.permission,
            ),
            title: _nonEmpty(input['contract_title']),
          );

          return jsonEncode({
            'spawned': true,
            'status': 'running_async',
            'nextAction':
                'Teammate is running asynchronously in the background. After '
                'dispatching all needed teammates, send 1-2 brief sentences '
                'noting who was dispatched and end your turn immediately — '
                'do NOT answer the task yourself or simulate teammate/user '
                'messages; BaoCode wakes you automatically when teammates post.',
            'member': member.toJson(),
          });
        },
      ),

      // 5. orchestrator_post
      ClaudeSdkTool(
        name: post,
        description:
            'Posts a structured peer-to-peer message onto the shared '
            'orchestration board without blocking the sender. Routes directly '
            'to target member(s) and runs watchdog checks.',
        inputSchema: _postSchema,
        kind: ToolKind.message,
        offeredIn: offeredIn,
        summary: (input, _) =>
            '${input['kind'] ?? 'post'} → ${input['to'] ?? 'all'}',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final to = _nonEmpty(input['to']);
          final body = _nonEmpty(input['body']);
          if (to == null) throw ArgumentError('to is required.');
          if (body == null) throw ArgumentError('body must not be empty.');
          final rawKind = _nonEmpty(input['kind'])?.toLowerCase();
          if (rawKind == 'human_intervention' ||
              rawKind == 'humanintervention') {
            throw ArgumentError(
              'human_intervention posts are system-only and cannot be '
              'submitted by agents.',
            );
          }
          final kind = OrchestratorBoardPostKind.parse(input['kind']);

          final files = [
            for (final raw in input['files'] as List? ?? const [])
              if (OrchestratorFileRef.fromJson(raw) case final ref
                  when ref.path.isNotEmpty)
                ref,
          ];
          final refs = [
            for (final raw in input['refs'] as List? ?? const [])
              if (raw is num)
                raw.toInt()
              else if (raw is String &&
                  int.tryParse(raw.replaceFirst('#', '')) != null)
                int.parse(raw.replaceFirst('#', '')),
          ];

          // Identify sender either by explicit `from`, bound worker session id,
          // member threadId, or isolated worker worktree cwd.
          String from = _nonEmpty(input['from']) ?? '';
          String? fromMemberId;
          if (from.isEmpty && call.sessionId != null) {
            final boundMemberId =
                OrchestratorRuntimeRegistry.resolveWorkerMemberId(
                  call.sessionId,
                );
            if (boundMemberId != null) {
              if (runtime.memberByIdOrName(boundMemberId) case final m?) {
                from = m.name;
                fromMemberId = m.id;
              }
            }
            if (from.isEmpty) {
              for (final m in runtime.members) {
                if (m.threadId == call.sessionId) {
                  from = m.name;
                  fromMemberId = m.id;
                  break;
                }
              }
            }
          }
          if (from.isEmpty && call.cwd.isNotEmpty && call.cwd != runtime.cwd) {
            for (final m in runtime.members) {
              if (m.worktreePath == call.cwd) {
                from = m.name;
                fromMemberId = m.id;
                break;
              }
            }
          }
          if (from.isEmpty) from = '指挥官';

          final posted = runtime.postMessage(
            from: from,
            to: to,
            kind: kind,
            body: body,
            files: files,
            refs: refs,
            fromMemberId: fromMemberId,
            fallbackNote: _nonEmpty(input['fallback_note']),
          );

          OrchestratorDeliverySummary? delivery;
          if (fromMemberId == null &&
              kind == OrchestratorBoardPostKind.done &&
              (input['delivery'] is Map ||
                  input['headline'] is String ||
                  input['highlights'] is List)) {
            final dMap = input['delivery'] is Map
                ? (input['delivery'] as Map).cast<Object?, Object?>()
                : input;
            delivery = runtime.completeRun(
              headline: _nonEmpty(dMap['headline']) ?? body.split('\n').first,
              highlights: [
                for (final h in dMap['highlights'] as List? ?? const [])
                  if (h is String && h.trim().isNotEmpty) h.trim(),
              ],
              files: files,
              testsPassed: (dMap['tests_passed'] as num?)?.toInt(),
              testsTotal: (dMap['tests_total'] as num?)?.toInt(),
              branchesCleaned: dMap['branches_cleaned'] != false,
            );
          }

          return jsonEncode({
            'posted': true,
            'seq': posted.seq,
            'post': posted.toJson(),
            if (runtime.pendingDecision != null)
              'pendingDecision': runtime.pendingDecision!.toJson(),
            if (delivery != null) 'delivery': delivery.toJson(),
          });
        },
      ),

      // 6. orchestrator_read
      ClaudeSdkTool(
        name: read,
        description:
            'Reads messages from the shared orchestration board with optional '
            'filtering by seqs, since, agent, or kind. Pass summary_only: true '
            'first to keep context compact.',
        inputSchema: _readSchema,
        kind: ToolKind.read,
        offeredIn: offeredIn,
        summary: (input, _) {
          if (input['seqs'] is List) return 'seqs ${input['seqs']}';
          if (input['since'] != null) return 'since #${input['since']}';
          return input['summary_only'] == true ? 'board summary' : 'read board';
        },
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final seqs = input['seqs'] is List
              ? [
                  for (final raw in input['seqs'] as List)
                    if (raw is num) raw.toInt(),
                ]
              : null;
          final since = (input['since'] as num?)?.toInt();
          final agent = _nonEmpty(input['agent']);
          final kind = _nonEmpty(input['kind']) != null
              ? OrchestratorBoardPostKind.parse(input['kind'])
              : null;
          final summaryOnly = input['summary_only'] == true;

          final posts = runtime.readBoard(
            seqs: seqs,
            since: since,
            agent: agent,
            kind: kind,
          );
          return jsonEncode({
            'total': runtime.board.length,
            'matched': posts.length,
            'formatted': runtime.formatBoardPosts(
              posts,
              summaryOnly: summaryOnly,
            ),
            if (posts.isEmpty)
              'hint':
                  'No matching posts yet. End your turn now without polling '
                  'or fabricating teammate replies — BaoCode will wake you '
                  'automatically when a teammate posts.',
            'posts': [
              for (final p in posts)
                summaryOnly
                    ? {
                        'seq': p.seq,
                        'from': p.from,
                        'to': p.to,
                        'kind': p.kind.id,
                        'excerpt': p.body.length > 140
                            ? '${p.body.substring(0, 140)}…'
                            : p.body,
                        if (p.refs.isNotEmpty) 'refs': p.refs,
                      }
                    : p.toJson(),
            ],
          });
        },
      ),

      // 7. orchestrator_status
      ClaudeSdkTool(
        name: status,
        description:
            'Returns the live snapshot of the orchestration runtime: phase, '
            'active mode, all members (status, activity, worktree, rejectCount), '
            'board post count, and any pending human decision.',
        inputSchema: const {
          'type': 'object',
          'properties': <String, Object?>{},
        },
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (_, _) => 'status',
        run: (_, call) async {
          final runtime = resolveRuntime(call);
          return jsonEncode(runtime.statusSnapshot());
        },
      ),

      // 8. orchestrator_control
      ClaudeSdkTool(
        name: control,
        description:
            'Controls an active team member: switch_target (hot-swap agent/model '
            'with handover brief), merge (merge member worktree branch), or '
            'kill (refused if worktree has unmerged commits unless force: true).',
        inputSchema: _controlSchema,
        kind: ToolKind.other,
        offeredIn: offeredIn,
        summary: (input, _) =>
            '${input['action'] ?? 'control'} ${input['member'] ?? ''}',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final memberId = _nonEmpty(input['member']) ?? _nonEmpty(input['id']);
          if (memberId == null) throw ArgumentError('member is required.');
          final action = OrchestratorControlAction.parse(input['action']);
          if (action == null) {
            throw ArgumentError(
              'action must be one of: switch_target, merge, kill.',
            );
          }
          final message = await runtime.controlMember(
            memberId: memberId,
            action: action,
            targetAgentId: _nonEmpty(input['agent']),
            targetAgentLabel: _nonEmpty(input['agent_label']),
            targetModel: _nonEmpty(input['model']),
            force: input['force'] == true,
          );
          return jsonEncode({'ok': true, 'message': message});
        },
      ),

      // 9. orchestrator_decide
      ClaudeSdkTool(
        name: decide,
        description:
            'Surfaces an interactive Human Decision Card in the main chat '
            'stream when the team hits a product ambiguity or tie-breaker, '
            'with clickable quick options so the user can unblock the team.',
        inputSchema: _decideSchema,
        kind: ToolKind.question,
        offeredIn: offeredIn,
        summary: (input, _) =>
            _nonEmpty(input['topic']) ??
            _nonEmpty(input['title']) ??
            'decision',
        run: (input, call) async {
          final runtime = resolveRuntime(call);
          final question = _nonEmpty(input['question']);
          if (question == null) throw ArgumentError('question is required.');
          final rawOptions = input['options'];
          if (rawOptions is! List || rawOptions.isEmpty) {
            throw ArgumentError('options must be a non-empty list.');
          }
          final options = [
            for (var i = 0; i < rawOptions.length; i++)
              OrchestratorDecisionOption.fromJson(
                rawOptions[i],
                fallbackIndex: i,
              ),
          ];
          final waitingMembers = [
            for (final raw in input['waiting_members'] as List? ?? const [])
              if (raw is String && raw.trim().isNotEmpty) raw.trim(),
          ];
          final request = runtime.requestDecision(
            title: _nonEmpty(input['title']) ?? '需要你拍板',
            topic: _nonEmpty(input['topic']) ?? '方案确认',
            question: question,
            options: options,
            requestedBy: _nonEmpty(input['requested_by']) ?? '指挥官',
            waitingMembers: waitingMembers,
            customMentionTarget: _nonEmpty(input['mention_target']),
          );
          return jsonEncode({'surfaced': true, 'decision': request.toJson()});
        },
      ),
    ];
  }

  static String? _nonEmpty(Object? raw) => switch (raw) {
    final String s when s.trim().isNotEmpty => s.trim(),
    _ => null,
  };

  // --- JSON Schemas ----------------------------------------------------------

  static const _draftSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string'},
      'name': {'type': 'string', 'description': 'Short reusable mode name.'},
      'description': {'type': 'string', 'description': '1-line summary.'},
      'commentary': {
        'type': 'string',
        'description': 'Short 1-sentence explanation shown above the card.',
      },
      'highlighted_node': {
        'type': 'string',
        'description': 'Optional role id or "leader" just changed.',
      },
      'leader': {
        'type': 'object',
        'properties': {
          'strategy': {
            'type': 'string',
            'enum': ['inherit', 'fixed'],
          },
          'agent': {'type': 'string'},
          'model': {'type': 'string'},
          'effort': {'type': 'string'},
        },
      },
      'roles': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'id': {'type': 'string'},
            'stage': {
              'type': 'string',
              'enum': ['build', 'verify'],
            },
            'name': {'type': 'string'},
            'duty': {'type': 'string'},
            'agent': {'type': 'string'},
            'model': {'type': 'string'},
            'effort': {
              'type': 'string',
              'description': 'Thinking / reasoning effort (e.g. low, medium, high, xhigh).',
            },
            'count': {
              'type': 'string',
              'enum': ['fixed_1', 'up_to_2', 'up_to_3', 'up_to_4'],
            },
            'permission': {
              'type': 'string',
              'enum': ['write', 'read_only', 'test_only'],
            },
            'fallback': {
              'type': 'string',
              'description': 'Fallback formatted as "Agent / model".',
            },
          },
          'required': ['name', 'agent', 'model'],
        },
      },
      'rules': {
        'type': 'object',
        'properties': {
          'review_gate': {'type': 'boolean'},
          'isolate_branch': {'type': 'boolean'},
          'auto_fallback': {'type': 'boolean'},
          'max_rejects': {'type': 'integer'},
        },
      },
    },
    'required': ['name', 'roles'],
  };

  static const _saveModeSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {'type': 'string'},
      'name': {'type': 'string'},
      'description': {'type': 'string'},
      'leader': {'type': 'object'},
      'roles': {
        'type': 'array',
        'items': {'type': 'object'},
      },
      'rules': {'type': 'object'},
    },
  };

  static const _spawnSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'id': {
        'type': 'string',
        'description': 'Unique roster id, e.g. fe / be / rev.',
      },
      'name': {
        'type': 'string',
        'description': 'Display role name, e.g. 前端开发.',
      },
      'role': {'type': 'string'},
      'stage': {
        'type': 'string',
        'enum': ['build', 'verify'],
      },
      'agent': {'type': 'string', 'description': 'Kernel/plugin id or label.'},
      'agent_label': {'type': 'string'},
      'model': {'type': 'string'},
      'effort': {'type': 'string'},
      'brief': {
        'type': 'string',
        'description': 'Complete self-contained assignment.',
      },
      'scope_summary': {
        'type': 'string',
        'description': '1-line contract summary.',
      },
      'contract_title': {'type': 'string'},
      'files_owned': {
        'type': 'array',
        'items': {'type': 'string'},
        'description':
            'Optional for research/debate/read-only roles; mandatory and '
            'disjoint when multiple writers edit repository files in parallel.',
      },
      'permission': {
        'type': 'string',
        'enum': ['write', 'read_only', 'test_only'],
      },
      'fallback': {
        'type': 'string',
        'description': '"Agent / model" fallback.',
      },
      'worktree': {
        'type': 'boolean',
        'description': 'Isolate this member in its own Git worktree branch.',
      },
    },
    'required': ['id', 'agent', 'model', 'brief'],
  };

  static const _postSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'from': {
        'type': 'string',
        'description': 'Sender role name (auto-detected if omitted).',
      },
      'to': {
        'type': 'string',
        'description': 'Target role name, "指挥官", or "all".',
      },
      'kind': {
        'type': 'string',
        'enum': [
          'align',
          'reply',
          'handoff',
          'review_reject',
          'review_pass',
          'blocker',
          'decision',
          'done',
        ],
      },
      'body': {'type': 'string'},
      'files': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'path': {'type': 'string'},
            'added': {'type': 'integer'},
            'removed': {'type': 'integer'},
          },
          'required': ['path'],
        },
      },
      'refs': {
        'type': 'array',
        'items': {'type': 'integer'},
        'description': 'Referenced earlier board #seq numbers.',
      },
      'fallback_note': {'type': 'string'},
      'delivery': {
        'type': 'object',
        'description':
            'Optional delivery summary metadata when kind == "done".',
        'properties': {
          'headline': {'type': 'string'},
          'highlights': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'tests_passed': {'type': 'integer'},
          'tests_total': {'type': 'integer'},
          'branches_cleaned': {'type': 'boolean'},
        },
      },
    },
    'required': ['to', 'kind', 'body'],
  };

  static const _readSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'summary_only': {'type': 'boolean'},
      'seqs': {
        'type': 'array',
        'items': {'type': 'integer'},
      },
      'since': {'type': 'integer'},
      'agent': {'type': 'string'},
      'kind': {
        'type': 'string',
        'enum': [
          'align',
          'reply',
          'handoff',
          'review_reject',
          'review_pass',
          'blocker',
          'decision',
          'done',
        ],
      },
    },
  };

  static const _controlSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'member': {'type': 'string', 'description': 'Member id or display name.'},
      'action': {
        'type': 'string',
        'enum': ['switch_target', 'merge', 'kill'],
      },
      'agent': {
        'type': 'string',
        'description': 'Target agent for switch_target.',
      },
      'agent_label': {'type': 'string'},
      'model': {
        'type': 'string',
        'description': 'Target model for switch_target.',
      },
      'force': {
        'type': 'boolean',
        'description': 'Override unmerged worktree kill guard or review gate.',
      },
    },
    'required': ['member', 'action'],
  };

  static const _decideSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'title': {'type': 'string'},
      'topic': {'type': 'string'},
      'question': {'type': 'string'},
      'requested_by': {'type': 'string'},
      'mention_target': {'type': 'string'},
      'waiting_members': {
        'type': 'array',
        'items': {'type': 'string'},
      },
      'options': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'id': {'type': 'string'},
            'label': {'type': 'string'},
            'recommended': {'type': 'boolean'},
            'description': {'type': 'string'},
          },
          'required': ['label'],
        },
      },
    },
    'required': ['question', 'options'],
  };
}
