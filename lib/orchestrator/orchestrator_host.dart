import 'dart:async';

import 'package:flutter/foundation.dart';

import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../ide/git/git_checkout.dart' show ideSanitizeBranchName;
import '../ide/git/git_service.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind, KernelDescriptor;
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
          label: label.trim().isEmpty ? defaultOrchestratorAgentLabel(id) : label,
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
        final currentModels = workspace?.current?.session.models?.options;
        if (currentModels != null) {
          for (final opt in currentModels) {
            bucket.addModel(
              OrchestratorModelOption(
                id: opt.id,
                label: opt.label,
                description: opt.description,
              ),
            );
          }
        }
      } else if (manager != null) {
        for (final opt in manager.cachedModelsOf(kernel.id)) {
          bucket.addModel(
            OrchestratorModelOption(
              id: opt.id,
              label: opt.label,
              description: opt.description,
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
        for (final opt in manager.cachedModelsOf(record.id)) {
          bucket.addModel(
            OrchestratorModelOption(
              id: opt.id,
              label: opt.label,
              description: opt.description,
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
        bucket.addModel(
          OrchestratorModelOption(
            id: model.id,
            label: model.displayName,
            description: provider.name,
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
class WorkspaceOrchestratorHost implements OrchestratorHostDelegate {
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
  final Map<String, AgentThread> _memberThreads = {};
  final Map<String, VoidCallback> _sessionListeners = {};
  final Map<String, int> _seenItemCounts = {};
  final Set<String> _handledRateLimits = {};
  final Map<String, List<({String from, String message, bool isUserDirect})>>
  _pendingMemberDispatches = {};
  final List<({String from, String message})> _pendingCoordinatorDispatches = [];
  AgentThread? _coordinatorBoundThread;
  VoidCallback? _coordinatorSessionListener;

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
    for (final MapEntry(key: memberId, value: listener)
        in _sessionListeners.entries) {
      final thread = _memberThreads[memberId];
      if (thread != null && thread.isOpen) {
        thread.session.removeListener(listener);
      }
    }
    if (_coordinatorBoundThread case final coord? when coord.isOpen) {
      if (_coordinatorSessionListener case final listener?) {
        coord.session.removeListener(listener);
      }
    }
    _coordinatorBoundThread = null;
    _coordinatorSessionListener = null;
    _sessionListeners.clear();
    _memberThreads.clear();
    _seenItemCounts.clear();
    _handledRateLimits.clear();
    _pendingMemberDispatches.clear();
    _pendingCoordinatorDispatches.clear();
    _runtime = null;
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
    if (coordinatorSessionId != null && coordinatorSessionId!.isNotEmpty) {
      if (SessionTools.threadOf(workspace, coordinatorSessionId!)
          case final thread?) {
        return thread;
      }
    }
    if (cwd != null && cwd!.trim().isNotEmpty) {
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
        choice.options
            .where((o) => o.id.toLowerCase() == wanted)
            .firstOrNull ??
        choice.options
            .where((o) => o.label.toLowerCase() == wanted)
            .firstOrNull;
    if (match != null && choice.selected.id != match.id) {
      choice.onSelected(match);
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
    final thread = workspace.startAgent(project);
    final session = thread.session;

    if (_findKernel(member.agentId) case final descriptor?) {
      session.setKernel(descriptor);
    }
    _selectModelIfPresent(session, member.model);
    _selectPermissionForRole(session, member.permission, caller);
    if (caller != null && !workspace.isAppFolder(caller.project.path)) {
      workspace.attachChild(thread, caller);
    }
    workspace.rename(thread, '${member.name} · ${member.role}');

    _bindMemberWatchdog(member.id, thread);

    final prompt = _composeWorkerPrompt(
      member: member,
      brief: brief,
      worktreePath: worktreePath,
      worktreeBranch: worktreeBranch,
    );
    session.send(
      ComposerMessage(text: prompt),
      notes: [
        '<system-reminder>You are "${member.name}" (${member.role}) in a '
            'BaoCode cross-agent orchestration team. '
            'Permission: ${member.permission.id}. '
            '${member.filesOwned.isNotEmpty ? 'Owned files: ${member.filesOwned.join(', ')}. Do NOT edit files outside your owned scope. ' : ''}'
            'Use mcp__baocode__orchestrator_post to coordinate with peers '
            '(align, reply, handoff, review_reject, review_pass, blocker, done) '
            'without filler pleasantries.</system-reminder>',
      ],
    );

    return OrchestratorSpawnResult(
      threadId: SessionTools.idOf(thread),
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

  void _bindMemberWatchdog(String memberId, AgentThread thread) {
    final oldThread = _memberThreads[memberId];
    final oldListener = _sessionListeners.remove(memberId);
    if (oldThread != null && oldListener != null && oldThread.isOpen) {
      oldThread.session.removeListener(oldListener);
    }
    _memberThreads[memberId] = thread;
    _seenItemCounts[memberId] = thread.session.itemCount;
    _handledRateLimits.remove(memberId);

    void listener() => _inspectMemberSession(memberId, thread);
    _sessionListeners[memberId] = listener;
    thread.session.addListener(listener);
  }

  void _inspectMemberSession(String memberId, AgentThread thread) {
    final runtime = _runtime;
    if (runtime == null || !thread.isOpen) return;
    final session = thread.session;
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
      scheduleMicrotask(() => _flushMemberQueue(memberId, thread));
    }
  }

  void _sendToMemberSession(
    ChatSession session,
    String targetName,
    ({String from, String message, bool isUserDirect}) payload,
  ) {
    session.send(
      ComposerMessage(
        text: payload.isUserDirect
            ? payload.message
            : _formatAgentMessage(payload.from, payload.message),
      ),
      notes: [
        if (payload.isUserDirect)
          '<system-reminder>Direct message from the user to you '
              '("$targetName") inside the active orchestration team. '
              'Act on it directly and report via mcp__baocode__orchestrator_post '
              'when relevant.</system-reminder>'
        else
          '<system-reminder>Structured message routed from teammate '
              '"${payload.from}" via the BaoCode orchestrator board. Reply '
              'directly to them with mcp__baocode__orchestrator_post when '
              'done.</system-reminder>',
      ],
    );
  }

  void _flushMemberQueue(String memberId, AgentThread thread) {
    final queue = _pendingMemberDispatches[memberId];
    if (queue == null || queue.isEmpty) return;
    if (thread.archived || !thread.isOpen) {
      _pendingMemberDispatches.remove(memberId);
      return;
    }
    final session = thread.session;
    final targetName =
        _runtime?.memberByIdOrName(memberId)?.name ?? memberId;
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
    session.send(
      ComposerMessage(
        text: _formatAgentMessage(payload.from, payload.message),
      ),
      notes: [
        '<system-reminder>Orchestrator board update routed from '
            '"${payload.from}". Inspect and coordinate next steps without '
            'unnecessary chatter.</system-reminder>',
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
    while (_pendingCoordinatorDispatches.isNotEmpty && _canDeliverNow(session)) {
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
    final thread =
        _memberThreads[targetMember.id] ??
        (targetMember.threadId != null
            ? SessionTools.threadOf(workspace, targetMember.threadId!)
            : null);
    if (thread == null || thread.archived) return;
    if (_sessionListeners[targetMember.id] == null) {
      _bindMemberWatchdog(targetMember.id, thread);
    }
    final payload = (from: from, message: message, isUserDirect: isUserDirect);
    final pending = _pendingMemberDispatches[targetMember.id];
    if ((pending == null || pending.isEmpty) && _canDeliverNow(thread.session)) {
      _sendToMemberSession(thread.session, targetMember.name, payload);
      return;
    }
    (_pendingMemberDispatches[targetMember.id] ??= []).add(payload);
    if (_canDeliverNow(thread.session)) {
      scheduleMicrotask(() => _flushMemberQueue(targetMember.id, thread));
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
    final oldThread = _memberThreads[member.id];
    if (oldThread != null && oldThread.isOpen && oldThread.session.isStreaming) {
      oldThread.session.stop();
    }
    final project = _resolveProject();
    if (project == null) return 'detached-${member.id}-$newModel';

    final caller = _coordinatorThread();
    final thread = workspace.startAgent(project);
    final session = thread.session;
    if (_findKernel(newAgentId) case final descriptor?) {
      session.setKernel(descriptor);
    }
    _selectModelIfPresent(session, newModel);
    _selectPermissionForRole(session, member.permission, caller);
    if (caller != null && !workspace.isAppFolder(caller.project.path)) {
      workspace.attachChild(thread, caller);
    }
    workspace.rename(thread, '${member.name} · 替补 ($newModel)');
    _bindMemberWatchdog(member.id, thread);

    session.send(
      ComposerMessage(text: handoverBrief),
      notes: [
        '<system-reminder>Seamless auto-heal handover for role "${member.name}". '
            'Continue directly in the existing branch/worktree without '
            'redoing completed work, and post updates via '
            'mcp__baocode__orchestrator_post.</system-reminder>',
      ],
    );
    return SessionTools.idOf(thread);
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
    final thread = _memberThreads.remove(member.id);
    final listener = _sessionListeners.remove(member.id);
    if (thread != null && thread.isOpen) {
      if (listener != null) thread.session.removeListener(listener);
      if (thread.session.isStreaming) thread.session.stop();
    }
    _seenItemCounts.remove(member.id);
    _handledRateLimits.remove(member.id);
    _pendingMemberDispatches.remove(member.id);
  }

  static String _formatAgentMessage(String from, String text) =>
      '<agent-message from="${from.replaceAll('"', "'")}">$text</agent-message>';
}
