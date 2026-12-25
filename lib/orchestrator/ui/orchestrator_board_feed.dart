import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_board.dart';
import 'pixel_bee_avatar.dart';

/// Compact chronological board message feed for the Orchestrator dock's
/// `消息板` tab.
///
/// Features poster filter chips (when > 1 poster exists), highlighted
/// `@mention` tags, clickable `#<seq>` citation pills that scroll to and
/// briefly highlight the referenced post, and bottom-sticky auto-scroll with
/// a compact `最新` jump button when scrolled up.
class OrchestratorBoardFeed extends StatefulWidget {
  const OrchestratorBoardFeed({
    super.key,
    required this.messages,
    required this.members,
    this.onOpenSender,
  });

  final List<OrchestratorBoardMessage> messages;
  final List<OrchestratorMemberView> members;
  final ValueChanged<String>? onOpenSender;

  @override
  State<OrchestratorBoardFeed> createState() => _OrchestratorBoardFeedState();
}

class _OrchestratorBoardFeedState extends State<OrchestratorBoardFeed>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _rowKeys = <int, GlobalKey>{};

  late final AnimationController _highlightController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  String? _selectedPoster;
  int? _highlightedSeq;
  bool _isAtBottom = true;
  int _unseenNewCount = 0;
  int _lastHeadSeq = 0;

  @override
  void initState() {
    super.initState();
    _lastHeadSeq = widget.messages.isEmpty ? 0 : widget.messages.last.seq;
    _scrollController.addListener(_onScroll);
    _highlightController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _highlightedSeq = null);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToBottom(animate: false);
    });
  }

  @override
  void didUpdateWidget(covariant OrchestratorBoardFeed oldWidget) {
    super.didUpdateWidget(oldWidget);
    final posters = _distinctPosters(widget.messages);
    if (_selectedPoster != null && !posters.contains(_selectedPoster)) {
      _selectedPoster = null;
    }

    final newHeadSeq = widget.messages.isEmpty ? 0 : widget.messages.last.seq;
    final added = widget.messages.where((m) => m.seq > _lastHeadSeq).length;
    if (added > 0) {
      _lastHeadSeq = newHeadSeq;
      if (_isAtBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _scrollToBottom(animate: !MediaQuery.disableAnimationsOf(context));
        });
      } else {
        _unseenNewCount += added;
      }
    } else if (newHeadSeq != _lastHeadSeq) {
      _lastHeadSeq = newHeadSeq;
    }

    // Prune stale row keys for messages no longer present.
    final activeSeqs = widget.messages.map((m) => m.seq).toSet();
    _rowKeys.removeWhere((seq, _) => !activeSeqs.contains(seq));
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _highlightController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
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

  void _scrollToBottom({required bool animate}) {
    if (!_scrollController.hasClients) return;
    final maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    if (animate) {
      _scrollController.animateTo(
        maxExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(maxExtent);
    }
    if (!_isAtBottom || _unseenNewCount > 0) {
      setState(() {
        _isAtBottom = true;
        _unseenNewCount = 0;
      });
    }
  }

  void _jumpToSeq(int seq) {
    final targetIndex = widget.messages.indexWhere((m) => m.seq == seq);
    if (targetIndex < 0) return;
    final target = widget.messages[targetIndex];
    final needsClearFilter =
        _selectedPoster != null && target.from != _selectedPoster;

    setState(() {
      if (needsClearFilter) {
        _selectedPoster = null;
      }
      _highlightedSeq = seq;
    });
    _highlightController.forward(from: 0);

    void reveal() {
      if (!mounted) return;
      final ctx = _rowKeys[seq]?.currentContext;
      if (ctx == null) return;
      final disableAnim = MediaQuery.disableAnimationsOf(context);
      Scrollable.ensureVisible(
        ctx,
        duration: disableAnim
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: 0.25,
      );
    }

    if (needsClearFilter) {
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    } else {
      reveal();
    }
  }

  List<String> _distinctPosters(List<OrchestratorBoardMessage> messages) {
    final seen = <String>{};
    final result = <String>[];
    for (final m in messages) {
      if (seen.add(m.from)) result.add(m.from);
    }
    return result;
  }

  BeeAvatarState _memberAvatarState(String sender) {
    for (final m in widget.members) {
      if (m.name.toLowerCase() == sender.toLowerCase()) {
        return switch (m.status) {
          OrchestratorLiveStatus.working => BeeAvatarState.working,
          OrchestratorLiveStatus.waiting => BeeAvatarState.waiting,
          OrchestratorLiveStatus.stopped => BeeAvatarState.stopped,
          OrchestratorLiveStatus.killed => BeeAvatarState.killed,
        };
      }
    }
    return BeeAvatarState.waiting;
  }

  String _displaySender(String name) =>
      isCoordinatorMemberName(name) ? '指挥官' : name;

  String _formatTime(DateTime ts) {
    final local = ts.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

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

    final posters = _distinctPosters(allMessages);
    final posterCounts = <String, int>{};
    for (final m in allMessages) {
      posterCounts[m.from] = (posterCounts[m.from] ?? 0) + 1;
    }

    final filtered = _selectedPoster == null
        ? allMessages
        : allMessages.where((m) => m.from == _selectedPoster).toList();
    final existingSeqs = allMessages.map((m) => m.seq).toSet();
    final showJumpLatest =
        !_isAtBottom &&
        _scrollController.hasClients &&
        _scrollController.position.maxScrollExtent > 8;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (posters.length > 1)
          _buildFilterStrip(context, posters, posterCounts, allMessages.length),
        Flexible(
          child: Stack(
            children: [
              SingleChildScrollView(
                key: const ValueKey('orchestrator-board-scroll'),
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < filtered.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          thickness: 0.5,
                          color: AppColors.partBorder.withValues(alpha: 0.55),
                        ),
                      _buildMessageRow(context, filtered[i], existingSeqs),
                    ],
                  ],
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
    final brightness = Theme.of(context).brightness;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: AppColors.partBorder.withValues(alpha: 0.6),
            width: 0.5,
          ),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _FilterChip(
              key: const ValueKey('board-filter-all'),
              label: '全部',
              count: total,
              selected: _selectedPoster == null,
              onTap: () => setState(() => _selectedPoster = null),
            ),
            for (final poster in posters) ...[
              const SizedBox(width: 5),
              _FilterChip(
                key: ValueKey('board-filter-$poster'),
                label: _displaySender(poster),
                count: counts[poster] ?? 0,
                dotColor: orchestratorMemberColor(
                  poster,
                  brightness: brightness,
                ),
                selected: _selectedPoster == poster,
                onTap: () => setState(() {
                  _selectedPoster = _selectedPoster == poster ? null : poster;
                }),
              ),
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
  ) {
    final rowKey = _rowKeys.putIfAbsent(msg.seq, GlobalKey.new);
    final isHighlighted = _highlightedSeq == msg.seq;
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
                  border: Border.all(
                    color: AppColors.inlineCodeBorder,
                    width: 0.5,
                  ),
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
              PixelBeeAvatar(
                name: msg.from,
                state: _memberAvatarState(msg.from),
                width: 14,
                height: 11,
                animate: false,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: GestureDetector(
                        onTap: widget.onOpenSender == null ||
                                isCoordinatorMemberName(msg.from)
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
                      ),
                    ),
                    if (hasMentions) ...[
                      Text(
                        ' → ',
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11,
                        ),
                      ),
                      Flexible(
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
                  ],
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
            child: _buildRichBody(context, msg, existingSeqs),
          ),
        ],
      ),
    );

    if (isHighlighted) {
      content = AnimatedBuilder(
        animation: _highlightController,
        builder: (context, child) {
          final t = _highlightController.value;
          final strength = t < 0.45 ? 1.0 : (1.0 - (t - 0.45) / 0.55).clamp(0.0, 1.0);
          return DecoratedBox(
            key: ValueKey('board-msg-highlight-${msg.seq}'),
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.16 * strength),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: AppColors.accent.withValues(alpha: 0.5 * strength),
                width: 1,
              ),
            ),
            child: child,
          );
        },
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

  Widget _buildRichBody(
    BuildContext context,
    OrchestratorBoardMessage msg,
    Set<int> existingSeqs,
  ) {
    final text = msg.text.trim();
    final spans = <InlineSpan>[];
    final seenCitations = <int, int>{};
    var cursor = 0;

    for (final match in _bodyTokenPattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final citeNumStr = match.group(1);
      final mentionName = match.group(2);
      final doneTag = match.group(3);

      if (citeNumStr != null) {
        final targetSeq = int.tryParse(citeNumStr);
        final exists = targetSeq != null && existingSeqs.contains(targetSeq);
        if (exists) {
          final occ = seenCitations[targetSeq] ?? 0;
          seenCitations[targetSeq] = occ + 1;
          final key = occ == 0
              ? ValueKey('board-cite-${msg.seq}-$targetSeq')
              : ValueKey('board-cite-${msg.seq}-$targetSeq-$occ');
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _CitationButton(
                key: key,
                seq: targetSeq,
                onTap: () => _jumpToSeq(targetSeq),
              ),
            ),
          );
        } else {
          spans.add(
            TextSpan(
              text: '#$citeNumStr',
              style: TextStyle(color: AppColors.textMuted),
            ),
          );
        }
      } else if (mentionName != null) {
        spans.add(
          TextSpan(
            text: '@$mentionName',
            style: TextStyle(
              color: AppColors.accent,
              fontWeight: FontWeight.w500,
            ),
          ),
        );
      } else if (doneTag != null) {
        spans.add(
          TextSpan(
            text: doneTag,
            style: TextStyle(
              color: AppColors.added,
              fontWeight: FontWeight.w500,
            ),
          ),
        );
      }
      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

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
        onTap: () => _scrollToBottom(
          animate: !MediaQuery.disableAnimationsOf(context),
        ),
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
    this.dotColor,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final Color? dotColor;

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
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.42)
                  : AppColors.partBorder,
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dotColor != null) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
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
