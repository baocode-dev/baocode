import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../base/step_clock.dart';
import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../todo_board.dart';
import '../widgets/hover_builder.dart';
import '../widgets/shimmer_text.dart';
import '../widgets/tool_call_row.dart'
    show TodoItem, TodoProgressRing, todoDoingIcon, todoDoneIcon, todoOpenIcon;

/// The agent's plan, docked over the composer for as long as it matters: one
/// line of progress (a ring filling as items are done, the one in progress
/// named, how long it has been at it), opening upward to the list.
///
/// It comes and goes with what [board] says, and tells the truth about a plan
/// the agent left: a turn ended with items open shows as unfinished, still and
/// grey, till the user dismisses it or sends the next message (see
/// [todoBoardOf]). One that finished fades after a moment; one that was
/// already finished when the conversation was opened does not show at all.
class TodoDock extends StatefulWidget {
  const TodoDock({super.key, required this.board});

  /// What the conversation holds; null for none.
  final TodoBoard? board;

  /// How long a finished plan stays.
  static const doneFor = Duration(seconds: 2);

  @override
  State<TodoDock> createState() => _TodoDockState();
}

class _TodoDockState extends State<TodoDock> {
  bool _open = false;
  bool _dismissed = false;

  /// Whether the plan was seen at work since it last was not shown: a
  /// finished one seen only so is not worth the room.
  bool _sawWorking = false;
  bool _doneGone = false;
  Timer? _doneTimer;

  /// What is in progress, and since when it was seen to be.
  String? _current;
  DateTime? _since;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(TodoDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final board = widget.board;
    if (board == null) {
      _reset();
      return;
    }
    switch (board.phase) {
      case TodoBoardPhase.working:
        _sawWorking = true;
        _dismissed = false;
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
      case TodoBoardPhase.unfinished:
        _stopMotion();
        _stopDone();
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

  void _reset() {
    _stopMotion();
    _stopDone();
    _dismissed = false;
    _sawWorking = false;
    _open = false;
  }

  @override
  void dispose() {
    _tick?.cancel();
    _doneTimer?.cancel();
    super.dispose();
  }

  bool get _shown {
    final board = widget.board;
    if (board == null || _dismissed) return false;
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
                  onToggle: () => setState(() => _open = !_open),
                  onDismiss: board.phase == TodoBoardPhase.working
                      ? null
                      : () => setState(() => _dismissed = true),
                ),
              ),
      ),
    );
  }
}

class _TodoBoardCard extends StatelessWidget {
  const _TodoBoardCard({
    required this.board,
    required this.open,
    required this.since,
    required this.onToggle,
    required this.onDismiss,
  });

  final TodoBoard board;
  final bool open;

  final DateTime? since;
  final VoidCallback onToggle;
  final VoidCallback? onDismiss;

  /// The list's room: more scrolls.
  static const maxListHeight = 220.0;

  static const _titleStyle = TextStyle(
    fontSize: 13.5,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final phase = board.phase;
    final working = phase == TodoBoardPhase.working;
    final count = phase == TodoBoardPhase.done
        ? '${board.total}/${board.total}'
        : '${board.done}/${board.total}';
    final title = switch (phase) {
      TodoBoardPhase.done => l10n.todoAllDone,
      _ => board.current?.content ?? '',
    };
    final toggle = open ? l10n.todoBoardCollapse : l10n.todoBoardExpand;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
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
                onTap: onToggle,
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.only(left: 11.5, right: 6),
                  decoration: BoxDecoration(
                    color: hovered ? AppColors.bubbleHover : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      // At work the ring turns, as a loader does: how far it
                      // is is read from its arcs, whatever way they point.
                      _Spin(
                        spinning: working,
                        child: TodoProgressRing(
                          done: board.done,
                          total: board.total,
                          hasInProgress: working && board.current != null,
                          size: 17,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        // At work, the item glints as the chat's other
                        // labels of work do; else it is just said.
                        child: working && title.isNotEmpty
                            ? ShimmerText(
                                title,
                                ellipsis: false,
                                padding: EdgeInsets.zero,
                                style: _titleStyle,
                              )
                            : Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _titleStyle.copyWith(
                                  color: AppColors.textMuted,
                                ),
                              ),
                      ),
                      if (working && since != null) _Elapsed(since: since!),
                      const SizedBox(width: 8),
                      Text(
                        count,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        open ? Codicons.chevronDown : Codicons.chevronUp,
                        size: 14,
                        color: AppColors.textMuted,
                      ),
                      if (onDismiss != null)
                        _Dismiss(
                          tooltip: l10n.todoBoardDismiss,
                          onTap: onDismiss!,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (open)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: maxListHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                child: _TodoList(todos: board.items, phase: phase),
              ),
            ),
        ],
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
          fontSize: 11.5,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _Dismiss extends StatelessWidget {
  const _Dismiss({required this.tooltip, required this.onTap});

  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Semantics(
          button: true,
          label: tooltip,
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.all(3),
              margin: const EdgeInsets.only(left: 4),
              decoration: BoxDecoration(
                color: hovered ? AppColors.bubbleHover : null,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                Codicons.close,
                size: 14,
                color: hovered ? AppColors.text : AppColors.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The plan's items, a mark and a line each: no numbers, nothing struck
/// through, what is done quiet and what is at work plain.
class _TodoList extends StatelessWidget {
  const _TodoList({required this.todos, required this.phase});

  final List<TodoItem> todos;
  final TodoBoardPhase phase;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final todo in todos)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.5),
            child: _row(todo),
          ),
      ],
    );
  }

  Widget _row(TodoItem todo) {
    final done = todo.status == 'completed';
    final active = todo.status == 'in_progress';
    final (icon, color) = switch (todo.status) {
      'completed' => (todoDoneIcon, themeColors['charts.green']),
      'in_progress' => (
        todoDoingIcon,
        phase == TodoBoardPhase.working
            ? themeColors['charts.blue']
            : AppColors.textMuted,
      ),
      _ => (todoOpenIcon, AppColors.textFaint),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: SvgPicture.asset(
            icon,
            width: 14,
            height: 14,
            colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            todo.content,
            style: TextStyle(
              color: done
                  ? AppColors.textMuted
                  : active
                  ? AppColors.textPrimary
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

/// [child] turning while [spinning], a turn each [_period], on the shared
/// clock of the app's loaders (see [StepClock]); still where motion is turned
/// down, and when not spinning.
class _Spin extends StatefulWidget {
  const _Spin({required this.spinning, required this.child});

  final bool spinning;
  final Widget child;

  @override
  State<_Spin> createState() => _SpinState();
}

class _SpinState extends State<_Spin> {
  static const _period = Duration(milliseconds: 1200);

  final StepClock _clock = StepClock(StepClock.frame);
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = _clock.keepTo(context);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.spinning || _still) return widget.child;
    return AnimatedBuilder(
      animation: _clock,
      child: widget.child,
      builder: (context, child) => Transform.rotate(
        angle:
            2 *
            math.pi *
            (_clock.time.inMicroseconds % _period.inMicroseconds) /
            _period.inMicroseconds,
        child: child,
      ),
    );
  }
}
