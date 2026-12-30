import 'package:flutter/foundation.dart';

import '../bots/bot_tools.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/session_links.dart';
import '../chat/widgets/agent_step.dart' show AgentStep;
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

  /// Threads whose `thread.id` was null/empty when [_threadIndex] was built;
  /// checked in O(|unassigned|) so in-place ID assignment becomes visible
  /// immediately without scanning 800+ history threads.
  final List<AgentThread> _unassignedIdThreads = [];

  /// Open threads and their `thread.id` snapshot at index build time so an
  /// in-place ID change on an open thread invalidates the index on lookup miss
  /// without degrading steady-state O(1) lookups.
  final Map<AgentThread, String?> _indexedOpenIds = Map.identity();

  /// Number of times the lazy thread ID index was built (for tests).
  @visibleForTesting
  int get threadIndexBuildCountForTesting => _threadIndexBuildCount;

  @override
  Listenable get statuses => this;

  Map<String, AgentThread> _rebuildThreadIndex() {
    final threads = workspace.threads;
    final index = <String, AgentThread>{};
    _unassignedIdThreads.clear();
    _indexedOpenIds.clear();
    for (final thread in threads) {
      final primary = thread.id;
      if (primary != null && primary.isNotEmpty) {
        index.putIfAbsent(primary, () => thread);
      } else {
        _unassignedIdThreads.add(thread);
      }
      if (thread.isOpen) {
        _indexedOpenIds[thread] = primary;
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

  Map<String, AgentThread> _ensureThreadIndex() {
    final threads = workspace.threads;
    final cached = _threadIndex;
    if (cached != null && _indexedThreadCount == threads.length) {
      if (_unassignedIdThreads.isNotEmpty) {
        for (var i = _unassignedIdThreads.length - 1; i >= 0; i--) {
          final thread = _unassignedIdThreads[i];
          final primary = thread.id;
          if (primary != null && primary.isNotEmpty) {
            cached.putIfAbsent(primary, () => thread);
            if (thread.isOpen) _indexedOpenIds[thread] = primary;
            final alias = BotTools.syntheticAliasOf(thread);
            if (alias != null && alias.isNotEmpty) {
              cached.putIfAbsent(alias, () => thread);
            }
            _unassignedIdThreads.removeAt(i);
          }
        }
      }
      return cached;
    }
    return _rebuildThreadIndex();
  }

  bool _hasOpenThreadIdDrift() {
    for (final entry in _indexedOpenIds.entries) {
      if (entry.key.id != entry.value) return true;
    }
    return false;
  }

  AgentThread? _lookupInIndex(Map<String, AgentThread> index, String id) {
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

  AgentThread? _threadFor(String id) {
    if (id.isEmpty) return null;
    final index = _ensureThreadIndex();
    if (_lookupInIndex(index, id) case final thread?) {
      if (!thread.isOpen ||
          !_indexedOpenIds.containsKey(thread) ||
          _indexedOpenIds[thread] == thread.id) {
        return thread;
      }
      return _lookupInIndex(_rebuildThreadIndex(), id);
    }
    if (_hasOpenThreadIdDrift()) {
      return _lookupInIndex(_rebuildThreadIndex(), id);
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
  void stop(String id) {
    final thread = _threadFor(id);
    if (thread == null || !thread.isOpen || !thread.session.isStreaming) return;
    thread.session.stop();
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
    _unassignedIdThreads.clear();
    _indexedOpenIds.clear();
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
    _unassignedIdThreads.clear();
    _indexedOpenIds.clear();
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
  int _prependedCount = 0;
  ChatItem? _firstScannedItem;
  String? _firstScannedId;
  String? _lastScannedId;
  final List<String> _handedIds = [];
  final Set<String> _handedIdSet = {};
  final Map<int, ChatItem> _handedSources = {};
  final Set<int> _pendingHanded = {};

  // Active listeners and cached latest step details for open running children.
  final Map<ChatSession, VoidCallback> _childListeners = Map.identity();
  final Map<ChatSession, _ChildDetail> _childDetails = Map.identity();

  void _stepped() {
    if (session.itemCount == _count &&
        session.isStreaming == _streaming &&
        session.prependedCount == _prependedCount &&
        _pendingHanded.isEmpty &&
        (_scannedCount == 0 ||
            session.itemIdAt(_scannedCount - 1) == _lastScannedId)) {
      return;
    }
    refresh();
  }

  void _resetScan() {
    _scannedCount = 0;
    _prependedCount = session.prependedCount;
    _firstScannedItem = null;
    _firstScannedId = null;
    _lastScannedId = null;
    _handedIds.clear();
    _handedIdSet.clear();
    _handedSources.clear();
    _pendingHanded.clear();
  }

  void _scanRange(int start, int end) {
    for (var i = start; i < end; i++) {
      final item = session.itemAt(i);
      if (i == 0) {
        _firstScannedItem = item;
        _firstScannedId = session.itemIdAt(0);
      }
      if (SessionTools.handedIdOf(item) case final id?) {
        _handedSources[i] = item;
        if (_handedIdSet.add(id)) _handedIds.add(id);
      } else if (SessionTools.isPendingHandedItem(item)) {
        _pendingHanded.add(i);
      }
    }
    _scannedCount = end;
    _prependedCount = session.prependedCount;
    _lastScannedId = end > 0 ? session.itemIdAt(end - 1) : null;
  }

  bool _needsFullRescan(int count) {
    if (count < _scannedCount) return true;
    if (session.prependedCount != _prependedCount) return true;
    if (_scannedCount > 0) {
      if (!identical(session.itemAt(0), _firstScannedItem)) return true;
      if (session.itemIdAt(0) != _firstScannedId) return true;
      if (session.itemIdAt(_scannedCount - 1) != _lastScannedId) return true;
    }
    for (final entry in _handedSources.entries) {
      if (entry.key >= count ||
          !identical(session.itemAt(entry.key), entry.value)) {
        return true;
      }
    }
    return false;
  }

  void _syncHandedIds() {
    final count = session.itemCount;
    if (count == 0) {
      if (_scannedCount != 0) _resetScan();
      return;
    }
    if (_needsFullRescan(count)) {
      _resetScan();
      _scanRange(0, count);
      return;
    }
    if (_pendingHanded.isNotEmpty) {
      var needOrderRescan = false;
      final pending = _pendingHanded.toList(growable: false);
      for (final index in pending) {
        if (index >= count) {
          _resetScan();
          _scanRange(0, count);
          return;
        }
        final item = session.itemAt(index);
        if (SessionTools.isPendingHandedItem(item)) continue;
        _pendingHanded.remove(index);
        if (SessionTools.handedIdOf(item) case final id?) {
          _handedSources[index] = item;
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

  void _childChanged(ChatSession child) {
    if (!_childListeners.containsKey(child)) return;
    final previous = _childDetails[child]?.detail;
    final next = _detailOf(child);
    if (next == previous) return;
    refresh();
  }

  String? _detailOf(ChatSession child) {
    final count = child.itemCount;
    if (count == 0) return null;
    final l10n = links.workspace.l10n();
    // Skip synthetic LiveStatusItem rows at the tail to grab the latest step.
    var topIndex = count - 1;
    var topItem = child.itemAt(topIndex);
    while (topItem is LiveStatusItem) {
      topIndex--;
      if (topIndex < 0) return null;
      topItem = child.itemAt(topIndex);
    }
    final topId = child.itemIdAt(topIndex);
    final cached = _childDetails[child];
    if (cached != null &&
        cached.topIndex == topIndex &&
        cached.topItemId == topId &&
        cached.locale == l10n.localeName &&
        identical(cached.topItem, topItem)) {
      return cached.detail;
    }
    String? detail;
    for (var i = topIndex; i >= 0; i--) {
      final item = i == topIndex ? topItem : child.itemAt(i);
      if (item is LiveStatusItem ||
          item is UserMessageItem ||
          item is NoticeItem ||
          item is KernelSwitchItem) {
        continue;
      }
      // Avoid per-token churn while a single-line text or thinking title streams.
      if (item is AssistantTextItem && !item.text.contains('\n')) continue;
      if (item is ThinkingItem &&
          !item.text.contains('\n') &&
          item.text.trimLeft().startsWith('**')) {
        continue;
      }
      if (AgentStep.latestItemText(item, l10n: l10n) case final line?) {
        detail = line;
        break;
      }
    }
    _childDetails[child] = _ChildDetail(
      topIndex: topIndex,
      topItemId: topId,
      locale: l10n.localeName,
      topItem: topItem,
      detail: detail,
    );
    return detail;
  }

  void _syncChildListeners(Set<ChatSession> active) {
    if (_childListeners.isNotEmpty) {
      final stale = [
        for (final child in _childListeners.keys)
          if (!active.contains(child)) child,
      ];
      for (final child in stale) {
        final listener = _childListeners.remove(child);
        if (listener != null) child.removeListener(listener);
        _childDetails.remove(child);
      }
    }
    for (final child in active) {
      if (_childListeners.containsKey(child)) continue;
      void listener() => _childChanged(child);
      _childListeners[child] = listener;
      child.addListener(listener);
    }
  }

  void refresh() {
    _count = session.itemCount;
    _streaming = session.isStreaming;
    _syncHandedIds();
    if (_handedIds.isEmpty) {
      if (_childListeners.isNotEmpty) _syncChildListeners(const {});
      if (value.isNotEmpty) value = const [];
      return;
    }
    final seen = Set<AgentThread>.identity();
    final activeChildren = Set<ChatSession>.identity();
    final items = <HandedConversation>[];
    for (final id in _handedIds) {
      final thread = links._threadFor(id);
      if (thread == null || !seen.add(thread)) continue;
      if (thread.archived || _isOrchestratorWorker(thread)) continue;
      final status = WorkspaceSessionLinks._status(thread);
      final String? detail;
      if (status == HandedStatus.running && thread.isOpen) {
        final child = thread.session;
        activeChildren.add(child);
        detail = _detailOf(child);
      } else {
        detail = null;
      }
      items.add(
        HandedConversation(
          id: SessionTools.idOf(thread),
          title: thread.title,
          status: status,
          model: SessionTools.modelOf(thread)?.label,
          detail: detail,
        ),
      );
    }
    _syncChildListeners(activeChildren);
    final now = prioritizeHanded(items);
    if (!listEquals(now, value)) value = now;
  }

  @override
  void dispose() {
    for (final entry in _childListeners.entries) {
      entry.key.removeListener(entry.value);
    }
    _childListeners.clear();
    _childDetails.clear();
    session.removeListener(_stepped);
    super.dispose();
  }
}

class _ChildDetail {
  const _ChildDetail({
    required this.topIndex,
    required this.topItemId,
    required this.locale,
    required this.topItem,
    required this.detail,
  });

  final int topIndex;
  final String? topItemId;
  final String locale;
  final ChatItem topItem;
  final String? detail;
}
