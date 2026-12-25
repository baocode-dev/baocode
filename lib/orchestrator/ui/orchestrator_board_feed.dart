import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/widgets/agent_message_block.dart' show ChatKernelAvatar;
import '../../chat/widgets/hover_builder.dart';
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
  });

  final List<OrchestratorBoardMessage> messages;
  final List<OrchestratorMemberView> members;
  final ValueChanged<String>? onOpenSender;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;

  @override
  State<OrchestratorBoardFeed> createState() => _OrchestratorBoardFeedState();
}

class _OrchestratorBoardFeedState extends State<OrchestratorBoardFeed> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _rowKeys = <int, GlobalKey>{};
  final Map<(int, String), List<_BodyToken>> _tokenCache =
      <(int, String), List<_BodyToken>>{};
  final Map<
    (int, String, int, Brightness, Color, Color, Color),
    List<InlineSpan>
  >
  _richSpanCache =
      <
        (int, String, int, Brightness, Color, Color, Color),
        List<InlineSpan>
      >{};

  Timer? _highlightTimer;

  List<String> _posters = const <String>[];
  Map<String, int> _posterCounts = const <String, int>{};
  Map<String, OrchestratorMemberView> _membersByLower =
      const <String, OrchestratorMemberView>{};
  Set<int> _existingSeqs = const <int>{};
  int _existingSeqsHash = 0;

  String? _selectedPoster;
  int? _highlightedSeq;
  bool _isAtBottom = true;
  int _unseenNewCount = 0;
  int _lastSeenFilteredSeq = 0;

  @override
  void initState() {
    super.initState();
    _syncMembersIndex(widget.members);
    _syncMessageMeta(widget.messages);
    final initialFiltered = _filteredMessages(widget.messages, _selectedPoster);
    _lastSeenFilteredSeq =
        initialFiltered.isEmpty ? 0 : initialFiltered.last.seq;
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToBottom();
    });
  }

  void _syncMembersIndex(List<OrchestratorMemberView> members) {
    _membersByLower = {
      for (final m in members) m.name.trim().toLowerCase(): m,
    };
  }

  void _syncMessageMeta(List<OrchestratorBoardMessage> messages) {
    final seenPosters = <String>{};
    final posters = <String>[];
    final counts = <String, int>{};
    final seqs = <int>{};
    for (final m in messages) {
      if (seenPosters.add(m.from)) {
        posters.add(m.from);
      }
      counts[m.from] = (counts[m.from] ?? 0) + 1;
      seqs.add(m.seq);
    }
    _posters = posters;
    _posterCounts = counts;
    _existingSeqs = seqs;
    _existingSeqsHash = Object.hashAll(
      messages.map((m) => m.seq),
    );
    _rowKeys.removeWhere((seq, _) => !seqs.contains(seq));
    _tokenCache.removeWhere((key, _) => !seqs.contains(key.$1));
    _richSpanCache.removeWhere(
      (key, _) => !seqs.contains(key.$1) || key.$3 != _existingSeqsHash,
    );
  }

  List<OrchestratorBoardMessage> _filteredMessages(
    List<OrchestratorBoardMessage> messages,
    String? poster,
  ) {
    if (poster == null) return messages;
    return [
      for (final m in messages)
        if (m.from == poster) m,
    ];
  }

  @override
  void didUpdateWidget(covariant OrchestratorBoardFeed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.members, widget.members)) {
      _syncMembersIndex(widget.members);
    }
    if (!identical(oldWidget.messages, widget.messages)) {
      _syncMessageMeta(widget.messages);
    }

    var filterCleared = false;
    if (_selectedPoster != null && !_posters.contains(_selectedPoster)) {
      _selectedPoster = null;
      _unseenNewCount = 0;
      filterCleared = true;
    }

    final filtered = _filteredMessages(widget.messages, _selectedPoster);
    final newFilteredHeadSeq = filtered.isEmpty ? 0 : filtered.last.seq;
    if (filterCleared) {
      _lastSeenFilteredSeq = newFilteredHeadSeq;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _recomputeAtBottom();
      });
    } else {
      final added = filtered.where((m) => m.seq > _lastSeenFilteredSeq).length;
      if (added > 0) {
        _lastSeenFilteredSeq = newFilteredHeadSeq;
        if (_isAtBottom) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _scrollToBottom();
          });
        } else {
          _unseenNewCount += added;
        }
      } else if (newFilteredHeadSeq < _lastSeenFilteredSeq) {
        _lastSeenFilteredSeq = newFilteredHeadSeq;
      }
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _highlightTimer?.cancel();
    _tokenCache.clear();
    _richSpanCache.clear();
    super.dispose();
  }

  void _onScroll() {
    _recomputeAtBottom();
  }

  void _recomputeAtBottom() {
    if (!_scrollController.hasClients) {
      if (!_isAtBottom || _unseenNewCount > 0) {
        setState(() {
          _isAtBottom = true;
          _unseenNewCount = 0;
        });
      }
      return;
    }
    final pos = _scrollController.position;
    final atBottom =
        pos.maxScrollExtent <= 4 || pos.pixels >= pos.maxScrollExtent - 24;
    if (atBottom != _isAtBottom || (atBottom && _unseenNewCount > 0)) {
      setState(() {
        _isAtBottom = atBottom;
        if (atBottom) _unseenNewCount = 0;
      });
    }
  }

  void _selectPoster(String? poster) {
    if (_selectedPoster == poster) return;
    final nextFiltered = _filteredMessages(widget.messages, poster);
    setState(() {
      _selectedPoster = poster;
      _unseenNewCount = 0;
      _lastSeenFilteredSeq = nextFiltered.isEmpty ? 0 : nextFiltered.last.seq;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _recomputeAtBottom();
    });
  }

  void _scrollToBottom() {
    if (!_isAtBottom || _unseenNewCount > 0) {
      setState(() {
        _isAtBottom = true;
        _unseenNewCount = 0;
      });
    }
    if (!_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    _scrollController.jumpTo(maxExtent);
  }

  void _jumpToSeq(int seq) {
    final targetIndex = widget.messages.indexWhere((m) => m.seq == seq);
    if (targetIndex < 0) return;
    final target = widget.messages[targetIndex];
    final needsClearFilter =
        _selectedPoster != null && target.from != _selectedPoster;

    _highlightTimer?.cancel();
    setState(() {
      if (needsClearFilter) {
        _selectedPoster = null;
        _unseenNewCount = 0;
        _lastSeenFilteredSeq =
            widget.messages.isEmpty ? 0 : widget.messages.last.seq;
      }
      _highlightedSeq = seq;
    });
    _highlightTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      setState(() => _highlightedSeq = null);
    });

    if (!needsClearFilter) {
      final existingCtx = _rowKeys[seq]?.currentContext;
      if (existingCtx != null) {
        _revealRowContext(existingCtx);
        return;
      }
    }

    if (targetIndex == 0 && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _scheduleRevealSeq(seq, attemptsLeft: 10, initialEstimate: true);
  }

  void _revealRowContext(BuildContext ctx) {
    Scrollable.ensureVisible(
      ctx,
      duration: Duration.zero,
      alignment: 0.25,
    );
  }

  void _scheduleRevealSeq(
    int seq, {
    required int attemptsLeft,
    required bool initialEstimate,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _rowKeys[seq]?.currentContext;
      if (ctx != null) {
        _revealRowContext(ctx);
        return;
      }
      if (attemptsLeft <= 0 || !_scrollController.hasClients) return;

      final activeList = _filteredMessages(widget.messages, _selectedPoster);
      final resolvedIdx = activeList.indexWhere((m) => m.seq == seq);
      if (resolvedIdx < 0) return;

      final pos = _scrollController.position;
      if (pos.maxScrollExtent <= 0) return;

      final double targetOffset;
      if (resolvedIdx == 0) {
        targetOffset = 0;
      } else if (resolvedIdx >= activeList.length - 1) {
        targetOffset = pos.maxScrollExtent;
      } else if (initialEstimate) {
        final ratio = resolvedIdx / math.max(1, activeList.length - 1);
        targetOffset = (pos.maxScrollExtent * ratio).clamp(
          0.0,
          pos.maxScrollExtent,
        );
      } else {
        int? minMountedIdx;
        int? maxMountedIdx;
        for (var i = 0; i < activeList.length; i++) {
          if (_rowKeys[activeList[i].seq]?.currentContext != null) {
            minMountedIdx ??= i;
            maxMountedIdx = i;
          }
        }
        final step = math.max(pos.viewportDimension * 0.8, 120.0);
        if (minMountedIdx != null && resolvedIdx < minMountedIdx) {
          targetOffset = math.max(0.0, pos.pixels - step);
        } else if (maxMountedIdx != null && resolvedIdx > maxMountedIdx) {
          targetOffset = math.min(pos.maxScrollExtent, pos.pixels + step);
        } else {
          final ratio = resolvedIdx / math.max(1, activeList.length - 1);
          targetOffset = (pos.maxScrollExtent * ratio).clamp(
            0.0,
            pos.maxScrollExtent,
          );
        }
      }

      if ((targetOffset - pos.pixels).abs() < 1.0) return;
      _scrollController.jumpTo(targetOffset);
      _scheduleRevealSeq(
        seq,
        attemptsLeft: attemptsLeft - 1,
        initialEstimate: false,
      );
    });
  }

  ({String? kernelId, String modelLabel}) _senderInfo(String sender) {
    if (isOrchestratorCoordinatorName(sender)) {
      final kernelId = resolveOrchestratorKernelId(
        agent: widget.coordinatorAgent,
        model: widget.coordinatorModel,
      );
      final modelLabel = formatOrchestratorModelAndEffort(
        widget.coordinatorModel ?? '',
        widget.coordinatorEffort ?? '',
      );
      return (kernelId: kernelId, modelLabel: modelLabel);
    }
    final member = _membersByLower[sender.trim().toLowerCase()];
    if (member == null) {
      return (kernelId: null, modelLabel: '');
    }
    final kernelId = resolveOrchestratorKernelId(
      agent: member.agent,
      model: member.model,
    );
    final modelLabel = formatOrchestratorModelAndEffort(
      member.model,
      member.effort,
    );
    return (kernelId: kernelId, modelLabel: modelLabel);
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

    final filtered = _filteredMessages(allMessages, _selectedPoster);
    final brightness = Theme.of(context).brightness;
    final showJumpLatest =
        !_isAtBottom &&
        (_unseenNewCount > 0 ||
            (_scrollController.hasClients &&
                _scrollController.position.maxScrollExtent > 8));

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_posters.length > 1)
          _buildFilterStrip(
            context,
            _posters,
            _posterCounts,
            allMessages.length,
          ),
        Flexible(
          child: Stack(
            children: [
              ListView.builder(
                key: const ValueKey('orchestrator-board-scroll'),
                controller: _scrollController,
                shrinkWrap: filtered.length <= _shrinkWrapThreshold,
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                itemCount: filtered.length,
                itemBuilder: (context, index) => _buildMessageRow(
                  context,
                  filtered[index],
                  _existingSeqs,
                  brightness,
                ),
              ),
              if (showJumpLatest)
                Positioned(
                  right: 10,
                  bottom: 8,
                  child: _buildJumpLatestPill(context),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterStrip(
    BuildContext context,
    List<String> posters,
    Map<String, int> counts,
    int total,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _FilterChip(
              key: const ValueKey('board-filter-all'),
              label: '全部',
              count: total,
              selected: _selectedPoster == null,
              onTap: () => _selectPoster(null),
            ),
            for (final poster in posters) ...[
              const SizedBox(width: 5),
              () {
                final info = _senderInfo(poster);
                return _FilterChip(
                  key: ValueKey('board-filter-$poster'),
                  label: _displaySender(poster),
                  count: counts[poster] ?? 0,
                  showKernelIcon: true,
                  kernelId: info.kernelId,
                  outbound: isOrchestratorCoordinatorName(poster),
                  selected: _selectedPoster == poster,
                  onTap: () => _selectPoster(
                    _selectedPoster == poster ? null : poster,
                  ),
                );
              }(),
            ],
          ],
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
    final rowKey = _rowKeys.putIfAbsent(msg.seq, GlobalKey.new);
    final isHighlighted = _highlightedSeq == msg.seq;
    final isCoord = isOrchestratorCoordinatorName(msg.from);
    final senderInfo = _senderInfo(msg.from);
    final hasMentions = msg.isAll || msg.mentions.isNotEmpty;
    final mentionSummary = msg.isAll
        ? '@all'
        : msg.mentions.map((m) => '@${_displaySender(m)}').join(' ');

    Widget content = Padding(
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
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final avail = constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : 320.0;
                    final senderWidget = GestureDetector(
                      onTap: widget.onOpenSender == null || isCoord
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
                    final hasModel = senderInfo.modelLabel.isNotEmpty;
                    if (!hasModel && !hasMentions) {
                      return senderWidget;
                    }
                    if (hasModel && !hasMentions) {
                      final senderMax = math.min(
                        140.0,
                        math.max(0.0, (avail - 6.0) * 0.45),
                      );
                      return Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: senderMax),
                            child: senderWidget,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              senderInfo.modelLabel,
                              key: ValueKey('board-msg-model-${msg.seq}'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.uiCodeStyle(10.5).copyWith(
                                color: AppColors.textFaint,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    if (!hasModel && hasMentions) {
                      final senderMax = math.min(
                        140.0,
                        math.max(0.0, (avail - 20.0) * 0.45),
                      );
                      return Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: senderMax),
                            child: senderWidget,
                          ),
                          Text(
                            ' → ',
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 11,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              mentionSummary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    final usable = math.max(0.0, avail - 24.0);
                    final senderMax = math.min(120.0, usable * 0.34);
                    final modelMax = math.min(180.0, usable * 0.44);
                    return Row(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: senderMax),
                          child: senderWidget,
                        ),
                        const SizedBox(width: 5),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: modelMax),
                          child: Text(
                            senderInfo.modelLabel,
                            key: ValueKey('board-msg-model-${msg.seq}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppFonts.uiCodeStyle(10.5).copyWith(
                              color: AppColors.textFaint,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              height: 1.2,
                            ),
                          ),
                        ),
                        Text(
                          ' → ',
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 11,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            mentionSummary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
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

    if (isHighlighted) {
      content = DecoratedBox(
        key: ValueKey('board-msg-highlight-${msg.seq}'),
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
        ),
        child: content,
      );
    }

    return Container(
      key: rowKey,
      child: KeyedSubtree(
        key: ValueKey('board-msg-${msg.seq}'),
        child: content,
      ),
    );
  }

  static final RegExp _bodyTokenPattern = RegExp(
    r'(?<![A-Za-z0-9_./])#(\d+)|(?<![A-Za-z0-9_.])@([\p{L}\p{N}_-]+)|(\[done\])',
    unicode: true,
  );

  List<_BodyToken> _tokenizeBody(int seq, String text) {
    return _tokenCache.putIfAbsent((seq, text), () {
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
      return List<_BodyToken>.unmodifiable(tokens);
    });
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
      _existingSeqsHash,
      brightness,
      accentColor,
      addedColor,
      mutedColor,
    );
    final spans = _richSpanCache.putIfAbsent(cacheKey, () {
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
      return List<InlineSpan>.unmodifiable(built);
    });

    return Text.rich(
      TextSpan(
        style: TextStyle(
          color: AppColors.text,
          fontSize: 12,
          height: 1.42,
        ),
        children: spans,
      ),
    );
  }

  Widget _buildJumpLatestPill(BuildContext context) {
    final label = _unseenNewCount > 0 ? '最新 (+$_unseenNewCount)' : '最新';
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
