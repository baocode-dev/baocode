import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:path/path.dart' as p;

import '../chat/chat_session.dart';
import '../remote/remote_location.dart';
import '../workspace/workspace.dart';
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
  });

  final Workspace workspace;
  final VoidCallback _onSessionIdle;
  final Duration historyWaitTimeout;

  final Map<ChatSession, VoidCallback> _idleWatchers = {};
  bool _disposed = false;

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
    );
    final session = thread.session;
    if (session.loadingHistory) {
      await _waitForHistory(session);
      if (_disposed) {
        return (
          outcome: ScheduleDispatchOutcome.failed,
          error: 'Workspace is closing.',
        );
      }
    }
    if (session.loadingHistory || !session.canSend) {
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
    if (session.loadingHistory) {
      await _waitForHistory(session);
      if (_disposed || !workspace.threads.contains(thread)) {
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

  /// Resolves the calling session ID for a CLI request whose environment did
  /// not carry `BAOCODE_SESSION_ID` (for example a multiplexed plugin process
  /// or turn 1 of a fresh Claude Code CLI session).
  String? resolveSessionIdForCwd(String cwd) {
    if (_disposed) return null;
    final normalizedCwd = _normalizePath(cwd);
    final streaming = <AgentThread>[
      for (final thread in workspace.threads)
        if (thread.isOpen &&
            thread.id != null &&
            thread.id!.isNotEmpty &&
            thread.session.isStreaming)
          thread,
    ];
    if (streaming.isEmpty) return null;

    if (normalizedCwd.isNotEmpty) {
      final matching = <AgentThread>[
        for (final thread in streaming)
          if (_matchesCwd(thread, normalizedCwd)) thread,
      ];
      if (matching.isNotEmpty) {
        final current = workspace.current;
        if (current != null && matching.contains(current)) {
          return current.id;
        }
        matching.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return matching.first.id;
      }
    }

    if (streaming.length == 1) {
      return streaming.single.id;
    }
    return null;
  }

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
    if (!session.loadingHistory) return Future.value();
    final completer = Completer<void>();
    void listener() {
      if (!session.loadingHistory && !completer.isCompleted) {
        completer.complete();
      }
    }

    session.addListener(listener);
    final timer = Timer(historyWaitTimeout, () {
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future.whenComplete(() {
      timer.cancel();
      session.removeListener(listener);
    });
  }

  void _watchUntilIdle(ChatSession session) {
    if (_disposed || _idleWatchers.containsKey(session)) return;
    late final VoidCallback listener;
    listener = () {
      if (_disposed) {
        session.removeListener(listener);
        _idleWatchers.remove(session);
        return;
      }
      if (!session.loadingHistory &&
          !session.isStreaming &&
          session.pendingInteraction == null &&
          session.canSend) {
        session.removeListener(listener);
        _idleWatchers.remove(session);
        _onSessionIdle();
      }
    };
    _idleWatchers[session] = listener;
    session.addListener(listener);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final MapEntry(key: session, value: listener)
        in _idleWatchers.entries) {
      session.removeListener(listener);
    }
    _idleWatchers.clear();
  }
}
