import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../todo_board.dart';
import '../widgets/hover_builder.dart';
import '../widgets/shimmer_text.dart';
import '../widgets/todo_step_icons.dart'
    show AnimatedTodoDoneMark, todoDoneGreen;
import '../widgets/tool_call_row.dart'
    show TodoItem, TodoProgressRing, todoOpenIcon;
import 'panel_card.dart' show DockBar, DockRadius;

/// Remembers each conversation's collapse choice while its live plan runs,
/// so switching away to another conversation and back never re-expands a
/// collapsed dock.
final Expando<bool> _rememberedOpen = Expando('todo dock open');

/// The agent's plan, docked over the composer only while the turn runs: one
/// line of progress (a ring filling as items are done, the one in progress
/// named, how long it has been at it), opening upward to the list.
///
/// Once the turn ends [board] is null and the dock clears immediately. One
/// that finishes mid-turn stays a moment, then fades out.
class TodoDock extends StatefulWidget {
  const TodoDock({super.key, required this.board, this.stateKey});

  /// What the live turn holds; null when idle or no plan exists.
  final TodoBoard? board;

  /// Conversation object to retain the open/collapsed state across switches.
  final Object? stateKey;

  /// How long a finished plan stays while the turn wraps up.
  static const doneFor = Duration(seconds: 2);

  @override
  State<TodoDock> createState() => _TodoDockState();
}

class _TodoDockState extends State<TodoDock> {
  late bool _open;

  /// Whether the plan was seen at work since it last was not shown: a
  /// finished one seen only so is not worth the room.
  bool _sawWorking = false;
  bool _doneGone = false;
  Timer? _doneTimer;

  /// What is in progress, and since when it was seen to be.
  String? _current;
  DateTime? _since;
  Timer? _tick;

  bool _savedOpenFor(Object? key) =>
      key == null ? false : (_rememberedOpen[key] ?? false);

  @override
  void initState() {
    super.initState();
    _open = _savedOpenFor(widget.stateKey);
    _sync(hadBoard: false);
  }

  @override
  void didUpdateWidget(TodoDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _open = _savedOpenFor(widget.stateKey);
    }
    _sync(
      hadBoard:
          identical(oldWidget.stateKey, widget.stateKey) &&
          oldWidget.board != null,
    );
  }

  void _sync({required bool hadBoard}) {
    final board = widget.board;
    if (board == null) {
      _reset(clearRemembered: hadBoard);
      return;
    }
    switch (board.phase) {
      case TodoBoardPhase.working:
        _sawWorking = true;
        _stopDone();
        final current = board.current?.content;
        if (current != _current) {
          _current = current;
          _since = current == null ? null : DateTime.now();
        }
        _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setState(() {});
        });
      case TodoBoardPhase.done:
        _stopMotion();
        if (_sawWorking && !_doneGone && _doneTimer == null) {
          _doneTimer = Timer(TodoDock.doneFor, () {
            if (!mounted) return;
            setState(() => _doneGone = true);
          });
        }
    }
  }

  void _stopMotion() {
    _tick?.cancel();
    _tick = null;
    _current = null;
    _since = null;
  }

  void _stopDone() {
    _doneTimer?.cancel();
    _doneTimer = null;
    _doneGone = false;
  }

  void _reset({required bool clearRemembered}) {
    _stopMotion();
    _stopDone();
    _sawWorking = false;
    if (clearRemembered) {
      if (widget.stateKey case final key?) {
        _rememberedOpen[key] = null;
      }
      _open = false;
    }
  }

  void _toggle() {
    setState(() {
      _open = !_open;
      if (widget.stateKey case final key?) {
        _rememberedOpen[key] = _open;
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _doneTimer?.cancel();
    super.dispose();
  }

  bool get _shown {
    final board = widget.board;
    if (board == null) return false;
    return board.phase != TodoBoardPhase.done || (_sawWorking && !_doneGone);
  }

  @override
  Widget build(BuildContext context) {
    final board = _shown ? widget.board : null;
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: (current, gone) => Stack(
          fit: StackFit.passthrough,
          alignment: Alignment.bottomCenter,
          children: [
            for (final panel in gone)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(child: panel),
              ),
            ?current,
          ],
        ),
        child: board == null
            ? const SizedBox(width: double.infinity, key: ValueKey('none'))
            : Padding(
                key: const ValueKey('todo-board'),
                padding: const EdgeInsets.only(bottom: 8),
                child: _TodoBoardCard(
                  board: board,
                  open: _open,
                  since: _since,
                  onToggle: _toggle,
                ),
              ),
      ),
    );
  }
}

class _TodoBoardCard extends StatefulWidget {
  const _TodoBoardCard({
    required this.board,
    required this.open,
    required this.since,
    required this.onToggle,
  });

  final TodoBoard board;
  final bool open;
  final DateTime? since;
  final VoidCallback onToggle;

  /// The list's room: more scrolls.
  static const maxListHeight = 220.0;

  @override
  State<_TodoBoardCard> createState() => _TodoBoardCardState();
}

class _TodoBoardCardState extends State<_TodoBoardCard>
    with SingleTickerProviderStateMixin {
  static const _headerHeight = DockBar.innerHeight;
  static const _collapsedRadius = DockRadius.pill;
  static const _expandedRadius = DockRadius.card;
  static const _iconLeft = 11.0;
  static const _iconSize = 18.0;
  static const _iconGap = 7.0;
  static const _textIndent = _iconLeft + _iconSize + _iconGap;
  static const _celebrateFor = Duration(milliseconds: 800);
  static const _titleStyle = TextStyle(
    fontSize: DockBar.fontSize,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 200),
    value: widget.open ? 1.0 : 0.0,
  );
  late final Animation<double> _sizeCurve = CurvedAnimation(
    parent: _expand,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _fadeCurve = CurvedAnimation(
    parent: _expand,
    curve: const Interval(0.15, 1.0, curve: Curves.easeOut),
    reverseCurve: const Interval(0.0, 0.7, curve: Curves.easeIn),
  );
  late final Animation<double> _chevronTurns = Tween<double>(
    begin: 0.0,
    end: 0.5,
  ).animate(_sizeCurve);

  /// Briefly holds a just-completed step so its green checkmark celebration
  /// plays in place before [FlipSwitcher] rolls up to the next step.
  ({int? index, String title, int done, int total})? _celebrating;
  Timer? _celebrateTimer;

  @override
  void didUpdateWidget(_TodoBoardCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _expand.forward();
      } else {
        _expand.reverse();
      }
    }
    final prev = oldWidget.board;
    final next = widget.board;
    if (next.phase == TodoBoardPhase.done) {
      _clearCelebration();
      return;
    }
    final prevTitle = prev.headline?.content;
    final nextTitle = next.headline?.content;
    if (_celebrating == null &&
        prev.phase == TodoBoardPhase.working &&
        prevTitle != null &&
        prevTitle.isNotEmpty &&
        prevTitle != nextTitle &&
        !MediaQuery.disableAnimationsOf(context)) {
      final completed = next.items.any(
        (item) => item.content == prevTitle && item.status == 'completed',
      );
      if (completed) {
        _celebrateTimer?.cancel();
        _celebrating = (
          index: prev.headlineIndex,
          title: prevTitle,
          done: next.done,
          total: next.total,
        );
        _celebrateTimer = Timer(_celebrateFor, () {
          if (!mounted) return;
          setState(() {
            _celebrating = null;
            _celebrateTimer = null;
          });
        });
      }
    }
  }

  void _clearCelebration() {
    _celebrateTimer?.cancel();
    _celebrateTimer = null;
    _celebrating = null;
  }

  @override
  void dispose() {
    _celebrateTimer?.cancel();
    _expand.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final board = widget.board;
    final phase = board.phase;
    final working = phase == TodoBoardPhase.working;
    final done = phase == TodoBoardPhase.done;
    final celebrating = _celebrating;
    final shownDone = celebrating?.done ?? (done ? board.total : board.done);
    final shownTotal = celebrating?.total ?? board.total;
    final shownTitle = celebrating?.title ?? (board.headline?.content ?? '');
    final shownIndex = celebrating?.index ?? board.headlineIndex;
    final count = l10n.todoCount(shownDone, shownTotal);
    final label = shownTitle.isEmpty ? count : '$count  $shownTitle';
    final toggle = widget.open ? l10n.todoBoardCollapse : l10n.todoBoardExpand;

    // Keep the same key during an in-place completion beat (or when the final
    // step finishes in place) so the ring pops into a checkmark before
    // FlipSwitcher rolls up to the next step.
    final flipKey = ValueKey((shownIndex, shownTitle));
    final showDoneMark = done || celebrating != null;
    final shimmers = working && celebrating == null;

    return AnimatedBuilder(
      animation: _sizeCurve,
      builder: (context, child) {
        final radius = BorderRadius.circular(
          lerpDouble(_collapsedRadius, _expandedRadius, _sizeCurve.value)!,
        );
        final style = ThemeSurfaceStyle.current;
        if (style != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: OpticalHoverRim(
              scale: SpecularScale.surface,
              borderRadius: radius,
              enabled: !themeColors.highContrast,
              showStaticRim: true,
              staticRimTopColor: style.bubbleRimTop,
              staticRimBottomColor: style.bubbleRimBottom,
              showInnerTopHighlight: true,
              outsetShadows: style.elev1Shadows,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [style.bubbleSurfaceTop, style.bubbleSurfaceBottom],
                  ),
                  borderRadius: radius,
                ),
                child: ClipRRect(borderRadius: radius, child: child),
              ),
            ),
          );
        }
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: AppColors.bubbleFill,
            borderRadius: radius,
            border: Border.all(color: AppColors.bubbleBorder()),
          ),
          child: ClipRRect(borderRadius: radius, child: child),
        );
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => Semantics(
              button: true,
              label: toggle,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggle,
                child: Container(
                  height: _headerHeight,
                  padding: const EdgeInsets.only(
                    left: _iconLeft - 4,
                    right: 12,
                  ),
                  color: hovered ? AppColors.bubbleHover : null,
                  child: Row(
                    children: [
                      Expanded(
                        child: ClipRect(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            layoutBuilder: (current, previous) => Stack(
                              alignment: Alignment.centerLeft,
                              children: [...previous, ?current],
                            ),
                            transitionBuilder: (child, animation) {
                              final incoming = child.key == flipKey;
                              final offset = Tween<Offset>(
                                begin: Offset(0, incoming ? 0.35 : -0.35),
                                end: Offset.zero,
                              ).animate(animation);
                              return SlideTransition(
                                position: offset,
                                child: FadeTransition(
                                  opacity: animation,
                                  child: child,
                                ),
                              );
                            },
                            child: Padding(
                              key: flipKey,
                              // 4px inner inset gives the emerald halo room
                              // inside the clip without shifting the icon's
                              // visual x = _iconLeft.
                              padding: const EdgeInsets.only(left: 4),
                              child: SizedBox(
                                height: _headerHeight,
                                child: Row(
                                  children: [
                                    if (showDoneMark)
                                      AnimatedTodoDoneMark(
                                        key: ValueKey((
                                          'done-mark',
                                          shownIndex,
                                          shownTitle,
                                        )),
                                        size: _iconSize,
                                      )
                                    else
                                      TodoProgressRing(
                                        done: board.done,
                                        total: board.total,
                                        hasInProgress: working,
                                        spinning: working,
                                        centerLabel: shownIndex?.toString(),
                                        size: _iconSize,
                                      ),
                                    const SizedBox(width: _iconGap),
                                    Expanded(
                                      // Unified shimmer across count + title
                                      // while working; settles cleanly on
                                      // completion.
                                      child: shimmers
                                          ? ShimmerText(
                                              label,
                                              ellipsis: false,
                                              padding: EdgeInsets.zero,
                                              style: _titleStyle,
                                            )
                                          : Text(
                                              label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: _titleStyle.copyWith(
                                                color: celebrating != null
                                                    ? AppColors.text
                                                    : AppColors.textMuted,
                                              ),
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (working &&
                          celebrating == null &&
                          widget.since != null)
                        _Elapsed(since: widget.since!),
                      if (done) ...[
                        const SizedBox(width: 8),
                        _DonePill(label: l10n.todoAllDone),
                      ],
                      const SizedBox(width: 6),
                      RotationTransition(
                        turns: _chevronTurns,
                        child: Icon(
                          Codicons.chevronUp,
                          size: 14,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _expand,
            builder: (context, child) {
              if (_expand.isDismissed) return const SizedBox.shrink();
              return SizeTransition(
                sizeFactor: _sizeCurve,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: _fadeCurve, child: child),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxHeight: _TodoBoardCard.maxListHeight,
              ),
              child: SingleChildScrollView(
                child: Stack(
                  children: [
                    // Subtle vertical guide centered beneath the leading ring.
                    Positioned(
                      left: _iconLeft + _iconSize / 2 - 0.5,
                      top: 2,
                      bottom: 12,
                      width: 1,
                      child: ColoredBox(
                        color: AppColors.text.withValues(alpha: 0.12),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        _textIndent,
                        2,
                        12,
                        10,
                      ),
                      child: _TodoList(todos: board.items, working: working),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DonePill extends StatelessWidget {
  const _DonePill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFF34C76E) : todoDoneGreen;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: todoDoneGreen.withValues(alpha: dark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
      ),
    );
  }
}

/// How long the plan's item has been in progress, once it is worth saying.
class _Elapsed extends StatelessWidget {
  const _Elapsed({required this.since});

  final DateTime since;

  /// Shorter than this is not worth a number.
  static const _after = Duration(seconds: 10);

  static String format(Duration d) {
    final s = d.inSeconds;
    if (s < 60) return '${s}s';
    final m = d.inMinutes;
    if (m < 60) return '${m}m${(s % 60).toString().padLeft(2, '0')}s';
    return '${d.inHours}h${(m % 60).toString().padLeft(2, '0')}m';
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(since);
    if (elapsed < _after) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Text(
        format(elapsed),
        style: TextStyle(
          color: AppColors.textFaint,
          fontSize: DockBar.fontSize,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// The plan's items, indented to the header text's edge: green filled check
/// for completed, neutral spinning ring for in-progress, quiet icons for the
/// rest.
class _TodoList extends StatelessWidget {
  const _TodoList({required this.todos, required this.working});

  final List<TodoItem> todos;
  final bool working;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final todo in todos)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: _row(todo),
          ),
      ],
    );
  }

  Widget _row(TodoItem todo) {
    final active = todo.status == 'in_progress';
    final skipped = todo.status == 'skipped';
    final Widget mark = switch (todo.status) {
      'completed' => const TodoProgressRing(done: 1, total: 1, size: 14),
      'in_progress' => TodoProgressRing(
        done: 0,
        total: 1,
        hasInProgress: true,
        spinning: working,
        size: 14,
      ),
      'skipped' => Icon(
        Codicons.circleSlash,
        size: 14,
        color: AppColors.textFaint,
      ),
      'failed' => Icon(Codicons.error, size: 14, color: AppColors.textMuted),
      _ => SvgPicture.asset(
        todoOpenIcon,
        width: 14,
        height: 14,
        colorFilter: ColorFilter.mode(AppColors.textFaint, BlendMode.srcIn),
      ),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: mark),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            todo.content,
            style: TextStyle(
              color: active
                  ? AppColors.textPrimary
                  : skipped
                  ? AppColors.textFaint
                  : AppColors.textMuted,
              fontSize: 12.5,
              height: 1.45,
              fontWeight: active ? FontWeight.w500 : FontWeight.normal,
            ),
          ),
        ),
      ],
    );
  }
}
