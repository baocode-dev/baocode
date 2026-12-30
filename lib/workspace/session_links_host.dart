import 'package:flutter/foundation.dart';

import '../bots/bot_tools.dart';
import '../chat/chat_models.dart';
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

  /// Lazily built ID -> [AgentThread] lookup invalidated on every workspace
  /// notification so resolving handed sessions and link cards stays O(1) even
  /// with hundreds of archived or background threads.
  Map<String, AgentThread>? _threadIndex;
  int _indexedThreadCount = -1;
  int _threadIndexBuildCount = 0;

  /// Number of times the lazy thread ID index was built (for tests).
  @visibleForTesting
  int get threadIndexBuildCountForTesting => _threadIndexBuildCount;

  @override
  Listenable get statuses => this;

  Map<String, AgentThread> _ensureThreadIndex() {
    final threads = workspace.threads;
    final cached = _threadIndex;
    if (cached != null && _indexedThreadCount == threads.length) {
      return cached;
    }
    final index = <String, AgentThread>{};
    for (final thread in threads) {
      final primary = thread.id;
      if (primary != null && primary.isNotEmpty) {
        index.putIfAbsent(primary, () => thread);
      }
      final bridgeId = BotTools.idOf(thread);
      if (bridgeId.isNotEmpty) {
        index.putIfAbsent(bridgeId, () => thread);
      }
      final alias = BotTools.syntheticAliasOf(thread);
      if (alias != null && alias.isNotEmpty) {
        index.putIfAbsent(alias, () => thread);
      }
    }
    _threadIndexBuildCount++;
    _indexedThreadCount = threads.length;
    return _threadIndex = index;
  }

  AgentThread? _threadFor(String id) {
    if (id.isEmpty) return null;
    final index = _ensureThreadIndex();
    if (index[id] case final thread?) return thread;
    final bridge = SessionTools.orchestratorBridge;
    if (bridge != null) {
      final resolved =
          bridge.resolveMemberSessionId(workspace.current?.id, id) ??
          bridge.resolveMemberSessionId(null, id);
      if (resolved != null && resolved != id) {
        return index[resolved];
      }
    }
    return null;
  }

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
    _threadIndex = null;
    _indexedThreadCount = -1;
    final hasHanded = _handed.isNotEmpty;
    final now = <AgentThread, (HandedStatus, String?, String)>{};
    final open = hasHanded ? <ChatSession>{} : null;
    for (final thread in workspace.threads) {
      if (!thread.isOpen) continue;
      now[thread] = (
        _status(thread),
        SessionTools.modelOf(thread)?.label,
        thread.title,
      );
      open?.add(thread.session);
    }
    if (!mapEquals(now, _was)) {
      _was = now;
      notifyListeners();
    }
    if (!hasHanded) return;
    // Gone with their conversations.
    final tracked = _handed.entries.toList(growable: false);
    for (final entry in tracked) {
      if (!identical(_handed[entry.key], entry.value)) continue;
      if (open!.contains(entry.key)) {
        entry.value.refresh();
      } else {
        _handed.remove(entry.key)?.dispose();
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
    _threadIndex = null;
    _indexedThreadCount = -1;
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

  // Incremental item scan state so workspace updates do not re-scan every item
  // in long conversations.
  int _scannedCount = 0;
  ChatItem? _firstScannedItem;
  final List<String> _handedIds = [];
  final Set<String> _handedIdSet = {};
  final Set<int> _pendingSessionNew = {};

  void _stepped() {
    if (session.itemCount == _count &&
        session.isStreaming == _streaming &&
        _pendingSessionNew.isEmpty) {
      return;
    }
    refresh();
  }

  void _resetScan() {
    _scannedCount = 0;
    _firstScannedItem = null;
    _handedIds.clear();
    _handedIdSet.clear();
    _pendingSessionNew.clear();
  }

  void _scanRange(int start, int end) {
    for (var i = start; i < end; i++) {
      final item = session.itemAt(i);
      if (i == 0) _firstScannedItem = item;
      if (SessionTools.handedIdOf(item) case final id?) {
        if (_handedIdSet.add(id)) _handedIds.add(id);
      } else if (SessionTools.isPendingHandedItem(item)) {
        _pendingSessionNew.add(i);
      }
    }
    _scannedCount = end;
  }

  void _syncHandedIds() {
    final count = session.itemCount;
    if (count == 0) {
      if (_scannedCount != 0) _resetScan();
      return;
    }
    if (count < _scannedCount ||
        (_scannedCount > 0 &&
            !identical(session.itemAt(0), _firstScannedItem))) {
      _resetScan();
      _scanRange(0, count);
      return;
    }
    if (_pendingSessionNew.isNotEmpty) {
      var needOrderRescan = false;
      final pending = _pendingSessionNew.toList(growable: false);
      for (final index in pending) {
        if (index >= count) {
          _resetScan();
          _scanRange(0, count);
          return;
        }
        final item = session.itemAt(index);
        if (SessionTools.isPendingHandedItem(item)) continue;
        _pendingSessionNew.remove(index);
        if (SessionTools.handedIdOf(item) case final id?) {
          if (_handedIds.isNotEmpty && index < _scannedCount - 1) {
            needOrderRescan = true;
          } else if (_handedIdSet.add(id)) {
            _handedIds.add(id);
          }
        }
      }
      if (needOrderRescan) {
        _resetScan();
        _scanRange(0, count);
        return;
      }
    }
    if (_scannedCount < count) {
      _scanRange(_scannedCount, count);
    }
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
    _syncHandedIds();
    if (_handedIds.isEmpty) {
      if (value.isNotEmpty) value = const [];
      return;
    }
    final seen = Set<AgentThread>.identity();
    final items = <HandedConversation>[];
    for (final id in _handedIds) {
      final thread = links._threadFor(id);
      if (thread == null || !seen.add(thread)) continue;
      if (thread.archived || _isOrchestratorWorker(thread)) continue;
      items.add(
        HandedConversation(
          id: SessionTools.idOf(thread),
          title: thread.title,
          status: WorkspaceSessionLinks._status(thread),
          model: SessionTools.modelOf(thread)?.label,
        ),
      );
    }
    final now = prioritizeHanded(items);
    if (!listEquals(now, value)) value = now;
  }

  @override
  void dispose() {
    session.removeListener(_stepped);
    super.dispose();
  }
}
