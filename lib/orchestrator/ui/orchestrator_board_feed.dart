import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin,
        ScrollCacheExtent;
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../chat/widgets/agent_message_block.dart' show ChatKernelAvatar;
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/scroll_edge_fade.dart';
import '../../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import '../../models/model_provider.dart' show parseModelRef;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_board.dart';

/// Whether [name] refers to the orchestration coordinator.
bool isOrchestratorCoordinatorName(String name) {
  final n = name.trim().toLowerCase();
  return n == 'coordinator' || n == '指挥官' || n == 'leader' || n == '主控';
}

/// Resolves the authoritative kernel/plugin id for [ChatKernelAvatar].
///
/// Prefers explicit `@plugin:<id>/...` plugin ids and custom `@<provider>/...`
/// model refs, then non-`claude-code` agent ids (such as `antigravity` or
/// `codex`), then concrete model ids so non-Claude models never fall back to
/// Claude's starburst icon.
String? resolveOrchestratorKernelId({String? agent, String? model}) {
  final m = model?.trim() ?? '';
  final a = agent?.trim() ?? '';
  if (m.isNotEmpty) {
    if (parsePluginModelRef(m) case final pluginRef?) {
      return pluginRef.pluginId;
    }
    if (parseModelRef(m) != null) {
      return m;
    }
  }
  if (a.isNotEmpty && canonicalOrchestratorAgentId(a) != 'claude-code') {
    return a;
  }
  if (m.isNotEmpty) {
    final lower = m.toLowerCase();
    if (lower != 'default' && lower != 'inherit') {
      return m;
    }
  }
  return a.isNotEmpty ? a : null;
}

/// Compact chronological board message feed for the Orchestrator dock's
/// `消息板` tab.
///
/// Features poster filter chips (when > 1 poster exists), real kernel icons
/// with compact model annotations, highlighted `@mention` tags, clickable
/// `#<seq>` citation pills that scroll to and briefly highlight the referenced
/// post, and bottom-sticky auto-scroll with a compact `最新` jump button when
/// scrolled up.
class OrchestratorBoardFeed extends StatefulWidget {
  const OrchestratorBoardFeed({
    super.key,
    required this.messages,
    required this.members,
    this.onOpenSender,
    this.coordinatorAgent,
    this.coordinatorModel,
    this.coordinatorEffort,
    this.fillHeight = false,
  });

  final List<OrchestratorBoardMessage> messages;
  final List<OrchestratorMemberView> members;
  final ValueChanged<String>? onOpenSender;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;

  /// When true (e.g. inside the full-height right side panel), expands to fill
  /// the available viewport and skips shrinkWrap layout.
  final bool fillHeight;

  /// Total cached key references tracked across unresolved `#seq` buckets;
  /// exposed for eviction leak regression tests.
  @visibleForTesting
  static int debugUnresolvedCiteKeyCount(State state) =>
      (state as _OrchestratorBoardFeedState)._unresolvedCiteDependents.values
          .fold<int>(0, (acc, set) => acc + set.length);

  /// Number of non-empty unresolved `#seq` buckets currently tracked; exposed
  /// for eviction leak regression tests.
  @visibleForTesting
  static int debugUnresolvedCiteBucketCount(State state) =>
      (state as _OrchestratorBoardFeedState)._unresolvedCiteDependents.length;

  @visibleForTesting
  static Widget debugBuildHeaderMiddleRow({
    required bool hasModel,
    required bool hasMentions,
    required List<Widget> children,
  }) => _HeaderMiddleRow(
    hasModel: hasModel,
    hasMentions: hasMentions,
    children: children,
  );

  @override
  State<OrchestratorBoardFeed> createState() => _OrchestratorBoardFeedState();
}

typedef _SenderInfo = ({String? kernelId, String modelLabel});
typedef _RichSpanCacheKey = (int, String, Brightness, int, int, int);

class _OrchestratorBoardFeedState extends State<OrchestratorBoardFeed> {
  static const int _maxTokenCacheEntries = 256;
  static const int _maxRichSpanCacheEntries = 256;
  static const int _maxUnresolvedCiteBuckets = 512;
  static const double _feedCacheExtent = 260.0;
  static const double _estimatedRowExtent = 58.0;

  final ScrollController _scrollController = ScrollController();
  final ListController _listController = ListController();
  final Map<(int, String), List<_BodyToken>> _tokenCache =
      <(int, String), List<_BodyToken>>{};
  final Map<_RichSpanCacheKey, List<InlineSpan>> _richSpanCache =
      <_RichSpanCacheKey, List<InlineSpan>>{};
  final Map<int, Set<_RichSpanCacheKey>> _unresolvedCiteDependents =
      <int, Set<_RichSpanCacheKey>>{};
  final Map<_RichSpanCacheKey, Set<int>> _unresolvedCitesByCacheKey =
      <_RichSpanCacheKey, Set<int>>{};

  final ValueNotifier<({bool show, int unseen})> _jumpLatestNotifier =
      ValueNotifier<({bool show, int unseen})>((show: false, unseen: 0));
  final ValueNotifier<int?> _highlightedSeqNotifier = ValueNotifier<int?>(null);

  Timer? _highlightTimer;

  List<OrchestratorBoardMessage>? _syncedMessagesRef;
  int _syncedCount = 0;
  OrchestratorBoardMessage? _syncedFirstMsg;
  OrchestratorBoardMessage? _syncedLastMsg;

  final List<String> _posters = <String>[];
  final Set<String> _seenPosters = <String>{};
  final Map<String, int> _posterCounts = <String, int>{};
  final Set<int> _existingSeqs = <int>{};
  final Map<String, List<OrchestratorBoardMessage>> _messagesByPoster =
      <String, List<OrchestratorBoardMessage>>{};

  List<OrchestratorBoardMessage> _filtered = const <OrchestratorBoardMessage>[];
  final Map<Key, int> _filteredKeyToIndex = <Key, int>{};
  final Map<int, int> _filteredSeqToIndex = <int, int>{};

  Map<String, _SenderInfo> _memberSenderInfoByLower =
      const <String, _SenderInfo>{};
  _SenderInfo _coordSenderInfo = (kernelId: null, modelLabel: '');

  String? _selectedPoster;
  bool _isAtBottom = true;
  int _unseenNewCount = 0;
  int _lastSeenFilteredSeq = 0;

  @override
  void initState() {
    super.initState();
    _syncCoordinatorInfo();
    _syncMembersIndex(widget.members);
    _syncMessageMeta(widget.messages);
    _rebuildFiltered(widget.messages);
    _lastSeenFilteredSeq = _filtered.isEmpty ? 0 : _filtered.last.seq;
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToBottom();
    });
  }

  void _syncCoordinatorInfo() {
    _coordSenderInfo = (
      kernelId: resolveOrchestratorKernelId(
        agent: widget.coordinatorAgent,
        model: widget.coordinatorModel,
      ),
      modelLabel: formatOrchestratorModelAndEffort(
        widget.coordinatorModel ?? '',
        widget.coordinatorEffort ?? '',
      ),
    );
  }

  void _syncMembersIndex(List<OrchestratorMemberView> members) {
    final next = <String, _SenderInfo>{};
    for (final m in members) {
      next[m.name.trim().toLowerCase()] = (
        kernelId: resolveOrchestratorKernelId(agent: m.agent, model: m.model),
        modelLabel: formatOrchestratorModelAndEffort(m.model, m.effort),
      );
    }
    _memberSenderInfoByLower = next;
  }

  void _removeRichSpanCacheEntry(_RichSpanCacheKey key) {
    _richSpanCache.remove(key);
    if (_unresolvedCitesByCacheKey.remove(key) case final citedSeqs?) {
      for (final seq in citedSeqs) {
        final deps = _unresolvedCiteDependents[seq];
        if (deps != null) {
          deps.remove(key);
          if (deps.isEmpty) {
            _unresolvedCiteDependents.remove(seq);
          }
        }
      }
    }
  }

  void _trackUnresolvedCite(int seq, _RichSpanCacheKey cacheKey) {
    if (!_unresolvedCiteDependents.containsKey(seq) &&
        _unresolvedCiteDependents.length >= _maxUnresolvedCiteBuckets) {
      final oldestSeq = _unresolvedCiteDependents.keys.first;
      final evictedKeys = _unresolvedCiteDependents.remove(oldestSeq);
      if (evictedKeys != null) {
        for (final key in evictedKeys) {
          final seqs = _unresolvedCitesByCacheKey[key];
          if (seqs != null) {
            seqs.remove(oldestSeq);
            if (seqs.isEmpty) {
              _unresolvedCitesByCacheKey.remove(key);
            }
          }
        }
      }
    }
    (_unresolvedCiteDependents[seq] ??= <_RichSpanCacheKey>{}).add(cacheKey);
    (_unresolvedCitesByCacheKey[cacheKey] ??= <int>{}).add(seq);
  }

  void _recordMessage(OrchestratorBoardMessage m) {
    if (!isOrchestratorSystemName(m.from) && _seenPosters.add(m.from)) {
      _posters.add(m.from);
    }
    _posterCounts[m.from] = (_posterCounts[m.from] ?? 0) + 1;
    _existingSeqs.add(m.seq);
    (_messagesByPoster[m.from] ??= <OrchestratorBoardMessage>[]).add(m);
    if (_unresolvedCiteDependents.remove(m.seq) case final keys?) {
      for (final key in keys.toList()) {
        _removeRichSpanCacheEntry(key);
      }
    }
  }

  /// Incrementally ingests newly appended messages in O(Δ) when [messages]
  /// extends the previously synced prefix (verified by message object
  /// identity so cross-board switches or reloads with matching `seq` numbers
  /// always trigger a clean rebuild). Returns `true` when incremental append
  /// was used.
  bool _syncMessageMeta(List<OrchestratorBoardMessage> messages) {
    if (identical(_syncedMessagesRef, messages)) return true;

    final isAppendOnly =
        _syncedCount > 0 &&
        messages.length >= _syncedCount &&
        identical(messages[0], _syncedFirstMsg) &&
        identical(messages[_syncedCount - 1], _syncedLastMsg);

    if (isAppendOnly) {
      final prevCount = _syncedCount;
      for (var i = prevCount; i < messages.length; i++) {
        _recordMessage(messages[i]);
      }
      _syncedMessagesRef = messages;
      _syncedCount = messages.length;
      _syncedLastMsg = messages.last;
      return true;
    }

    _posters.clear();
    _seenPosters.clear();
    _posterCounts.clear();
    _existingSeqs.clear();
    _messagesByPoster.clear();
    for (final m in messages) {
      _recordMessage(m);
    }
    _syncedMessagesRef = messages;
    _syncedCount = messages.length;
    _syncedFirstMsg = messages.isEmpty ? null : messages.first;
    _syncedLastMsg = messages.isEmpty ? null : messages.last;

    _tokenCache.removeWhere((key, _) => !_existingSeqs.contains(key.$1));
    _richSpanCache.clear();
    _unresolvedCiteDependents.clear();
    _unresolvedCitesByCacheKey.clear();
    return false;
  }

  void _rebuildFiltered(List<OrchestratorBoardMessage> messages) {
    final poster = _selectedPoster;
    final list = poster == null
        ? messages
        : (_messagesByPoster[poster] ?? const <OrchestratorBoardMessage>[]);
    _filtered = list;
    _filteredKeyToIndex.clear();
    _filteredSeqToIndex.clear();
    for (var i = 0; i < list.length; i++) {
      final seq = list[i].seq;
      _filteredKeyToIndex[ValueKey('board-msg-$seq')] = i;
      _filteredSeqToIndex[seq] = i;
    }
  }

  void _appendFilteredDelta(
    List<OrchestratorBoardMessage> messages,
    int prevSyncedCount,
  ) {
    final poster = _selectedPoster;
    if (poster == null) {
      _filtered = messages;
      for (var i = prevSyncedCount; i < messages.length; i++) {
        final seq = messages[i].seq;
        _filteredKeyToIndex[ValueKey('board-msg-$seq')] = i;
        _filteredSeqToIndex[seq] = i;
      }
      return;
    }
    final list =
        _messagesByPoster[poster] ?? const <OrchestratorBoardMessage>[];
    final prevLen = _filteredKeyToIndex.length;
    _filtered = list;
    if (list.length >= prevLen) {
      for (var i = prevLen; i < list.length; i++) {
        final seq = list[i].seq;
        _filteredKeyToIndex[ValueKey('board-msg-$seq')] = i;
        _filteredSeqToIndex[seq] = i;
      }
    } else {
      _rebuildFiltered(messages);
    }
  }

  int _countAddedAfterSeq(List<OrchestratorBoardMessage> list, int afterSeq) {
    var count = 0;
    for (var i = list.length - 1; i >= 0; i--) {
      if (list[i].seq > afterSeq) {
        count++;
      } else {
        break;
      }
    }
    return count;
  }

  void _syncJumpLatestNotifier() {
    final hasOverflow =
        _scrollController.hasClients &&
        _scrollController.position.maxScrollExtent > 8;
    final show = !_isAtBottom && (_unseenNewCount > 0 || hasOverflow);
    final next = (show: show, unseen: _unseenNewCount);
    if (_jumpLatestNotifier.value != next) {
      _jumpLatestNotifier.value = next;
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorBoardFeed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coordinatorAgent != widget.coordinatorAgent ||
        oldWidget.coordinatorModel != widget.coordinatorModel ||
        oldWidget.coordinatorEffort != widget.coordinatorEffort) {
      _syncCoordinatorInfo();
    }
    if (!identical(oldWidget.members, widget.members)) {
      _syncMembersIndex(widget.members);
    }

    final messagesChanged = !identical(oldWidget.messages, widget.messages);
    final prevSyncedCount = _syncedCount;
    var incremental = true;
    if (messagesChanged) {
      incremental = _syncMessageMeta(widget.messages);
    }

    var filterCleared = false;
    if (_selectedPoster != null && !_seenPosters.contains(_selectedPoster)) {
      _selectedPoster = null;
      _unseenNewCount = 0;
      filterCleared = true;
    }

    if (filterCleared || (messagesChanged && !incremental)) {
      _rebuildFiltered(widget.messages);
    } else if (messagesChanged && widget.messages.length > prevSyncedCount) {
      _appendFilteredDelta(widget.messages, prevSyncedCount);
    }

    final newFilteredHeadSeq = _filtered.isEmpty ? 0 : _filtered.last.seq;
    if (filterCleared) {
      _lastSeenFilteredSeq = newFilteredHeadSeq;
      _syncJumpLatestNotifier();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _recomputeAtBottom();
      });
    } else if (messagesChanged) {
      final added = _countAddedAfterSeq(_filtered, _lastSeenFilteredSeq);
      if (added > 0) {
        _lastSeenFilteredSeq = newFilteredHeadSeq;
        if (_isAtBottom) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _scrollToBottom();
          });
        } else {
          _unseenNewCount += added;
          _syncJumpLatestNotifier();
        }
      } else if (newFilteredHeadSeq < _lastSeenFilteredSeq) {
        _lastSeenFilteredSeq = newFilteredHeadSeq;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _recomputeAtBottom();
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _listController.dispose();
    _jumpLatestNotifier.dispose();
    _highlightedSeqNotifier.dispose();
    _highlightTimer?.cancel();
    _tokenCache.clear();
    _richSpanCache.clear();
    _unresolvedCiteDependents.clear();
    _unresolvedCitesByCacheKey.clear();
    super.dispose();
  }

  void _onScroll() {
    _recomputeAtBottom();
  }

  void _recomputeAtBottom() {
    if (!_scrollController.hasClients) {
      if (!_isAtBottom || _unseenNewCount > 0) {
        _isAtBottom = true;
        _unseenNewCount = 0;
      }
      _syncJumpLatestNotifier();
      return;
    }
    final pos = _scrollController.position;
    final atBottom =
        pos.maxScrollExtent <= 4 || pos.pixels >= pos.maxScrollExtent - 24;
    if (atBottom != _isAtBottom || (atBottom && _unseenNewCount > 0)) {
      _isAtBottom = atBottom;
      if (atBottom) _unseenNewCount = 0;
    }
    _syncJumpLatestNotifier();
  }

  void _selectPoster(String? poster) {
    if (_selectedPoster == poster) return;
    setState(() {
      _selectedPoster = poster;
      _unseenNewCount = 0;
      _rebuildFiltered(widget.messages);
      _lastSeenFilteredSeq = _filtered.isEmpty ? 0 : _filtered.last.seq;
    });
    _syncJumpLatestNotifier();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _recomputeAtBottom();
    });
  }

  void _scrollToBottom() {
    _isAtBottom = true;
    _unseenNewCount = 0;
    _syncJumpLatestNotifier();
    if (!_scrollController.hasClients) return;
    if (_filtered.isNotEmpty &&
        _filtered.length > _shrinkWrapThreshold &&
        _listController.isAttached &&
        !_listController.isLocked &&
        _listController.numberOfItems == _filtered.length) {
      _listController.jumpToItem(
        index: _filtered.length - 1,
        scrollController: _scrollController,
        alignment: 1.0,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isAtBottom || !_scrollController.hasClients) return;
        final pos = _scrollController.position;
        if (pos.maxScrollExtent > pos.pixels + 1) {
          _scrollController.jumpTo(pos.maxScrollExtent);
        }
        _recomputeAtBottom();
      });
      return;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    _scrollController.jumpTo(maxExtent);
  }

  int _findMessageIndexBySeq(List<OrchestratorBoardMessage> list, int seq) {
    if (identical(list, _filtered)) {
      return _filteredSeqToIndex[seq] ?? -1;
    }
    var lo = 0;
    var hi = list.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final midSeq = list[mid].seq;
      if (midSeq == seq) return mid;
      if (midSeq < seq) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    for (var i = 0; i < list.length; i++) {
      if (list[i].seq == seq) return i;
    }
    return -1;
  }

  void _jumpToSeq(int seq) {
    if (!_existingSeqs.contains(seq)) return;
    final targetIndex = _findMessageIndexBySeq(widget.messages, seq);
    if (targetIndex < 0) return;
    final target = widget.messages[targetIndex];
    final needsClearFilter =
        _selectedPoster != null && target.from != _selectedPoster;

    _highlightTimer?.cancel();
    _highlightedSeqNotifier.value = seq;
    _highlightTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      _highlightedSeqNotifier.value = null;
    });

    if (needsClearFilter) {
      setState(() {
        _selectedPoster = null;
        _unseenNewCount = 0;
        _rebuildFiltered(widget.messages);
        _lastSeenFilteredSeq = _filtered.isEmpty ? 0 : _filtered.last.seq;
      });
      _syncJumpLatestNotifier();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _revealFilteredSeq(seq);
      });
      return;
    }

    _revealFilteredSeq(seq);
  }

  void _revealFilteredSeq(int seq) {
    final resolvedIdx = _filteredSeqToIndex[seq];
    if (resolvedIdx == null || !_scrollController.hasClients) return;
    if (resolvedIdx == 0) {
      _scrollController.jumpTo(0);
      _recomputeAtBottom();
      return;
    }
    if (_listController.isAttached &&
        !_listController.isLocked &&
        resolvedIdx < _listController.numberOfItems) {
      _listController.jumpToItem(
        index: resolvedIdx,
        scrollController: _scrollController,
        alignment: 0.25,
      );
      _recomputeAtBottom();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final idx = _filteredSeqToIndex[seq];
      if (idx == null) return;
      if (idx == 0) {
        _scrollController.jumpTo(0);
      } else if (_listController.isAttached &&
          !_listController.isLocked &&
          idx < _listController.numberOfItems) {
        _listController.jumpToItem(
          index: idx,
          scrollController: _scrollController,
          alignment: 0.25,
        );
      }
      _recomputeAtBottom();
    });
  }

  _SenderInfo _senderInfo(String sender) {
    if (isOrchestratorCoordinatorName(sender)) {
      return _coordSenderInfo;
    }
    return _memberSenderInfoByLower[sender.trim().toLowerCase()] ??
        const (kernelId: null, modelLabel: '');
  }

  String _displaySender(String name) =>
      isOrchestratorCoordinatorName(name) ? '指挥官' : name;

  String _formatTime(DateTime ts) {
    final local = ts.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  /// Short message lists shrink tightly to content height; longer lists exceed
  /// the 340px dock viewport anyway and stay non-shrinkWrap for lazy layout.
  static const int _shrinkWrapThreshold = 12;

  static double _estimateRowExtent(int? index, double crossAxisExtent) =>
      _estimatedRowExtent;

  @override
  Widget build(BuildContext context) {
    final allMessages = widget.messages;
    if (allMessages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
        child: Center(
          child: Text(
            '消息板暂无记录',
            style: TextStyle(color: AppColors.textFaint, fontSize: 12),
          ),
        ),
      );
    }

    final filtered = _filtered;
    final brightness = Theme.of(context).brightness;

    return LayoutBuilder(
      builder: (context, constraints) {
        final expandHeight =
            widget.fillHeight && constraints.maxHeight.isFinite;
        final shrinkWrap =
            !expandHeight && filtered.length <= _shrinkWrapThreshold;

        final listStack = Stack(
          children: [
            ScrollEdgeFade(
              fadeLength: 28,
              child: SuperListView.builder(
                key: const ValueKey('orchestrator-board-scroll'),
                controller: _scrollController,
                listController: _listController,
                shrinkWrap: shrinkWrap,
                cacheExtent: _feedCacheExtent,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                extentEstimation: _estimateRowExtent,
                findChildIndexCallback: (key) => _filteredKeyToIndex[key],
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                itemCount: filtered.length,
                itemBuilder: (context, index) => _buildMessageRow(
                  context,
                  filtered[index],
                  _existingSeqs,
                  brightness,
                ),
              ),
            ),
            ValueListenableBuilder<({bool show, int unseen})>(
              valueListenable: _jumpLatestNotifier,
              builder: (context, state, _) {
                if (!state.show) return const SizedBox.shrink();
                return Positioned(
                  right: 10,
                  bottom: 8,
                  child: _buildJumpLatestPill(context, state.unseen),
                );
              },
            ),
          ],
        );

        return Column(
          mainAxisSize: expandHeight ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_posters.length > 1)
              _buildFilterStrip(
                context,
                _posters,
                _posterCounts,
                allMessages.length,
              ),
            if (expandHeight)
              Expanded(child: listStack)
            else
              Flexible(child: listStack),
          ],
        );
      },
    );
  }

  Widget _buildFilterStrip(
    BuildContext context,
    List<String> posters,
    Map<String, int> counts,
    int total,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    final stripHeight = math.max(28.0, textScaler.scale(11.0) * 1.45 + 12.0);
    return SizedBox(
      height: stripHeight,
      child: ScrollEdgeFade(
        axis: Axis.horizontal,
        fadeLength: 20,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          scrollCacheExtent: const ScrollCacheExtent.pixels(160.0),
          addAutomaticKeepAlives: false,
          addRepaintBoundaries: true,
          padding: const EdgeInsets.fromLTRB(10, 5, 10, 2),
          itemCount: posters.length + 1,
          separatorBuilder: (_, _) => const SizedBox(width: 5),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Align(
                alignment: Alignment.centerLeft,
                child: _FilterChip(
                  key: const ValueKey('board-filter-all'),
                  label: '全部',
                  count: total,
                  selected: _selectedPoster == null,
                  onTap: () => _selectPoster(null),
                ),
              );
            }
            final poster = posters[index - 1];
            final info = _senderInfo(poster);
            return Align(
              alignment: Alignment.centerLeft,
              child: _FilterChip(
                key: ValueKey('board-filter-$poster'),
                label: _displaySender(poster),
                count: counts[poster] ?? 0,
                showKernelIcon: true,
                kernelId: info.kernelId,
                outbound: isOrchestratorCoordinatorName(poster),
                selected: _selectedPoster == poster,
                onTap: () =>
                    _selectPoster(_selectedPoster == poster ? null : poster),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildMessageRow(
    BuildContext context,
    OrchestratorBoardMessage msg,
    Set<int> existingSeqs,
    Brightness brightness,
  ) {
    final isCoord = isOrchestratorCoordinatorName(msg.from);
    final isSystem = isOrchestratorSystemName(msg.from);
    final senderInfo = _senderInfo(msg.from);
    final hasMentions = msg.isAll || msg.mentions.isNotEmpty;
    final hasModel = senderInfo.modelLabel.isNotEmpty;
    final mentionSummary = msg.isAll
        ? '@all'
        : msg.mentions.map((m) => '@${_displaySender(m)}').join(' ');

    final senderWidget = GestureDetector(
      onTap: widget.onOpenSender == null || isCoord || isSystem
          ? null
          : () => widget.onOpenSender!(msg.from),
      child: Text(
        _displaySender(msg.from),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: AppColors.textPrimary,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    final Widget headerMiddle;
    if (!hasModel && !hasMentions) {
      headerMiddle = senderWidget;
    } else if (hasModel && !hasMentions) {
      headerMiddle = _HeaderMiddleRow(
        hasModel: true,
        hasMentions: false,
        children: [
          senderWidget,
          Text(
            senderInfo.modelLabel,
            key: ValueKey('board-msg-model-${msg.seq}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.uiCodeStyle(10.5).copyWith(
              color: AppColors.textFaint,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1.2,
            ),
          ),
        ],
      );
    } else if (!hasModel && hasMentions) {
      headerMiddle = _HeaderMiddleRow(
        hasModel: false,
        hasMentions: true,
        children: [
          senderWidget,
          Text(
            ' → ',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: TextStyle(color: AppColors.textFaint, fontSize: 11),
          ),
          Text(
            mentionSummary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.accent,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      );
    } else {
      headerMiddle = _HeaderMiddleRow(
        hasModel: true,
        hasMentions: true,
        children: [
          senderWidget,
          Text(
            senderInfo.modelLabel,
            key: ValueKey('board-msg-model-${msg.seq}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.uiCodeStyle(10.5).copyWith(
              color: AppColors.textFaint,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1.2,
            ),
          ),
          Text(
            ' → ',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: TextStyle(color: AppColors.textFaint, fontSize: 11),
          ),
          Text(
            mentionSummary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.accent,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      );
    }

    final Widget content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // #seq pill
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: AppColors.inlineCodeBackground,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '#${msg.seq}',
                  style: AppFonts.uiCodeStyle(10.5).copyWith(
                    color: AppColors.textMuted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    height: 1.25,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              ChatKernelAvatar(
                kernelId: senderInfo.kernelId,
                outbound: isCoord,
                size: 13,
                tooltip: senderInfo.modelLabel.isNotEmpty
                    ? senderInfo.modelLabel
                    : _displaySender(msg.from),
              ),
              const SizedBox(width: 5),
              Expanded(child: headerMiddle),
              if (msg.isDone) ...[
                const SizedBox(width: 6),
                _TinyTag(label: 'done', color: AppColors.added),
              ] else if (msg.isClose) ...[
                const SizedBox(width: 6),
                _TinyTag(label: 'close', color: AppColors.textMuted),
              ] else if (msg.isBrief) ...[
                const SizedBox(width: 6),
                _TinyTag(label: 'brief', color: AppColors.textMuted),
              ],
              const SizedBox(width: 8),
              Text(
                _formatTime(msg.ts),
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 10.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: _buildRichBody(context, msg, existingSeqs, brightness),
          ),
        ],
      ),
    );

    return KeyedSubtree(
      key: ValueKey('board-msg-${msg.seq}'),
      child: ValueListenableBuilder<int?>(
        valueListenable: _highlightedSeqNotifier,
        builder: (context, highlightedSeq, child) {
          if (highlightedSeq != msg.seq) return child!;
          return DecoratedBox(
            key: ValueKey('board-msg-highlight-${msg.seq}'),
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: child,
          );
        },
        child: content,
      ),
    );
  }

  static final RegExp _bodyTokenPattern = RegExp(
    r'(?<![A-Za-z0-9_./])#(\d+)|(?<![A-Za-z0-9_.])@([\p{L}\p{N}_-]+)|(\[done\])',
    unicode: true,
  );

  List<_BodyToken> _tokenizeBody(int seq, String text) {
    final key = (seq, text);
    final existing = _tokenCache[key];
    if (existing != null) return existing;
    if (_tokenCache.length >= _maxTokenCacheEntries) {
      _tokenCache.remove(_tokenCache.keys.first);
    }
    final tokens = <_BodyToken>[];
    var cursor = 0;
    for (final match in _bodyTokenPattern.allMatches(text)) {
      if (match.start > cursor) {
        tokens.add(_PlainToken(text.substring(cursor, match.start)));
      }
      final citeNumStr = match.group(1);
      final mentionName = match.group(2);
      final doneTag = match.group(3);
      if (citeNumStr != null) {
        tokens.add(_CiteToken(citeNumStr, int.tryParse(citeNumStr)));
      } else if (mentionName != null) {
        tokens.add(_MentionToken(mentionName));
      } else if (doneTag != null) {
        tokens.add(_DoneToken(doneTag));
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      tokens.add(_PlainToken(text.substring(cursor)));
    }
    final frozen = List<_BodyToken>.unmodifiable(tokens);
    _tokenCache[key] = frozen;
    return frozen;
  }

  Widget _buildRichBody(
    BuildContext context,
    OrchestratorBoardMessage msg,
    Set<int> existingSeqs,
    Brightness brightness,
  ) {
    final text = msg.text.trim();
    final accentColor = AppColors.accent;
    final addedColor = AppColors.added;
    final mutedColor = AppColors.textMuted;
    final cacheKey = (
      msg.seq,
      text,
      brightness,
      accentColor.toARGB32(),
      addedColor.toARGB32(),
      mutedColor.toARGB32(),
    );
    var spans = _richSpanCache[cacheKey];
    if (spans == null) {
      if (_richSpanCache.length >= _maxRichSpanCacheEntries) {
        _removeRichSpanCacheEntry(_richSpanCache.keys.first);
      }
      final tokens = _tokenizeBody(msg.seq, text);
      final built = <InlineSpan>[];
      final seenCitations = <int, int>{};
      for (final token in tokens) {
        switch (token) {
          case _PlainToken(:final text):
            built.add(TextSpan(text: text));
          case _CiteToken(:final rawNum, :final seq):
            final exists = seq != null && existingSeqs.contains(seq);
            if (exists) {
              final occ = seenCitations[seq] ?? 0;
              seenCitations[seq] = occ + 1;
              final key = occ == 0
                  ? ValueKey('board-cite-${msg.seq}-$seq')
                  : ValueKey('board-cite-${msg.seq}-$seq-$occ');
              built.add(
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: _CitationButton(
                    key: key,
                    seq: seq,
                    onTap: () => _jumpToSeq(seq),
                  ),
                ),
              );
            } else {
              if (seq != null) {
                _trackUnresolvedCite(seq, cacheKey);
              }
              built.add(
                TextSpan(
                  text: '#$rawNum',
                  style: TextStyle(color: mutedColor),
                ),
              );
            }
          case _MentionToken(:final name):
            built.add(
              TextSpan(
                text: '@$name',
                style: TextStyle(
                  color: accentColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            );
          case _DoneToken(:final raw):
            built.add(
              TextSpan(
                text: raw,
                style: TextStyle(
                  color: addedColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            );
        }
      }
      spans = List<InlineSpan>.unmodifiable(built);
      _richSpanCache[cacheKey] = spans;
    }

    return Text.rich(
      TextSpan(
        style: TextStyle(color: AppColors.text, fontSize: 12, height: 1.42),
        children: spans,
      ),
    );
  }

  Widget _buildJumpLatestPill(BuildContext context, int unseenCount) {
    final label = unseenCount > 0 ? '最新 (+$unseenCount)' : '最新';
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: const ValueKey('board-jump-latest'),
        behavior: HitTestBehavior.opaque,
        onTap: _scrollToBottom,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: hovered ? AppColors.surfaceRaised : AppColors.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: AppColors.accent.withValues(alpha: hovered ? 0.65 : 0.4),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Codicons.arrowDown, size: 11, color: AppColors.accent),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.showKernelIcon = false,
    this.kernelId,
    this.outbound = false,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final bool showKernelIcon;
  final String? kernelId;
  final bool outbound;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.14)
                : hovered
                ? AppColors.bubbleHover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showKernelIcon) ...[
                ChatKernelAvatar(
                  kernelId: kernelId,
                  outbound: outbound,
                  size: 11,
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppColors.textPrimary : AppColors.textMuted,
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
                ),
              ),
              const SizedBox(width: 3),
              Text(
                '$count',
                style: TextStyle(
                  color: selected ? AppColors.accent : AppColors.textFaint,
                  fontSize: 10.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CitationButton extends StatelessWidget {
  const _CitationButton({super.key, required this.seq, required this.onTap});

  final int seq;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 1),
          padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
          decoration: BoxDecoration(
            color: AppColors.accent.withValues(alpha: hovered ? 0.22 : 0.12),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: AppColors.accent.withValues(alpha: hovered ? 0.55 : 0.28),
              width: 0.6,
            ),
          ),
          child: Text(
            '#$seq',
            style: AppFonts.uiCodeStyle(10.5).copyWith(
              color: AppColors.accent,
              fontWeight: FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}

class _TinyTag extends StatelessWidget {
  const _TinyTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(3.5),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
    );
  }
}

sealed class _BodyToken {
  const _BodyToken();
}

final class _PlainToken extends _BodyToken {
  const _PlainToken(this.text);
  final String text;
}

final class _CiteToken extends _BodyToken {
  const _CiteToken(this.rawNum, this.seq);
  final String rawNum;
  final int? seq;
}

final class _MentionToken extends _BodyToken {
  const _MentionToken(this.name);
  final String name;
}

final class _DoneToken extends _BodyToken {
  const _DoneToken(this.raw);
  final String raw;
}

/// Zero-`LayoutBuilder` single-pass horizontal layout for the message header
/// middle segment (`sender`, optional `model`, optional `' → '` + `mentions`)
/// that clamps sender/model proportionally to exact available width and never
/// overflows regardless of font metrics.
class _HeaderMiddleRow extends MultiChildRenderObjectWidget {
  const _HeaderMiddleRow({
    required this.hasModel,
    required this.hasMentions,
    required super.children,
  });

  final bool hasModel;
  final bool hasMentions;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeaderMiddleRow(hasModel, hasMentions);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderHeaderMiddleRow renderObject,
  ) {
    renderObject
      ..hasModel = hasModel
      ..hasMentions = hasMentions;
  }
}

class _HeaderMiddleParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeaderMiddleRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeaderMiddleParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeaderMiddleParentData> {
  _RenderHeaderMiddleRow(this._hasModel, this._hasMentions);

  bool _hasModel;
  bool _hasMentions;

  set hasModel(bool value) {
    if (_hasModel == value) return;
    _hasModel = value;
    markNeedsLayout();
  }

  set hasMentions(bool value) {
    if (_hasMentions == value) return;
    _hasMentions = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeaderMiddleParentData) {
      child.parentData = _HeaderMiddleParentData();
    }
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final avail = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
    final maxH = constraints.maxHeight;
    final boxes = <RenderBox>[];
    for (var child = firstChild; child != null; child = childAfter(child)) {
      boxes.add(child);
    }
    if (boxes.isEmpty) {
      return constraints.constrain(Size.zero);
    }

    var height = 0.0;
    if (_hasModel && !_hasMentions && boxes.length >= 2) {
      final gap = math.min(5.0, avail);
      final senderMax = math.min(140.0, math.max(0.0, (avail - gap) * 0.45));
      final senderSz = boxes[0].getDryLayout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
      );
      final effectiveGap = math.min(gap, math.max(0.0, avail - senderSz.width));
      final modelW = math.max(0.0, avail - senderSz.width - effectiveGap);
      final modelSz = boxes[1].getDryLayout(
        BoxConstraints(minWidth: modelW, maxWidth: modelW, maxHeight: maxH),
      );
      height = math.max(senderSz.height, modelSz.height);
    } else if (!_hasModel && _hasMentions && boxes.length >= 3) {
      final arrowSz = boxes[1].getDryLayout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
      );
      final arrowW = math.min(arrowSz.width, avail);
      final senderMax = math.min(140.0, math.max(0.0, (avail - arrowW) * 0.45));
      final senderSz = boxes[0].getDryLayout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
      );
      final mentionsW = math.max(0.0, avail - senderSz.width - arrowW);
      final mentionsSz = boxes[2].getDryLayout(
        BoxConstraints(
          minWidth: mentionsW,
          maxWidth: mentionsW,
          maxHeight: maxH,
        ),
      );
      height = math.max(
        senderSz.height,
        math.max(arrowSz.height, mentionsSz.height),
      );
    } else if (_hasModel && _hasMentions && boxes.length >= 4) {
      final arrowSz = boxes[2].getDryLayout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
      );
      final arrowW = math.min(arrowSz.width, avail);
      final remForSenderAndModel = math.max(0.0, avail - arrowW);
      final gap = math.min(5.0, remForSenderAndModel);
      final usable = math.max(0.0, remForSenderAndModel - gap);
      final senderMax = math.min(120.0, usable * 0.34);
      final modelCap = math.min(180.0, usable * 0.44);
      final senderSz = boxes[0].getDryLayout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
      );
      final effectiveGap = math.min(
        gap,
        math.max(0.0, remForSenderAndModel - senderSz.width),
      );
      final modelMax = math.min(
        modelCap,
        math.max(0.0, remForSenderAndModel - senderSz.width - effectiveGap),
      );
      final modelSz = boxes[1].getDryLayout(
        BoxConstraints(maxWidth: modelMax, maxHeight: maxH),
      );
      final used = senderSz.width + effectiveGap + modelSz.width + arrowW;
      final mentionsW = math.max(0.0, avail - used);
      final mentionsSz = boxes[3].getDryLayout(
        BoxConstraints(
          minWidth: mentionsW,
          maxWidth: mentionsW,
          maxHeight: maxH,
        ),
      );
      height = math.max(
        math.max(senderSz.height, modelSz.height),
        math.max(arrowSz.height, mentionsSz.height),
      );
    } else {
      final firstSz = boxes.first.getDryLayout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
      );
      height = firstSz.height;
    }

    return constraints.constrain(Size(avail, height));
  }

  @override
  void performLayout() {
    final avail = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
    final maxH = constraints.maxHeight;
    final boxes = <RenderBox>[];
    for (var child = firstChild; child != null; child = childAfter(child)) {
      boxes.add(child);
    }
    if (boxes.isEmpty) {
      size = constraints.constrain(Size.zero);
      return;
    }

    var height = 0.0;
    var x = 0.0;
    void place(RenderBox box, double dx) {
      (box.parentData! as _HeaderMiddleParentData).offset = Offset(dx, 0);
      height = math.max(height, box.size.height);
    }

    void zeroRest(int fromIndex) {
      for (var i = fromIndex; i < boxes.length; i++) {
        boxes[i].layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
        (boxes[i].parentData! as _HeaderMiddleParentData).offset = Offset.zero;
      }
    }

    if (_hasModel && !_hasMentions && boxes.length >= 2) {
      final gap = math.min(5.0, avail);
      final sender = boxes[0];
      final model = boxes[1];
      final senderMax = math.min(140.0, math.max(0.0, (avail - gap) * 0.45));
      sender.layout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(sender, 0);
      final effectiveGap = math.min(
        gap,
        math.max(0.0, avail - sender.size.width),
      );
      x = sender.size.width + effectiveGap;
      final modelW = math.max(0.0, avail - x);
      model.layout(
        BoxConstraints(minWidth: modelW, maxWidth: modelW, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(model, x);
      zeroRest(2);
    } else if (!_hasModel && _hasMentions && boxes.length >= 3) {
      final sender = boxes[0];
      final arrow = boxes[1];
      final mentions = boxes[2];
      arrow.layout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
        parentUsesSize: true,
      );
      final arrowW = math.min(arrow.size.width, avail);
      final senderMax = math.min(140.0, math.max(0.0, (avail - arrowW) * 0.45));
      sender.layout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(sender, 0);
      x = sender.size.width;
      place(arrow, x);
      x += arrowW;
      final mentionsW = math.max(0.0, avail - x);
      mentions.layout(
        BoxConstraints(
          minWidth: mentionsW,
          maxWidth: mentionsW,
          maxHeight: maxH,
        ),
        parentUsesSize: true,
      );
      place(mentions, x);
      zeroRest(3);
    } else if (_hasModel && _hasMentions && boxes.length >= 4) {
      final sender = boxes[0];
      final model = boxes[1];
      final arrow = boxes[2];
      final mentions = boxes[3];
      arrow.layout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
        parentUsesSize: true,
      );
      final arrowW = math.min(arrow.size.width, avail);
      final remForSenderAndModel = math.max(0.0, avail - arrowW);
      final gap = math.min(5.0, remForSenderAndModel);
      final usable = math.max(0.0, remForSenderAndModel - gap);
      final senderMax = math.min(120.0, usable * 0.34);
      final modelCap = math.min(180.0, usable * 0.44);
      sender.layout(
        BoxConstraints(maxWidth: senderMax, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(sender, 0);
      final effectiveGap = math.min(
        gap,
        math.max(0.0, remForSenderAndModel - sender.size.width),
      );
      x = sender.size.width + effectiveGap;
      final modelMax = math.min(
        modelCap,
        math.max(0.0, remForSenderAndModel - sender.size.width - effectiveGap),
      );
      model.layout(
        BoxConstraints(maxWidth: modelMax, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(model, x);
      x += model.size.width;
      place(arrow, x);
      x += arrowW;
      final mentionsW = math.max(0.0, avail - x);
      mentions.layout(
        BoxConstraints(
          minWidth: mentionsW,
          maxWidth: mentionsW,
          maxHeight: maxH,
        ),
        parentUsesSize: true,
      );
      place(mentions, x);
      zeroRest(4);
    } else {
      boxes.first.layout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
        parentUsesSize: true,
      );
      place(boxes.first, 0);
      zeroRest(1);
    }

    size = constraints.constrain(Size(avail, height));
    for (final box in boxes) {
      final pd = box.parentData! as _HeaderMiddleParentData;
      pd.offset = Offset(pd.offset.dx, (size.height - box.size.height) / 2);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
