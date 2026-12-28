import 'package:flutter/foundation.dart';

import '../bots/bot_tools.dart';
import '../chat/chat_session.dart';
import '../chat/session_links.dart';
import 'session_tools.dart';
import 'workspace.dart';

/// The workspace's conversations, for a conversation's steps, cards and
/// strip to name and open ([SessionLinkHost]); [onOpen] shows one and
/// [onDelete] deletes one (falling back to [Workspace.delete]).
class WorkspaceSessionLinks extends ChangeNotifier
    implements SessionLinkHost, SessionLinkActions {
  WorkspaceSessionLinks(this.workspace, {required this.onOpen, this.onDelete}) {
    workspace.addListener(_changed);
  }

  final Workspace workspace;
  final ValueChanged<AgentThread> onOpen;
  final ValueChanged<AgentThread>? onDelete;

  /// What each conversation's strip shows, by conversation.
  final Map<ChatSession, _Handed> _handed = Map.identity();

  /// How each stood, its model, and its title when last told: [statuses]
  /// told only as one changes.
  Map<AgentThread, (HandedStatus, String?, String)> _was = const {};

  @override
  Listenable get statuses => this;

  AgentThread? _threadFor(String id) => SessionTools.threadOf(workspace, id);

  String _resolvedId(String id) {
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return id;
    return bridge.resolveMemberSessionId(workspace.current?.id, id) ??
        bridge.resolveMemberSessionId(null, id) ??
        id;
  }

  @override
  String? titleOf(String id) {
    if (_threadFor(id) case final thread?) return thread.title;
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return null;
    final resolved = _resolvedId(id);
    return bridge.workerDescriptor(resolved)?.title ??
        bridge.workerDescriptor(id)?.title ??
        bridge.displayNameForSession(workspace.current?.id, resolved) ??
        bridge.displayNameForSession(null, resolved);
  }

  @override
  HandedStatus? statusOf(String id) {
    if (_threadFor(id) case final thread?) return _status(thread);
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return null;
    final resolved = _resolvedId(id);
    if (bridge.workerDescriptor(resolved) != null ||
        bridge.workerDescriptor(id) != null) {
      return HandedStatus.done;
    }
    return null;
  }

  @override
  String? modelOf(String id) => switch (_threadFor(id)) {
    final thread? => SessionTools.modelOf(thread)?.label,
    null => null,
  };

  @override
  void open(String id) {
    if (_threadFor(id) case final thread?) {
      onOpen(thread);
      return;
    }
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return;
    final resolved = _resolvedId(id);
    final desc =
        bridge.workerDescriptor(resolved) ?? bridge.workerDescriptor(id);
    if (desc == null) return;
    final projectPath = desc.projectPath ?? desc.cwd;
    final project = (projectPath != null && projectPath.isNotEmpty)
        ? workspace.projectAt(projectPath)
        : (workspace.current?.project ?? workspace.projects.firstOrNull);
    if (project == null) return;
    final kernel = desc.agentId == null
        ? null
        : SessionTools.kernelNamed(workspace, desc.agentId!);
    final thread = workspace.ensureOrchestratorWorkerThread(
      project,
      sessionId: desc.sessionId,
      title: desc.title,
      kernel: kernel,
      cwd: desc.cwd,
      parentSessionId: desc.parentSessionId,
    );
    if (thread != null) onOpen(thread);
  }

  @override
  void archive(String id) {
    if (_threadFor(id) case final thread? when !thread.archived) {
      workspace.setArchived(thread, true);
    }
  }

  @override
  void archiveAll(Iterable<String> ids) {
    final threads = [
      for (final id in ids)
        if (_threadFor(id) case final thread? when !thread.archived) thread,
    ];
    if (threads.isNotEmpty) workspace.setArchivedAll(threads, true);
  }

  @override
  void delete(String id) {
    final thread = _threadFor(id);
    if (thread == null) return;
    if (onDelete case final onDelete?) {
      onDelete(thread);
    } else {
      workspace.delete(thread);
    }
  }

  @override
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session) =>
      _handed[session] ??= _Handed(this, session);

  static HandedStatus _status(AgentThread thread) => switch (thread.status) {
    ThreadStatus.needsInput => HandedStatus.waiting,
    ThreadStatus.running => HandedStatus.running,
    _ when BotTools.statusOf(thread) == 'failed' => HandedStatus.failed,
    _ => HandedStatus.done,
  };

  void _changed() {
    final now = {
      for (final thread in workspace.threads)
        if (thread.isOpen)
          thread: (
            _status(thread),
            SessionTools.modelOf(thread)?.label,
            thread.title,
          ),
    };
    if (!mapEquals(now, _was)) {
      _was = now;
      notifyListeners();
    }
    // Gone with their conversations.
    final open = {
      for (final thread in workspace.threads)
        if (thread.isOpen) thread.session,
    };
    for (final session in [..._handed.keys]) {
      if (open.contains(session)) {
        _handed[session]!.refresh();
      } else {
        _handed.remove(session)!.dispose();
      }
    }
  }

  @override
  void dispose() {
    workspace.removeListener(_changed);
    for (final handed in _handed.values) {
      handed.dispose();
    }
    _handed.clear();
    super.dispose();
  }
}

/// Those [session] handed work to, as they stand: read again as its
/// steps come (not on each word of them) and as the workspace changes.
class _Handed extends ValueNotifier<List<HandedConversation>> {
  _Handed(this.links, this.session) : super(const []) {
    session.addListener(_stepped);
    refresh();
  }

  final WorkspaceSessionLinks links;
  final ChatSession session;
  int _count = -1;
  bool _streaming = false;

  void _stepped() {
    if (session.itemCount == _count && session.isStreaming == _streaming) {
      return;
    }
    refresh();
  }

  bool _isOrchestratorWorker(AgentThread thread) {
    if (links.workspace.isOrchestratorWorkerThread(thread)) return true;
    final bridge = SessionTools.orchestratorBridge;
    if (bridge == null) return false;
    final tid = SessionTools.idOf(thread);
    return bridge.isOrchestratorMember(tid) &&
        !bridge.isOrchestratorCoordinator(tid);
  }

  void refresh() {
    _count = session.itemCount;
    _streaming = session.isStreaming;
    final now = prioritizeHanded([
      for (final thread in SessionTools.handedFrom(session, links.workspace))
        if (!thread.archived && !_isOrchestratorWorker(thread))
          HandedConversation(
            id: SessionTools.idOf(thread),
            title: thread.title,
            status: WorkspaceSessionLinks._status(thread),
            model: SessionTools.modelOf(thread)?.label,
          ),
    ]);
    if (!listEquals(now, value)) value = now;
  }

  @override
  void dispose() {
    session.removeListener(_stepped);
    super.dispose();
  }
}
