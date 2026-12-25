import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../ide/git/git_checkout.dart' show ideSanitizeBranchName;
import '../ide/git/git_service.dart';
import '../kernel/agent_kernel.dart'
    show KernelChoiceKind, KernelDescriptor, SessionRecord;
import '../kernel/kernel_types.dart'
    show
        ApprovalAnswer,
        ApprovalDecision,
        ApprovalRequest,
        QuestionAnswer,
        QuestionRequest;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../remote/project_host.dart';
import '../remote/remote_services.dart' show remoteGitService;
import '../remote/ssh_host.dart' show SshHost;
import '../workspace/chat_branch_bar.dart' show ideNewWorktreePath;
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'orchestrator_events.dart';
import 'orchestrator_mode.dart';
import 'orchestrator_runtime.dart';

/// Discovers real available agents/kernels and their models across BaoCode's
/// [Workspace], [KernelPluginManager], and [ModelProviders].
abstract final class OrchestratorAgentCatalog {
  /// Returns available agents & models. Falls back cleanly to defaults for any
  /// kernel that has not yet loaded its model catalog.
  static List<OrchestratorAgentOption> discover({
    Workspace? workspace,
    KernelPluginManager? pluginManager,
    ModelProviders? modelProviders,
  }) {
    final manager = pluginManager ?? KernelPluginManager.current;
    final providers = modelProviders ?? ModelProviders.current;

    final byId = <String, _AgentBucket>{};

    _AgentBucket bucketFor(
      String rawId, {
      required String label,
      required String source,
      bool available = true,
    }) {
      final id = canonicalOrchestratorAgentId(rawId);
      return byId.putIfAbsent(
        id,
        () => _AgentBucket(
          id: id,
          label: label.trim().isEmpty
              ? defaultOrchestratorAgentLabel(id)
              : label,
          source: source,
          available: available,
        ),
      );
    }

    // 1. Registered workspace kernels (Claude Code + active plugin kernels).
    for (final kernel in workspace?.kernels ?? const <KernelDescriptor>[]) {
      final isBuiltin = kernel.id == 'claude-code';
      final bucket = bucketFor(
        kernel.id,
        label: kernel.label,
        source: isBuiltin ? 'builtin' : 'plugin',
      );
      if (isBuiltin) {
        final currentSession = workspace?.current?.session;
        final currentModels = currentSession?.kernel.id == 'claude-code'
            ? currentSession?.models?.options
            : null;
        if (currentModels != null) {
          for (final opt in currentModels) {
            final pluginRef = parsePluginModelRef(opt.id);
            final pluginId =
                parsePluginGroupId(opt.group?.id) ?? pluginRef?.pluginId;
            final effortSetting = currentSession
                ?.modelSettings(opt.id)
                .where((s) => s.kind == KernelChoiceKind.effort)
                .firstOrNull;
            final efforts = <String>[
              for (final e in effortSetting?.options ?? const []) e.id,
            ];
            if (pluginId != null) {
              final rawModelId = pluginRef?.modelId ?? opt.id;
              if (rawModelId == pluginDefaultModelId) continue;
              final pluginLabel =
                  manager?.installedById(pluginId)?.manifest.label ??
                  opt.group?.label ??
                  defaultOrchestratorAgentLabel(pluginId);
              final pluginBucket = bucketFor(
                pluginId,
                label: pluginLabel,
                source: 'plugin',
              );
              pluginBucket.addModel(
                OrchestratorModelOption(
                  id: rawModelId,
                  label: opt.label,
                  description: opt.description,
                  efforts: efforts,
                ),
              );
              continue;
            }
            bucket.addModel(
              OrchestratorModelOption(
                id: opt.id,
                label: opt.label,
                description: opt.description,
                efforts: efforts,
                groupId: opt.group?.id ?? '',
                groupLabel: opt.group?.label ?? '',
              ),
            );
          }
        }
      } else if (manager != null) {
        final effortsMap = manager.cachedEffortsOf(kernel.id);
        final wildcardEfforts = effortsMap['*'] ?? const [];
        for (final opt in manager.cachedModelsOf(kernel.id)) {
          final modelEfforts = effortsMap[opt.id] ?? wildcardEfforts;
          bucket.addModel(
            OrchestratorModelOption(
              id: opt.id,
              label: opt.label,
              description: opt.description,
              efforts: [for (final e in modelEfforts) e.id],
            ),
          );
        }
      }
    }

    // 2. Enabled kernel plugins (e.g. Codex, Antigravity, custom ACP plugins).
    if (manager != null) {
      final probes = manager.cliProbes;
      for (final record in manager.enabledPlugins) {
        final probe = probes[record.id];
        final bucket = bucketFor(
          record.id,
          label: record.manifest.label,
          source: 'plugin',
          available: probe?.available ?? true,
        );
        final effortsMap = manager.cachedEffortsOf(record.id);
        final wildcardEfforts = effortsMap['*'] ?? const [];
        for (final opt in manager.cachedModelsOf(record.id)) {
          final modelEfforts = effortsMap[opt.id] ?? wildcardEfforts;
          bucket.addModel(
            OrchestratorModelOption(
              id: opt.id,
              label: opt.label,
              description: opt.description,
              efforts: [for (final e in modelEfforts) e.id],
            ),
          );
        }
      }
    }

    // 3. Enabled custom/OAuth model providers (Settings → Models).
    for (final provider in providers.enabled) {
      final targetId = switch (provider.protocol) {
        ProviderProtocol.codex => 'codex',
        ProviderProtocol.antigravity => 'antigravity',
        _ => 'claude-code',
      };
      final bucket = bucketFor(
        targetId,
        label: targetId == 'claude-code'
            ? 'Claude Code'
            : (provider.name.trim().isEmpty
                  ? defaultOrchestratorAgentLabel(targetId)
                  : provider.name),
        source: targetId == 'claude-code' ? 'builtin' : 'provider',
      );
      for (final model in provider.models) {
        if (!model.enabled || model.kind != ModelKind.chat) continue;
        if (targetId == 'claude-code' &&
            bucket.hasModel(modelRef(provider.id, model.id))) {
          continue;
        }
        bucket.addModel(
          OrchestratorModelOption(
            id: model.id,
            label: provider.labelOf(model),
            description: provider.name,
            efforts: model.effortLevels,
            groupId: targetId == 'claude-code' ? provider.id : '',
            groupLabel: targetId == 'claude-code' ? provider.name : '',
          ),
        );
      }
    }

    // Ensure Claude Code is always listed even before a live session opens.
    final claude = bucketFor(
      'claude-code',
      label: 'Claude Code',
      source: 'builtin',
    );
    if (claude.models.isEmpty) {
      claude
        ..addModel(
          const OrchestratorModelOption(
            id: 'claude-opus-4-6',
            label: 'claude-opus-4-6',
          ),
        )
        ..addModel(
          const OrchestratorModelOption(
            id: 'claude-sonnet-4-6',
            label: 'claude-sonnet-4-6',
          ),
        );
    }

    // Provide default models for known plugins if their model cache is empty.
    for (final entry in byId.values) {
      if (entry.models.isNotEmpty) continue;
      for (final fallback in _defaultModelsFor(entry.id)) {
        entry.addModel(fallback);
      }
    }

    return [
      for (final bucket in byId.values)
        OrchestratorAgentOption(
          id: bucket.id,
          label: bucket.label,
          models: List.unmodifiable(bucket.models),
          available: bucket.available,
          source: bucket.source,
        ),
    ];
  }

  static List<OrchestratorModelOption> _defaultModelsFor(String agentId) {
    return switch (agentId) {
      'codex' => const [
        OrchestratorModelOption(id: 'gpt-5.4-codex', label: 'gpt-5.4-codex'),
        OrchestratorModelOption(id: 'gpt-5.4-mini', label: 'gpt-5.4-mini'),
      ],
      'antigravity' => const [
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
      _ => const [],
    };
  }
}

class _AgentBucket {
  _AgentBucket({
    required this.id,
    required this.label,
    required this.source,
    required this.available,
  });

  final String id;
  final String label;
  final String source;
  final bool available;
  final List<OrchestratorModelOption> models = [];
  final Set<String> _seenModelIds = {};

  bool hasModel(String id) => _seenModelIds.contains(id.toLowerCase());

  void addModel(OrchestratorModelOption option) {
    if (option.id.isEmpty) return;
    if (_seenModelIds.add(option.id.toLowerCase())) {
      models.add(option);
    }
  }
}

/// Live BaoCode [OrchestratorHostDelegate] connecting [OrchestratorRuntime] to
/// real [Workspace] child sessions, kernel switching, Git worktrees, and the
/// 0-token session activity & rate-limit watchdog.
class WorkspaceOrchestratorHost
    implements OrchestratorHostDelegate, OrchestratorDesignSessionHost {
  WorkspaceOrchestratorHost({
    required this.workspace,
    this.coordinatorSessionId,
    this.cwd,
    this.pluginManager,
    this.modelProviders,
  });

  final Workspace workspace;
  final String? coordinatorSessionId;
  final String? cwd;
  final KernelPluginManager? pluginManager;
  final ModelProviders? modelProviders;

  OrchestratorRuntime? _runtime;
  final Map<String, ChatSession> _memberSessions = {};
  final Map<String, String> _boundWorkerSessionIds = {};
  final Map<String, VoidCallback> _sessionListeners = {};
  final Map<String, int> _seenItemCounts = {};
  final Set<String> _handledRateLimits = {};
  final Map<
    String,
    List<({String from, String message, bool isUserDirect, String? extraNote})>
  >
  _pendingMemberDispatches = {};
  final List<({String from, String message})> _pendingCoordinatorDispatches =
      [];
  AgentThread? _coordinatorBoundThread;
  VoidCallback? _coordinatorSessionListener;
  final Map<ChatSession, VoidCallback> _designSessionListeners = {};

  /// Interactive prompt tools stripped from unattended orchestrator sessions
  /// (Design Studio and background workers have no [InteractionPanel]).
  static const List<String> _unattendedDisallowedTools = [
    'AskUserQuestion',
    'EnterPlanMode',
    'ExitPlanMode',
  ];

  /// Pattern matching rate-limit / quota / capacity error notices emitted by
  /// Claude Code, Codex, Antigravity, or custom providers.
  static final RegExp rateLimitPattern = RegExp(
    r'(?:429|rate[\s_-]?limit|quota|usage\s+limit|limit\s+reached|'
    r'too\s+many\s+requests|overloaded|capacity|insufficient_quota|限流)',
    caseSensitive: false,
  );

  static bool _canDeliverNow(ChatSession session) =>
      !session.loadingHistory &&
      session.pendingInteraction == null &&
      !session.canStartPlan &&
      session.canSend;

  @override
  void attachRuntime(OrchestratorRuntime runtime) {
    _runtime = runtime;
  }

  @override
  void detachRuntime() {
    for (final MapEntry(key: memberId, value: session)
        in _memberSessions.entries) {
      final listener = _sessionListeners.remove(memberId);
      if (listener != null) session.removeListener(listener);
      if (session.isStreaming) session.stop();
      session.dispose();
    }
    if (_coordinatorBoundThread case final coord? when coord.isOpen) {
      if (_coordinatorSessionListener case final listener?) {
        coord.session.removeListener(listener);
      }
    }
    for (final MapEntry(key: designSession, value: listener)
        in _designSessionListeners.entries) {
      designSession.removeListener(listener);
      if (designSession.isStreaming) designSession.stop();
      designSession.dispose();
    }
    _designSessionListeners.clear();
    _coordinatorBoundThread = null;
    _coordinatorSessionListener = null;
    _sessionListeners.clear();
    _memberSessions.clear();
    _boundWorkerSessionIds.clear();
    _seenItemCounts.clear();
    _handledRateLimits.clear();
    _pendingMemberDispatches.clear();
    _pendingCoordinatorDispatches.clear();
    _runtime = null;
  }

  @override
  ChatSession? createDesignSession({String? cwd}) {
    final project = _resolveProject();
    if (project == null) return null;
    final caller = _coordinatorThread();
    final callerSession = caller?.isOpen == true ? caller!.session : null;
    final session = workspace.openOrchestratorWorkerSession(
      project,
      kernel: callerSession?.kernel,
      cwd: (cwd != null && cwd.trim().isNotEmpty) ? cwd : project.path,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
    );
    if (callerSession != null) {
      final modelId = callerSession.models?.selected.id ?? '';
      if (modelId.isNotEmpty) _selectModelIfPresent(session, modelId);
      final effortId = callerSession.selected(KernelChoiceKind.effort) ?? '';
      if (effortId.isNotEmpty) {
        _selectEffortIfPresent(session, modelId, effortId);
      }
    }
    // Design Studio runs completely unattended without an InteractionPanel:
    // always pick full-access permissions so tool calls never pause for approval.
    final permChoice = session.permissions;
    if (permChoice != null) {
      final unattended =
          permChoice.options
              .where((o) => o.id == 'bypassPermissions')
              .firstOrNull ??
          permChoice.options
              .where(
                (o) =>
                    o.id.toLowerCase().contains('bypass') ||
                    o.id.toLowerCase().contains('full'),
              )
              .firstOrNull;
      if (unattended != null) permChoice.onSelected(unattended);
    }
    String? boundId;
    String? lastAutoAnsweredId;
    void syncDesignSession() {
      if (session.isDisposed) return;
      final pending = session.pendingInteraction;
      if (pending != null && pending.id != lastAutoAnsweredId) {
        lastAutoAnsweredId = pending.id;
        final requestId = pending.id;
        scheduleMicrotask(() {
          if (session.isDisposed ||
              session.pendingInteraction?.id != requestId) {
            return;
          }
          switch (pending) {
            case QuestionRequest():
              session.answer(const QuestionAnswer([], skipped: true));
            case ApprovalRequest():
              session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
          }
        });
      }
      final sid = session.sessionId;
      final runtime = _runtime;
      if (runtime == null || sid == null || sid.isEmpty || sid == boundId) {
        return;
      }
      boundId = sid;
      workspace.markOrchestratorWorkerSession(sid);
      OrchestratorRuntimeRegistry.bindWorkerSession(runtime, sid);
    }

    session.addListener(syncDesignSession);
    _designSessionListeners[session] = syncDesignSession;
    syncDesignSession();
    return session;
  }

  @override
  void disposeDesignSession(Object session) {
    if (session is! ChatSession) return;
    final listener = _designSessionListeners.remove(session);
    if (listener != null) session.removeListener(listener);
    if (session.isStreaming) session.stop();
    session.dispose();
  }

  @override
  ChatSession? sessionForMember(String memberId) => _memberSessions[memberId];

  @override
  ChatSession? ensureMemberSession(OrchestratorMemberState member) =>
      _ensureMemberSession(member, allowFreshFallback: false)?.session;

  static bool _isResumableThreadId(String? threadId) {
    final id = threadId?.trim() ?? '';
    if (id.isEmpty) return false;
    return !id.startsWith('orch-worker-') &&
        !id.startsWith('detached-') &&
        !id.startsWith('sim-');
  }

  ({ChatSession session, bool revivedFresh})? _ensureMemberSession(
    OrchestratorMemberState member, {
    required bool allowFreshFallback,
  }) {
    if (_memberSessions[member.id] case final existing?) {
      if (_sessionListeners[member.id] == null) {
        _bindMemberWatchdog(
          member.id,
          existing,
          worktreePath: member.worktreePath,
        );
      }
      return (session: existing, revivedFresh: false);
    }
    final project = _resolveProject();
    if (project == null) return null;
    final workerCwd =
        (member.worktreePath != null && member.worktreePath!.trim().isNotEmpty)
        ? member.worktreePath!.trim()
        : project.path;
    final caller = _coordinatorThread();

    if (_isResumableThreadId(member.threadId)) {
      final tid = member.threadId!.trim();
      final session = workspace.openOrchestratorWorkerSession(
        project,
        kernel: _findKernel(member.agentId),
        cwd: workerCwd,
        resume: SessionRecord(
          id: tid,
          title: member.name,
          updatedAt: DateTime.now(),
          cwd: workerCwd,
        ),
        approvesAll: member.permission != OrchestratorRolePermission.readOnly,
        noQuestions: true,
        disallowedTools: _unattendedDisallowedTools,
      );
      _selectModelIfPresent(session, member.model);
      _selectEffortIfPresent(session, member.model, member.effort);
      _selectPermissionForRole(session, member.permission, caller);
      _bindMemberWatchdog(
        member.id,
        session,
        worktreePath: member.worktreePath,
      );
      return (session: session, revivedFresh: false);
    }

    if (!allowFreshFallback) return null;

    // Fallback for pre-fix legacy snapshots whose persisted threadId was a
    // placeholder (e.g. `orch-worker-left`): open a fresh session under the
    // exact same member id and seed it with its original brief + recent board.
    final session = workspace.openOrchestratorWorkerSession(
      project,
      kernel: _findKernel(member.agentId),
      cwd: workerCwd,
      approvesAll: member.permission != OrchestratorRolePermission.readOnly,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
    );
    _selectModelIfPresent(session, member.model);
    _selectEffortIfPresent(session, member.model, member.effort);
    _selectPermissionForRole(session, member.permission, caller);
    _bindMemberWatchdog(member.id, session, worktreePath: member.worktreePath);
    return (session: session, revivedFresh: true);
  }

  String _reviveMemberContextNote(OrchestratorMemberState member) {
    final runtime = _runtime;
    final recentPosts = runtime == null
        ? const <OrchestratorBoardPost>[]
        : runtime.board.reversed.take(8).toList().reversed.toList();
    final buf = StringBuffer()
      ..write(
        '<system-reminder>$orchestratorInternalSessionMarker'
        'You are "${member.name}" (${member.role}) in a '
        'BaoCode cross-agent orchestration team, continuing after a session '
        'restart. Permission: ${member.permission.id}. ',
      );
    if (member.filesOwned.isNotEmpty) {
      buf.write(
        'Owned files: ${member.filesOwned.join(', ')}. '
        'Do NOT edit files outside your owned scope. ',
      );
    }
    if (member.brief.trim().isNotEmpty) {
      buf
        ..writeln()
        ..writeln('Original assignment:')
        ..writeln(member.brief.trim());
    }
    if (recentPosts.isNotEmpty && runtime != null) {
      buf
        ..writeln()
        ..writeln('Recent orchestration board posts:')
        ..writeln(runtime.formatBoardPosts(recentPosts));
    }
    buf.write(
      'Continue directly without repeating completed work and reply via '
      'mcp__baocode__orchestrator_post (align, reply, handoff, review_reject, '
      'review_pass, blocker). After posting or while waiting for a teammate, '
      'end your turn immediately — NEVER poll with sleep or simulate/fabricate '
      'teammate replies or user interventions in your output.</system-reminder>',
    );
    return buf.toString();
  }

  @override
  List<OrchestratorAgentOption> listAvailableAgents() =>
      OrchestratorAgentCatalog.discover(
        workspace: workspace,
        pluginManager: pluginManager,
        modelProviders: modelProviders,
      );

  Project? _resolveProject() {
    final caller = _coordinatorThread();
    if (caller != null) return caller.project;
    if (cwd != null && cwd!.trim().isNotEmpty) {
      return workspace.projectAt(cwd!);
    }
    return workspace.current?.project;
  }

  AgentThread? _coordinatorThread() {
    final liveSessionId = _runtime?.sessionId;
    final targetId = (liveSessionId != null && liveSessionId.isNotEmpty)
        ? liveSessionId
        : coordinatorSessionId;
    if (targetId != null && targetId.isNotEmpty) {
      if (SessionTools.threadOf(workspace, targetId) case final thread?) {
        return thread;
      }
    }
    if (cwd != null && cwd!.trim().isNotEmpty) {
      final current = workspace.current;
      if (current != null && current.project.path == cwd && !current.archived) {
        return current;
      }
      for (final thread in workspace.threads) {
        if (thread.project.path == cwd && !thread.archived) return thread;
      }
    }
    return workspace.current;
  }

  IdeGitService? _gitForProject(Project project) {
    if (workspace.multiRootAt(project.path) != null) return null;
    final host = ProjectHost.of(project.path);
    return switch (host) {
      final SshHost ssh => remoteGitService(ssh, project.root),
      _ => IdeGitService(project.root),
    };
  }

  KernelDescriptor? _findKernel(String agentId) {
    final canonical = canonicalOrchestratorAgentId(agentId);
    for (final kernel in workspace.kernels) {
      if (canonicalOrchestratorAgentId(kernel.id) == canonical ||
          kernel.id.toLowerCase() == agentId.toLowerCase()) {
        return kernel;
      }
    }
    final manager = pluginManager ?? KernelPluginManager.current;
    if (manager?.findByKernelId(agentId) case final plugin?) {
      for (final kernel in workspace.kernels) {
        if (kernel.id == plugin.id) return kernel;
      }
    }
    return null;
  }

  void _selectModelIfPresent(ChatSession session, String model) {
    final choice = session.models;
    if (choice == null || model.trim().isEmpty) return;
    final wanted = model.trim().toLowerCase();
    final match =
        choice.options.where((o) => o.id.toLowerCase() == wanted).firstOrNull ??
        choice.options
            .where((o) => o.label.toLowerCase() == wanted)
            .firstOrNull ??
        choice.options
            .where((o) => parseModelRef(o.id)?.model.toLowerCase() == wanted)
            .firstOrNull;
    if (match != null && choice.selected.id != match.id) {
      choice.onSelected(match);
    }
  }

  void _selectEffortIfPresent(
    ChatSession session,
    String model,
    String effort,
  ) {
    final wanted = effort.trim().toLowerCase();
    if (wanted.isEmpty) return;
    final modelId = session.models?.selected.id ?? model.trim();
    if (modelId.isEmpty) return;
    final setting = session
        .modelSettings(modelId)
        .where((s) => s.kind == KernelChoiceKind.effort)
        .firstOrNull;
    if (setting == null) return;
    final match =
        setting.options
            .where((o) => o.id.toLowerCase() == wanted)
            .firstOrNull ??
        setting.options
            .where((o) => o.label.toLowerCase() == wanted)
            .firstOrNull;
    if (match != null && setting.selected?.id != match.id) {
      setting.onSelected(match);
    }
  }

  void _selectPermissionForRole(
    ChatSession session,
    OrchestratorRolePermission permission,
    AgentThread? caller,
  ) {
    final choice = session.permissions;
    if (choice == null) return;
    if (permission == OrchestratorRolePermission.readOnly) {
      final readOnlyOpt = choice.options
          .where(
            (o) =>
                o.id.toLowerCase().contains('plan') ||
                o.id.toLowerCase().contains('read'),
          )
          .firstOrNull;
      if (readOnlyOpt != null) {
        choice.onSelected(readOnlyOpt);
        return;
      }
    }
    if (caller?.session.selected(KernelChoiceKind.permission)
        case final permId?) {
      final opt = choice.options.where((o) => o.id == permId).firstOrNull;
      if (opt != null) choice.onSelected(opt);
    }
  }

  @override
  Future<OrchestratorSpawnResult> spawnWorker({
    required OrchestratorMemberState member,
    required String brief,
    required bool isolateBranch,
  }) async {
    final project = _resolveProject();
    if (project == null) {
      return OrchestratorSpawnResult(
        threadId: 'detached-${member.id}',
        worktreeBranch: isolateBranch ? 'orch/${member.id}' : null,
      );
    }

    String? worktreePath;
    String? worktreeBranch;
    if (isolateBranch) {
      final git = _gitForProject(project);
      if (git != null) {
        try {
          final repoRoot = await git.repositoryRoot();
          if (repoRoot != null) {
            final branch = ideSanitizeBranchName('orch/${member.id}');
            final host = ProjectHost.of(project.path);
            final worktrees = await git.worktrees();
            final main =
                worktrees.where((w) => w.main).firstOrNull?.path ??
                project.root;
            final path = ideNewWorktreePath(
              main,
              branch,
              taken: [for (final w in worktrees) w.path],
              paths: host.paths,
            );
            await git.addWorktree(path, newBranch: branch);
            worktreePath = path;
            worktreeBranch = branch;
          }
        } on Object catch (error) {
          debugPrint('Orchestrator worktree skipped for ${member.id}: $error');
        }
      }
    }

    final caller = _coordinatorThread();
    final session = workspace.openOrchestratorWorkerSession(
      project,
      kernel: _findKernel(member.agentId),
      cwd: worktreePath ?? project.path,
      approvesAll: member.permission != OrchestratorRolePermission.readOnly,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
    );

    _selectModelIfPresent(session, member.model);
    _selectEffortIfPresent(session, member.model, member.effort);
    _selectPermissionForRole(session, member.permission, caller);

    _bindMemberWatchdog(member.id, session, worktreePath: worktreePath);

    final prompt = _composeWorkerPrompt(
      member: member,
      brief: brief,
      worktreePath: worktreePath,
      worktreeBranch: worktreeBranch,
    );
    session.send(
      ComposerMessage(text: prompt),
      notes: [
        '<system-reminder>$orchestratorInternalSessionMarker'
            'You are "${member.name}" (${member.role}) in a '
            'BaoCode cross-agent orchestration team. '
            'Permission: ${member.permission.id}. '
            '${member.filesOwned.isNotEmpty ? 'Owned files: ${member.filesOwned.join(', ')}. Do NOT edit files outside your owned scope. ' : ''}'
            'Use mcp__baocode__orchestrator_post to coordinate with peers '
            '(align, reply, handoff, review_reject, review_pass, blocker) '
            'without filler pleasantries (only the coordinator closes the run '
            'with kind="done"). Always deliver your substantive result via '
            'mcp__baocode__orchestrator_post (to the target peer or "指挥官") '
            'and end your turn immediately — if you need a teammate post that '
            'has not arrived yet, end your turn and wait for automatic wakeup. '
            'NEVER run sleep/polling loops and NEVER simulate or fabricate '
            'teammate replies or user interventions in your output.'
            '</system-reminder>',
      ],
    );

    final resolvedId = session.sessionId ?? 'orch-worker-${member.id}';
    if (session.sessionId case final sid? when sid.isNotEmpty) {
      workspace.markOrchestratorWorkerSession(sid);
    }

    return OrchestratorSpawnResult(
      threadId: resolvedId,
      worktreePath: worktreePath,
      worktreeBranch: worktreeBranch,
    );
  }

  String _composeWorkerPrompt({
    required OrchestratorMemberState member,
    required String brief,
    String? worktreePath,
    String? worktreeBranch,
  }) {
    final buf = StringBuffer();
    if (worktreePath != null) {
      buf
        ..writeln(
          'Work in $worktreePath (branch $worktreeBranch, isolated worktree for this role): '
          'read/edit files and run commands there.',
        )
        ..writeln();
    }
    if (member.filesOwned.isNotEmpty) {
      buf
        ..writeln('Files owned: ${member.filesOwned.join(', ')}')
        ..writeln();
    }
    buf.write(brief.trim());
    return buf.toString();
  }

  void _syncWorkerSessionBinding(
    String memberId,
    ChatSession session, {
    String? worktreePath,
  }) {
    final sid = session.sessionId;
    if (sid == null || sid.isEmpty) return;
    final runtime = _runtime;
    if (_boundWorkerSessionIds[memberId] == sid) {
      if (runtime != null &&
          runtime.memberByIdOrName(memberId)?.threadId != sid) {
        runtime.bindMemberThreadId(memberId, sid);
      }
      return;
    }
    _boundWorkerSessionIds[memberId] = sid;
    workspace.markOrchestratorWorkerSession(sid);
    if (runtime != null) {
      OrchestratorRuntimeRegistry.bindWorkerSession(
        runtime,
        sid,
        memberId: memberId,
        worktreePath:
            worktreePath ?? runtime.memberByIdOrName(memberId)?.worktreePath,
      );
      runtime.bindMemberThreadId(memberId, sid);
    }
  }

  void _bindMemberWatchdog(
    String memberId,
    ChatSession session, {
    String? worktreePath,
  }) {
    final oldSession = _memberSessions[memberId];
    final oldListener = _sessionListeners.remove(memberId);
    if (oldSession != null && !identical(oldSession, session)) {
      if (oldListener != null) oldSession.removeListener(oldListener);
      if (oldSession.isStreaming) oldSession.stop();
      oldSession.dispose();
    } else if (oldSession != null && oldListener != null) {
      oldSession.removeListener(oldListener);
    }
    _memberSessions[memberId] = session;
    _seenItemCounts[memberId] = session.itemCount;
    _handledRateLimits.remove(memberId);
    _syncWorkerSessionBinding(memberId, session, worktreePath: worktreePath);

    void listener() => _inspectMemberSession(memberId, session);
    _sessionListeners[memberId] = listener;
    session.addListener(listener);
  }

  void _inspectMemberSession(String memberId, ChatSession session) {
    final runtime = _runtime;
    if (runtime == null) return;
    if (session.pendingInteraction case final QuestionRequest question) {
      final requestId = question.id;
      scheduleMicrotask(() {
        if (!session.isDisposed &&
            session.pendingInteraction?.id == requestId) {
          session.answer(const QuestionAnswer([], skipped: true));
        }
      });
    }
    _syncWorkerSessionBinding(memberId, session);
    final seen = _seenItemCounts[memberId] ?? 0;
    final count = session.itemCount;
    final editedCount = session.fileChanges.length;

    for (var i = seen; i < count; i++) {
      final item = session.itemAt(i);
      if (item case final ToolCallItem call) {
        final kind = switch (call.kind) {
          ToolKind.read || ToolKind.grep || ToolKind.listDir => 'read',
          ToolKind.edit => 'edit',
          ToolKind.command => 'run',
          _ => 'tool',
        };
        final detail = call.path?.isNotEmpty == true
            ? call.path!
            : (call.target.isNotEmpty ? call.target : (call.label ?? kind));
        runtime.updateMemberActivity(
          memberId,
          status: OrchestratorMemberStatus.working,
          currentActivity: '$kind: $detail',
          editedFilesCount: editedCount,
          hasUnmergedCommits: editedCount > 0 ? true : null,
          trace: OrchestratorTraceEntry(
            kind: kind,
            detail: detail,
            timestamp: DateTime.now(),
          ),
        );
      } else if (item case NoticeItem(kind: NoticeKind.error, :final text)) {
        if (rateLimitPattern.hasMatch(text) &&
            _handledRateLimits.add(memberId)) {
          final diffSummary = session.fileChanges.isEmpty
              ? null
              : session.fileChanges
                    .map((c) => '${c.path} (+${c.added} -${c.removed})')
                    .join('\n');
          unawaited(
            runtime.handleMemberRateLimit(
              memberId,
              reason: text.split('\n').first.trim(),
              currentDiffSummary: diffSummary,
            ),
          );
        }
      }
    }
    _seenItemCounts[memberId] = count;
    if (_pendingMemberDispatches[memberId]?.isNotEmpty ?? false) {
      scheduleMicrotask(() => _flushMemberQueue(memberId, session));
    }
  }

  void _sendToMemberSession(
    ChatSession session,
    String targetName,
    ({String from, String message, bool isUserDirect, String? extraNote})
    payload,
  ) {
    session.send(
      ComposerMessage(
        text: payload.isUserDirect
            ? payload.message
            : _formatAgentMessage(payload.from, payload.message),
      ),
      now: true,
      notes: [
        if (payload.extraNote != null) payload.extraNote!,
        if (payload.isUserDirect)
          '<system-reminder>Authoritative direct message from the user to you '
              '("$targetName") inside the active orchestration team. '
              'Act on it directly, report via mcp__baocode__orchestrator_post '
              'when relevant, and end your turn without fabricating teammate '
              'replies.</system-reminder>'
        else
          '<system-reminder>Structured message routed from teammate '
              '"${payload.from}" via the BaoCode orchestrator board. Reply '
              'directly with mcp__baocode__orchestrator_post and end your turn '
              'to wait — NEVER poll with sleep or simulate teammate replies or '
              'user interventions in your output.</system-reminder>',
      ],
    );
  }

  void _flushMemberQueue(String memberId, ChatSession session) {
    final queue = _pendingMemberDispatches[memberId];
    if (queue == null || queue.isEmpty) return;
    if (!identical(_memberSessions[memberId], session)) {
      _pendingMemberDispatches.remove(memberId);
      return;
    }
    final targetName = _runtime?.memberByIdOrName(memberId)?.name ?? memberId;
    while (queue.isNotEmpty && _canDeliverNow(session)) {
      final next = queue.removeAt(0);
      _sendToMemberSession(session, targetName, next);
    }
    if (queue.isEmpty) {
      _pendingMemberDispatches.remove(memberId);
    }
  }

  void _ensureCoordinatorListener(AgentThread coordinator) {
    if (identical(_coordinatorBoundThread, coordinator) &&
        _coordinatorSessionListener != null) {
      return;
    }
    if (_coordinatorBoundThread case final old? when old.isOpen) {
      if (_coordinatorSessionListener case final listener?) {
        old.session.removeListener(listener);
      }
    }
    _coordinatorBoundThread = coordinator;
    void listener() {
      if (_pendingCoordinatorDispatches.isNotEmpty) {
        scheduleMicrotask(_flushCoordinatorQueue);
      }
    }

    _coordinatorSessionListener = listener;
    coordinator.session.addListener(listener);
  }

  void _sendToCoordinatorSession(
    ChatSession session,
    ({String from, String message}) payload,
  ) {
    final isHumanIntervention = payload.from == '人工介入';
    session.send(
      ComposerMessage(
        text: _formatCoordinatorWake(payload.from, payload.message),
      ),
      now: true,
      notes: [
        if (isHumanIntervention)
          '<system-reminder>Authoritative user intervention entered directly '
              'inside a teammate conversation. Align ongoing coordination and '
              'acceptance criteria to this latest user instruction. Do NOT '
              'fabricate additional teammate replies; wait for real posts '
              'before closing the run.</system-reminder>'
        else
          '<system-reminder>Orchestrator board update routed from '
              '"${payload.from}". Inspect and advance the workflow: if another '
              'role (e.g. a verify/review role) is still working or needs to '
              'respond, spawn or message them via '
              'mcp__baocode__orchestrator_spawn / orchestrator_post and end '
              'your turn immediately to wait (NEVER simulate or fabricate '
              'teammate replies or user interventions in your output); only '
              'once all required stages have genuinely posted their results '
              'and passed review, present the synthesized final answer to the '
              'user and close the run with '
              'mcp__baocode__orchestrator_post(kind: "done", to: "all").'
              '</system-reminder>',
      ],
    );
  }

  void _flushCoordinatorQueue() {
    if (_pendingCoordinatorDispatches.isEmpty) return;
    final coordinator = _coordinatorBoundThread ?? _coordinatorThread();
    if (coordinator == null || coordinator.archived) {
      _pendingCoordinatorDispatches.clear();
      return;
    }
    if (!coordinator.isOpen) return;
    final session = coordinator.session;
    while (_pendingCoordinatorDispatches.isNotEmpty &&
        _canDeliverNow(session)) {
      final next = _pendingCoordinatorDispatches.removeAt(0);
      _sendToCoordinatorSession(session, next);
    }
  }

  @override
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  }) async {
    final ensured = _ensureMemberSession(
      targetMember,
      allowFreshFallback: true,
    );
    if (ensured == null) return;
    final session = ensured.session;
    final payload = (
      from: from,
      message: message,
      isUserDirect: isUserDirect,
      extraNote: ensured.revivedFresh
          ? _reviveMemberContextNote(targetMember)
          : null,
    );
    final pending = _pendingMemberDispatches[targetMember.id];
    if ((pending == null || pending.isEmpty) && _canDeliverNow(session)) {
      _sendToMemberSession(session, targetMember.name, payload);
      return;
    }
    (_pendingMemberDispatches[targetMember.id] ??= []).add(payload);
    if (_canDeliverNow(session)) {
      scheduleMicrotask(() => _flushMemberQueue(targetMember.id, session));
    }
  }

  @override
  Future<void> dispatchToCoordinator({
    required String from,
    required String message,
  }) async {
    final coordinator = _coordinatorThread();
    if (coordinator == null || coordinator.archived) return;
    final payload = (from: from, message: message);
    if (_pendingCoordinatorDispatches.isEmpty &&
        _canDeliverNow(coordinator.session)) {
      _sendToCoordinatorSession(coordinator.session, payload);
      return;
    }
    _pendingCoordinatorDispatches.add(payload);
    _ensureCoordinatorListener(coordinator);
    if (_canDeliverNow(coordinator.session)) {
      scheduleMicrotask(_flushCoordinatorQueue);
    }
  }

  @override
  Future<String?> handoverMember({
    required OrchestratorMemberState member,
    required String newAgentId,
    required String newAgentLabel,
    required String newModel,
    required String handoverBrief,
  }) async {
    _pendingMemberDispatches.remove(member.id);
    _boundWorkerSessionIds.remove(member.id);
    final project = _resolveProject();
    if (project == null) return 'detached-${member.id}-$newModel';

    final caller = _coordinatorThread();
    final session = workspace.openOrchestratorWorkerSession(
      project,
      kernel: _findKernel(newAgentId),
      cwd: member.worktreePath ?? project.path,
      approvesAll: member.permission != OrchestratorRolePermission.readOnly,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
    );
    _selectModelIfPresent(session, newModel);
    _selectPermissionForRole(session, member.permission, caller);
    _bindMemberWatchdog(member.id, session, worktreePath: member.worktreePath);

    session.send(
      ComposerMessage(text: handoverBrief),
      notes: [
        '<system-reminder>$orchestratorInternalSessionMarker'
            'Seamless auto-heal handover for role "${member.name}". '
            'Continue directly in the existing branch/worktree without '
            'redoing completed work, post updates via '
            'mcp__baocode__orchestrator_post, and end your turn to wait — '
            'NEVER poll with sleep or simulate teammate replies or user '
            'interventions in your output.</system-reminder>',
      ],
    );
    return session.sessionId ?? 'orch-worker-${member.id}-$newModel';
  }

  @override
  Future<int> unmergedCommitCount(OrchestratorMemberState member) async {
    final project = _resolveProject();
    final branch = member.worktreeBranch;
    if (project == null || branch == null || branch.isEmpty) {
      return member.hasUnmergedCommits ? 1 : 0;
    }
    final git = _gitForProject(project);
    if (git == null) return member.hasUnmergedCommits ? 1 : 0;
    try {
      final cmp = await git.compareWithHead(branch);
      if (cmp.ahead > 0) return cmp.ahead;
      if (member.worktreePath != null) {
        final wtGit = IdeGitService(member.worktreePath!);
        final status = await wtGit.status();
        if (status != null && status.resources.isNotEmpty) return 1;
      }
      return 0;
    } on Object {
      return member.hasUnmergedCommits ? 1 : 0;
    }
  }

  @override
  Future<String> mergeMemberWorktree(OrchestratorMemberState member) async {
    final project = _resolveProject();
    final branch = member.worktreeBranch;
    if (project == null || branch == null || branch.isEmpty) {
      return 'No isolated worktree branch to merge for ${member.name}.';
    }
    final git = _gitForProject(project);
    if (git == null) {
      return 'Git unavailable for ${project.name}; skipped merge of $branch.';
    }
    await git.merge(branch);
    return 'Merged branch $branch into current branch.';
  }

  @override
  Future<void> stopMember(
    OrchestratorMemberState member, {
    bool force = false,
  }) async {
    final session = _memberSessions.remove(member.id);
    final listener = _sessionListeners.remove(member.id);
    if (session != null) {
      if (listener != null) session.removeListener(listener);
      for (final (turnId, _) in List.of(session.queued)) {
        unawaited(session.cancelQueued(turnId));
      }
      if (session.isStreaming) session.stop();
      session.dispose();
    }
    _boundWorkerSessionIds.remove(member.id);
    _seenItemCounts.remove(member.id);
    _handledRateLimits.remove(member.id);
    _pendingMemberDispatches.remove(member.id);
  }

  @override
  void stopAllMembers() {
    _pendingMemberDispatches.clear();
    _pendingCoordinatorDispatches.clear();
    for (final session in List.of(_memberSessions.values)) {
      for (final (turnId, _) in List.of(session.queued)) {
        unawaited(session.cancelQueued(turnId));
      }
      session.stop();
    }
  }

  static String _formatAgentMessage(String from, String text) =>
      '<agent-message from="${from.replaceAll('"', "'")}">$text</agent-message>';

  static String _formatCoordinatorWake(String from, String text) =>
      '<agent-message from="${from.replaceAll('"', "'")}" '
      'session="$orchestratorInternalSessionTag">$text</agent-message>';
}
