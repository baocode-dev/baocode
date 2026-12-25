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
import 'orchestrator_session_store.dart';

/// Selected replacement `(agentId, agentLabel, model)` chosen by the v2
/// `fallback: "auto"` rate-limit handover engine.
typedef AutoFallbackTarget = ({
  String agentId,
  String agentLabel,
  String model,
});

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
/// real sidebar-hidden [Workspace] child threads (`Workspace.startAgent`),
/// kernel/model switching, Git worktrees, and the 0-token activity &
/// `fallback: "auto"` rate-limit handover watchdog.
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

  // Live v2 node watchdog state (backed by Workspace.startAgent threads).
  final Map<String, AgentThread> _nodeThreads = {};
  final Map<String, VoidCallback> _nodeListeners = {};
  final Map<String, Set<String>> _nodeSeenItemIds = {};
  final Map<String, bool> _nodeWasStreaming = {};
  final Set<String> _nodeRateLimitInFlight = {};
  final Set<String> _awaitingHandoverReport = {};
  final Map<String, Set<String>> _triedFallbackKeys = {};

  // Legacy member state (kept until Wave 2 removes legacy callers).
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
  final List<({String from, String message, String? fromSession, String? headerNote})>
  _pendingCoordinatorDispatches = [];
  AgentThread? _coordinatorBoundThread;
  VoidCallback? _coordinatorSessionListener;
  final Map<ChatSession, VoidCallback> _designSessionListeners = {};

  /// Interactive prompt tools stripped from unattended orchestrator sessions.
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

  /// Pure `fallback: "auto"` target selector:
  /// 1. Prefers the coordinator's current kernel & model if its upstream differs
  ///    from the rate-limited worker's upstream and has not been tried yet.
  /// 2. Otherwise chooses the next available agent/model with a distinct
  ///    upstream from [catalog].
  /// 3. As a last resort when only one upstream exists, chooses another untried
  ///    model on that upstream.
  static AutoFallbackTarget? selectAutoFallbackTarget({
    required String failedAgentId,
    required String failedModel,
    required List<OrchestratorAgentOption> catalog,
    String? coordinatorAgentId,
    String? coordinatorModel,
    String? coordinatorAgentLabel,
    Set<String> triedKeys = const {},
  }) {
    String canonicalTargetKey(String agentId, String model) =>
        '${canonicalOrchestratorAgentId(agentId)}::${model.trim().toLowerCase()}';

    String upstreamKey(String agentId, String model) {
      final ref = parseModelRef(model.trim());
      if (ref != null && ref.provider.isNotEmpty) {
        return 'provider:${ref.provider.toLowerCase()}';
      }
      final canonAgent = canonicalOrchestratorAgentId(agentId);
      final lowerModel = model.trim().toLowerCase();
      for (final option in catalog) {
        if (canonicalOrchestratorAgentId(option.id) != canonAgent) continue;
        for (final m in option.models) {
          if (m.id.toLowerCase() == lowerModel && m.groupId.isNotEmpty) {
            return 'group:${m.groupId.toLowerCase()}';
          }
        }
      }
      return 'agent:$canonAgent';
    }

    final failedUpstream = upstreamKey(failedAgentId, failedModel);
    final excluded = <String>{
      ...triedKeys,
      canonicalTargetKey(failedAgentId, failedModel),
    };

    // 1. Prefer coordinator's current kernel/model when on a distinct upstream.
    if (coordinatorAgentId != null &&
        coordinatorAgentId.trim().isNotEmpty &&
        coordinatorModel != null &&
        coordinatorModel.trim().isNotEmpty) {
      final coordCanon = canonicalOrchestratorAgentId(coordinatorAgentId);
      final coordModel = coordinatorModel.trim();
      final coordKey = canonicalTargetKey(coordCanon, coordModel);
      final coordUpstream = upstreamKey(coordCanon, coordModel);
      if (!excluded.contains(coordKey) && coordUpstream != failedUpstream) {
        final label = (coordinatorAgentLabel != null &&
                coordinatorAgentLabel.trim().isNotEmpty)
            ? coordinatorAgentLabel.trim()
            : defaultOrchestratorAgentLabel(coordCanon);
        return (agentId: coordCanon, agentLabel: label, model: coordModel);
      }
    }

    // 2. Next available distinct upstream/model in catalog.
    for (final agent in catalog) {
      if (!agent.available) continue;
      for (final model in agent.models) {
        final key = canonicalTargetKey(agent.id, model.id);
        final up = upstreamKey(agent.id, model.id);
        if (!excluded.contains(key) && up != failedUpstream) {
          return (agentId: agent.id, agentLabel: agent.label, model: model.id);
        }
      }
    }

    // 3. Fallback: distinct untried model even if sharing the sole upstream.
    for (final agent in catalog) {
      if (!agent.available) continue;
      for (final model in agent.models) {
        final key = canonicalTargetKey(agent.id, model.id);
        if (!excluded.contains(key)) {
          return (agentId: agent.id, agentLabel: agent.label, model: model.id);
        }
      }
    }

    return null;
  }

  /// Attaches the 0-token activity & `fallback: "auto"` rate-limit watchdog to
  /// a v2 worker [thread] created by `SessionTools` (`session_new`) or
  /// [handoverNodeOnRateLimit].
  void attachWorkerThread(
    String nodeName,
    AgentThread thread, {
    String? worktreePath,
  }) {
    final prevThread = _nodeThreads[nodeName];
    final prevListener = _nodeListeners.remove(nodeName);
    if (prevThread != null && prevListener != null && prevThread.isOpen) {
      prevThread.session.removeListener(prevListener);
    }

    final session = thread.session;
    _nodeThreads[nodeName] = thread;
    _memberSessions[nodeName] = session;
    final initialSeen = <String>{};
    for (var i = 0; i < session.itemCount; i++) {
      final id = session.itemIdAt(i);
      if (id != null && id.isNotEmpty) initialSeen.add(id);
    }
    _nodeSeenItemIds[nodeName] = initialSeen;
    _nodeWasStreaming[nodeName] = session.isStreaming;
    _nodeRateLimitInFlight.remove(nodeName);

    _syncV2NodeSessionId(nodeName, thread, worktreePath: worktreePath);
    _captureInitialNodeBriefIfMissing(nodeName, session);

    void listener() => _inspectV2NodeThread(nodeName, thread);
    _nodeListeners[nodeName] = listener;
    session.addListener(listener);
  }

  /// Extracts the initial task assignment text from a worker thread's first
  /// inbound [UserMessageItem] (unwrapping any raw `<agent-message>` tag).
  static String? _extractInitialBrief(ChatSession session) {
    if (session.isDisposed) return null;
    for (var i = 0; i < session.itemCount; i++) {
      final item = session.itemAt(i);
      if (item case final UserMessageItem msg) {
        var text = msg.text.trim();
        if (text.isEmpty) continue;
        final wrapped = RegExp(
          r'^<agent-message\b[^>]*>([\s\S]*?)</agent-message>$',
        ).firstMatch(text);
        if (wrapped != null) {
          text = wrapped.group(1)!.trim();
        }
        if (text.isNotEmpty) return text;
      }
    }
    return null;
  }

  void _captureInitialNodeBriefIfMissing(
    String nodeName,
    ChatSession session,
  ) {
    final runtime = _runtime;
    if (runtime == null) return;
    final node = runtime.nodeByNameOrSession(nodeName);
    if (node == null || node.brief.trim().isNotEmpty) return;
    final extracted = _extractInitialBrief(session);
    if (extracted != null && extracted.isNotEmpty) {
      runtime.updateNodeActivity(node.name, brief: extracted);
    }
  }

  /// Returns the live [AgentThread] currently backing v2 node [nodeName].
  AgentThread? threadForNode(String nodeName) => _nodeThreads[nodeName];

  void _syncV2NodeSessionId(
    String nodeName,
    AgentThread thread, {
    String? worktreePath,
  }) {
    final rawSid = thread.session.sessionId ?? thread.id;
    final sid = (rawSid != null && rawSid.isNotEmpty)
        ? rawSid
        : SessionTools.idOf(thread);
    final runtime = _runtime;
    if (runtime == null) return;
    workspace.markOrchestratorWorkerSession(sid);
    final parentSid = runtime.sessionId ?? coordinatorSessionId;
    if (parentSid != null && parentSid.isNotEmpty) {
      workspace.recordOrchestratorParentSession(sid, parentSid);
    }
    if (thread.session.sessionId case final realSid? when realSid.isNotEmpty) {
      unawaited(OrchestratorSessionStore.instance.recordWorkerId(realSid));
    }
    runtime.bindNodeSessionId(nodeName, sid);
    OrchestratorRuntimeRegistry.bindWorkerSession(
      runtime,
      sid,
      memberId: nodeName,
      worktreePath:
          worktreePath ?? runtime.nodeByNameOrSession(nodeName)?.worktreePath,
    );
  }

  void _inspectV2NodeThread(String nodeName, AgentThread thread) {
    final runtime = _runtime;
    if (runtime == null || !thread.isOpen) return;
    if (!identical(_nodeThreads[nodeName], thread)) return;
    final session = thread.session;
    if (session.isDisposed) return;

    // Auto-resolve stray interactive prompts in unattended background workers.
    if (session.pendingInteraction case final pending?) {
      final requestId = pending.id;
      scheduleMicrotask(() {
        if (session.isDisposed || session.pendingInteraction?.id != requestId) {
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

    _syncV2NodeSessionId(nodeName, thread);
    _captureInitialNodeBriefIfMissing(nodeName, session);

    final seenIds = _nodeSeenItemIds.putIfAbsent(nodeName, () => <String>{});
    final count = session.itemCount;
    final editedCount = session.fileChanges.length;

    for (var i = 0; i < count; i++) {
      final itemId = session.itemIdAt(i);
      if (itemId == null || itemId.isEmpty) continue;
      if (!seenIds.add(itemId)) continue;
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
        runtime.updateNodeActivity(
          nodeName,
          status: OrchestratorMemberStatus.working,
          lastActivity: '$kind: $detail',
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
            _nodeRateLimitInFlight.add(nodeName)) {
          final diffSummary = session.fileChanges.isEmpty
              ? null
              : session.fileChanges
                    .map((c) => '${c.path} (+${c.added} -${c.removed})')
                    .join('\n');
          unawaited(
            handoverNodeOnRateLimit(
              nodeName,
              reason: text.split('\n').first.trim(),
              currentDiffSummary: diffSummary,
            ),
          );
        }
      }
    }

    // If a rate-limit handover inside the loop already replaced this thread,
    // stop here so the retired thread never corrupts the replacement's state.
    if (!identical(_nodeThreads[nodeName], thread)) return;

    final wasStreaming = _nodeWasStreaming[nodeName] ?? false;
    final isStreaming = session.isStreaming;
    _nodeWasStreaming[nodeName] = isStreaming;
    if (wasStreaming && !isStreaming && !_nodeRateLimitInFlight.contains(nodeName)) {
      final node = runtime.nodeByNameOrSession(nodeName);
      if (node != null && node.status == OrchestratorMemberStatus.working) {
        runtime.updateNodeActivity(
          nodeName,
          status: OrchestratorMemberStatus.waiting,
          editedFilesCount: editedCount,
        );
      }
      if (_awaitingHandoverReport.remove(nodeName)) {
        final rawReply = session.lastTurnReply?.trim();
        final replyText = (rawReply != null && rawReply.isNotEmpty)
            ? (rawReply.length > 20000
                  ? '${rawReply.substring(0, 20000)}…'
                  : rawReply)
            : '已完成接力回合。';
        final rawSid = session.sessionId ?? thread.id;
        final fromSid = (rawSid != null && rawSid.isNotEmpty)
            ? rawSid
            : SessionTools.idOf(thread);
        unawaited(
          _dispatchHandoverReportToCoordinator(
            fromName: nodeName,
            fromSessionId: fromSid,
            replyText: replyText,
          ),
        );
      }
    }
  }

  Future<void> _dispatchHandoverReportToCoordinator({
    required String fromName,
    required String fromSessionId,
    required String replyText,
  }) async {
    final coordinator = _coordinatorThread();
    if (coordinator == null || coordinator.archived) return;
    final payload = (
      from: fromName,
      message: replyText,
      fromSession: fromSessionId,
      headerNote:
          '<system-reminder>A report from a conversation you handed work '
          'to (after automatic rate-limit handover), sent by the app, not by '
          'the user: $fromName is done: the message is its whole reply. Go on '
          'with the coordinating as it needs, and tell the user what they '
          'should know.</system-reminder>',
    );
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

  /// Performs Orchestrator v2 `fallback: "auto"` rate-limit auto-handover:
  /// chooses the coordinator's current kernel/model (or next available distinct
  /// upstream/model if the coordinator's own upstream hit rate limit), starts
  /// a replacement sidebar-hidden worker thread in the **same worktree** via
  /// [Workspace.startAgent], keeps the **exact same node short name**, and
  /// records `[限流接力]` in `runtime.pendingEvents`.
  Future<AgentThread?> handoverNodeOnRateLimit(
    String nodeName, {
    required String reason,
    String? currentDiffSummary,
  }) async {
    final runtime = _runtime;
    if (runtime == null) return null;
    final node = runtime.nodeByNameOrSession(nodeName);
    if (node == null) return null;

    final tried = _triedFallbackKeys.putIfAbsent(node.name, () => <String>{});
    tried.add(
      '${canonicalOrchestratorAgentId(node.agentId)}::${node.model.trim().toLowerCase()}',
    );

    final coordThread = _coordinatorThread();
    final coordSession = coordThread?.isOpen == true
        ? coordThread!.session
        : null;
    final coordAgentId = coordSession?.kernel.id ?? coordThread?.kernel.id;
    final coordAgentLabel =
        coordSession?.kernel.label ?? coordThread?.kernel.label;
    final coordModel = coordSession?.models?.selected.id;

    final target = selectAutoFallbackTarget(
      failedAgentId: node.agentId,
      failedModel: node.model,
      catalog: listAvailableAgents(),
      coordinatorAgentId: coordAgentId,
      coordinatorAgentLabel: coordAgentLabel,
      coordinatorModel: coordModel,
      triedKeys: tried,
    );

    if (target == null) {
      _nodeRateLimitInFlight.remove(node.name);
      runtime.updateNodeActivity(
        node.name,
        status: OrchestratorMemberStatus.rateLimited,
        lastActivity: '触发限流（无可用替补模型）：$reason',
      );
      runtime.recordPendingEvent(
        '[限流接力] 「${node.name}」触发限流（$reason），当前没有可用的替补上游/模型',
      );
      return null;
    }

    tried.add(
      '${canonicalOrchestratorAgentId(target.agentId)}::${target.model.trim().toLowerCase()}',
    );

    // Stop the rate-limited worker thread cleanly without destroying its worktree.
    final oldThread = _nodeThreads[node.name];
    final effectiveBrief = node.brief.trim().isNotEmpty
        ? node.brief.trim()
        : (oldThread != null && oldThread.isOpen
              ? (_extractInitialBrief(oldThread.session) ?? '')
              : '');
    if (effectiveBrief.isNotEmpty && node.brief.trim().isEmpty) {
      runtime.updateNodeActivity(node.name, brief: effectiveBrief);
    }
    final oldListener = _nodeListeners.remove(node.name);
    if (oldThread != null && oldThread.isOpen) {
      if (oldListener != null) oldThread.session.removeListener(oldListener);
      for (final (turnId, _) in List.of(oldThread.session.queued)) {
        unawaited(oldThread.session.cancelQueued(turnId));
      }
      if (oldThread.session.isStreaming) oldThread.session.stop();
    }

    final project = _resolveProject();
    if (project == null) {
      runtime.recordNodeRateLimitHandover(
        nodeName: node.name,
        fromAgentLabel: node.agentLabel,
        fromModel: node.model,
        toAgentId: target.agentId,
        toAgentLabel: target.agentLabel,
        toModel: target.model,
        reason: reason,
      );
      return null;
    }

    final workerCwd =
        (node.worktreePath != null && node.worktreePath!.trim().isNotEmpty)
        ? node.worktreePath!.trim()
        : project.path;
    final parentSid = runtime.sessionId ?? coordinatorSessionId;

    final replacement = workspace.startAgent(
      project,
      kernel: _findKernel(target.agentId),
      cwd: workerCwd,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
    );
    workspace.rename(replacement, node.name);

    final replacementSession = replacement.session;
    _selectModelIfPresent(replacementSession, target.model);
    if (node.effort.isNotEmpty) {
      _selectEffortIfPresent(replacementSession, target.model, node.effort);
    }

    final rawNewSid = replacementSession.sessionId ?? replacement.id;
    final newSid = (rawNewSid != null && rawNewSid.isNotEmpty)
        ? rawNewSid
        : SessionTools.idOf(replacement);
    runtime.recordNodeRateLimitHandover(
      nodeName: node.name,
      fromAgentLabel: node.agentLabel,
      fromModel: node.model,
      toAgentId: target.agentId,
      toAgentLabel: target.agentLabel,
      toModel: target.model,
      reason: reason,
      newSessionId: newSid,
    );

    attachWorkerThread(node.name, replacement, worktreePath: node.worktreePath);

    final role =
        runtime.frame?.roleByNameOrId(node.roleName) ??
        OrchestratorRole(
          id: node.roleId.isEmpty ? node.roleName : node.roleId,
          stage: node.stage,
          name: node.roleName,
          duty: node.brief,
          agentId: target.agentId,
          agentLabel: target.agentLabel,
          model: target.model,
        );
    final boardPath = runtime.boardPath ?? '';
    final identityNote = ContextReminderBuilder.workerIdentityNote(
      assignedName: node.name,
      role: role,
      boardPath: boardPath,
      peerRoster: runtime.peerRosterNames(includeName: node.name),
      filesOwned: node.filesOwned,
      worktreePath: node.worktreePath,
      worktreeBranch: node.worktreeBranch,
    );

    final handoverBuf = StringBuffer()
      ..writeln(
        '【限流自动接力】原模型 ${node.agentLabel}/${node.model} 触发限流（$reason），'
        '你已无缝接替节点「${node.name}」在原工作目录继续未完成工作，请勿重复已完成部分。',
      );
    if (node.worktreePath != null && node.worktreePath!.isNotEmpty) {
      handoverBuf.writeln(
        '工作树目录：${node.worktreePath}'
        '${node.worktreeBranch != null ? '（分支：${node.worktreeBranch}）' : ''}',
      );
    }
    if (effectiveBrief.isNotEmpty) {
      handoverBuf
        ..writeln()
        ..writeln('原始任务：')
        ..writeln(effectiveBrief);
    }
    if (boardPath.isNotEmpty) {
      handoverBuf
        ..writeln()
        ..writeln('共享共识板（$boardPath）近期摘要：')
        ..writeln(runtime.recentBoardSummary);
    }
    if (currentDiffSummary != null && currentDiffSummary.trim().isNotEmpty) {
      handoverBuf
        ..writeln()
        ..writeln('已有文件改动：')
        ..writeln(currentDiffSummary.trim());
    }

    _awaitingHandoverReport.add(node.name);
    replacementSession.send(
      ComposerMessage(
        text: _formatAgentMessage(
          '指挥官',
          handoverBuf.toString().trim(),
          session: parentSid,
        ),
      ),
      now: true,
      notes: [identityNote],
    );

    return replacement;
  }

  @override
  void attachRuntime(OrchestratorRuntime runtime) {
    _runtime = runtime;
  }

  @override
  void detachRuntime() {
    for (final MapEntry(key: nodeName, value: thread) in _nodeThreads.entries) {
      final listener = _nodeListeners.remove(nodeName);
      if (thread.isOpen) {
        if (listener != null) thread.session.removeListener(listener);
        if (thread.session.isStreaming) thread.session.stop();
      }
    }
    for (final MapEntry(key: memberId, value: session)
        in _memberSessions.entries) {
      final listener = _sessionListeners.remove(memberId);
      if (listener != null && !session.isDisposed) {
        session.removeListener(listener);
      }
      if (!session.isDisposed && session.isStreaming) session.stop();
    }
    if (_coordinatorBoundThread case final coord? when coord.isOpen) {
      if (_coordinatorSessionListener case final listener?) {
        coord.session.removeListener(listener);
      }
    }
    for (final MapEntry(key: designSession, value: listener)
        in _designSessionListeners.entries) {
      if (!designSession.isDisposed) {
        designSession.removeListener(listener);
        if (designSession.isStreaming) designSession.stop();
      }
    }
    _nodeThreads.clear();
    _nodeListeners.clear();
    _nodeSeenItemIds.clear();
    _nodeWasStreaming.clear();
    _nodeRateLimitInFlight.clear();
    _awaitingHandoverReport.clear();
    _triedFallbackKeys.clear();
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
    final thread = workspace.startAgent(
      project,
      kernel: callerSession?.kernel,
      cwd: (cwd != null && cwd.trim().isNotEmpty) ? cwd : project.path,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: _runtime?.sessionId ?? coordinatorSessionId,
    );
    final session = thread.session;
    if (callerSession != null) {
      final modelId = callerSession.models?.selected.id ?? '';
      if (modelId.isNotEmpty) _selectModelIfPresent(session, modelId);
      final effortId = callerSession.selected(KernelChoiceKind.effort) ?? '';
      if (effortId.isNotEmpty) {
        _selectEffortIfPresent(session, modelId, effortId);
      }
    }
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
    if (listener != null && !session.isDisposed) {
      session.removeListener(listener);
    }
    if (!session.isDisposed && session.isStreaming) session.stop();
  }

  @override
  ChatSession? sessionForMember(String memberId) {
    if (_nodeThreads[memberId] case final thread? when thread.isOpen) {
      return thread.session;
    }
    return _memberSessions[memberId];
  }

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
    if (_memberSessions[member.id] case final existing?
        when !existing.isDisposed) {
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
    final parentSid = _runtime?.sessionId ?? coordinatorSessionId;

    if (_isResumableThreadId(member.threadId)) {
      final tid = member.threadId!.trim();
      final thread = workspace.startAgent(
        project,
        kernel: _findKernel(member.agentId),
        cwd: workerCwd,
        resume: SessionRecord(
          id: tid,
          title: member.name,
          updatedAt: DateTime.now(),
          cwd: workerCwd,
        ),
        approvesAll: true,
        noQuestions: true,
        disallowedTools: _unattendedDisallowedTools,
        hideFromSidebar: true,
        parentSessionId: parentSid,
      );
      workspace.rename(thread, member.name);
      final session = thread.session;
      _selectModelIfPresent(session, member.model);
      _selectEffortIfPresent(session, member.model, member.effort);
      _bindMemberWatchdog(
        member.id,
        session,
        worktreePath: member.worktreePath,
      );
      return (session: session, revivedFresh: false);
    }

    if (!allowFreshFallback) return null;

    final thread = workspace.startAgent(
      project,
      kernel: _findKernel(member.agentId),
      cwd: workerCwd,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
    );
    workspace.rename(thread, member.name);
    final session = thread.session;
    _selectModelIfPresent(session, member.model);
    _selectEffortIfPresent(session, member.model, member.effort);
    _bindMemberWatchdog(member.id, session, worktreePath: member.worktreePath);
    return (session: session, revivedFresh: true);
  }

  String _reviveMemberContextNote(OrchestratorMemberState member) {
    final runtime = _runtime;
    final buf = StringBuffer()
      ..write(
        '<system-reminder>$orchestratorInternalSessionMarker'
        'You are "${member.name}" (${member.role}) in a '
        'BaoCode cross-agent orchestration team, continuing after a session '
        'restart. ',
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
    if (runtime != null && runtime.boardPath != null) {
      buf
        ..writeln()
        ..writeln('Shared consensus board (${runtime.boardPath}):')
        ..writeln(runtime.recentBoardSummary);
    }
    buf.write(
      'Continue directly without repeating completed work. Record updates via '
      'board_write and coordinate with teammates via session_send.</system-reminder>',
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

    final parentSid = _runtime?.sessionId ?? coordinatorSessionId;
    final thread = workspace.startAgent(
      project,
      kernel: _findKernel(member.agentId),
      cwd: worktreePath ?? project.path,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
    );
    workspace.rename(thread, member.name);
    final session = thread.session;

    _selectModelIfPresent(session, member.model);
    _selectEffortIfPresent(session, member.model, member.effort);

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
            '${member.filesOwned.isNotEmpty ? 'Owned files: ${member.filesOwned.join(', ')}. Do NOT edit files outside your owned scope. ' : ''}'
            '你处于无人关注、静默完全权限的后台协作环境，严禁向用户提问或等待确认，遇分歧或阻塞直接发消息给队友或指挥官并写共识板。'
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
    if (oldSession != null && !oldSession.isDisposed) {
      if (oldListener != null) oldSession.removeListener(oldListener);
      if (!identical(oldSession, session) && oldSession.isStreaming) {
        oldSession.stop();
      }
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
    if (runtime == null || session.isDisposed) return;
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
              '("$targetName") inside the active orchestration team. Act on '
              'it directly and record key changes via board_write.</system-reminder>'
        else
          '<system-reminder>Message routed from teammate "${payload.from}". '
              'Reply via session_send and record shared consensus via '
              'board_write.</system-reminder>',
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
    ({String from, String message, String? fromSession, String? headerNote})
    payload,
  ) {
    final note = _runtime?.buildCoordinatorReminder();
    final text = payload.fromSession != null && payload.fromSession!.isNotEmpty
        ? _formatAgentMessage(
            payload.from,
            payload.message,
            session: payload.fromSession,
          )
        : _formatCoordinatorWake(payload.from, payload.message);
    session.send(
      ComposerMessage(text: text),
      now: true,
      notes: [
        ?payload.headerNote,
        ?note,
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
    final payload = (
      from: from,
      message: message,
      fromSession: null,
      headerNote: null,
    );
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

    final parentSid = _runtime?.sessionId ?? coordinatorSessionId;
    final thread = workspace.startAgent(
      project,
      kernel: _findKernel(newAgentId),
      cwd: member.worktreePath ?? project.path,
      approvesAll: true,
      noQuestions: true,
      disallowedTools: _unattendedDisallowedTools,
      hideFromSidebar: true,
      parentSessionId: parentSid,
    );
    workspace.rename(thread, member.name);
    final session = thread.session;
    _selectModelIfPresent(session, newModel);
    _bindMemberWatchdog(member.id, session, worktreePath: member.worktreePath);

    session.send(
      ComposerMessage(text: handoverBrief),
      notes: [
        '<system-reminder>$orchestratorInternalSessionMarker'
            'Seamless auto-heal handover for role "${member.name}". '
            'Continue directly in the existing branch/worktree without '
            'redoing completed work, record updates via board_write, and '
            'coordinate via session_send.</system-reminder>',
      ],
    );
    final resolvedId = session.sessionId ?? 'orch-worker-${member.id}-$newModel';
    if (session.sessionId case final sid? when sid.isNotEmpty) {
      workspace.markOrchestratorWorkerSession(sid);
    }
    return resolvedId;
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
    final nodeThread = _nodeThreads.remove(member.id);
    final nodeListener = _nodeListeners.remove(member.id);
    if (nodeThread != null && nodeThread.isOpen) {
      if (nodeListener != null) nodeThread.session.removeListener(nodeListener);
      for (final (turnId, _) in List.of(nodeThread.session.queued)) {
        unawaited(nodeThread.session.cancelQueued(turnId));
      }
      if (nodeThread.session.isStreaming) nodeThread.session.stop();
    }

    final session = _memberSessions.remove(member.id);
    final listener = _sessionListeners.remove(member.id);
    if (session != null && !session.isDisposed) {
      if (listener != null) session.removeListener(listener);
      for (final (turnId, _) in List.of(session.queued)) {
        unawaited(session.cancelQueued(turnId));
      }
      if (session.isStreaming) session.stop();
    }
    _boundWorkerSessionIds.remove(member.id);
    _seenItemCounts.remove(member.id);
    _handledRateLimits.remove(member.id);
    _pendingMemberDispatches.remove(member.id);
    _nodeSeenItemIds.remove(member.id);
    _nodeWasStreaming.remove(member.id);
    _nodeRateLimitInFlight.remove(member.id);
    _awaitingHandoverReport.remove(member.id);
  }

  @override
  void stopAllMembers() {
    _pendingMemberDispatches.clear();
    _pendingCoordinatorDispatches.clear();
    final stopped = <ChatSession>{};
    for (final thread in List.of(_nodeThreads.values)) {
      if (!thread.isOpen) continue;
      final s = thread.session;
      if (!stopped.add(s) || s.isDisposed) continue;
      for (final (turnId, _) in List.of(s.queued)) {
        unawaited(s.cancelQueued(turnId));
      }
      s.stop();
    }
    for (final session in List.of(_memberSessions.values)) {
      if (!stopped.add(session) || session.isDisposed) continue;
      for (final (turnId, _) in List.of(session.queued)) {
        unawaited(session.cancelQueued(turnId));
      }
      session.stop();
    }
  }

  static String _formatAgentMessage(
    String from,
    String text, {
    String? session,
  }) {
    final safeFrom = from.replaceAll('"', "'");
    if (session != null && session.isNotEmpty) {
      return '<agent-message from="$safeFrom" '
          'session="${session.replaceAll('"', "'")}">$text</agent-message>';
    }
    return '<agent-message from="$safeFrom">$text</agent-message>';
  }

  static String _formatCoordinatorWake(String from, String text) =>
      '<agent-message from="${from.replaceAll('"', "'")}" '
      'session="$orchestratorInternalSessionTag">$text</agent-message>';
}
