import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/sync.dart' show CatalogScreenCapability;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show VoidCallback, visibleForTesting;
import 'package:path/path.dart' as p;

import '../bots/bot.dart';
import '../bots/bot_group_prompt.dart' show BotGroup;
import '../bots/bot_groups.dart';
import '../bots/bots.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/composer/composer_files.dart' show fileReferenceText;
import '../chat/composer/composer_images.dart' show compactImage;
import '../chat/composer/composer_polish.dart';
import '../chat/composer/paste_store.dart';
import '../chat/composer/remote_drops.dart';
import '../chat/panels/context_usage_panel.dart' show ContextUsagePanel;
import '../chat/rewind_files_setting.dart';
import '../customize/customization_store.dart';
import '../customize/customizations.dart';
import '../ide/file_service.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/claude_code/claude_haiku.dart' show ClaudeHaikuCancelled;
import '../kernel/kernel_types.dart';
import '../orchestrator/orchestrator_board.dart'
    show
        OrchestratorMemberView,
        orchestratorCoordinatorName,
        orchestratorModeId,
        resolveOrchestratorMemberCwd;
import '../orchestrator/orchestrator_runtime.dart'
    show OrchestratorRuntime, OrchestratorRuntimeRegistry;
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import '../platform/native_path.dart';
import '../remote/project_host.dart';
import '../remote/ssh_host.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'chat_codec.dart';
import 'interaction_codec.dart';
import 'link_quota.dart';
import 'screen_host_service.dart';

/// A project's files, on its host, and how it spells their paths.
typedef ProjectFiles = ({IdeFileService files, p.Context paths});

/// [project]'s files on its host: this machine's, or one over SSH.
ProjectFiles hostFilesOf(Project project) {
  final host = ProjectHost.of(project.path);
  return (files: host.files(host.pathOf(project.path)), paths: host.paths);
}

/// Where the files the phone sends for [project]'s agent go
/// ([LinkMethods.upload]), on its host through [files]: a remote one's
/// drops folder, as files let go on its composer; here, by the long
/// pastes. Its agent reads both without asking (see
/// [ClaudeLaunch.readable]). Null where there is none (the web).
String? phoneUploadsOf(Project project, IdeFileService files) {
  if (ProjectHost.of(project.path) is SshHost) {
    return RemoteDrops.folderOf(files);
  }
  return switch (PasteStore.directory) {
    final pastes? => p.join(pastes, 'phone'),
    null => null,
  };
}

/// [project]'s host connected, if it is one over SSH: as a window opened on
/// it would, one that failed tried again (the phone asking is the user
/// asking). Throws what connecting failed with.
Future<void> reachProjectHost(Project project) async {
  if (ProjectHost.of(project.path) case final SshHost host) {
    try {
      await host.ready;
    } on Object {
      await host.reconnect();
    }
  }
}

/// A paired phone's view of the [Workspace], over its [LinkPeer]: the
/// projects and agents, as the sidebar lists them; the agents it follows,
/// item by item as they change; the projects' files, and Claude Code's
/// customizations; and what it asks (send, stop, answer, …), done as the
/// window would.
class WorkspaceBridge {
  WorkspaceBridge({
    required this.workspace,
    required this.peer,
    required this.device,
    this.branchOf,
    this.filesOf = hostFilesOf,
    this.reachHost = reachProjectHost,
    this.uploadsOf = phoneUploadsOf,
    this.customizations,
    this.bots,
    this.quota,
    this.screenHost,
    this.hasPushToken,
    this.throttle = const Duration(milliseconds: 150),
    this.outputEvery = const Duration(milliseconds: 500),
    this.historyWaitTimeout = const Duration(seconds: 15),
    this.acks = false,
    this.maxInFlight = 2,
  });

  final Workspace workspace;
  final LinkPeer peer;

  /// This desktop, as the phone lists it.
  final DeviceInfo Function() device;

  /// A project's Git branch, if it is a repository and it can be told.
  final String? Function(Project project)? branchOf;

  /// A project's files: none but the projects listed are given out.
  final ProjectFiles Function(Project project) filesOf;

  /// A project's host connected before its files are asked of it.
  final Future<void> Function(Project project) reachHost;

  /// Where a project's agent finds the phone's files ([phoneUploadsOf]).
  final String? Function(Project project, IdeFileService files) uploadsOf;

  /// [project]'s host reached ([reachHost]); one that cannot be, said to
  /// the phone as such ([LinkErrors.unreachable]), not as files missing.
  Future<void> _reach(Project project) async {
    try {
      await reachHost(project);
    } on Object catch (error) {
      throw LinkRemoteException(LinkErrors.unreachable, '$error');
    }
  }

  /// Claude Code's customizations on this machine; none told without.
  final CustomizationStore? customizations;

  /// The user's bots; none told without.
  final Bots? bots;

  /// The conversations' quota; none told without.
  final LinkQuota? quota;

  /// Remote screen host service; none told without.
  final ScreenHostService? screenHost;

  /// Whether this phone has an active APNs push token registered. When false
  /// and the phone is away, urgent interactive prompts still bypass [setAway]
  /// suppression so they are not silently dropped.
  final bool Function()? hasPushToken;

  /// How often a phone hears of changes at most: a turn's text streams in
  /// many more times than that.
  final Duration throttle;

  /// How often a watched task's output is looked at.
  final Duration outputEvery;

  /// Maximum time [LinkMethods.open] waits for a cold session's initial
  /// history replay ([ChatSession.loadingHistory]) before responding.
  final Duration historyWaitTimeout;

  /// Whether the phone acknowledges [LinkEvents.session] updates
  /// ([LinkEvents.ack]), letting the desktop cap in-flight updates.
  final bool acks;

  /// Unacknowledged session updates allowed in flight per followed session
  /// when [acks] is enabled.
  final int maxInFlight;

  /// How many agents the phone gets listed, the most recent first.
  static const maxSessions = 300;

  /// Canonical wire mode id representing Orchestrator Mode across PhoneLink
  /// v2 and Protocol v3 (normalized from desktop's internal
  /// [orchestratorModeId]).
  static const String orchestratorWireMode = 'orchestrator';

  /// Unified push event name carrying an authoritative
  /// [encodeOrchestratorBoard] snapshot on v2 (`LinkPeer.emit`) and v3
  /// (`legacy.event`).
  static const String orchestratorEvent = 'orchestrator';

  /// RPC methods for reading and controlling Orchestrator boards (aligned with
  /// desktop PR #1985: stop member, retry blocked coordinator, refresh
  /// snapshot — no pause/resume UI endpoints).
  static const String orchestratorSnapshotMethod = 'orchestrator.snapshot';
  static const String orchestratorStopMemberMethod = 'orchestrator.stopMember';
  static const String orchestratorRetryCoordinatorMethod =
      'orchestrator.retryCoordinator';

  /// Maximum board feed messages included in a single snapshot payload.
  static const int maxOrchestratorBoardMessages = 200;

  static const LinkOption _orchestratorModeOption = LinkOption(
    id: orchestratorWireMode,
    label: 'Swarm',
    description: 'Coordinate multiple agents in parallel',
  );

  /// Normalizes [session.activeModeId] onto the wire (mapping desktop's
  /// internal [orchestratorModeId] to [orchestratorWireMode]).
  static String? wireModeOf(ChatSession session) {
    final active = session.activeModeId;
    if (active == orchestratorModeId) return orchestratorWireMode;
    return active;
  }

  /// Whether [thread] is permitted to enter Orchestrator Mode from mobile
  /// (respecting desktop's `disallowOrchestrator` / `isAppFolder` /
  /// `isOrchestratorWorkerThread` / `isDelegatedSubConversation` / bot
  /// boundaries).
  static bool allowsOrchestratorFor(
    Workspace workspace,
    AgentThread thread, {
    Bots? bots,
  }) {
    if (bots?.botAt(thread.project.path) != null) return false;
    if (workspace.isAppFolder(thread.project.path)) return false;
    if (workspace.isOrchestratorWorkerThread(thread)) return false;
    if (workspace.isDelegatedSubConversation(thread)) return false;
    final sid = thread.id ?? thread.record?.id;
    if (sid != null && workspace.isOrchestratorWorkerSessionId(sid)) {
      return false;
    }
    return true;
  }

  /// Encodes an authoritative Orchestrator board snapshot for mobile clients.
  static Map<String, Object?> encodeOrchestratorBoard(
    Workspace workspace, {
    required String sessionId,
    required OrchestratorRuntime runtime,
  }) {
    final snap = runtime.snapshot;
    final allMessages = snap.messages;
    final messagesStart = allMessages.length > maxOrchestratorBoardMessages
        ? allMessages.length - maxOrchestratorBoardMessages
        : 0;
    final tailMessages = messagesStart == 0
        ? allMessages
        : allMessages.sublist(messagesStart);
    return {
      'boardKey': runtime.boardKey,
      'sessionId': sessionId,
      'title': snap.title,
      'isEnabled': runtime.isEnabled,
      'hasActivity': runtime.hasActivity,
      'closed': snap.closed,
      'head': snap.head,
      'runningCount': snap.runningCount,
      'stoppableRunningCount': snap.stoppableRunningCount,
      'waitingCount': snap.waitingCount,
      'activeMemberCount': snap.activeMemberCount,
      'members': [
        for (final m in snap.members) _encodeOrchestratorMember(workspace, m),
      ],
      'messages': [
        for (final msg in tailMessages)
          {
            'seq': msg.seq,
            'from': msg.from,
            'mentions': msg.mentions,
            'text': msg.text,
            'ts': msg.ts.millisecondsSinceEpoch,
            'isAll': msg.isAll,
            'isDone': msg.isDone,
            'isBrief': msg.isBrief,
            'isClose': msg.isClose,
            'broadcastTargets': ?msg.broadcastTargets,
          },
      ],
      'totalMessages': allMessages.length,
      'edges': [
        for (final e in snap.edges)
          {
            'from': e.from,
            'to': e.to,
            'directCount': e.directCount,
            'viaAllCount': e.viaAllCount,
          },
      ],
      if (snap.coordinatorBlock case final block?)
        'coordinatorBlock': {
          'kind': block.kind.name,
          'reason': block.reason,
          'resetsAt': ?block.resetsAt?.millisecondsSinceEpoch,
          'modelId': ?block.modelId,
          'detectedAt': block.detectedAt.millisecondsSinceEpoch,
        },
      if (snap.stallAlert case final alert?)
        'stallAlert': {
          'seq': alert.seq,
          'reason': alert.reason,
          'targetName': ?alert.targetName,
          'createdAt': alert.createdAt.millisecondsSinceEpoch,
        },
    };
  }

  static Map<String, Object?> _encodeOrchestratorMember(
    Workspace workspace,
    OrchestratorMemberView m,
  ) {
    final rawSid = m.sessionId?.trim();
    final hasSid = rawSid != null && rawSid.isNotEmpty;
    final phoneSid = hasSid ? phoneSessionOf(workspace, rawSid) : null;
    return {
      'name': m.name,
      'sessionId': ?phoneSid,
      if (hasSid && phoneSid != rawSid) 'rawSessionId': rawSid,
      'agent': m.agent,
      'agentLabel': m.agentLabel,
      'model': m.model,
      'effort': m.effort,
      'status': m.status.name,
      'currentActivity': m.currentActivity,
      'stepsCount': m.stepsCount,
      'postsCount': m.postsCount,
      'lastPostSeq': m.lastPostSeq,
      'lastPostAt': ?m.lastPostAt?.millisecondsSinceEpoch,
      'unreadCount': m.unreadCount,
      'waitingOnUser': m.waitingOnUser,
      'failure': ?m.failure,
      'failureIsQuota': m.failureIsQuota,
      'taskDone': m.taskDone,
      'merged': m.merged,
      'adopted': m.adopted,
      if (m.brief.isNotEmpty) 'brief': m.brief,
      if (m.filesOwned.isNotEmpty) 'filesOwned': m.filesOwned,
      'worktreeBranch': ?m.worktreeBranch,
    };
  }

  /// Resolves an active or recorded [OrchestratorRuntime] and its coordinator
  /// phone-visible session id from either a session id (`idOf`, `thread.id`,
  /// `record.id`) or a `boardKey`.
  static ({AgentThread? thread, String sessionId, OrchestratorRuntime runtime})?
  resolveOrchestratorBoard(
    Workspace workspace, {
    String? sessionId,
    String? boardKey,
  }) {
    final sid = sessionId?.trim() ?? '';
    final bKey = boardKey?.trim() ?? '';
    if (sid.isEmpty && bKey.isEmpty) return null;

    for (final thread in workspace.threads) {
      if (!thread.isOpen) continue;
      final runtime = thread.session.orchestratorOrNull;
      if (runtime == null) continue;
      final phoneId = idOf(thread);
      final matchesSession =
          sid.isNotEmpty &&
          (phoneId == sid ||
              thread.id == sid ||
              thread.record?.id == sid ||
              runtime.boardKey == sid ||
              runtime.sessionId == sid);
      final matchesBoard =
          bKey.isNotEmpty &&
          (runtime.boardKey == bKey ||
              runtime.sessionId == bKey ||
              phoneId == bKey ||
              thread.id == bKey);
      if (matchesSession || matchesBoard) {
        return (thread: thread, sessionId: phoneId, runtime: runtime);
      }
    }

    for (final runtime in OrchestratorRuntimeRegistry.allRuntimes) {
      final matchesSession =
          sid.isNotEmpty &&
          (runtime.boardKey == sid || runtime.sessionId == sid);
      final matchesBoard =
          bKey.isNotEmpty &&
          (runtime.boardKey == bKey || runtime.sessionId == bKey);
      if (matchesSession || matchesBoard) {
        final resolvedSid =
            runtime.sessionId != null && runtime.sessionId!.isNotEmpty
            ? phoneSessionOf(workspace, runtime.sessionId!)
            : runtime.boardKey;
        return (thread: null, sessionId: resolvedSid, runtime: runtime);
      }
    }
    return null;
  }

  /// Stops a single running member (by name or sessionId) or all non-adopted
  /// running members when [member] is null, empty, or `'all'`.
  static Future<void> stopOrchestratorMember(
    Workspace workspace,
    OrchestratorRuntime runtime, {
    String? member,
  }) async {
    final target = member?.trim() ?? '';
    if (target.isEmpty || target.toLowerCase() == 'all') {
      runtime.stopAllMembers();
      return;
    }
    final snap = runtime.snapshot;
    final view = snap.memberByNameOrSession(target);
    if (view == null) {
      throw LinkRemoteException(
        LinkErrors.notFound,
        'No orchestrator member $target',
      );
    }
    await runtime.host.stopMember(view);
    final rawSid = view.sessionId?.trim();
    if (rawSid != null && rawSid.isNotEmpty) {
      for (final thread in workspace.threads) {
        if (!thread.isOpen || thread.session.isDisposed) continue;
        if (idOf(thread) == rawSid ||
            thread.id == rawSid ||
            thread.record?.id == rawSid) {
          if (thread.session.isStreaming) {
            thread.session.stop();
          }
          break;
        }
      }
    }
    runtime.notifyLiveChanged(structural: true);
  }

  /// Resolves an existing [AgentThread] for [id], or lazily restores a hidden
  /// orchestrator worker thread via [Workspace.ensureOrchestratorWorkerThread]
  /// (including cold-restored historical members), returning any recorded
  /// member `(agent, model, effort, adopted)` metadata for model sync.
  static ({
    AgentThread thread,
    ({String agent, String model, String effort, bool adopted})? member,
  })?
  resolveOrEnsureThread(Workspace workspace, String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;

    AgentThread? existing;
    for (final thread in workspace.threads) {
      if (idOf(thread) == trimmed) {
        existing = thread;
        break;
      }
    }
    if (existing == null) {
      for (final thread in workspace.threads) {
        if (thread.id == trimmed || thread.record?.id == trimmed) {
          existing = thread;
          break;
        }
      }
    }

    final foundDesc = _lookupWorkerDescriptor(
      workspace,
      trimmed,
      extraIds: existing == null
          ? const []
          : [?existing.id, ?existing.record?.id, idOf(existing)],
    );

    if (existing != null) {
      return (
        thread: existing,
        member: foundDesc == null
            ? null
            : (
                agent: foundDesc.agentId ?? '',
                model: foundDesc.model ?? '',
                effort: foundDesc.effort ?? '',
                adopted: foundDesc.adopted,
              ),
      );
    }

    if (foundDesc == null) return null;
    final projectPath = foundDesc.projectPath ?? foundDesc.cwd;
    final project = (projectPath != null && projectPath.isNotEmpty)
        ? workspace.projectAt(projectPath)
        : (foundDesc.coordinatorProject ??
              workspace.current?.project ??
              workspace.projects.firstOrNull);
    if (project == null) return null;
    final kernel = (foundDesc.agentId == null || foundDesc.agentId!.isEmpty)
        ? null
        : SessionTools.kernelNamed(workspace, foundDesc.agentId!);
    final restored = workspace.ensureOrchestratorWorkerThread(
      project,
      sessionId: foundDesc.sessionId,
      title: foundDesc.title,
      kernel: kernel,
      model: foundDesc.model,
      effort: foundDesc.effort,
      cwd: foundDesc.cwd,
      parentSessionId: foundDesc.parentSessionId,
      workerName: foundDesc.title,
      hideFromSidebar: !foundDesc.adopted,
    );
    if (restored == null) return null;
    return (
      thread: restored,
      member: (
        agent: foundDesc.agentId ?? '',
        model: foundDesc.model ?? '',
        effort: foundDesc.effort ?? '',
        adopted: foundDesc.adopted,
      ),
    );
  }

  static ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? model,
    String? effort,
    String? cwd,
    String? parentSessionId,
    bool adopted,
    Project? coordinatorProject,
  })?
  _lookupWorkerDescriptor(
    Workspace workspace,
    String id, {
    List<String> extraIds = const [],
  }) {
    final candidates = <String>{
      id,
      for (final extra in extraIds)
        if (extra.trim().isNotEmpty) extra.trim(),
    };
    final bridge = SessionTools.orchestratorBridge;
    if (bridge != null) {
      for (final candidate in candidates) {
        final desc = bridge.workerDescriptor(candidate);
        if (desc != null) {
          return (
            sessionId: desc.sessionId,
            title: desc.title,
            projectPath: desc.projectPath,
            agentId: desc.agentId,
            model: desc.model,
            effort: desc.effort,
            cwd: desc.cwd,
            parentSessionId: desc.parentSessionId,
            adopted: desc.adopted,
            coordinatorProject: null,
          );
        }
      }
    }

    for (final thread in workspace.threads) {
      if (!thread.isOpen) continue;
      final runtime = thread.session.orchestratorOrNull;
      if (runtime == null) continue;
      final snap = runtime.snapshot;
      for (final candidate in candidates) {
        final member = snap.memberByNameOrSession(candidate);
        if (member != null &&
            member.sessionId != null &&
            member.sessionId!.isNotEmpty) {
          return (
            sessionId: member.sessionId!,
            title: member.name,
            projectPath: member.projectPath,
            agentId: member.agent,
            model: member.model.isEmpty ? null : member.model,
            effort: member.effort.isEmpty ? null : member.effort,
            cwd: resolveOrchestratorMemberCwd(member, fallbackCwd: runtime.cwd),
            parentSessionId: runtime.sessionId ?? thread.id ?? idOf(thread),
            adopted: member.adopted,
            coordinatorProject: thread.project,
          );
        }
      }
    }

    for (final runtime in OrchestratorRuntimeRegistry.allRuntimes) {
      final snap = runtime.snapshot;
      for (final candidate in candidates) {
        final member = snap.memberByNameOrSession(candidate);
        if (member != null &&
            member.sessionId != null &&
            member.sessionId!.isNotEmpty) {
          return (
            sessionId: member.sessionId!,
            title: member.name,
            projectPath: member.projectPath,
            agentId: member.agent,
            model: member.model.isEmpty ? null : member.model,
            effort: member.effort.isEmpty ? null : member.effort,
            cwd: resolveOrchestratorMemberCwd(member, fallbackCwd: runtime.cwd),
            parentSessionId: runtime.sessionId ?? runtime.boardKey,
            adopted: member.adopted,
            coordinatorProject: null,
          );
        }
      }
    }
    return null;
  }

  @visibleForTesting
  static int get base64EncodeCount => _base64Cache.encodeCount;

  @visibleForTesting
  static int get isolateOffloadCount => _isolateOffloadCount;

  @visibleForTesting
  static void resetSerializationStatsForTest() {
    _base64Cache.resetForTest();
    _isolateOffloadCount = 0;
  }

  final Map<String, _Follow> _follows = {};

  /// The groups the phone has open, each the last of its messages sent.
  final Map<String, int> _groupsOpen = {};

  /// Task outputs the phone watches, by session and task.
  final Map<String, OutputWatch> _watches = {};

  /// In-flight prompt polish requests from the phone, keyed by request id.
  final Map<String, Completer<void>> _polishing = {};
  final Expando<(String, String, String)> _appliedWorkerModels = Expando();
  final Map<ChatSession, VoidCallback> _pendingWorkerModelSyncs =
      Map.identity();
  StreamSubscription<LinkEvent>? _events;
  Timer? _stateTimer;
  Map<String, Object?>? _stateSent;
  bool _stateSending = false;
  bool _stateDirty = false;
  bool _groupDirty = false;
  bool _away = false;
  bool _disposed = false;

  /// Pauses real-time push events ([LinkEvents.state], [LinkEvents.session],
  /// [LinkEvents.group], [LinkEvents.output]) while the phone is in the
  /// background, marking changes dirty and catching up once when it returns.
  void setAway(bool away) {
    if (_disposed || _away == away) return;
    _away = away;
    if (away) {
      if (_stateTimer != null) {
        _stateTimer?.cancel();
        _stateTimer = null;
        _stateDirty = true;
      }
      for (final follow in _follows.values) {
        follow.setAway(true);
      }
      for (final watch in _watches.values) {
        watch.setAway(true);
      }
      return;
    }
    if (_groupDirty) {
      _groupDirty = false;
      _flushGroups();
    }
    for (final follow in _follows.values) {
      follow.setAway(false);
    }
    for (final watch in _watches.values) {
      watch.setAway(false);
    }
    if (_stateDirty) {
      _stateDirty = false;
      _stateChanged();
    }
  }

  /// Triggers a throttled [LinkEvents.state] check (e.g. after async Git
  /// branch refresh finishes).
  void refreshState() => _stateChanged();

  /// Starts telling the phone of changes; what it asks goes to [handle].
  void start() {
    workspace.addListener(_stateChanged);
    bots?.addListener(_stateChanged);
    bots?.groups.addListener(_groupsChanged);
    screenHost?.addListener(_stateChanged);
    _events = peer.events.listen(_event);
    unawaited(peer.done.then((_) => dispose()));
  }

  void _event(LinkEvent event) {
    if (_disposed || event.name != LinkEvents.ack) return;
    if (event.data case {'session': final String id, 'seq': final int seq}) {
      _follows[id]?.ack(seq);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    workspace.removeListener(_stateChanged);
    bots?.removeListener(_stateChanged);
    bots?.groups.removeListener(_groupsChanged);
    screenHost?.removeListener(_stateChanged);
    unawaited(_events?.cancel());
    _events = null;
    _stateTimer?.cancel();
    for (final follow in _follows.values) {
      follow.dispose();
    }
    _follows.clear();
    for (final watch in _watches.values) {
      watch.dispose();
    }
    _watches.clear();
    for (final cancel in _polishing.values) {
      if (!cancel.isCompleted) cancel.complete();
    }
    _polishing.clear();
    for (final entry in _pendingWorkerModelSyncs.entries.toList()) {
      if (!entry.key.isDisposed) entry.key.removeListener(entry.value);
    }
    _pendingWorkerModelSyncs.clear();
  }

  /// A command task's output as it is now; null when there is none.
  Future<String?> _outputOf(Object? session, Object? task) async {
    final thread = _thread(session);
    final path = _task(thread.session, task)?.outputFile;
    if (path == null) return null;
    try {
      return await _filesOf(thread.project).files.read(path, force: true);
    } on Object {
      return null;
    }
  }

  static String _tail(String text) => text.length <= LinkLimits.output
      ? text
      : text.substring(text.length - LinkLimits.output);

  // --- Ids ------------------------------------------------------------------

  /// Each agent's id for the phones: its session's, else one given here
  /// (a new agent's, until it has one), kept for the run. Those given here
  /// are this run's alone: a phone keeps what it had of the last run's
  /// `new-0`, not to be shown as this one's.
  static final Expando<String> _ids = Expando('link id');
  static int _nextId = 0;
  static final _run = DateTime.now().millisecondsSinceEpoch.toRadixString(36);

  static String idOf(AgentThread thread) =>
      _ids[thread] ??= thread.id ?? 'new-$_run-${_nextId++}';

  /// The initial synthetic `new-*` handle assigned to [thread] before its
  /// persistent kernel session id arrived, if any.
  static String? syntheticAliasOf(AgentThread thread) => switch (_ids[thread]) {
    final id? when id.startsWith('new-') => id,
    _ => null,
  };

  /// Read-only alias exposed for Protocol v3 catalog projection.
  static String? aliasOf(AgentThread thread) => _aliasOf(thread);

  /// Maps a [ThreadStatus] to its [LinkSessionStatus] representation without
  /// mutating bridge state.
  static LinkSessionStatus sessionStatusOf(AgentThread thread) =>
      switch (thread.shownStatus) {
        ThreadStatus.needsInput => LinkSessionStatus.needsInput,
        ThreadStatus.running => LinkSessionStatus.running,
        ThreadStatus.unread || ThreadStatus.idle => LinkSessionStatus.idle,
      };

  /// Maps a [ScreenHostService] capability snapshot to its v3 catalog summary.
  static CatalogScreenCapability? catalogScreenCapabilityOf(
    ScreenHostService? screenHost,
  ) {
    final cap = screenHost?.capability();
    if (cap == null) return null;
    return CatalogScreenCapability(
      enabled: cap.enabled,
      canControl: cap.canControl,
      permissionScreen: cap.permissionScreen,
      permissionInput: cap.permissionInput,
      viewing: cap.viewing,
    );
  }

  /// Resolves a tool-level session identifier to the stable handle exposed to
  /// paired clients ([idOf]).
  static String phoneSessionOf(Workspace workspace, String id) =>
      switch (SessionTools.threadOf(workspace, id)) {
        final thread? => idOf(thread),
        null => id,
      };

  /// [thread]'s session's own id, when the phones know it by another
  /// ([idOf]: given before it had a session, and kept for the run). That
  /// is what the agents' tools call it ([SessionTools.idOf]), and so what
  /// a bot writes in a card of its chat: the phone takes either.
  static String? _aliasOf(AgentThread thread) => switch (thread.id) {
    final id? when id != idOf(thread) => id,
    _ => null,
  };

  /// A conversation's id ([SessionTools.idOf]: its session's, kept across
  /// runs) as the phones know it ([idOf]): a new agent's, given here, until
  /// the run ends.
  String _phoneSession(String id) =>
      switch (SessionTools.threadOf(workspace, id)) {
        final thread? => idOf(thread),
        null => id,
      };

  /// Captures the prompt in the phone's window. Recheck its position after
  /// each await as the desktop may have loaded earlier turns meanwhile.
  int Function() _editTarget(AgentThread thread, Map<String, Object?> params) {
    final session = thread.session;
    if (!session.canEditMessages) {
      throw const LinkRemoteException(
        LinkErrors.unsupported,
        'This agent cannot go back',
      );
    }
    const missing = LinkRemoteException(
      LinkErrors.notFound,
      'No message there',
    );
    final offset = params['index'];
    if (offset is! int || offset < 0) throw missing;
    final index = (_follows[idOf(thread)]?.from ?? 0) + offset;
    bool isPrompt(int at) =>
        at >= 0 &&
        at < session.itemCount &&
        session.itemAt(at) is UserMessageItem;
    if (!isPrompt(index)) throw missing;
    final id = session.itemIdAt(index);
    return () {
      if (session.isDisposed ||
          !identical(thread.session, session) ||
          !workspace.threads.contains(thread)) {
        throw missing;
      }
      // Only the fixed history prefix uses a position in place of an ID.
      final at = id == null ? index : session.indexOfItem(id);
      if (at == null || !isPrompt(at) || session.itemIdAt(at) != id) {
        throw missing;
      }
      return at;
    };
  }

  bool _allowsOrchestrator(AgentThread thread) =>
      allowsOrchestratorFor(workspace, thread, bots: bots);

  void _cancelPendingWorkerModelSync(ChatSession session) {
    final listener = _pendingWorkerModelSyncs.remove(session);
    if (listener != null && !session.isDisposed) {
      session.removeListener(listener);
    }
  }

  /// Syncs an orchestrator member's recorded `(agent, model, effort)` onto
  /// [worker]'s [ChatSession] so mobile displays the worker's own model and
  /// thinking effort (mirroring desktop PR #1987).
  void _syncOrchestratorWorkerModel(
    AgentThread worker,
    ({String agent, String model, String effort, bool adopted})? member,
  ) {
    if (member == null || member.adopted) return;
    final agent = member.agent.trim();
    final model = member.model.trim();
    final effort = member.effort.trim();
    if (agent.isEmpty && model.isEmpty && effort.isEmpty) return;
    final session = worker.session;
    if (session.isDisposed || session.isStreaming) return;
    final spec = (agent, model, effort);
    if (_appliedWorkerModels[session] == spec) return;

    _cancelPendingWorkerModelSync(session);

    bool applyNow() {
      if (session.isDisposed || session.isStreaming) return true;
      if (session.models == null) return false;
      final bridge = SessionTools.orchestratorBridge;
      if (bridge != null && agent.isNotEmpty) {
        bridge.selectModelForAgent(
          session,
          agent,
          model.isEmpty ? null : model,
          effort: effort.isEmpty ? null : effort,
        );
      } else {
        session.selectModelAndEffort(
          agentId: agent.isEmpty ? null : agent,
          modelId: model.isEmpty ? null : model,
          effortId: effort.isEmpty ? null : effort,
        );
      }
      _appliedWorkerModels[session] = spec;
      return true;
    }

    if (applyNow()) return;
    late final VoidCallback listener;
    listener = () {
      if (_disposed || session.isDisposed) {
        _cancelPendingWorkerModelSync(session);
        return;
      }
      if (applyNow()) {
        _cancelPendingWorkerModelSync(session);
      }
    };
    _pendingWorkerModelSyncs[session] = listener;
    session.addListener(listener);
  }

  AgentThread _thread(Object? id) {
    if (id is String) {
      for (final thread in workspace.threads) {
        if (idOf(thread) == id) return thread;
      }
      for (final thread in workspace.threads) {
        if (thread.id == id || thread.record?.id == id) return thread;
      }
    }
    throw LinkRemoteException(LinkErrors.notFound, 'No agent $id');
  }

  ({
    AgentThread thread,
    ({String agent, String model, String effort, bool adopted})? member,
  })
  _threadOrEnsure(Object? id) {
    if (id is String) {
      if (resolveOrEnsureThread(workspace, id) case final resolved?) {
        return resolved;
      }
    }
    throw LinkRemoteException(LinkErrors.notFound, 'No agent $id');
  }

  /// The project [id] (its path), one of those the phone is told of: no
  /// other folder of the machine is.
  Project _project(Object? id) {
    if (id is String) {
      for (final project in workspace.sidebarProjects) {
        if (project.path == id) return project;
      }
    }
    throw LinkRemoteException(LinkErrors.notFound, 'No project $id');
  }

  /// Where the files [params] ask for are: a project's, or a bot's (its
  /// folder, where its agent works; any file by its full path).
  Project _filesProject(Map<String, Object?> params) => switch (params['bot']) {
    final Object id => workspace.projectAt(_bot(id).folder),
    _ => _project(params['project']),
  };

  final Map<String, ProjectFiles> _files = {};

  ProjectFiles _filesOf(Project project) =>
      _files[project.path] ??= filesOf(project);

  // --- State ----------------------------------------------------------------

  LinkState state() {
    final projects = workspace.sidebarProjects;
    final listed = projects.toSet();
    final threads = [
      for (final thread in workspace.threads)
        if (!thread.archived &&
            listed.contains(thread.project) &&
            workspace.listsInSidebar(thread))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final l10n = workspace.l10n();
    return LinkState(
      device: device(),
      projects: [
        for (final project in projects)
          ProjectInfo(
            id: project.path,
            name: project.name,
            path: project.root,
            branch: branchOf?.call(project),
            icon: workspace.iconOf(project)?.toJson(),
            pinned: workspace.isPinnedProject(project),
          ),
      ],
      sessions: [
        for (final thread in threads.take(maxSessions))
          SessionSummary(
            id: idOf(thread),
            alias: _aliasOf(thread),
            project: thread.project.path,
            title: thread.localizedTitle(l10n),
            updatedAt: thread.updatedAt,
            status: switch (thread.shownStatus) {
              ThreadStatus.needsInput => LinkSessionStatus.needsInput,
              ThreadStatus.running => LinkSessionStatus.running,
              ThreadStatus.unread ||
              ThreadStatus.idle => LinkSessionStatus.idle,
            },
            unread: thread.status == ThreadStatus.unread,
            pinned: thread.pinned,
            model: thread.isOpen
                ? thread.session.selected(KernelChoiceKind.model)
                : null,
            mode: thread.isOpen ? wireModeOf(thread.session) : null,
            permission: thread.isOpen
                ? thread.session.selected(KernelChoiceKind.permission)
                : null,
          ),
      ],
      bots: [
        if (bots case final bots?)
          for (final bot in bots.bots) _linkBot(bots, bot),
      ],
      groups: [
        if (bots?.groups case final groups?)
          for (final group in groups.groups) _linkGroup(groups, group),
      ],
      screen: screenHost?.capability(),
    );
  }

  LinkGroup _linkGroup(BotGroups groups, BotGroup group) {
    final last = groups.messages(group.id).lastOrNull;
    return LinkGroup(
      id: group.id,
      name: group.name,
      members: group.members,
      typing: groups.typing(group.id),
      unread: groups.unread(group.id),
      last: last,
      updatedAt: last?.at ?? group.created,
      holder: groups.relay(group.id).holder,
      passesLeft: groups.relay(group.id).left,
      passes: group.passes,
      rules: group.rules,
      gap: group.gap,
    );
  }

  /// The groups changed: what came of those open sent, read as it comes;
  /// the state told.
  void _groupsChanged() {
    if (_disposed) return;
    if (_away) {
      _groupDirty = true;
      _stateDirty = true;
      return;
    }
    _flushGroups();
    _stateChanged();
  }

  void _flushGroups() {
    final groups = bots?.groups;
    if (groups == null) return;
    for (final MapEntry(key: id, value: sent) in [..._groupsOpen.entries]) {
      final fresh = [
        for (final message in groups.messages(id))
          if (message.seq > sent) message,
      ];
      if (fresh.isEmpty) continue;
      _groupsOpen[id] = fresh.last.seq;
      groups.seen(id);
      peer.emit(LinkEvents.group, {
        'group': id,
        'messages': [for (final message in fresh) message.toJson()],
      });
    }
  }

  BotGroups _groups() => _bots().groups;

  BotGroup _group(Object? id) =>
      switch (id) {
        final String id => _groups().byId(id),
        _ => null,
      } ??
      (throw LinkRemoteException(LinkErrors.notFound, 'No group $id'));

  /// [group]'s messages, [count] at most, before the [before]th if given.
  Map<String, Object?> _groupPage(
    BotGroup group, {
    int? before,
    int count = 50,
  }) {
    final all = [
      for (final message in _groups().messages(group.id))
        if (before == null || message.seq < before) message,
    ];
    final from = all.length > count ? all.length - count : 0;
    return {
      'messages': [for (final message in all.skip(from)) message.toJson()],
      'more': from > 0,
    };
  }

  LinkBot _linkBot(Bots bots, Bot bot) {
    final existing = bots.threadOf(bot);
    final existingSession = existing == null ? null : idOf(existing);
    // Read as it comes, while the phone follows it.
    if (existingSession != null && _follows.containsKey(existingSession)) {
      bots.seen(bot);
    }
    final summary = bots.summary(bot);
    final session = summary.thread == null ? null : idOf(summary.thread!);
    return LinkBot(
      id: bot.id,
      name: bot.name,
      avatar: bot.avatar,
      gender: bot.gender,
      signature: bot.signature,
      identity: bot.identity,
      style: bot.style,
      abilities: bot.abilities,
      proactive: bot.proactive,
      model: summary.model,
      assistant: bot.assistant,
      chatOnly: bot.chatOnly,
      writesFirst: bot.writesFirst,
      session: session,
      status: summary.typing ? BotStatus.typing : BotStatus.idle,
      unread: summary.unread,
      last: summary.lastLine,
      // Its chat's, not its groups'.
      updatedAt: summary.chattedAt,
      notices: bots.notices(bot),
    );
  }

  Bots _bots() =>
      bots ??
      (throw const LinkRemoteException(LinkErrors.unsupported, 'No bots'));

  Bot _bot(Object? id) =>
      switch (id) {
        final String id => _bots().byId(id),
        _ => null,
      } ??
      (throw LinkRemoteException(LinkErrors.notFound, 'No bot $id'));

  void _stateChanged() {
    if (_disposed) return;
    _refollow();
    final urgent =
        _away &&
        hasPushToken != null &&
        !hasPushToken!() &&
        workspace.threads.any((t) => t.shownStatus == ThreadStatus.needsInput);
    if ((_away && !urgent) || _stateSending) {
      _stateDirty = true;
      return;
    }
    if (_stateTimer != null) return;
    _stateTimer = Timer(throttle, _sendState);
  }

  void _sendState() {
    _stateTimer = null;
    final urgent =
        _away &&
        hasPushToken != null &&
        !hasPushToken!() &&
        workspace.threads.any((t) => t.shownStatus == ThreadStatus.needsInput);
    if (_disposed || (_away && !urgent) || _stateSending) {
      if (_away && !_disposed) _stateDirty = true;
      return;
    }
    final json = state().toJson();
    if (_stateSent != null && _jsonEquals(json, _stateSent)) return;
    _stateSent = json;
    _stateSending = true;
    _stateDirty = false;
    unawaited(
      peer.emit(LinkEvents.state, json).whenComplete(() {
        _stateSending = false;
        if (_stateDirty && !_disposed && !_away) {
          _stateDirty = false;
          _stateChanged();
        }
      }),
    );
  }

  /// Follows anew the agents whose conversation was opened again (see
  /// [Workspace.reload]): the phone sent all of it, as when it opened it.
  void _refollow() {
    for (final MapEntry(key: id, value: follow) in [..._follows.entries]) {
      final AgentThread thread;
      try {
        thread = _thread(id);
      } on LinkRemoteException {
        continue;
      }
      if (!thread.isOpen || identical(thread.session, follow.session)) {
        continue;
      }
      final wasAttached = follow.isAttached;
      follow.dispose();
      final fresh = _follows[id] = follow.over(thread.session);
      if (wasAttached || thread.session.needsPrepareForOpen) {
        fresh.activate();
      } else {
        unawaited(thread.session.ensureReview());
      }
      if (_away) {
        fresh.deferFull();
      } else {
        final wire = fresh.start();
        peer.emit(LinkEvents.session, wire);
      }
    }
  }

  // --- Requests -------------------------------------------------------------

  /// The phones' messages taken, by phone and message id, with what they
  /// were answered: for the last [_takenKept], whatever the connection.
  static final Map<String, Future<Object?>> _taken = {};
  static const _takenKept = 200;

  /// Where the user writes to [thread] from, as its agent is told: the
  /// phone; for a bot, nothing (its prompt has it so already).
  UserPlace? _from(AgentThread thread) =>
      bots?.botAt(thread.project.path) == null ? UserPlace.phone : null;

  /// Sends [params]' message ([LinkMethods.send]).
  Future<Object?> _send(Map<String, Object?> params) async {
    final text = (params['text'] as String? ?? '').trim();
    if (text.isEmpty && _images(params['images']).isEmpty) return null;
    final images = await _compacted(params['images']);
    final AgentThread thread;
    var notes = const <String>[];
    if (params['bot'] case final Object id) {
      // Its conversation, whichever it is now: the last run's, once
      // listed, not another started.
      if (workspace.loading) await workspace.loaded;
      final bot = _bot(id);
      thread = _bots().threadFor(bot);
      // What the user might say next, as the phone's switch has it.
      notes = _bots().suggestionNotes(bot, wanted: params['suggest'] == true);
    } else if (params['session'] case final Object id) {
      thread = _thread(id);
    } else if (params['project'] case final String path) {
      thread = workspace.startAgent(_project(path));
    } else {
      throw const LinkRemoteException(
        LinkErrors.notFound,
        'No agent nor project',
      );
    }
    final session = thread.session;
    if (!session.canSend) {
      throw const LinkRemoteException('busy', 'The agent is at work');
    }
    _follows[idOf(thread)]?.activate();
    final turnId = session.send(
      _message(thread, params, images),
      now: params['now'] == true,
      from: _from(thread),
      notes: notes,
      fromUser: true,
    );
    return {'session': idOf(thread), 'turn': ?turnId};
  }

  Future<Object?> handle(String method, Map<String, Object?> params) async {
    switch (method) {
      case LinkMethods.ping:
        return linkPingReply();
      case LinkMethods.state:
        final sw = Stopwatch()..start();
        final linkState = state();
        final json = linkState.toJson();
        _stateSent = json;
        if (EventLog.current != null) {
          final bytes = _estimateJsonSizeBounded(json);
          appEvent(
            'link',
            'rpc state ms=${sw.elapsedMilliseconds} bytes=$bytes '
                'projects=${linkState.projects.length} '
                'sessions=${linkState.sessions.length} '
                'bots=${linkState.bots.length} '
                'groups=${linkState.groups.length}',
          );
        }
        return json;
      case LinkMethods.open:
        final sw = Stopwatch()..start();
        final resolved = _threadOrEnsure(params['session']);
        final thread = resolved.thread;
        final id = idOf(thread);
        if (bots?.botAt(thread.project.path) case final bot?) {
          bots!.seen(bot);
        }
        _syncOrchestratorWorkerModel(thread, resolved.member);
        final previous = _follows.remove(id);
        final sameSession =
            previous != null && identical(previous.session, thread.session);
        final carryAttach = sameSession ? previous.takeAttachment() : false;
        previous?.dispose();
        final window = params['window'] as int?;
        final have = [
          for (final digest in (params['have'] as List?) ?? const [])
            if (digest is String) digest,
        ];
        final follow = _follows[id] = _Follow(
          id: id,
          workspace: workspace,
          session: thread.session,
          peer: peer,
          throttle: throttle,
          window: window,
          pathOf: (full) => _phonePath(thread.project, full),
          sessionOf: _phoneSession,
          allowOrchestrator: () => _allowsOrchestrator(thread),
          quota: quota,
          acks: acks,
          maxInFlight: maxInFlight,
          historyWaitTimeout: historyWaitTimeout,
          hasPushToken: hasPushToken,
          attached: carryAttach,
        )..setAway(_away);
        if (thread.session.needsPrepareForOpen) {
          follow.activate();
        } else {
          unawaited(thread.session.ensureReview());
        }
        final wire = await follow.startAsync(have: have);
        if (EventLog.current != null) {
          final bytes = _estimateJsonSizeBounded(wire);
          final items = switch (wire['items']) {
            final List list => list.length,
            _ => 0,
          };
          appEvent(
            'link',
            'rpc open ms=${sw.elapsedMilliseconds} bytes=$bytes '
                'window=${window ?? -1} have=${have.length} items=$items '
                'waitedHistoryMs=${follow.waitedHistoryMs}',
          );
        }
        return wire;
      case LinkMethods.earlier:
        final sw = Stopwatch()..start();
        final follow = _follows[params['session']];
        if (follow == null) {
          throw LinkRemoteException(
            LinkErrors.notFound,
            'No agent ${params['session']} followed',
          );
        }
        final count = params['count'] as int? ?? 50;
        final result = await follow.earlier(count);
        if (EventLog.current != null) {
          final bytes = _estimateJsonSizeBounded(result);
          final items = switch (result['items']) {
            final List list => list.length,
            _ => 0,
          };
          appEvent(
            'link',
            'rpc earlier ms=${sw.elapsedMilliseconds} bytes=$bytes '
                'count=$count items=$items',
          );
        }
        return result;
      case LinkMethods.quota:
        final thread = _thread(params['session']);
        await quota?.refresh(thread.session);
        return null;
      case LinkMethods.close:
        if (params['session'] case final String id) {
          _follows.remove(id)?.dispose();
        }
        return null;
      case LinkMethods.send:
        // Sent again (its answer lost on the way, the connection dropped):
        // answered as it was, not taken twice.
        final key = switch (params['id']) {
          final String id => '${peer.remote}/$id',
          _ => null,
        };
        if (key == null) return _send(params);
        if (_taken[key] case final taken?) return taken;
        final taking = _taken[key] = _send(params);
        if (_taken.length > _takenKept) _taken.remove(_taken.keys.first);
        try {
          return await taking;
        } on Object {
          // Not taken (the agent busy…): it may be sent again.
          _taken.remove(key);
          rethrow;
        }
      case LinkMethods.edit:
        final thread = _thread(params['session']);
        final requireIndex = _editTarget(thread, params);
        final images = await _compacted(params['images']);
        final index = requireIndex();
        final message = _message(thread, params, images);
        if (message.isEmpty) return null;
        _follows[idOf(thread)]?.activate();
        thread.session.editMessage(
          index,
          message,
          from: _from(thread),
          revertFiles: params['revertFiles'] == true,
        );
        return null;
      case LinkMethods.rewindPlan:
        final thread = _thread(params['session']);
        final requireIndex = _editTarget(thread, params);
        await thread.session.ensureReview();
        final files = await thread.session.rewindPlanAt(requireIndex());
        requireIndex(); // The prompt must still exist when the plan arrives.
        return {
          'files': [
            for (final file in files)
              {'name': file.name, 'outcome': file.outcome.name},
          ],
          'setting': RewindFilesSetting.current().name,
        };
      case LinkMethods.stop:
        final session = _thread(params['session']).session;
        if (session.runningOrchestratorMemberCount > 0 &&
            !session.isStreaming) {
          session.stopOrchestratorMembers();
        } else {
          session.stop();
        }
        return null;
      case LinkMethods.cancelQueued:
        final session = _thread(params['session']).session;
        final id = params['id'];
        if (id is! String) {
          throw const LinkRemoteException('bad', 'No queued message id');
        }
        return {'cancelled': await session.cancelQueued(id)};
      case LinkMethods.sendQueuedNow:
        final thread = _thread(params['session']);
        final session = thread.session;
        final id = params['id'];
        if (id is! String) {
          throw const LinkRemoteException('bad', 'No queued message id');
        }
        _follows[idOf(thread)]?.activate();
        session.sendQueuedNow(id);
        return null;
      case LinkMethods.moveQueued:
        final session = _thread(params['session']).session;
        final id = params['id'];
        final index = params['index'];
        if (id is! String || index is! int) {
          throw const LinkRemoteException('bad', 'Bad queued move');
        }
        session.moveQueued(id, index);
        return null;
      case LinkMethods.setQueuedHeld:
        final thread = _thread(params['session']);
        final session = thread.session;
        final id = params['id'];
        final held = params['held'];
        if (id is! String || held is! bool) {
          throw const LinkRemoteException('bad', 'Bad queued hold');
        }
        if (!held) _follows[idOf(thread)]?.activate();
        final updatedId = await session.setQueuedHeld(id, held: held);
        return {'changed': updatedId != null, 'id': ?updatedId};
      case LinkMethods.answer:
        final session = _thread(params['session']).session;
        final pending = session.pendingInteraction;
        final answer = InteractionCodec.decodeAnswer(params['answer']);
        if (pending == null || pending.id != params['request']) {
          throw const LinkRemoteException(
            LinkErrors.notFound,
            'Nothing is asked',
          );
        }
        if (answer == null) {
          throw const LinkRemoteException('bad', 'Not an answer');
        }
        _follows[params['session']]?.activate();
        session.answer(answer);
        return null;
      case LinkMethods.startPlan:
        final session = _thread(params['session']).session;
        if (session.awaitingPlan == null) {
          throw const LinkRemoteException(
            LinkErrors.notFound,
            'No plan awaits',
          );
        }
        if (!session.canStartPlan) {
          throw const LinkRemoteException('busy', 'The agent is at work');
        }
        _follows[params['session']]?.activate();
        session.startPlan(workspace.l10n().planStartMessage);
        return null;
      case LinkMethods.choose:
        final thread = _thread(params['session']);
        final kind = params['kind'] as String? ?? '';
        final option = params['option'] as String? ?? '';
        final bot = bots?.botAt(thread.project.path);
        // A bot's agent asks nothing and works as one: only its model,
        // and how it thinks, are the user's to pick.
        if (bot != null && (kind == 'mode' || kind == 'permission')) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'A bot works as it does',
          );
        }
        if (kind == 'mode' &&
            (option == orchestratorWireMode || option == orchestratorModeId) &&
            !_allowsOrchestrator(thread)) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Orchestrator mode is not allowed for this session',
          );
        }
        if (kind == 'account') {
          final result = await quota?.activateAccount(thread.session, option);
          if (result == null) {
            throw const LinkRemoteException(
              LinkErrors.unsupported,
              'Account switching is not supported for this session',
            );
          }
          if (!result.ok) {
            throw LinkRemoteException(
              'failed',
              result.message?.resolve('en') ?? 'Failed to switch account',
            );
          }
          return null;
        }
        if (kind == 'balance') {
          final result = await quota?.setBalance(thread.session, option);
          if (result == null) {
            throw const LinkRemoteException(
              LinkErrors.unsupported,
              'Account balancing is not supported for this session',
            );
          }
          if (!result.ok) {
            throw LinkRemoteException(
              'failed',
              result.message?.resolve('en') ??
                  'Failed to update balance strategy',
            );
          }
          return null;
        }
        _follows[idOf(thread)]?.activate();
        _choose(thread.session, kind, option);
        if (kind == 'mode') {
          _stateChanged();
        }
        if (kind == 'model') {
          if (bot != null) {
            if (thread.session.models?.selected.id case final model?) {
              bots!.setModel(bot, model);
            }
          }
          unawaited(
            quota?.refresh(thread.session, force: false).catchError((_) {}),
          );
        }
        return null;
      case LinkMethods.rename:
        workspace.rename(
          _thread(params['session']),
          params['title'] as String? ?? '',
        );
        return null;
      case LinkMethods.pin:
        workspace.setPinned(
          _thread(params['session']),
          params['pinned'] == true,
        );
        return null;
      case LinkMethods.pinProject:
        workspace.setPinnedProject(
          _project(params['project']),
          params['pinned'] == true,
        );
        return null;
      case LinkMethods.archive:
        workspace.setArchived(_thread(params['session']), true);
        return null;
      case LinkMethods.delete:
        workspace.delete(_thread(params['session']));
        return null;
      case LinkMethods.hideProject:
        workspace.hideProject(_project(params['project']));
        return null;
      case LinkMethods.keep:
        final session = _thread(params['session']).session;
        await session.ensureReview();
        switch (_paths(params, session)) {
          case null:
            session.keepAllChanges();
          case final paths:
            session.keepChanges([
              for (final change in session.fileChanges)
                if (paths.contains(change.path)) change,
            ]);
        }
        return null;
      case LinkMethods.undo:
        final session = _thread(params['session']).session;
        await session.ensureReview();
        switch (_paths(params, session)) {
          case null:
            session.undoAllChanges?.call();
          case final paths:
            session.undoChanges?.call([
              for (final change in session.fileChanges)
                if (paths.contains(change.path)) change,
            ]);
        }
        return null;
      case LinkMethods.stopTask:
        final session = _thread(params['session']).session;
        if (params['agent'] case final String agent) {
          session.stopOf(agent)?.call();
          return null;
        }
        final task = _task(session, params['task']);
        if (task != null && session.canStopTask(task)) session.stopTask(task);
        return null;
      case LinkMethods.output:
        final text = await _outputOf(params['session'], params['task']);
        return {'text': _tail(text ?? '')};
      case LinkMethods.watchOutput:
        final session = params['session'];
        final task = params['task'];
        if (session is! String || task is! String) {
          throw const LinkRemoteException('bad', 'No session or task');
        }
        final key = '$session\n$task';
        _watches.remove(key)?.dispose();
        final text = await _outputOf(session, task) ?? '';
        if (_disposed) return {'text': '', 'offset': 0};
        _watches[key] = OutputWatch(
          session: session,
          task: task,
          text: text,
          read: () => _outputOf(session, task),
          emit: (output) => peer.emit(LinkEvents.output, output.toJson()),
          every: outputEvery,
        )..setAway(_away);
        return {'text': _tail(text), 'offset': text.length};
      case LinkMethods.unwatchOutput:
        _watches.remove('${params['session']}\n${params['task']}')?.dispose();
        return null;
      case LinkMethods.files:
        return _listFiles(_project(params['project']));
      case LinkMethods.folder:
        return _listFolder(
          _project(params['project']),
          params['path'] as String? ?? '',
        );
      case LinkMethods.read:
        return _readFile(
          _filesProject(params),
          params['path'] as String? ?? '',
        );
      case LinkMethods.image:
        return _readImage(
          _filesProject(params),
          params['path'] as String? ?? '',
          stamp: params['stamp'] as String?,
        );
      case LinkMethods.download:
        return _download(
          _filesProject(params),
          params['path'] as String? ?? '',
          pieces: params['pieces'] == true,
          offset: (params['offset'] as num?)?.toInt() ?? 0,
          expectedSize: (params['expectedSize'] as num?)?.toInt(),
        );
      case LinkMethods.upload:
        return _upload(_filesProject(params), params);
      case LinkMethods.uploadPieces:
        return _uploadPieces(_filesProject(params), params);
      case LinkMethods.extensions:
        return {
          'items': [for (final item in await _extensions()) item.toJson()],
        };
      case LinkMethods.draft:
        return {
          'session': idOf(workspace.startAgent(_project(params['project']))),
        };
      case LinkMethods.saveBot:
        final bots = _bots();
        final saved = bots.save(
          id: params['bot'] as String?,
          name: params['name'] as String? ?? '',
          avatar: params['avatar'] as String?,
          gender: params['gender'] as String? ?? '',
          signature: params['signature'] as String? ?? '',
          identity: params['identity'] as String? ?? '',
          style: params['style'] as String? ?? '',
          abilities: {
            for (final name in (params['abilities'] as List?) ?? const [])
              ?BotAbility.values.asNameMap()[name],
          },
          proactive: switch (params['proactive']) {
            final Map<String, Object?> json => BotProactive.fromJson(json),
            _ => const BotProactive(),
          },
          avatarImage: _avatarImage(params['avatarImage']),
          // Not said (a phone from before): as it was.
          chatOnly: params['chatOnly'] as bool?,
          writesFirst: params['writesFirst'] as bool?,
        );
        return {'bot': _linkBot(bots, saved).toJson()};
      case LinkMethods.botAvatar:
        final image = _bots().avatarImage(_bot(params['bot']));
        if (image == null) {
          throw const LinkRemoteException(LinkErrors.notFound, 'No picture');
        }
        return {
          'type': image.type,
          'data': await _base64Cache.encodeAsync(image.bytes),
        };
      case LinkMethods.deleteBot:
        final bot = _bot(params['bot']);
        if (bot.assistant) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'The assistant stays',
          );
        }
        _bots().delete(bot.id);
        return null;
      case LinkMethods.clearBotChat:
        _bots().clearChat(_bot(params['bot']));
        return null;
      case LinkMethods.botMemory:
        final bot = _bot(params['bot']);
        return {'text': _bots().memory(bot), 'self': _bots().selfNotes(bot)};
      case LinkMethods.setBotMemory:
        _bots().setMemory(_bot(params['bot']), params['text'] as String? ?? '');
        return null;
      case LinkMethods.setBotSelf:
        _bots().setSelfNotes(
          _bot(params['bot']),
          params['text'] as String? ?? '',
          restart: true,
        );
        return null;
      case LinkMethods.saveGroup:
        final group = _groups().save(
          id: params['group'] as String?,
          name: params['name'] as String? ?? '',
          members: [
            for (final member in (params['members'] as List?) ?? const [])
              if (member is String) member,
          ],
          passes: (params['passes'] as num?)?.toInt(),
          rules: params['rules'] as String?,
          gap: (params['gap'] as num?)?.toInt(),
        );
        return {'group': _linkGroup(_groups(), group).toJson()};
      case LinkMethods.deleteGroup:
        _groups().delete(_group(params['group']).id);
        _groupsOpen.remove(params['group']);
        return null;
      case LinkMethods.openGroup:
        final group = _group(params['group']);
        _groupsOpen[group.id] =
            _groups().messages(group.id).lastOrNull?.seq ?? 0;
        _groups().seen(group.id);
        return _groupPage(group, count: params['count'] as int? ?? 50);
      case LinkMethods.earlierGroup:
        return _groupPage(
          _group(params['group']),
          before: params['before'] as int?,
          count: params['count'] as int? ?? 50,
        );
      case LinkMethods.closeGroup:
        _groupsOpen.remove(params['group']);
        return null;
      case LinkMethods.sendGroup:
        final group = _group(params['group']);
        final text = (params['text'] as String? ?? '').trim();
        final images = _images(params['images']);
        if (text.isEmpty && images.isEmpty) return null;
        final key = switch (params['id']) {
          final String id => '${peer.remote}/group/$id',
          _ => null,
        };
        if (key != null) {
          if (_taken[key] case final taken?) return taken;
        }
        // Kept before its pictures are made smaller: one sent again
        // meanwhile is answered as it, not taken twice.
        final answer = () async {
          final compacted = await Future.wait(images.map(compactImage));
          return <String, Object?>{
            'seq': _groups().send(
              group.id,
              text: text,
              images: compacted,
              ref: (params['ref'] as num?)?.toInt(),
            ),
          };
        }();
        if (key == null) return answer;
        _taken[key] = answer;
        if (_taken.length > _takenKept) _taken.remove(_taken.keys.first);
        try {
          return await answer;
        } on Object {
          // Not taken: it may be sent again.
          _taken.remove(key);
          rethrow;
        }
      case LinkMethods.groupImage:
        final image = _groups().image(
          _group(params['group']).id,
          params['image'] as String? ?? '',
        );
        if (image == null) {
          throw LinkRemoteException(
            LinkErrors.notFound,
            'No picture ${params['image']}',
          );
        }
        return {
          'type': image.type,
          'data': await _base64Cache.encodeAsync(image.bytes),
        };
      case LinkMethods.setMe:
        String text(String key) => switch (params[key]) {
          final String value => value.trim(),
          _ => '',
        };
        _bots().setMe(
          BotUser(
            name: text('name'),
            gender: text('gender'),
            signature: text('signature'),
          ),
          _avatarImage(params['picture']),
        );
        return null;
      case LinkMethods.icon:
        final id = params['id'];
        final image = id is String ? workspace.icons[id] : null;
        if (image == null) {
          throw LinkRemoteException(LinkErrors.notFound, 'No icon $id');
        }
        return {
          'kind': image.kind.name,
          'data': await _base64Cache.encodeAsync(image.bytes),
        };
      case LinkMethods.screenStatus:
        final host = screenHost;
        if (host == null) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Remote screen is not supported',
          );
        }
        return host.getStatus();
      case LinkMethods.screenClipboardRead:
        final host = screenHost;
        if (host == null) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Remote screen is not supported',
          );
        }
        return {'text': await host.readClipboard()};
      case LinkMethods.screenClipboardWrite:
        final host = screenHost;
        if (host == null) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Remote screen is not supported',
          );
        }
        final text = params['text'] as String? ?? '';
        final ok = await host.writeClipboard(
          text,
          paste: params['paste'] == true,
        );
        return {'ok': ok};
      case LinkMethods.screenListModes:
        final host = screenHost;
        if (host == null) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Remote screen is not supported',
          );
        }
        final displayId = (params['displayId'] as num?)?.toInt();
        return host.listDisplayModes(displayId: displayId);
      case LinkMethods.screenSetResolution:
        final host = screenHost;
        if (host == null) {
          throw const LinkRemoteException(
            LinkErrors.unsupported,
            'Remote screen is not supported',
          );
        }
        final displayId = (params['displayId'] as num?)?.toInt();
        final width = (params['width'] as num?)?.toInt() ?? 0;
        final height = (params['height'] as num?)?.toInt() ?? 0;
        return host.setDisplayResolution(
          displayId: displayId,
          width: width,
          height: height,
        );
      case LinkMethods.polishPrompt:
        return _polishPrompt(params);
      case LinkMethods.cancelPolishPrompt:
        if (params['id'] case final String id when id.isNotEmpty) {
          final cancel = _polishing.remove(id);
          if (cancel != null && !cancel.isCompleted) cancel.complete();
        }
        return null;
      case orchestratorSnapshotMethod:
        final sessionParam =
            (params['session'] ?? params['sessionId']) as String?;
        final boardKeyParam = params['boardKey'] as String?;
        final board = resolveOrchestratorBoard(
          workspace,
          sessionId: sessionParam,
          boardKey: boardKeyParam,
        );
        if (board == null) {
          return {'found': false, 'snapshot': null};
        }
        board.runtime.invalidateLiveSnapshot();
        return {
          'found': true,
          'snapshot': encodeOrchestratorBoard(
            workspace,
            sessionId: board.sessionId,
            runtime: board.runtime,
          ),
        };
      case orchestratorStopMemberMethod:
        final sessionParam =
            (params['session'] ?? params['sessionId']) as String?;
        final boardKeyParam = params['boardKey'] as String?;
        final board = resolveOrchestratorBoard(
          workspace,
          sessionId: sessionParam,
          boardKey: boardKeyParam,
        );
        if (board == null) {
          throw LinkRemoteException(
            LinkErrors.notFound,
            'No orchestrator board ${sessionParam ?? boardKeyParam}',
          );
        }
        await stopOrchestratorMember(
          workspace,
          board.runtime,
          member: params['member'] as String?,
        );
        return {
          'ok': true,
          'snapshot': encodeOrchestratorBoard(
            workspace,
            sessionId: board.sessionId,
            runtime: board.runtime,
          ),
        };
      case orchestratorRetryCoordinatorMethod:
        final sessionParam =
            (params['session'] ?? params['sessionId']) as String?;
        final boardKeyParam = params['boardKey'] as String?;
        final board = resolveOrchestratorBoard(
          workspace,
          sessionId: sessionParam,
          boardKey: boardKeyParam,
        );
        if (board == null) {
          throw LinkRemoteException(
            LinkErrors.notFound,
            'No orchestrator board ${sessionParam ?? boardKeyParam}',
          );
        }
        _follows[board.sessionId]?.activate();
        await board.runtime.resumeMember(
          orchestratorCoordinatorName,
          text: params['text'] as String?,
        );
        return {
          'ok': true,
          'snapshot': encodeOrchestratorBoard(
            workspace,
            sessionId: board.sessionId,
            runtime: board.runtime,
          ),
        };
    }
    throw LinkRemoteException('unknown', 'No such request: $method');
  }

  Future<Map<String, Object?>> _polishPrompt(
    Map<String, Object?> params,
  ) async {
    final text = params['text'] as String? ?? '';
    final asked = composerPolishText(text);
    if (!asked.hasWords) return {'text': text};

    AgentThread? thread;
    if (params['session'] case final String sessionId
        when sessionId.isNotEmpty) {
      for (final candidate in workspace.threads) {
        if (idOf(candidate) == sessionId) {
          thread = candidate;
          break;
        }
      }
    }
    String? location = thread?.session.kernelContext.cwd;
    if (location == null) {
      if (params['project'] case final String projectId
          when projectId.isNotEmpty) {
        for (final project in workspace.sidebarProjects) {
          if (project.path == projectId) {
            location = project.path;
            break;
          }
        }
      }
    }

    final reqId = switch (params['id']) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };
    final cancel = Completer<void>();
    if (reqId != null) {
      final previous = _polishing.remove(reqId);
      if (previous != null && !previous.isCompleted) previous.complete();
      _polishing[reqId] = cancel;
    }
    try {
      final polished = await polishComposerText(
        asked,
        reply: thread?.session.lastTurnReply,
        model: thread?.session.selected(KernelChoiceKind.model),
        location: location,
        cancel: cancel.future,
      );
      return {'text': polished};
    } on ClaudeHaikuCancelled {
      throw const LinkRemoteException('cancelled', 'Cancelled');
    } on ComposerPolishException catch (error) {
      throw LinkRemoteException(
        'failed',
        error.message ?? 'Could not enhance prompt',
      );
    } finally {
      if (reqId != null && identical(_polishing[reqId], cancel)) {
        _polishing.remove(reqId);
      }
    }
  }

  static KernelTask? _task(ChatSession session, Object? id) {
    for (final task in session.terminalTasks) {
      if (task.id == id) return task;
    }
    for (final task in session.tasks ?? const <KernelTask>[]) {
      if (task.id == id) return task;
    }
    return null;
  }

  /// What the phone sent ([LinkMethods.send], [LinkMethods.edit]) as the
  /// composer would send it to [thread]: its files named by their paths as
  /// the agent finds them, its pictures numbered on from the
  /// conversation's and named in the text.
  ComposerMessage _message(
    AgentThread thread,
    Map<String, Object?> params,
    List<ImageAttachment> images,
  ) {
    var text = (params['text'] as String? ?? '').trim();
    final named = <String>[
      for (final mention in (params['mentions'] as List?) ?? const [])
        if (mention is String && mention.isNotEmpty) mention,
    ];
    for (final file in (params['files'] as List?) ?? const []) {
      final path = switch (file) {
        final String p when p.isNotEmpty => p,
        {'path': final String p} when p.isNotEmpty => p,
        _ => null,
      };
      if (path != null && !named.contains(path)) {
        named.add(path);
      }
    }
    // A workspace's files named from its folders' names: by their
    // paths, as its agent finds them.
    final mentions = <String>[];
    final multiRoot = _rootsOf(thread.project).first.$1.isNotEmpty;
    for (final mention in named) {
      final full = _fullPath(thread.project, mention);
      if (full == null || !multiRoot) {
        mentions.add(mention);
        continue;
      }
      text = text.replaceAll(
        fileReferenceText(mention),
        fileReferenceText(full),
      );
      mentions.add(full);
    }
    // Numbered on from the conversation's, as the composer numbers what
    // is pasted, and named in the text as it names them.
    var next = thread.session.lastImageNumber + 1;
    final numbered = [for (final image in images) image.withNumber(next++)];
    if (numbered.isNotEmpty) {
      final references = [
        for (final image in numbered) '[Image #${image.number}]',
      ].join(' ');
      text = text.isEmpty ? references : '$text\n$references';
    }
    return ComposerMessage(text: text, mentions: mentions, images: numbered);
  }

  /// A picture of [project] the phone shows, as a reply names it. When the
  /// phone sends its cached [stamp] and the file has not changed, responds
  /// with `{'unchanged': true, 'stamp': ...}` instead of re-sending bytes.
  Future<Map<String, Object?>> _readImage(
    Project project,
    String path, {
    String? stamp,
  }) async {
    await _reach(project);
    final (:files, :paths) = _filesOf(project);
    final candidates = [
      ..._candidates(project, path),
      // A workspace's own folder too, not one of its roots: a picture an
      // agent working there made (a screenshot) and showed, named by the
      // phone from the project's path, as it names any file under that.
      if (workspace.workspaceAt(project.path) != null &&
          !paths.isAbsolute(path) &&
          path.isNotEmpty)
        if (paths.normalize(paths.join(project.root, path)) case final full
            when paths.isWithin(project.root, full))
          full,
    ];
    final type = switch (paths.extension(path).toLowerCase()) {
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.gif' => 'image/gif',
      '.webp' => 'image/webp',
      _ => null,
    };
    if (type == null) {
      throw LinkRemoteException('bad', 'Not a picture: $path');
    }
    final local = isLocalFileService(files);
    for (final full in candidates) {
      if (await _isSensitiveCandidate(files, full)) continue;
      String? currentStamp;
      if (local) {
        if (await fileStamp(full) case (final int modified, final int size)) {
          currentStamp = 'stat:$modified:$size';
          if (stamp != null && stamp == currentStamp) {
            return {'unchanged': true, 'stamp': currentStamp};
          }
        }
      }
      final Uint8List bytes;
      try {
        bytes = await readBytesThrough(files, full);
      } on Object {
        continue; // Not there: the next place it may be.
      }
      if (bytes.length > LinkLimits.image) {
        return {'tooLarge': true, 'size': bytes.length};
      }
      currentStamp ??= 'sha256:${sha256.convert(bytes)}';
      if (stamp != null && stamp == currentStamp) {
        return {'unchanged': true, 'stamp': currentStamp};
      }
      return {
        'type': type,
        'data': await _encodeBytesAsync(bytes),
        'stamp': currentStamp,
      };
    }
    throw LinkRemoteException(LinkErrors.notFound, 'No file $path');
  }

  /// A file of [project], or any of its machine, as it is: for the phone
  /// to open in an app of its own. In [pieces], of any size; else whole,
  /// for a phone before them.
  Future<Object?> _download(
    Project project,
    String path, {
    bool pieces = false,
    int offset = 0,
    int? expectedSize,
  }) async {
    await _reach(project);
    final (:files, paths: _) = _filesOf(project);
    for (final full in _candidates(project, path)) {
      if (await _isSensitiveCandidate(files, full)) continue;
      if (pieces) {
        final ({int size, int totalSize, int offset, Stream<Uint8List> bytes})
        read;
        try {
          read = await readPiecesThrough(
            files,
            full,
            length: LinkLimits.piece,
            offset: offset,
            expectedSize: expectedSize,
          );
        } on Object {
          continue; // Not there: the next place it may be.
        }
        return LinkPieces(
          read.size,
          read.bytes,
          offset: read.offset,
          totalSize: read.totalSize,
        );
      }
      final Uint8List bytes;
      try {
        bytes = await readBytesThrough(files, full);
      } on Object {
        continue; // Not there: the next place it may be.
      }
      if (bytes.length > LinkLimits.download) {
        return {'tooLarge': true, 'size': bytes.length};
      }
      return {'data': await _encodeBytesAsync(bytes)};
    }
    throw LinkRemoteException(LinkErrors.notFound, 'No file $path');
  }

  /// The phone's file in [params] ([LinkMethods.upload]) put where
  /// [project]'s agent reads it ([uploadsOf]): in a folder of its own, so
  /// that it keeps its name.
  Future<Map<String, Object?>> _upload(
    Project project,
    Map<String, Object?> params,
  ) async {
    final raw = params['data'] as String? ?? '';
    final Uint8List bytes;
    try {
      bytes = await _decodeBytesAsync(raw);
    } on FormatException {
      throw const LinkRemoteException('bad', 'Not base64');
    }
    if (bytes.length > LinkLimits.upload) {
      return {'tooLarge': true, 'size': bytes.length};
    }
    final (:files, :path) = await _uploadPath(project, params['name']);
    await files.writeBytes(path, bytes);
    return {'path': path};
  }

  /// Maximum raw byte payload accepted by [_uploadPieces] when passed inline
  /// via `bytesBase64` over a Protocol v3 JSON-RPC frame (23 MiB expands to
  /// ~30.67 MiB Base64, leaving comfortable headroom for JSON and envelope
  /// overhead inside the 32 MiB `defaultMaxFrameBytes` ceiling).
  static const int maxInlineUploadPiecesBytes = 23 * 1024 * 1024;

  static const int _maxInlineUploadPiecesBase64Chars =
      ((maxInlineUploadPiecesBytes + 2) ~/ 3) * 4;

  /// [_upload], the file's bytes in pieces after the request
  /// ([LinkMethods.uploadPieces]): of any size, written as they come. Also
  /// accepts inline `bytesBase64` for Protocol v3 JSON-RPC callers.
  Future<Map<String, Object?>> _uploadPieces(
    Project project,
    Map<String, Object?> params,
  ) async {
    final pieces = LinkPeer.piecesOf(params);
    if (pieces != null) {
      final (:files, :path) = await _uploadPath(project, params['name']);
      await writePiecesThrough(files, path, pieces.bytes);
      return {'path': path};
    }
    final rawBase64 = params['bytesBase64'];
    if (rawBase64 is String) {
      final declaredSize = (params['size'] as num?)?.toInt();
      if (declaredSize != null && declaredSize < 0) {
        throw LinkRemoteException('bad', 'Negative size: $declaredSize');
      }
      if (declaredSize != null && declaredSize > maxInlineUploadPiecesBytes) {
        return {'tooLarge': true, 'size': declaredSize};
      }
      if (rawBase64.length > _maxInlineUploadPiecesBase64Chars) {
        final pad = rawBase64.endsWith('==')
            ? 2
            : rawBase64.endsWith('=')
            ? 1
            : 0;
        final estimatedSize = (rawBase64.length ~/ 4) * 3 - pad;
        return {
          'tooLarge': true,
          'size': declaredSize ?? (estimatedSize > 0 ? estimatedSize : 0),
        };
      }
      final Uint8List bytes;
      try {
        bytes = await _decodeBytesAsync(rawBase64);
      } on FormatException {
        throw const LinkRemoteException('bad', 'Not base64');
      }
      if (declaredSize != null && declaredSize != bytes.length) {
        throw LinkRemoteException(
          'bad',
          'Size mismatch: expected $declaredSize, got ${bytes.length}',
        );
      }
      if (bytes.length > maxInlineUploadPiecesBytes) {
        return {'tooLarge': true, 'size': bytes.length};
      }
      final (:files, :path) = await _uploadPath(project, params['name']);
      await files.writeBytes(path, bytes);
      return {'path': path};
    }
    throw const LinkRemoteException('bad', 'No pieces');
  }

  /// Where a file the phone sends, [name], goes for [project]'s agent
  /// ([uploadsOf]): in a folder of its own, so that it keeps its name.
  Future<({IdeFileService files, String path})> _uploadPath(
    Project project,
    Object? name,
  ) async {
    await _reach(project);
    final (:files, :paths) = _filesOf(project);
    final folder = uploadsOf(project, files);
    if (folder == null) {
      throw const LinkRemoteException(LinkErrors.unsupported, 'No files');
    }
    final into = paths.join(
      folder,
      DateTime.now().microsecondsSinceEpoch.toRadixString(36),
    );
    for (final directory in [paths.dirname(folder), folder, into]) {
      try {
        await files.create(directory, directory: true);
      } on IdeFileExistsException {
        // Made before.
      }
    }
    return (files: files, path: paths.join(into, uploadName(name)));
  }

  /// [name], the phone's for a file it sends, as one to keep it by on any
  /// host: no folders, nothing Windows refuses.
  @visibleForTesting
  static String uploadName(Object? name) {
    final last = '${name ?? ''}'.split(RegExp(r'[/\\]')).last;
    final kept = last.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_').trim();
    if (kept.isEmpty || kept == '.' || kept == '..') return 'file';
    return kept;
  }

  static const _imageTypes = {
    'image/png',
    'image/jpeg',
    'image/gif',
    'image/webp',
  };

  static List<ImageAttachment> _images(Object? json) => [
    for (final image in (json as List?) ?? const [])
      if (image case {'data': final String data, 'type': final String type}
          when _imageTypes.contains(type))
        ?_image(data, type, image['name'] as String?),
  ];

  /// A bot's new picture, as [LinkMethods.saveBot] sends it; none for
  /// none, `bad` for what is not one.
  static BotAvatarImage? _avatarImage(Object? json) {
    if (json == null) return null;
    if (json case {'data': final String data, 'type': final String type}
        when _imageTypes.contains(type)) {
      if (_image(data, type, null) case final image?
          when image.bytes.isNotEmpty &&
              image.bytes.length <= LinkLimits.avatar) {
        return (bytes: image.bytes, type: type);
      }
    }
    throw const LinkRemoteException('bad', 'Not a picture, or too large');
  }

  /// [json]'s pictures ([_images]), an opaque PNG (a phone's screenshot,
  /// which its picker keeps PNG) as JPEG ([compactImage]).
  static Future<List<ImageAttachment>> _compacted(Object? json) =>
      Future.wait(_images(json).map(compactImage));

  static ImageAttachment? _image(String data, String type, String? name) {
    try {
      return ImageAttachment(
        bytes: base64.decode(data),
        mediaType: type,
        name: name,
      );
    } on FormatException {
      return null;
    }
  }

  /// The changes not kept yet of [project]'s agents open, by path.
  Map<String, FileChange> _changesIn(Project project) => {
    for (final thread in workspace.threads)
      if (thread.project == project && thread.isOpen)
        for (final change in thread.session.fileChanges) change.path: change,
  };

  /// Where the file the phone names [path] in [project] may be, the likeliest
  /// first: in one of its folders, as the phone names them; one its agents
  /// changed; any by its full path. Then, a path as an agent wrote it in its
  /// words (`lib/main.dart`, of a workspace's folder, not named): under each
  /// of the project's folders, the first there the one.
  List<String> _candidates(Project project, String path) {
    final paths = _filesOf(project).paths;
    final found = <String>[
      ?_fullPath(project, path),
      ..._changesIn(project).keys.where((c) => paths.equals(c, path)),
      ?_anywhere(project, path),
      if (!paths.isAbsolute(path) && path.isNotEmpty)
        for (final (_, root) in _rootsOf(project))
          if (paths.normalize(paths.join(root, path)) case final full
              when paths.isWithin(root, full))
            full,
    ];
    return [
      for (final (i, full) in found.indexed)
        if (found.indexWhere((f) => paths.equals(f, full)) == i) full,
    ];
  }

  /// [path] anywhere on [project]'s machine, by its full path (a log in
  /// /tmp, what an agent or its subagent read elsewhere): the phone is the
  /// user's own, and opens what they would here. Null for one not full or
  /// matching a sensitive credential/key/state location.
  String? _anywhere(Project project, String path) {
    final paths = _filesOf(project).paths;
    path = nativePath(path, paths);
    if (!paths.isAbsolute(path)) return null;
    final normalized = paths.normalize(path);
    if (isSensitiveExternalPath(normalized)) return null;
    return normalized;
  }

  static String? _cachedDataDirKey;
  static List<String> _cachedSensitivePrefixes = const [];

  static List<String> _sensitiveDataPrefixes() {
    final dataDir = DataDirectory.current.path;
    if (_cachedDataDirKey == dataDir) return _cachedSensitivePrefixes;
    final prefixes = <String>{};
    for (final raw in [
      DataDirectory.current.stateDir,
      p.join(dataDir, 'secrets'),
    ]) {
      prefixes.add(_normalizeForPolicy(p.normalize(raw)));
      try {
        final resolved = Directory(raw).resolveSymbolicLinksSync();
        prefixes.add(_normalizeForPolicy(resolved));
      } on Object {
        // Directory may not exist yet (e.g. under test).
      }
    }
    _cachedDataDirKey = dataDir;
    return _cachedSensitivePrefixes = [
      for (final prefix in prefixes) prefix.replaceFirst(RegExp(r'/+$'), ''),
    ];
  }

  /// Normalizes slashes, case, Windows extended-length prefixes (`\\?\`,
  /// `\\?\UNC\`, `\\.\`), and NTFS alternate data streams (`::$DATA`) before
  /// policy evaluation.
  static String _normalizeForPolicy(String value, {bool? isWindows}) {
    var out = value.replaceAll(r'\', '/').toLowerCase();
    final lowerValue = value.toLowerCase();
    final hasExtendedPrefix =
        lowerValue.startsWith(r'\\?\') ||
        lowerValue.startsWith(r'\\.\') ||
        lowerValue.startsWith('//?/') ||
        lowerValue.startsWith('//./');
    final hasUncBackslash = value.startsWith(r'\\');
    if (out.startsWith('//?/unc/')) {
      out = '//${out.substring(8)}';
    } else if (out.startsWith('//?/') || out.startsWith('//./')) {
      out = out.substring(4);
    }
    final hasWindowsDrive = RegExp(r'^[a-z]:').hasMatch(out);
    // Strip NTFS alternate data streams such as `file.json::$DATA` only for
    // Windows paths (or when running on Windows), preserving POSIX directory
    // and file names that legitimately contain `:`.
    if ((isWindows ?? Platform.isWindows) ||
        hasWindowsDrive ||
        hasExtendedPrefix ||
        hasUncBackslash) {
      final colonBase = hasWindowsDrive ? 2 : 0;
      final streamColon = out.indexOf(':', colonBase);
      if (streamColon != -1) {
        out = out.substring(0, streamColon);
      }
    }
    final isUnc = out.startsWith('//');
    out = out.replaceAll(RegExp(r'/+'), '/');
    if (isUnc && !out.startsWith('//')) out = '/$out';
    if (out.length > 1) {
      out = out.replaceFirst(RegExp(r'/+$'), '');
    }
    return out;
  }

  /// Checks both the logical candidate path and (for local files) its resolved
  /// symlink target against [isSensitiveExternalPath].
  static Future<bool> _isSensitiveCandidate(
    IdeFileService files,
    String candidate,
  ) async {
    if (isSensitiveExternalPath(candidate)) return true;
    if (!isLocalFileService(files)) return false;
    try {
      final resolved = await File(candidate).resolveSymbolicLinks();
      if (isSensitiveExternalPath(resolved)) return true;
    } on Object {
      // Missing file or dangling symlink; let the file service handle it
      // unless it's already blocked logically above.
    }
    return false;
  }

  /// Whether [path] refers to a high-risk credential, private key, or
  /// BaoCode internal state location that must never be served through the
  /// phone link file endpoints.
  @visibleForTesting
  static bool isSensitiveExternalPath(String path, {bool? isWindows}) {
    final candidate = _normalizeForPolicy(path, isWindows: isWindows);

    // Block BaoCode's own state/secrets directories (e.g. mobile.json key),
    // including resolved realpath variants.
    for (final prefix in _sensitiveDataPrefixes()) {
      if (candidate == prefix || candidate.startsWith('$prefix/')) {
        return true;
      }
    }

    // Check normalized segment-level sensitive directories.
    const sensitiveSegments = [
      '/.ssh/',
      '/.gnupg/',
      '/.aws/',
      '/.kube/',
      '/.azure/',
      '/.config/gcloud/',
      '/.baocode/state/',
      '/.baocode/secrets/',
      '/application support/baocode/state/',
      '/application support/baocode/secrets/',
      '/appdata/roaming/baocode/state/',
      '/appdata/roaming/baocode/secrets/',
      '/appdata/local/baocode/state/',
      '/appdata/local/baocode/secrets/',
      '/.config/baocode/state/',
      '/.config/baocode/secrets/',
      '/library/keychains/',
      '/windows/system32/config/',
      '/appdata/local/microsoft/credentials/',
      '/appdata/roaming/microsoft/credentials/',
      '/appdata/roaming/microsoft/protect/',
    ];
    final matchBase = RegExp(r'^[a-z]:[^/]').hasMatch(candidate)
        ? '${candidate.substring(0, 2)}/${candidate.substring(2)}'
        : candidate;
    final padded = '$matchBase/';
    for (final segment in sensitiveSegments) {
      if (padded.contains(segment)) return true;
    }

    // Block BaoCode mobile identity file regardless of custom data dir layout.
    if (matchBase.endsWith('/mobile.json') &&
        (matchBase.contains('/state/') || matchBase.contains('baocode'))) {
      return true;
    }

    const sensitiveSuffixes = [
      '/.docker/config.json',
      '/.netrc',
      '/.git-credentials',
      '/.npmrc',
      '/.pypirc',
      '/.claude/.credentials.json',
      '/.codex/auth.json',
      '/gh/hosts.yml',
      '/cookies.sqlite',
      '/cookies.binarycookies',
      '/config-dir.json',
    ];
    for (final suffix in sensitiveSuffixes) {
      if (candidate.endsWith(suffix)) return true;
    }

    const exactSystemFiles = {
      '/etc/shadow',
      '/etc/gshadow',
      '/etc/master.passwd',
      '/etc/sudoers',
      '/private/etc/shadow',
      '/private/etc/gshadow',
      '/private/etc/master.passwd',
      '/private/etc/sudoers',
    };
    if (exactSystemFiles.contains(candidate)) return true;
    if (RegExp(r'^/proc/[^/]+/environ$').hasMatch(candidate)) return true;

    const browserDirs = [
      '/google/chrome/',
      '/chromium/',
      '/microsoft/edge/',
      '/brave-browser/',
      '/mozilla/firefox/',
      '/safari/',
      '/arc/',
    ];
    const browserFiles = [
      '/cookies',
      '/login data',
      '/key4.db',
      '/logins.json',
      '/web data',
    ];
    if (browserDirs.any(candidate.contains) &&
        browserFiles.any(candidate.endsWith)) {
      return true;
    }
    return false;
  }

  /// The folders [project]'s files are in, each with the name the phone
  /// gives it: a folder's project, its own, unnamed; a workspace's (or a
  /// project's with folders added to it), each of its folders under its
  /// name, as VS Code's Explorer has them (not the workspace's own folder,
  /// which holds only its settings).
  List<(String, String)> _rootsOf(Project project) {
    final folders = workspace.multiRootAt(project.path)?.folders ?? const [];
    if (folders.isEmpty) return [('', project.root)];
    final paths = _filesOf(project).paths;
    final taken = <String>{};
    return [
      for (final folder in folders)
        (_unique(paths.basename(folder), taken), folder),
    ];
  }

  static String _unique(String name, Set<String> taken) {
    var unique = name.isEmpty ? 'folder' : name;
    for (var i = 2; !taken.add(unique); i++) {
      unique = '$name ($i)';
    }
    return unique;
  }

  /// [full] as the phone names it in [project] (POSIX, from its roots);
  /// null when it is in none of them.
  String? _phonePath(Project project, String full) {
    final paths = _filesOf(project).paths;
    for (final (name, root) in _rootsOf(project)) {
      if (!paths.isWithin(root, full)) continue;
      final relative = paths.relative(full, from: root).replaceAll(r'\', '/');
      return name.isEmpty ? relative : '$name/$relative';
    }
    return null;
  }

  /// The file the phone names [path] in [project]: in one of its roots,
  /// `..` getting no further; null for none.
  String? _fullPath(Project project, String path) {
    final paths = _filesOf(project).paths;
    for (final (name, root) in _rootsOf(project)) {
      final rest = name.isEmpty
          ? path
          : path.startsWith('$name/')
          ? path.substring(name.length + 1)
          : null;
      if (rest == null || rest.isEmpty) continue;
      final full = paths.normalize(paths.join(root, rest));
      if (paths.isWithin(root, full)) return full;
    }
    return null;
  }

  Future<Map<String, Object?>> _listFiles(Project project) async {
    await _reach(project);
    final (:files, :paths) = _filesOf(project);
    final listed = <String>[];
    var truncated = false;
    for (final (name, root) in _rootsOf(project)) {
      final left = LinkLimits.files - listed.length;
      if (left <= 0) {
        truncated = true;
        break;
      }
      final IdeFileListing listing;
      try {
        listing = await listProjectFiles(files, root, limit: left);
      } on Object {
        continue; // A folder gone: the others still are.
      }
      for (final path in listing.paths) {
        final relative = paths.relative(path, from: root).replaceAll(r'\', '/');
        listed.add(name.isEmpty ? relative : '$name/$relative');
      }
      truncated |= listing.truncated;
    }
    return {
      'paths': listed,
      if (truncated) 'truncated': true,
      'changes': {
        for (final change in _changesIn(project).values)
          if (change.kind != FileChangeKind.deleted)
            ?_phonePath(project, change.path): change.kind.name,
      },
    };
  }

  /// What is in [project]'s folder at [path], all of it: the phone shows
  /// what Git ignores too, as the Explorer does.
  Future<Map<String, Object?>> _listFolder(Project project, String path) async {
    await _reach(project);
    final roots = _rootsOf(project);
    // A workspace's root: its folders, by the names the phone has them.
    if (path.isEmpty && roots.first.$1.isNotEmpty) {
      return {
        'folders': [for (final (name, _) in roots) name],
        'files': const <String>[],
      };
    }
    final full = path.isEmpty
        ? roots.first.$2
        : roots.where((r) => r.$1 == path).firstOrNull?.$2 ??
              _fullPath(project, path);
    if (full == null) {
      throw LinkRemoteException(LinkErrors.notFound, 'No folder $path');
    }
    final List<IdeFile> entries;
    try {
      entries = await _filesOf(project).files.list(full);
    } on Object {
      throw LinkRemoteException(LinkErrors.notFound, 'No folder $path');
    }
    return {
      'folders': [
        for (final entry in entries)
          if (entry.isDirectory) entry.name,
      ],
      'files': [
        for (final entry in entries)
          if (!entry.isDirectory) entry.name,
      ],
    };
  }

  Future<Map<String, Object?>> _readFile(Project project, String path) async {
    await _reach(project);
    final (:files, :paths) = _filesOf(project);
    String? full;
    String? text;
    for (final candidate in _candidates(project, path)) {
      if (await _isSensitiveCandidate(files, candidate)) continue;
      try {
        text = await files.read(candidate);
        full = candidate;
        break;
      } on IdeBinaryFileException {
        return {'binary': true};
      } on IdeFileTooLargeException catch (error) {
        return {'tooLarge': true, 'size': error.size};
      } on Object {
        continue; // Not there: the next place it may be.
      }
    }
    if (full == null || text == null) {
      throw LinkRemoteException(LinkErrors.notFound, 'No file $path');
    }
    final file = full;
    if (text.length > LinkLimits.file) {
      return {'tooLarge': true, 'size': text.length};
    }
    String? original;
    for (final thread in workspace.threads) {
      if (thread.project != project || !thread.isOpen) continue;
      final session = thread.session;
      final change = session.fileChanges
          .where((c) => paths.equals(c.path, file))
          .firstOrNull;
      if (change == null) continue;
      if (change.kind == FileChangeKind.added) {
        original = '';
        break;
      }
      try {
        original = await session.originalOf(change)?.call();
      } on Object {
        // Not known: shown as it is.
      }
      if (original != null) break;
    }
    return {
      'text': text,
      if (original != null && original.length <= LinkLimits.file)
        'original': original,
    };
  }

  /// The skills, servers, plugins and subagents: the user's, and those of
  /// the projects on this machine.
  Future<List<LinkExtension>> _extensions() async {
    final store = customizations;
    if (store == null || !store.supported) return const [];
    const kinds = {
      CustomizationKind.skills: 'skill',
      CustomizationKind.mcps: 'mcp',
      CustomizationKind.plugins: 'plugin',
      CustomizationKind.subagents: 'agent',
    };
    final local = [
      for (final project in workspace.sidebarProjects)
        if (project.host == null) project,
    ];
    Future<List<LinkExtension>> of(
      CustomizationKind kind,
      Project? project,
    ) async {
      final List<Customization> items;
      try {
        items = await store.list(kind, project: project?.root);
      } on Object {
        return const [];
      }
      return [
        for (final item in items)
          // A project's own; the user's come once, with no project.
          if ((project == null) ==
              (item.scope != CustomizationScope.project &&
                  item.scope != CustomizationScope.local))
            LinkExtension(
              kind: kinds[kind]!,
              scope: item.scope.name,
              name: item.name,
              description: item.description,
              project: project?.path,
              enabled: item.enabled,
            ),
      ];
    }

    final lists = await Future.wait([
      for (final kind in kinds.keys) ...[
        of(kind, null),
        for (final project in local) of(kind, project),
      ],
    ]);
    return [for (final list in lists) ...list];
  }

  /// The changes' paths [params] names, absolute as [session] has them;
  /// null for all of them.
  static Set<String>? _paths(Map<String, Object?> params, ChatSession session) {
    final paths = params['paths'];
    if (paths is! List) return null;
    return {
      for (final path in paths.whereType<String>().map(
        (path) => nativePath(path, session.paths),
      ))
        session.paths.isAbsolute(path) || session.root == null
            ? path
            : session.paths.join(session.root!, path),
    };
  }

  static void _choose(ChatSession session, String kind, String id) {
    if (kind == 'mode') {
      if (id == orchestratorWireMode || id == orchestratorModeId) {
        session.enterOrchestratorMode();
        return;
      }
      final modes = session.modes;
      final option = modes?.options.where((o) => o.id == id).firstOrNull;
      if (option != null) {
        modes!.onSelected(option);
      } else if (session.isOrchestratorMode) {
        session.exitOrchestratorMode(nextMode: id.isEmpty ? 'agent' : id);
      }
      return;
    }
    final KernelChoice? choice = switch (kind) {
      'model' => session.models,
      'permission' => session.permissions,
      _ => null,
    };
    if (choice != null) {
      final option = choice.options.where((o) => o.id == id).firstOrNull;
      if (option != null) choice.onSelected(option);
      return;
    }
    final model = session.models?.selected.id;
    if (model == null) return;
    for (final setting in session.modelSettings(model)) {
      if (setting.kind?.name != kind) continue;
      final option = setting.options.where((o) => o.id == id).firstOrNull;
      if (option != null) setting.onSelected(option);
    }
  }
}

/// An agent a phone follows: everything at first, then what changed, at
/// most every [throttle].
class _Follow {
  _Follow({
    required this.id,
    required this.workspace,
    required this.session,
    required this.peer,
    required this.throttle,
    required this.pathOf,
    required this.sessionOf,
    required this.allowOrchestrator,
    this.window,
    this.quota,
    this.acks = false,
    this.maxInFlight = 2,
    this.historyWaitTimeout = const Duration(seconds: 15),
    this.hasPushToken,
    bool attached = false,
  }) {
    _attached = attached;
  }

  final String id;
  final Workspace workspace;
  final ChatSession session;
  final LinkPeer peer;
  final Duration throttle;
  final bool acks;
  final int maxInFlight;
  final Duration historyWaitTimeout;
  final bool Function()? hasPushToken;
  final bool Function() allowOrchestrator;

  /// Milliseconds spent waiting for [ChatSession.loadingHistory] on open.
  int waitedHistoryMs = 0;

  /// The same following, of [session] (its conversation read anew).
  _Follow over(ChatSession session) => _Follow(
    id: id,
    workspace: workspace,
    session: session,
    peer: peer,
    throttle: throttle,
    pathOf: pathOf,
    sessionOf: sessionOf,
    allowOrchestrator: allowOrchestrator,
    window: window,
    quota: quota,
    acks: acks,
    maxInFlight: maxInFlight,
    historyWaitTimeout: historyWaitTimeout,
    hasPushToken: hasPushToken,
  );

  /// How many of the last items the phone follows at first, if it pages
  /// back through the rest (see [earlier]); null for all of them.
  final int? window;

  /// A changed file's path as the phone names it in the project; null for
  /// one outside it, given as it is.
  final String? Function(String full) pathOf;

  /// A conversation's id as the phone knows it, for one an item names.
  final String Function(String id) sessionOf;

  /// Its quota, told as it changes.
  final LinkQuota? quota;

  static const _itemCacheLimit = 128;

  /// Encoded JSON per [ChatItem] identity (bounded LRU, cleared on dispose),
  /// skipping items whose encoding depends on dynamic [sessionOf] lookups.
  final LinkedHashMap<ChatItem, Map<String, Object?>> _encodedItems =
      LinkedHashMap<ChatItem, Map<String, Object?>>.identity();

  /// [linkDigest] per [ChatItem] identity for [have] matching across opens.
  final LinkedHashMap<ChatItem, String> _itemDigests =
      LinkedHashMap<ChatItem, String>.identity();

  Map<String, Object?> _encode(ChatItem item) => _encodeWithMeta(item).json;

  ({Map<String, Object?> json, bool cacheable}) _encodeWithMeta(ChatItem item) {
    if (_encodedItems.remove(item) case final cached?) {
      _encodedItems[item] = cached;
      return (json: cached, cacheable: true);
    }
    var dependsOnSession = false;
    String resolveSession(String id) {
      dependsOnSession = true;
      return sessionOf(id);
    }

    final encoded = _encodeItemWithCachedImages(item, resolveSession);
    if (!dependsOnSession) {
      _encodedItems[item] = encoded;
      if (_encodedItems.length > _itemCacheLimit) {
        _encodedItems.remove(_encodedItems.keys.first);
      }
    }
    return (json: encoded, cacheable: !dependsOnSession);
  }

  /// The session's index of the phone's first item: 0 unless it has a
  /// [window].
  int _from = 0;

  /// [_from], as it is now (items put before the first move it).
  int get from {
    _syncFrom();
    return _from;
  }

  /// The session's [ChatSession.prependedCount] as last seen, to move
  /// [_from] along with items put before the first.
  int _prependedSeen = 0;

  /// The items as last sent, from [_from]: what is still the same object
  /// was not changed (items are not changed in place).
  List<ChatItem> _sent = const [];

  /// [_sent]'s items as encoded JSON maps, to compare without `jsonEncode`
  /// and supply [_before] without `jsonDecode`.
  List<Map<String, Object?>> _sentEncoded = const [];
  List<Object?>? _restSent;
  Timer? _timer;
  int _seq = 0;
  int _acked = 0;
  bool _sending = false;
  bool _dirty = false;
  DateTime? _lastSent;
  bool _attached = false;
  bool _listening = false;
  bool _away = false;
  bool _pendingFull = false;
  bool _disposed = false;
  Future<void>? _preparing;
  Completer<void>? _historyWaiter;
  OrchestratorRuntime? _orchestrator;
  Timer? _orchTimer;
  Map<String, Object?>? _lastOrchSent;
  bool _orchDirty = false;

  bool get isAttached => _attached;

  /// Transfers ownership of the session attachment to a replacement [_Follow]
  /// so disposing the old one does not drop [_views] and release the CLI.
  bool takeAttachment() {
    if (!_attached) return false;
    _attached = false;
    return true;
  }

  bool get _hasUrgentInteraction =>
      _away &&
      hasPushToken != null &&
      !hasPushToken!() &&
      session.pendingInteraction != null;

  bool get _paused =>
      (_away && !_hasUrgentInteraction) ||
      _sending ||
      (acks && _seq - _acked >= maxInFlight);

  /// Slims what follows the first update against what was sent (see
  /// [LinkSessionWire]).
  var _slimmer = LinkSessionSlimmer();

  /// The JSON of the first item an update changes, as sent before; set by
  /// [_update] when it was sent.
  Object? _before;

  /// Activates the underlying session (starting its kernel process and review
  /// watcher) once the phone actually interacts with it rather than merely
  /// browsing history.
  void activate() {
    if (_attached || _disposed) return;
    _attached = true;
    session.attach();
  }

  /// Defers emitting the initial full snapshot until the phone returns from
  /// [setAway](false), avoiding consuming the [_slimmer] baseline while away.
  void deferFull() {
    _away = true;
    _pendingFull = true;
    _dirty = true;
    _prependedSeen = session.prependedCount;
    if (window case final window?) {
      _from = math.max(0, session.itemCount - window);
    }
    _listen();
  }

  void setAway(bool away) {
    if (_disposed || _away == away) return;
    _away = away;
    if (away) {
      if (_timer != null) {
        _timer?.cancel();
        _timer = null;
        _dirty = true;
      }
      if (_orchTimer != null) {
        _orchTimer?.cancel();
        _orchTimer = null;
        _orchDirty = true;
      }
      return;
    }
    _timer?.cancel();
    _timer = null;
    if (_orchDirty) {
      _orchDirty = false;
      _scheduleOrchestratorEmit(immediate: true);
    }
    if (_sending) {
      _dirty = true;
      return;
    }
    if (_pendingFull) {
      if (!_paused) {
        _dirty = false;
        unawaited(_flushAsync());
      } else {
        _dirty = true;
      }
      return;
    }
    if (_dirty && !_paused) {
      _dirty = false;
      _schedule();
    }
  }

  Future<void> _waitForHistory() async {
    if (!session.loadingHistory || _disposed) return;
    final sw = Stopwatch()..start();
    final waiter = Completer<void>();
    _historyWaiter = waiter;
    void onSession() {
      if ((!session.loadingHistory || _disposed) && !waiter.isCompleted) {
        waiter.complete();
      }
    }

    final timer = Timer(historyWaitTimeout, () {
      if (!waiter.isCompleted) waiter.complete();
    });
    session.addListener(onSession);
    try {
      if (session.loadingHistory && !_disposed) {
        await waiter.future;
      }
    } finally {
      timer.cancel();
      session.removeListener(onSession);
      if (identical(_historyWaiter, waiter)) _historyWaiter = null;
      waitedHistoryMs = sw.elapsedMilliseconds;
    }
  }

  void _listen() {
    if (_listening || _disposed) return;
    _listening = true;
    session.addListener(_changed);
    _syncOrchestratorSubscription(emitIfActive: true);
    if (quota case final quota?) {
      quota.changes.addListener(_changed);
      // Not known, or old: nothing on the desktop may be asking now.
      unawaited(quota.refresh(session, force: false).catchError((_) {}));
    }
  }

  void _syncOrchestratorSubscription({bool emitIfActive = false}) {
    if (_disposed) return;
    final runtime = session.orchestratorOrNull;
    if (identical(runtime, _orchestrator)) return;
    _orchestrator?.removeListener(_onOrchestratorChanged);
    _orchestrator = runtime;
    if (runtime == null) return;
    runtime.addListener(_onOrchestratorChanged);
    if (emitIfActive && (runtime.isEnabled || runtime.hasActivity)) {
      _scheduleOrchestratorEmit(immediate: true);
    }
  }

  void _onOrchestratorChanged() {
    if (_disposed) return;
    _scheduleOrchestratorEmit();
  }

  void _scheduleOrchestratorEmit({bool immediate = false}) {
    if (_disposed) return;
    if (_away) {
      _orchDirty = true;
      return;
    }
    if (_orchTimer != null) {
      if (!immediate) return;
      _orchTimer?.cancel();
      _orchTimer = null;
    }
    _orchTimer = Timer(
      immediate ? Duration.zero : throttle,
      _emitOrchestratorSnapshot,
    );
  }

  void _emitOrchestratorSnapshot() {
    _orchTimer = null;
    if (_disposed) return;
    if (_away) {
      _orchDirty = true;
      return;
    }
    final runtime = _orchestrator;
    if (runtime == null) return;
    if (_lastOrchSent == null && !runtime.isEnabled && !runtime.hasActivity) {
      return;
    }
    final next = WorkspaceBridge.encodeOrchestratorBoard(
      workspace,
      sessionId: id,
      runtime: runtime,
    );
    if (_lastOrchSent != null && _jsonEquals(next, _lastOrchSent)) return;
    _lastOrchSent = next;
    peer.emit(WorkspaceBridge.orchestratorEvent, next);
  }

  /// Follows [session]: all of it at first, or the last of it with a
  /// [window]. What the phone [have]s of it from before ([linkDigest]s of
  /// its items, its first to its last), where it is found: from there,
  /// those that are still as it has them left out.
  Map<String, Object?> start({List<String> have = const []}) {
    _prependedSeen = session.prependedCount;
    if (window case final window?) {
      _from = math.max(0, session.itemCount - window);
    }
    _listen();
    if (_had(have) case (:final from, :final same)) {
      _from = from;
      _sent = [for (var i = from; i < from + same; i++) session.itemAt(i)];
      _sentEncoded = [for (final item in _sent) _encode(item)];
      _restSent = null;
      if (_update() case final update?) {
        return _slimmer.encode(update, full: true);
      }
    }
    return _slimmer.encode(_update(full: true)!, full: true);
  }

  /// Async [start] for [LinkMethods.open]: waits for cold history replay to
  /// finish before [have] matching, then pre-warms large uncached image
  /// base64 and heavy [have] digests / slimming off the UI isolate while
  /// holding [_sending] and [_preparing], so no delta or [earlier] call can
  /// interleave or race on [_slimmer] before the initial response returns.
  /// Read-only browsing does not call [ChatSession.attach] (no CLI cold start).
  Future<Map<String, Object?>> startAsync({
    List<String> have = const [],
  }) async {
    _sending = true;
    _dirty = false;
    final preparing = Completer<void>();
    _preparing = preparing.future;
    try {
      await _waitForHistory();
      if (_disposed) return const {};
      final total = session.itemCount;
      final cap = window;
      final lowest = have.isNotEmpty
          ? math.max(
              0,
              cap != null
                  ? total - have.length - cap
                  : total - have.length - 200,
            )
          : (cap != null ? math.max(0, total - cap) : 0);
      await _warmImagesInRange(lowest, total, includeQueued: true);
      if (_disposed) return const {};

      final matched = await _hadAsync(have);
      if (_disposed) return const {};

      _prependedSeen = session.prependedCount;
      if (window case final window?) {
        _from = math.max(0, session.itemCount - window);
      }
      // Attached while `_sending == true`: notifications arriving during an
      // offloaded `_slimEncode` set `_dirty = true` and flush only afterward.
      _listen();

      LinkSessionUpdate? update;
      if (matched case (:final from, :final same)
          when from + same <= session.itemCount) {
        _from = from;
        _sent = [for (var i = from; i < from + same; i++) session.itemAt(i)];
        _sentEncoded = [for (final item in _sent) _encode(item)];
        _restSent = null;
        update = _update();
      }
      update ??= _update(full: true)!;
      final wire = await _slimEncode(update, full: true);
      if (_disposed) return const {};
      _lastSent = DateTime.now();
      return wire;
    } finally {
      _finishPreparing(preparing);
      _sending = false;
      if (_dirty && !_disposed && !_paused) {
        // Defer to the next event-loop turn so `startAsync()`'s return
        // microtask (writing the `open` reply frame) completes before any
        // deferred delta flush can emit onto the control stream.
        _timer ??= Timer(Duration.zero, () {
          _timer = null;
          if (_disposed || _paused || !_dirty) return;
          _dirty = false;
          _schedule();
        });
      }
    }
  }

  /// Where the phone's first item ([have]'s) is in the session, and how
  /// many from there are as it has them: the most; null where none is
  /// (or the phone has nothing).
  ({int from, int same})? _had(List<String> have) {
    if (have.isEmpty) return null;
    final total = session.itemCount;
    final cap = window;
    // With a window, only reuse `have` when the new items since what the
    // phone had fit within one window; a bigger gap snaps to the latest
    // window instead of sending hundreds of stale items at once.
    final lowest = math.max(
      0,
      cap != null ? total - have.length - cap : total - have.length - 200,
    );
    final digests = <int, String>{};
    String digestAt(int i) => digests[i] ??= _digestItem(session.itemAt(i));
    return _matchHad(have, total, lowest, cap, digestAt);
  }

  Future<({int from, int same})?> _hadAsync(List<String> have) async {
    if (have.isEmpty) return null;
    final initialTotal = session.itemCount;
    final cap = window;
    final initialLowest = math.max(
      0,
      cap != null
          ? initialTotal - have.length - cap
          : initialTotal - have.length - 200,
    );
    final uncachedItems = <(ChatItem item, bool cacheable)>[];
    final uncachedJson = <Map<String, Object?>>[];
    var estimated = 0;
    for (var i = initialLowest; i < initialTotal; i++) {
      final item = session.itemAt(i);
      if (_itemDigests.containsKey(item)) continue;
      final (:json, :cacheable) = _encodeWithMeta(item);
      uncachedItems.add((item, cacheable));
      uncachedJson.add(json);
      if (estimated < _isolateJsonThreshold) {
        estimated += _estimateJsonSize(
          json,
          limit: _isolateJsonThreshold - estimated,
        );
      }
    }
    Map<ChatItem, String>? ephemeralDigests;
    if (uncachedJson.isNotEmpty && estimated >= _isolateJsonThreshold) {
      _isolateOffloadCount++;
      final computed = await _computeDigestsInIsolate(uncachedJson);
      if (_disposed) return null;
      for (var i = 0; i < uncachedItems.length; i++) {
        final (item, cacheable) = uncachedItems[i];
        if (cacheable) {
          _cacheDigest(item, computed[i]);
        } else {
          (ephemeralDigests ??= Map<ChatItem, String>.identity())[item] =
              computed[i];
        }
      }
    }
    final total = session.itemCount;
    final lowest = math.max(
      0,
      cap != null ? total - have.length - cap : total - have.length - 200,
    );
    final digests = <int, String>{};
    String digestAt(int i) => digests[i] ??= () {
      final item = session.itemAt(i);
      return ephemeralDigests?[item] ?? _digestItem(item);
    }();
    return _matchHad(have, total, lowest, cap, digestAt);
  }

  ({int from, int same})? _matchHad(
    List<String> have,
    int total,
    int lowest,
    int? cap,
    String Function(int index) digestAt,
  ) {
    ({int from, int same})? best;
    for (var from = total - 1; from >= lowest; from--) {
      if (digestAt(from) != have.first) continue;
      var same = 1;
      while (same < have.length &&
          from + same < total &&
          digestAt(from + same) == have[same]) {
        same++;
      }
      if (best == null || same > best.same) best = (from: from, same: same);
      if (same == have.length) break;
    }
    if (best != null && cap != null && total - (best.from + best.same) > cap) {
      return null;
    }
    return best;
  }

  String _digestItem(ChatItem item) {
    if (_itemDigests.remove(item) case final cached?) {
      _itemDigests[item] = cached;
      return cached;
    }
    final (:json, :cacheable) = _encodeWithMeta(item);
    final digest = linkDigest(json);
    if (cacheable) _cacheDigest(item, digest);
    return digest;
  }

  void _cacheDigest(ChatItem item, String digest) {
    _itemDigests.remove(item);
    _itemDigests[item] = digest;
    if (_itemDigests.length > _itemCacheLimit) {
      _itemDigests.remove(_itemDigests.keys.first);
    }
  }

  Future<void> _warmImagesInRange(
    int start,
    int end, {
    bool includeQueued = false,
  }) async {
    final seen = Set<Uint8List>.identity();
    final batch = <Uint8List>[];
    final clampedStart = math.max(0, start);
    final clampedEnd = math.min(session.itemCount, end);
    for (var i = clampedStart; i < clampedEnd; i++) {
      _collectUncachedImages(session.itemAt(i), seen, batch);
    }
    if (includeQueued && session.canQueue) {
      for (final (_, item) in session.queued) {
        _collectUncachedImages(item, seen, batch);
      }
    }
    if (batch.isNotEmpty) await _base64Cache.warm(batch);
  }

  List<Uint8List> _uncachedPendingImages() {
    final seen = Set<Uint8List>.identity();
    final batch = <Uint8List>[];
    final total = session.itemCount;
    final from = _from < total ? _from : total;
    for (var i = from; i < total; i++) {
      final index = i - from;
      final item = session.itemAt(i);
      if (index < _sent.length && identical(_sent[index], item)) continue;
      _collectUncachedImages(item, seen, batch);
    }
    if (session.canQueue) {
      for (final (_, item) in session.queued) {
        _collectUncachedImages(item, seen, batch);
      }
    }
    return batch;
  }

  Future<Map<String, Object?>> _slimEncode(
    LinkSessionUpdate update, {
    required bool full,
    Object? before,
  }) async {
    if (!_shouldOffloadSlim(update, before)) {
      return _slimmer.encode(update, full: full, before: before);
    }
    _isolateOffloadCount++;
    final (nextSlimmer, wire) = await _slimEncodeInIsolate(
      _slimmer,
      update,
      full,
      before,
    );
    if (!_disposed) _slimmer = nextSlimmer;
    return wire;
  }

  void _changed() {
    if (_disposed) return;
    _syncOrchestratorSubscription(emitIfActive: true);
    if (_paused) {
      _dirty = true;
      return;
    }
    if (_timer != null) return;
    _schedule();
  }

  void _schedule() {
    if (_disposed || _paused || _timer != null) return;
    final remaining = switch (_lastSent) {
      final at? => throttle - DateTime.now().difference(at),
      null => throttle,
    };
    _timer = Timer(
      remaining > Duration.zero ? remaining : Duration.zero,
      _flush,
    );
  }

  void _flush() {
    _timer = null;
    if (_disposed) return;
    if (_paused) {
      _dirty = true;
      return;
    }
    unawaited(_flushAsync());
  }

  void _finishPreparing(Completer<void> preparing) {
    // Clear `_preparing` before completing the future: `earlier()` loops on
    // `while (_preparing != null) { await _preparing; }`, so leaving a
    // completed future in `_preparing` while `await emitFuture` is pending
    // spins forever in the microtask loop and starves the event loop.
    if (identical(_preparing, preparing.future)) _preparing = null;
    if (!preparing.isCompleted) preparing.complete();
  }

  Future<void> _flushAsync() async {
    if (_disposed || _paused) return;
    _sending = true;
    _dirty = false;
    final preparing = Completer<void>();
    _preparing = preparing.future;
    try {
      final isPendingFull = _pendingFull;
      if (isPendingFull) {
        _pendingFull = false;
        _sent = const [];
        _sentEncoded = const [];
        _restSent = null;
        _slimmer = LinkSessionSlimmer();
        _prependedSeen = session.prependedCount;
        if (window case final window?) {
          _from = math.max(0, session.itemCount - window);
        }
      }
      final uncached = _uncachedPendingImages();
      if (uncached.isNotEmpty) {
        await _base64Cache.warm(uncached);
        if (_disposed) return;
      }
      final update = _update(full: isPendingFull);
      if (update == null) return;
      final full = isPendingFull || (update.start == 0 && _wasFull);
      final wire = await _slimEncode(
        update,
        full: full,
        before: full ? null : _before,
      );
      if (_disposed) return;
      if (acks) wire['seq'] = ++_seq;
      _lastSent = DateTime.now();
      final emitFuture = peer.emit(LinkEvents.session, wire);
      _finishPreparing(preparing);
      await emitFuture;
    } finally {
      _finishPreparing(preparing);
      _sending = false;
      if (_dirty && !_disposed && !_paused) {
        _dirty = false;
        _schedule();
      }
    }
  }

  void ack(int seq) {
    if (_disposed || seq <= _acked || seq > _seq) return;
    _acked = seq;
    if (_dirty && !_paused) {
      _dirty = false;
      _schedule();
    }
  }

  /// The last [_update] was a whole one (rewound before the window).
  bool _wasFull = false;

  /// What changed since last sent; everything when [full]. Null when
  /// nothing did.
  LinkSessionUpdate? _update({bool full = false}) {
    _syncFrom();
    final total = session.itemCount;
    if (total < _from) {
      // Rewound to before the window.
      _from = total;
      full = true;
    }
    final count = total - _from;
    final items = [for (var i = _from; i < total; i++) session.itemAt(i)];
    final encoded = List<Map<String, Object?>?>.filled(count, null);
    var start = 0;
    if (!full) {
      // The same object, or another of the same JSON (a history read
      // afresh), is what was sent.
      while (start < _sent.length && start < count) {
        if (!identical(_sent[start], items[start])) {
          final json = encoded[start] = _encode(items[start]);
          if (!_jsonEquals(json, _sentEncoded[start])) break;
        }
        start++;
      }
    }
    final interaction = switch (session.pendingInteraction) {
      final request? => InteractionCodec.encode(request),
      null => null,
    };
    final choices = _choices();
    final changes = [for (final change in session.fileChanges) _change(change)];
    final tasks = _tasks();
    final earlier = window == null
        ? null
        : _from > 0 || session.hasEarlierHistory || session.loadingEarlier;
    final goal = _goal(session.goal);
    final context = _context(session.context);
    final quota = this.quota?.of(session);
    final queued = session.canQueue
        ? [
            for (final (id, item) in session.queued)
              {'id': id, 'item': _encode(item), if (item.held) 'held': true},
          ]
        : null;
    final rest = <Object?>[
      earlier,
      goal,
      context,
      session.isStreaming,
      interaction,
      [for (final choice in choices) choice.toJson()],
      changes,
      [for (final task in tasks) task.toJson()],
      quota,
      queued,
    ];
    if (!full &&
        start == count &&
        _sent.length == count &&
        _restSent != null &&
        _jsonEquals(rest, _restSent)) {
      return null;
    }
    final json = [
      for (var i = start; i < count; i++) encoded[i] ?? _encode(items[i]),
    ];
    _wasFull = full;
    _before = !full && start < count && start < _sentEncoded.length
        ? _sentEncoded[start]
        : null;
    _sentEncoded = [..._sentEncoded.take(start), ...json];
    _sent = items;
    _restSent = rest;
    return LinkSessionUpdate(
      session: id,
      start: start,
      count: count,
      items: json,
      live: session.isStreaming,
      interaction: interaction,
      choices: choices,
      changes: changes,
      tasks: tasks,
      earlier: earlier,
      goal: goal,
      context: context,
      quota: quota,
      queued: queued,
    );
  }

  /// [usage] as the phone reads it (see [LinkSessionUpdate.context]).
  static Map<String, Object?>? _context(ContextUsage? usage) {
    if (usage == null || usage.window <= 0) return null;
    final parts = <String, int>{};
    for (final segment in usage.segments) {
      if (segment.kind != ContextKind.used || segment.tokens <= 0) continue;
      final part = ContextUsagePanel.partOf(segment.label) ?? segment.label;
      parts[part] = (parts[part] ?? 0) + segment.tokens;
    }
    return {
      'window': usage.window,
      'used': usage.used,
      if (parts.isNotEmpty)
        'parts': [
          for (final MapEntry(:key, :value) in parts.entries)
            {'part': key, 'tokens': value},
        ],
      'compactAt': ?usage.detail?.autoCompactAt,
    };
  }

  /// [goal] as the phone reads it (see [LinkSessionUpdate.goal]).
  static Map<String, Object?>? _goal(KernelGoal? goal) => switch (goal) {
    null => null,
    final goal => {
      'condition': goal.condition,
      'state': goal.state.name,
      if (goal.checks > 0) 'checks': goal.checks,
      'reason': ?goal.lastReason,
      'setAt': ?goal.setAt?.millisecondsSinceEpoch,
      'duration': ?goal.duration?.inMilliseconds,
      'tokens': ?goal.tokens,
    },
  };

  /// Moves [_from] along with the items put before the session's first
  /// (the phone's own first is still the same one).
  void _syncFrom() {
    final moved = session.prependedCount - _prependedSeen;
    _prependedSeen = session.prependedCount;
    if (window != null) _from += moved;
  }

  /// Up to [count] items before the phone's first, oldest first, read from
  /// the history first if the session has no more in memory.
  Future<Map<String, Object?>> earlier(int count) async {
    if (window == null) {
      throw const LinkRemoteException('bad', 'Not opened with a window');
    }
    while (_preparing != null) {
      await _preparing;
    }
    if (_disposed) return {'items': const [], 'earlier': false};
    _syncFrom();
    if (_from == 0 && session.hasEarlierHistory) await session.loadEarlier();
    if (_disposed) return {'items': const [], 'earlier': false};
    _syncFrom();
    final previewCount = math.min(math.max(count, 0), _from);
    await _warmImagesInRange(_from - previewCount, _from);
    while (_preparing != null) {
      await _preparing;
    }
    if (_disposed) return {'items': const [], 'earlier': false};
    // No await from here on: no update comes between taking the items and
    // telling of them.
    _syncFrom();
    final n = math.min(math.max(count, 0), _from);
    final items = [for (var i = _from - n; i < _from; i++) session.itemAt(i)];
    final json = [for (final item in items) _encode(item)];
    _sent = [...items, ..._sent];
    _sentEncoded = [...json, ..._sentEncoded];
    _from -= n;
    return {'items': json, 'earlier': _from > 0 || session.hasEarlierHistory};
  }

  /// Those running, and the commands that ended, for their output.
  List<LinkTask> _tasks() {
    final tasks = <String, KernelTask>{
      for (final task in session.tasks ?? const <KernelTask>[]) task.id: task,
      for (final task in session.terminalTasks) task.id: task,
    };
    return [
      for (final task in tasks.values)
        LinkTask(
          id: task.id,
          kind: task.kind.name,
          description: task.description,
          status: task.status.name,
          startedAt: task.startedAt,
          toolUseId: task.toolUseId,
          command: task.kind == KernelTaskKind.command
              ? session.commandOf(task.toolUseId)
              : null,
          summary: task.summary,
          output: task.outputFile != null,
          stoppable: session.canStopTask(task),
        ),
    ];
  }

  Map<String, Object?> _change(FileChange change) {
    final path = pathOf(change.path) ?? change.path;
    return {
      // POSIX on the phone, whatever the desktop.
      'path': path.replaceAll(r'\', '/'),
      'added': change.added,
      'removed': change.removed,
      if (change.kind != FileChangeKind.modified) 'kind': change.kind.name,
      if (change.binary) 'binary': true,
      if (!change.tracked) 'tracked': false,
      if (change.conflict) 'conflict': true,
    };
  }

  List<LinkChoice> _choices() {
    LinkChoice? of(String kind, KernelChoice? choice) => switch (choice) {
      final choice? => LinkChoice(
        kind: kind,
        selected: choice.selected.id,
        options: [for (final option in choice.options) _option(option)],
      ),
      null => null,
    };
    LinkChoice? modeChoice() {
      final modes = session.modes;
      final includeOrchestrator =
          allowOrchestrator() || session.isOrchestratorMode;
      if (modes == null) {
        if (!session.isOrchestratorMode) return null;
        return const LinkChoice(
          kind: 'mode',
          selected: WorkspaceBridge.orchestratorWireMode,
          options: [WorkspaceBridge._orchestratorModeOption],
        );
      }
      return LinkChoice(
        kind: 'mode',
        selected: WorkspaceBridge.wireModeOf(session),
        options: [
          for (final option in modes.options) _option(option),
          if (includeOrchestrator) WorkspaceBridge._orchestratorModeOption,
        ],
      );
    }

    final model = session.models;
    return [
      ?of('model', model),
      ?modeChoice(),
      ?of('permission', session.permissions),
      if (model != null)
        for (final setting in session.modelSettings(model.selected.id))
          if (setting.kind case final kind?)
            LinkChoice(
              kind: kind.name,
              selected: setting.selected?.id,
              options: [for (final option in setting.options) _option(option)],
            ),
    ];
  }

  static LinkOption _option(KernelOption option) => LinkOption(
    id: option.id,
    label: option.label,
    description: option.description,
    group: option.group?.id,
    groupLabel: option.group?.label,
    caution: option.caution,
  );

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _orchTimer?.cancel();
    _orchTimer = null;
    _orchestrator?.removeListener(_onOrchestratorChanged);
    _orchestrator = null;
    if (_historyWaiter case final waiter? when !waiter.isCompleted) {
      waiter.complete();
    }
    if (_listening) {
      _listening = false;
      session.removeListener(_changed);
      quota?.changes.removeListener(_changed);
    }
    if (_attached) {
      _attached = false;
      session.detach();
    }
    _encodedItems.clear();
    _itemDigests.clear();
  }
}

// --- Serialization caches & isolate offload --------------------------------

const _isolateBytesThreshold = 64 * 1024;
const _isolateJsonThreshold = 64 * 1024;

int _isolateOffloadCount = 0;

final _base64Cache = _Base64Cache();

final _placeholderImage = ImageAttachment(bytes: Uint8List(0), mediaType: '');
const _placeholderChild = LiveStatusItem('');

/// Bounded weak-keyed base64 cache for immutable image byte buffers: avoids
/// repeating [base64Encode] across updates/reopens while automatically letting
/// GC reclaim closed conversations' buffers and capping active memory.
class _Base64Cache {
  static const _maxEntries = 64;
  static const _maxChars = 24 * 1024 * 1024;
  static const _maxSingleChars = 8 * 1024 * 1024;

  Expando<String> _entries = Expando<String>('link base64');
  final Queue<(WeakReference<Uint8List>, int)> _order = Queue();
  int _chars = 0;
  int encodeCount = 0;

  String? lookup(Uint8List bytes) => _entries[bytes];

  String encodeSync(Uint8List bytes) {
    if (_entries[bytes] case final cached?) return cached;
    encodeCount++;
    final encoded = base64Encode(bytes);
    _store(bytes, encoded);
    return encoded;
  }

  Future<String> encodeAsync(Uint8List bytes) async {
    if (_entries[bytes] case final cached?) return cached;
    encodeCount++;
    final encoded = await _encodeBytesAsync(bytes);
    _store(bytes, encoded);
    return encoded;
  }

  Future<void> warm(List<Uint8List> batch) async {
    final missing = <Uint8List>[];
    var totalBytes = 0;
    for (final bytes in batch) {
      if (_entries[bytes] != null) continue;
      missing.add(bytes);
      totalBytes += bytes.length;
    }
    if (missing.isEmpty) return;
    encodeCount += missing.length;
    final List<String> encoded;
    if (totalBytes >= _isolateBytesThreshold) {
      _isolateOffloadCount++;
      encoded = await _encodeBase64BatchInIsolate(missing);
    } else {
      encoded = [for (final bytes in missing) base64Encode(bytes)];
    }
    for (var i = 0; i < missing.length; i++) {
      _store(missing[i], encoded[i]);
    }
  }

  void _store(Uint8List bytes, String encoded) {
    if (_entries[bytes] != null || encoded.length > _maxSingleChars) return;
    _entries[bytes] = encoded;
    _order.addLast((WeakReference(bytes), encoded.length));
    _chars += encoded.length;
    while (_order.length > _maxEntries || _chars > _maxChars) {
      final (ref, length) = _order.removeFirst();
      _chars -= length;
      if (ref.target case final target?) {
        _entries[target] = null;
      }
    }
  }

  void resetForTest() {
    _entries = Expando<String>('link base64');
    _order.clear();
    _chars = 0;
    encodeCount = 0;
  }
}

Future<List<String>> _encodeBase64BatchInIsolate(List<Uint8List> batch) =>
    Isolate.run(() => [for (final bytes in batch) base64Encode(bytes)]);

Future<List<String>> _computeDigestsInIsolate(
  List<Map<String, Object?>> items,
) => Isolate.run(() => [for (final json in items) linkDigest(json)]);

Future<(LinkSessionSlimmer, Map<String, Object?>)> _slimEncodeInIsolate(
  LinkSessionSlimmer slimmer,
  LinkSessionUpdate update,
  bool full,
  Object? before,
) => Isolate.run(() {
  final wire = slimmer.encode(update, full: full, before: before);
  return (slimmer, wire);
});

Future<String> _encodeBytesAsync(Uint8List bytes) {
  if (bytes.length < _isolateBytesThreshold) {
    return Future.value(base64Encode(bytes));
  }
  _isolateOffloadCount++;
  return Isolate.run(() => base64Encode(bytes));
}

Future<Uint8List> _decodeBytesAsync(String data) {
  if (data.length < _isolateBytesThreshold) {
    return Future.value(base64Decode(data));
  }
  _isolateOffloadCount++;
  return Isolate.run(() => base64Decode(data));
}

List<Map<String, Object?>> _encodeImagesCached(List<ImageAttachment> images) =>
    [
      for (final image in images)
        {
          'data': _base64Cache.encodeSync(image.bytes),
          'type': image.mediaType,
          'name': ?image.name,
          'n': ?image.number,
        },
    ];

bool _hasImages(Iterable<ChatItem> items) {
  for (final item in items) {
    switch (item) {
      case UserMessageItem(:final images) when images.isNotEmpty:
        return true;
      case ToolCallItem(:final images, :final status)
          when images.isNotEmpty && status != ToolStatus.failed:
        return true;
      case AgentItem(:final children) when _hasImages(children):
        return true;
      default:
        break;
    }
  }
  return false;
}

void _collectUncachedImages(
  ChatItem item,
  Set<Uint8List> seen,
  List<Uint8List> out,
) {
  void addAll(List<ImageAttachment> images) {
    for (final image in images) {
      if (_base64Cache.lookup(image.bytes) == null && seen.add(image.bytes)) {
        out.add(image.bytes);
      }
    }
  }

  switch (item) {
    case UserMessageItem(:final images):
      addAll(images);
    case ToolCallItem(:final images, :final status)
        when status != ToolStatus.failed:
      addAll(images);
    case AgentItem(:final children):
      for (final child in children) {
        _collectUncachedImages(child, seen, out);
      }
    default:
      break;
  }
}

/// Encodes [item] identically to [ChatCodec.encode] (including map key order),
/// substituting cached base64 strings for any [ImageAttachment]s so unchanged
/// image bytes are never re-encoded.
Map<String, Object?> _encodeItemWithCachedImages(
  ChatItem item,
  String Function(String id) session,
) {
  switch (item) {
    case UserMessageItem(:final images) when images.isNotEmpty:
      final encoded = ChatCodec.encode(
        UserMessageItem(
          text: item.text,
          queued: item.queued,
          images: [_placeholderImage],
          worked: item.worked,
          usage: item.usage,
          stopped: item.stopped,
          sentAt: item.sentAt,
          finishedAt: item.finishedAt,
          fromAgent: item.fromAgent,
          fromSession: item.fromSession,
        ),
        session: session,
      );
      encoded['images'] = _encodeImagesCached(images);
      return encoded;
    case ToolCallItem(:final images, :final status)
        when images.isNotEmpty && status != ToolStatus.failed:
      final encoded = ChatCodec.encode(
        ToolCallItem(
          kind: item.kind,
          target: item.target,
          detail: item.detail,
          path: item.path,
          results: item.results,
          label: item.label,
          status: item.status,
          output: item.output,
          tool: item.tool,
          callId: item.callId,
          input: item.input,
          images: [_placeholderImage],
          imageFiles: item.imageFiles,
        ),
        session: session,
      );
      encoded['images'] = _encodeImagesCached(images);
      return encoded;
    case AgentItem(:final children) when _hasImages(children):
      final encoded = ChatCodec.encode(
        AgentItem(
          description: item.description,
          id: item.id,
          agentType: item.agentType,
          prompt: item.prompt,
          status: item.status,
          tokens: item.tokens,
          toolUses: item.toolUses,
          lastTool: item.lastTool,
          activity: item.activity,
          startedAt: item.startedAt,
          duration: item.duration,
          model: item.model,
          children: const [_placeholderChild],
          result: item.result,
          background: item.background,
          ranBefore: item.ranBefore,
        ),
        session: session,
      );
      encoded['children'] = [
        for (final child in children)
          _encodeItemWithCachedImages(child, session),
      ];
      return encoded;
    default:
      return ChatCodec.encode(item, session: session);
  }
}

/// Structural equality for JSON-shaped trees ([Map], [List], primitives),
/// matching `jsonEncode` semantics (distinguishing `int` from `double`) with
/// an [identical] fast path and zero allocations.
bool _jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is num && b is num) {
    return (a is int) == (b is int) && a == b;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final MapEntry(:key, :value) in a.entries) {
      if (!b.containsKey(key) || !_jsonEquals(value, b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Bounded JSON byte-size estimator used only when [EventLog.current] is
/// enabled, avoiding full-tree walks on large payloads.
int _estimateJsonSizeBounded(
  Object? value, {
  int limit = 4 * 1024 * 1024,
  int maxNodes = 2000,
}) {
  final visited = [0];
  int walk(Object? node, int remaining) {
    if (remaining <= 0 || visited[0] >= maxNodes) return 0;
    visited[0]++;
    if (node == null || node is bool) return 5;
    if (node is num) return 8;
    if (node is String) return node.length + 2;
    var total = 2;
    if (node is List) {
      for (final element in node) {
        total += walk(element, remaining - total) + 1;
        if (total >= remaining || visited[0] >= maxNodes) return total;
      }
      return total;
    }
    if (node is Map) {
      for (final MapEntry(:key, :value) in node.entries) {
        total += (key is String ? key.length + 3 : 8);
        if (total >= remaining || visited[0] >= maxNodes) return total;
        total += walk(value, remaining - total) + 1;
        if (total >= remaining || visited[0] >= maxNodes) return total;
      }
      return total;
    }
    return 16;
  }

  return walk(value, limit);
}

/// Rough serialized size of JSON-shaped [value], stopping once [limit] is hit.
int _estimateJsonSize(Object? value, {int limit = _isolateJsonThreshold}) {
  if (value == null || value is bool) return 5;
  if (value is num) return 8;
  if (value is String) return value.length + 2;
  var total = 2;
  if (value is List) {
    for (final element in value) {
      total += _estimateJsonSize(element, limit: limit - total) + 1;
      if (total >= limit) return total;
    }
    return total;
  }
  if (value is Map) {
    for (final MapEntry(:key, :value) in value.entries) {
      total += (key is String ? key.length + 3 : 8);
      if (total >= limit) return total;
      total += _estimateJsonSize(value, limit: limit - total) + 1;
      if (total >= limit) return total;
    }
    return total;
  }
  return 16;
}

bool _shouldOffloadSlim(LinkSessionUpdate update, Object? before) {
  var total = 0;
  bool add(Object? value) {
    total += _estimateJsonSize(value, limit: _isolateJsonThreshold - total);
    return total >= _isolateJsonThreshold;
  }

  if (update.queued != null && add(update.queued)) return true;
  if (update.interaction != null && add(update.interaction)) return true;
  if (update.changes.isNotEmpty && add(update.changes)) return true;
  if (before != null) {
    if (add(before)) return true;
    if (update.items.isNotEmpty && add(update.items.first)) return true;
  }
  return false;
}

/// A task's output the phone watches: looked at every so often, and what
/// was added sent ([LinkEvents.output]); all of its tail again when it was
/// cut, or more came at once than the phone keeps.
@visibleForTesting
class OutputWatch {
  OutputWatch({
    required this.session,
    required this.task,
    required String text,
    required this.read,
    required this.emit,
    required Duration every,
  }) : _length = text.length,
       _end = text.substring(math.max(0, text.length - 64)) {
    _timer = Timer.periodic(every, (_) => unawaited(_look()));
  }

  final String session;
  final String task;
  final Future<String?> Function() read;
  final void Function(LinkOutput output) emit;
  late final Timer _timer;

  /// How much of it the phone has.
  int _length;

  /// The end of what the phone has, to tell more added from it rewritten.
  String _end;
  bool _looking = false;
  bool _away = false;
  bool _disposed = false;

  void setAway(bool away) {
    if (_disposed || _away == away) return;
    _away = away;
    if (!away) unawaited(_look());
  }

  Future<void> _look() async {
    if (_looking || _away || _disposed) return;
    _looking = true;
    try {
      final text = await read();
      if (text == null || _disposed || _away || text.length == _length) return;
      final follows =
          text.length > _length &&
          text.substring(_length - _end.length, _length) == _end;
      final added = follows ? text.length - _length : null;
      if (added != null && added <= LinkLimits.output) {
        emit(
          LinkOutput(
            session: session,
            task: task,
            offset: text.length,
            text: text.substring(_length),
          ),
        );
      } else {
        emit(
          LinkOutput(
            session: session,
            task: task,
            offset: text.length,
            text: WorkspaceBridge._tail(text),
            reset: true,
          ),
        );
      }
      _length = text.length;
      _end = text.substring(math.max(0, text.length - 64));
    } finally {
      _looking = false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer.cancel();
  }
}
