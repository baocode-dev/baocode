import 'dart:async';

import 'package:flutter/foundation.dart'
    show VoidCallback, debugPrint, visibleForTesting;
import 'package:path/path.dart' as p;

import '../chat/chat_session.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/kernel_types.dart' show KernelOption;
import '../kernel/plugins/kernel_plugin_manager.dart'
    show parsePluginModelRef, pluginModelRef;
import '../models/model_provider.dart' show parseModelRef;
import '../remote/remote_location.dart';
import '../workspace/workspace.dart';
import 'schedule_control_server.dart';
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Connects [TaskSchedulerService] to [Workspace] so due scheduled prompts are
/// delivered safely to existing `ChatSession`s (resuming closed ones and
/// deferring while busy) or freshly created chats (`--new-chat`).
///
/// Never executes shell commands directly: every scheduled prompt flows through
/// a normal BaoCode [ChatSession] with its existing approval/permission bounds.
class WorkspaceScheduleDispatcher {
  WorkspaceScheduleDispatcher({
    required this.workspace,
    required this._onSessionIdle,
    this.historyWaitTimeout = const Duration(seconds: 15),
  }) {
    workspace.addListener(_pruneIdleWatchers);
  }

  final Workspace workspace;
  final VoidCallback _onSessionIdle;
  final Duration historyWaitTimeout;

  final Map<ChatSession, VoidCallback> _idleWatchers = {};
  Timer? _idleWakeTimer;
  bool _disposed = false;

  @visibleForTesting
  int get idleWatcherCount => _idleWatchers.length;

  /// Dispatches [formattedPrompt] for [task] into the appropriate BaoCode
  /// session.
  Future<ScheduleDispatchResult> dispatch(
    ScheduledTask task,
    String formattedPrompt,
  ) async {
    if (_disposed) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Workspace is closing.',
      );
    }

    if (task.newChat || task.sessionId == null || task.sessionId!.isEmpty) {
      return _dispatchNewChat(task, formattedPrompt);
    }
    return _dispatchExistingSession(task, formattedPrompt);
  }

  Future<ScheduleDispatchResult> _dispatchNewChat(
    ScheduledTask task,
    String formattedPrompt,
  ) async {
    final cwd = task.cwd.trim();
    if (cwd.isNotEmpty && RemoteLocation.isRemote(cwd)) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error:
            'Remote SSH working directory "$cwd" is not supported for '
            'local scheduled tasks.',
      );
    }

    final project = cwd.isNotEmpty
        ? workspace.projectAt(cwd)
        : workspace.current?.project;
    if (project == null) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error:
            'No target project or working directory available for '
            'scheduled task "${task.id}". Recreate with --cwd <dir>.',
      );
    }

    final thread = workspace.startAgent(
      project,
      cwd: cwd.isNotEmpty ? cwd : null,
      fresh: true,
      persistModelChoice: false,
    );
    final session = thread.session;
    if (session.isDisposed) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Target session for "${task.id}" was closed before delivery.',
      );
    }
    if (session.loadingHistory) {
      await _waitForHistory(session);
      if (_disposed || session.isDisposed) {
        return (
          outcome: ScheduleDispatchOutcome.failed,
          error: 'Target session for "${task.id}" is no longer available.',
        );
      }
    }
    if (session.loadingHistory || !session.canSend) {
      _watchUntilIdle(session);
      return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
    }
    if ((task.model != null && task.model!.isNotEmpty) ||
        (task.effort != null && task.effort!.isNotEmpty)) {
      _applyTaskModelAndEffort(session, task);
    }
    final turnId = session.send(ComposerMessage(text: formattedPrompt));
    if (turnId == null) {
      _watchUntilIdle(session);
      return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
    }
    return (outcome: ScheduleDispatchOutcome.delivered, error: null);
  }

  /// Applies [task]'s persisted model/effort overrides to the newly started
  /// isolated [session] and logs an explicit warning when a configured model
  /// or effort is unavailable on the target kernel (falling back safely rather
  /// than silently swallowing the mismatch).
  void _applyTaskModelAndEffort(ChatSession session, ScheduledTask task) {
    final requestedModel = task.model?.trim() ?? '';
    final requestedEffort = task.effort?.trim() ?? '';
    final models = session.models;

    if (requestedModel.isNotEmpty) {
      if (models == null || models.options.isEmpty) {
        debugPrint(
          '[Scheduler] Task "${task.id}": kernel "${session.kernel.id}" '
          'exposes no model options; cannot apply model "$requestedModel".',
        );
      } else {
        final matchedModel = _matchesModelOption(
          models.options,
          requestedModel,
        );
        if (matchedModel == null) {
          debugPrint(
            '[Scheduler] Task "${task.id}": model "$requestedModel" was not '
            'found on kernel "${session.kernel.id}"; falling back to '
            '"${models.selected.id}".',
          );
        }
      }
    }

    session.selectModelAndEffort(
      modelId: requestedModel.isEmpty ? null : requestedModel,
      effortId: requestedEffort.isEmpty ? null : requestedEffort,
    );

    if (requestedEffort.isNotEmpty) {
      final activeModelId = session.models?.selected.id ?? requestedModel;
      final effortSetting = activeModelId.isEmpty
          ? null
          : session
                .modelSettings(activeModelId)
                .where((s) => s.kind == KernelChoiceKind.effort)
                .firstOrNull;
      final wantedEffort = requestedEffort.toLowerCase();
      final matchedEffort = effortSetting?.options.any(
        (o) =>
            o.id.toLowerCase() == wantedEffort ||
            o.label.toLowerCase() == wantedEffort,
      );
      if (matchedEffort != true) {
        debugPrint(
          '[Scheduler] Task "${task.id}": effort "$requestedEffort" is not '
          'supported by model "${activeModelId.isEmpty ? 'default' : activeModelId}" '
          'on kernel "${session.kernel.id}"; keeping '
          '"${effortSetting?.selected?.id ?? 'default'}".',
        );
      }
    }
  }

  static KernelOption? _matchesModelOption(
    List<KernelOption> options,
    String requestedModel,
  ) {
    final explicitPlugin = parsePluginModelRef(requestedModel);
    final effective = explicitPlugin?.modelId.trim() ?? requestedModel;
    final rawLower = requestedModel.toLowerCase();
    final lower = effective.toLowerCase();
    for (final o in options) {
      if (o.id.toLowerCase() == rawLower) return o;
    }
    if (explicitPlugin != null) {
      final pluginId = explicitPlugin.pluginId.toLowerCase();
      final fullRef = pluginModelRef(pluginId, effective).toLowerCase();
      for (final o in options) {
        final oRef = parsePluginModelRef(o.id);
        if (o.id.toLowerCase() == fullRef ||
            (oRef?.pluginId.toLowerCase() == pluginId &&
                oRef?.modelId.toLowerCase() == lower)) {
          return o;
        }
      }
      return null;
    }
    for (final o in options) {
      if (o.id.toLowerCase() == lower ||
          o.label.toLowerCase() == lower ||
          parseModelRef(o.id)?.model.toLowerCase() == lower) {
        return o;
      }
    }
    return null;
  }

  Future<ScheduleDispatchResult> _dispatchExistingSession(
    ScheduledTask task,
    String formattedPrompt,
  ) async {
    final targetId = task.sessionId!.trim();
    final thread = _findThread(targetId);
    if (thread == null) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error:
            'Target session "$targetId" was not found. Recreate the '
            'schedule with --new-chat or delete it.',
      );
    }

    final session = thread.session;
    if (session.isDisposed) {
      return (
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Target session "$targetId" is no longer available.',
      );
    }
    if (session.loadingHistory) {
      await _waitForHistory(session);
      if (_disposed ||
          session.isDisposed ||
          !workspace.threads.contains(thread)) {
        return (
          outcome: ScheduleDispatchOutcome.failed,
          error: 'Target session "$targetId" is no longer available.',
        );
      }
    }

    if (session.loadingHistory ||
        session.isStreaming ||
        session.pendingInteraction != null ||
        !session.canSend) {
      _watchUntilIdle(session);
      return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
    }

    final turnId = session.send(ComposerMessage(text: formattedPrompt));
    if (turnId == null) {
      _watchUntilIdle(session);
      return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
    }
    return (outcome: ScheduleDispatchOutcome.delivered, error: null);
  }

  /// Resolves the calling session for a CLI request whose environment did not
  /// carry `BAOCODE_SESSION_ID`.
  ///
  /// Strict disambiguation rules:
  /// - When [cwd] is non-empty, only active streaming threads matching [cwd]
  ///   are eligible; never falls back to an unrelated project's streaming
  ///   thread and never guesses when multiple concurrent threads match.
  /// - App-wide single-streaming fallback is only allowed when [cwd] is empty.
  ScheduleSessionResolution resolveSessionForCwd(String cwd) {
    if (_disposed) {
      return const (
        status: ScheduleSessionResolutionStatus.notFound,
        sessionId: null,
      );
    }
    final normalizedCwd = _normalizePath(cwd);
    final streaming = <AgentThread>[
      for (final thread in workspace.threads)
        if (thread.isOpen &&
            !thread.session.isDisposed &&
            thread.id != null &&
            thread.id!.isNotEmpty &&
            thread.session.isStreaming)
          thread,
    ];
    if (streaming.isEmpty) {
      return const (
        status: ScheduleSessionResolutionStatus.notFound,
        sessionId: null,
      );
    }

    if (normalizedCwd.isNotEmpty) {
      final matching = <AgentThread>[
        for (final thread in streaming)
          if (_matchesCwd(thread, normalizedCwd)) thread,
      ];
      if (matching.length == 1) {
        return (
          status: ScheduleSessionResolutionStatus.resolved,
          sessionId: matching.single.id,
        );
      }
      if (matching.length > 1) {
        return const (
          status: ScheduleSessionResolutionStatus.ambiguous,
          sessionId: null,
        );
      }
      return const (
        status: ScheduleSessionResolutionStatus.notFound,
        sessionId: null,
      );
    }

    if (streaming.length == 1) {
      return (
        status: ScheduleSessionResolutionStatus.resolved,
        sessionId: streaming.single.id,
      );
    }
    return const (
      status: ScheduleSessionResolutionStatus.ambiguous,
      sessionId: null,
    );
  }

  /// Convenience wrapper returning the uniquely resolved session ID or `null`.
  String? resolveSessionIdForCwd(String cwd) =>
      resolveSessionForCwd(cwd).sessionId;

  AgentThread? _findThread(String sessionId) {
    for (final thread in workspace.threads) {
      if (thread.id == sessionId || thread.record?.id == sessionId) {
        return thread;
      }
    }
    return null;
  }

  static bool _matchesCwd(AgentThread thread, String normalizedCwd) {
    final sessionCwd = thread.session.kernelContext.cwd ?? thread.project.path;
    if (RemoteLocation.isRemote(sessionCwd)) return false;
    final normalizedThreadCwd = _normalizePath(sessionCwd);
    if (normalizedThreadCwd.isEmpty) return false;
    if (normalizedCwd == normalizedThreadCwd) return true;
    return p.isWithin(normalizedThreadCwd, normalizedCwd);
  }

  static String _normalizePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return p.normalize(trimmed);
  }

  Future<void> _waitForHistory(ChatSession session) {
    if (session.isDisposed || !session.loadingHistory) return Future.value();
    final completer = Completer<void>();
    void finish() {
      if (!completer.isCompleted) completer.complete();
    }

    void sessionListener() {
      if (session.isDisposed || !session.loadingHistory) finish();
    }

    void workspaceListener() {
      if (_disposed ||
          session.isDisposed ||
          !workspace.threads.any(
            (t) => t.isOpen && identical(t.session, session),
          )) {
        finish();
      }
    }

    session.addListener(sessionListener);
    workspace.addListener(workspaceListener);
    final timer = Timer(historyWaitTimeout, finish);
    return completer.future.whenComplete(() {
      timer.cancel();
      if (!session.isDisposed) {
        session.removeListener(sessionListener);
      }
      if (!_disposed) {
        workspace.removeListener(workspaceListener);
      }
    });
  }

  void _watchUntilIdle(ChatSession session) {
    if (_disposed || session.isDisposed || _idleWatchers.containsKey(session)) {
      return;
    }
    late final VoidCallback listener;
    listener = () {
      if (_disposed || session.isDisposed) {
        _idleWatchers.remove(session);
        if (!session.isDisposed) session.removeListener(listener);
        return;
      }
      if (!session.loadingHistory &&
          !session.isStreaming &&
          session.pendingInteraction == null &&
          session.canSend) {
        _idleWatchers.remove(session);
        session.removeListener(listener);
        _scheduleSessionIdle();
      }
    };
    _idleWatchers[session] = listener;
    session.addListener(listener);
  }

  void _scheduleSessionIdle() {
    if (_disposed || _idleWakeTimer != null) return;
    // Defer out of the synchronous `ChatSession.notifyListeners()` ->
    // `KernelEventSource.emit(TurnEnded)` stack (and any TurnEnded microtasks)
    // before notifying the scheduler.
    _idleWakeTimer = Timer(Duration.zero, () {
      _idleWakeTimer = null;
      if (_disposed) return;
      _onSessionIdle();
    });
  }

  void _pruneIdleWatchers() {
    if (_disposed || _idleWatchers.isEmpty) return;
    final liveSessions = <ChatSession>{
      for (final thread in workspace.threads)
        if (thread.isOpen) thread.session,
    };
    for (final MapEntry(key: session, value: listener) in List.of(
      _idleWatchers.entries,
    )) {
      if (session.isDisposed || !liveSessions.contains(session)) {
        _idleWatchers.remove(session);
        if (!session.isDisposed) {
          session.removeListener(listener);
        }
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _idleWakeTimer?.cancel();
    _idleWakeTimer = null;
    workspace.removeListener(_pruneIdleWatchers);
    for (final MapEntry(key: session, value: listener) in List.of(
      _idleWatchers.entries,
    )) {
      if (!session.isDisposed) {
        session.removeListener(listener);
      }
    }
    _idleWatchers.clear();
  }
}
