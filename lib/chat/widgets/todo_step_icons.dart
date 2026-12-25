import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../base/step_clock.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../selection/chat_selection.dart';
import '../todo_board.dart' show isTodoResolved;
import 'hover_builder.dart';
import 'step_header.dart' show StepBody, StepHeader;
import 'tool_call_row.dart' show TodoItem, todoOpenIcon;

/// Crisp emerald green for completed todo marks (high contrast with white
/// checkmarks on both dark and light surfaces).
const todoDoneGreen = Color(0xFF179A4D);

Path _doneCheckPath(Offset center, double side) => Path()
  ..moveTo(center.dx - side * 0.23, center.dy + side * 0.01)
  ..lineTo(center.dx - side * 0.06, center.dy + side * 0.18)
  ..lineTo(center.dx + side * 0.24, center.dy - side * 0.16);

/// Solid emerald completed badge that plays a crisp one-shot celebration when
/// mounted: spring pop, vector-drawn white checkmark, and a subtle fading
/// emerald halo ring (within its fixed [size] layout box).
class AnimatedTodoDoneMark extends StatefulWidget {
  const AnimatedTodoDoneMark({super.key, this.size = 20.0});

  final double size;

  @override
  State<AnimatedTodoDoneMark> createState() => _AnimatedTodoDoneMarkState();
}

class _AnimatedTodoDoneMarkState extends State<AnimatedTodoDoneMark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => CustomPaint(
          painter: _AnimatedDonePainter(progress: _controller.value),
        ),
      ),
    );
  }
}

class _AnimatedDonePainter extends CustomPainter {
  const _AnimatedDonePainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final side = math.min(size.width, size.height);
    final baseRadius = side / 2;

    // Subtle outer emerald halo expanding and fading out.
    if (progress > 0.08 && progress < 1.0) {
      final haloT = Curves.easeOut.transform(
        ((progress - 0.08) / 0.92).clamp(0.0, 1.0),
      );
      final haloPaint = Paint()
        ..color = todoDoneGreen.withValues(alpha: 0.42 * (1.0 - haloT))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      canvas.drawCircle(center, baseRadius + 4.0 * haloT, haloPaint);
    }

    // Springy circle pop-in.
    final popT = Curves.easeOutBack.transform(
      (progress / 0.52).clamp(0.0, 1.0),
    );
    final radius = baseRadius * (0.72 + 0.28 * popT);
    final fillPaint = Paint()
      ..color = todoDoneGreen
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius, fillPaint);

    // Vector ink-drawn white checkmark.
    final checkT = Curves.easeOutCubic.transform(
      ((progress - 0.16) / 0.64).clamp(0.0, 1.0),
    );
    if (checkT > 0) {
      final full = _doneCheckPath(center, side);
      final partial = Path();
      for (final metric in full.computeMetrics()) {
        partial.addPath(
          metric.extractPath(0, metric.length * checkT),
          Offset.zero,
        );
      }
      final checkPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = side >= 18 ? 1.9 : 1.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(partial, checkPaint);
    }
  }

  @override
  bool shouldRepaint(_AnimatedDonePainter old) => old.progress != progress;
}

/// Extracts the single display glyph for a todo item. Kept exported for
/// compatibility with callers/tests.
String todoInitial(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return '·';
  final first = trimmed.characters.first;
  final upper = first.toUpperCase();
  return upper.characters.length == 1 ? upper : first;
}

/// Compact circular progress ring painted for both the composer dock and
/// standalone todo rows. While in progress, draws a faint track with a neutral
/// grey arc that turns on the shared loader clock (keeping any [centerLabel]
/// upright); once all items are done, draws a solid green circle with a crisp
/// white checkmark.
class TodoProgressRing extends StatelessWidget {
  const TodoProgressRing({
    super.key,
    required this.done,
    required this.total,
    this.hasInProgress = false,
    this.spinning = false,
    this.centerLabel,
    this.size = 15.0,
  });

  final int done;
  final int total;
  final bool hasInProgress;
  final bool spinning;

  /// Optional upright label centered inside the ring while running (e.g. step
  /// number `2`). Hidden once completed.
  final String? centerLabel;
  final double size;

  @override
  Widget build(BuildContext context) {
    final completed = total > 0 && done >= total;
    final paint = SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TodoRingPainter(
          done: done,
          total: total,
          hasInProgress: hasInProgress,
          trackColor: AppColors.text.withValues(alpha: 0.14),
          arcColor: AppColors.text.withValues(alpha: 0.55),
          doneColor: todoDoneGreen,
        ),
      ),
    );
    final ring = spinning && !completed ? _RingSpin(child: paint) : paint;
    if (completed || centerLabel == null || centerLabel!.isEmpty) return ring;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          ring,
          Text(
            centerLabel!,
            style: TextStyle(
              color: AppColors.text,
              fontSize: size * 0.52,
              fontWeight: FontWeight.w500,
              height: 1.0,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Turns [child] a full revolution each [_period] on the shared loader clock
/// ([StepClock]); stays still where motion is turned down.
class _RingSpin extends StatefulWidget {
  const _RingSpin({required this.child});

  final Widget child;

  @override
  State<_RingSpin> createState() => _RingSpinState();
}

class _RingSpinState extends State<_RingSpin> {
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
    if (_still) return widget.child;
    return RepaintBoundary(
      child: AnimatedBuilder(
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
      ),
    );
  }
}

class _TodoRingPainter extends CustomPainter {
  const _TodoRingPainter({
    required this.done,
    required this.total,
    required this.hasInProgress,
    required this.trackColor,
    required this.arcColor,
    required this.doneColor,
  });

  final int done;
  final int total;
  final bool hasInProgress;
  final Color trackColor;
  final Color arcColor;
  final Color doneColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final side = math.min(size.width, size.height);

    if (total > 0 && done >= total) {
      final fillPaint = Paint()
        ..color = doneColor
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, side / 2, fillPaint);

      final check = _doneCheckPath(center, side);
      final checkPaint = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = side >= 18 ? 1.9 : 1.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawPath(check, checkPaint);
      return;
    }

    final stroke = side >= 18.0
        ? 1.9
        : side >= 15.0
        ? 1.75
        : 1.6;
    final radius = (side - stroke) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawCircle(center, radius, trackPaint);

    if (total <= 0) return;

    final doneFrac = (done / total).clamp(0.0, 1.0);
    // Keep a visible grey arc even at 0/N while actively running.
    final arcFrac = hasInProgress
        ? math.max(doneFrac, 0.26).clamp(0.0, 0.85)
        : doneFrac;
    if (arcFrac > 0) {
      const startAngle = -math.pi / 2;
      final arcPaint = Paint()
        ..color = arcColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, startAngle, 2 * math.pi * arcFrac, false, arcPaint);
    }
  }

  @override
  bool shouldRepaint(_TodoRingPainter old) =>
      old.done != done ||
      old.total != total ||
      old.hasInProgress != hasInProgress ||
      old.trackColor != trackColor ||
      old.arcColor != arcColor ||
      old.doneColor != doneColor;
}

/// Leading icon for a standalone or non-list [ToolKind.todo] step: a subtle
/// progress ring when [todos] is non-empty, or the standard checklist icon
/// otherwise. Keeps a fixed 15px height so toggling never shifts layout.
class TodoStepLeading extends StatelessWidget {
  const TodoStepLeading({
    super.key,
    required this.todos,
    required this.expanded,
    this.live = false,
  });

  final List<TodoItem>? todos;
  final bool expanded;

  /// Whether this is the active todo row of a running turn: spins the ring
  /// while items remain.
  final bool live;

  static const _iconSize = 15.0;

  @override
  Widget build(BuildContext context) {
    final items = todos;
    if (items == null || items.isEmpty) {
      return Icon(
        Icons.checklist_rounded,
        key: const ValueKey('todo_icon'),
        size: _iconSize,
        color: AppColors.textMuted,
      );
    }
    final done = items.where((t) => isTodoResolved(t.status)).length;
    final hasInProgress = items.any((t) => t.status == 'in_progress');
    final active = live && done < items.length;
    return ChatUnselectable(
      child: SizedBox(
        width: _iconSize,
        height: _iconSize,
        child: Center(
          child: TodoProgressRing(
            key: const ValueKey('todo_ring'),
            done: done,
            total: items.length,
            hasInProgress: hasInProgress || (active && done == 0),
            spinning: active,
            size: 14.0,
          ),
        ),
      ),
    );
  }
}

/// A todo list for the expanded standalone todo rows: monochrome, a mark and a
/// line each, no numbers, nothing struck through.
class TodoNumberedList extends StatelessWidget {
  const TodoNumberedList({super.key, required this.todos});

  final List<TodoItem> todos;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < todos.length; i++) ...[
          if (i > 0) const SizedBox(height: 3),
          _item(todos[i]),
        ],
      ],
    );
  }

  Widget _item(TodoItem todo) {
    final active = todo.status == 'in_progress';
    final skipped = todo.status == 'skipped';
    final Widget mark = switch (todo.status) {
      'completed' => const TodoProgressRing(done: 1, total: 1, size: 14),
      'in_progress' => const TodoProgressRing(
        done: 0,
        total: 1,
        hasInProgress: true,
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
        ChatUnselectable(
          child: Padding(padding: const EdgeInsets.only(top: 3.5), child: mark),
        ),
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
              fontSize: StepHeader.fontSize,
              fontWeight: active ? FontWeight.w500 : FontWeight.normal,
              height: 1.55,
            ),
          ),
        ),
      ],
    );
  }
}

/// Ultra-light single-line milestone rendered for earlier todo snapshots that
/// have been superseded by a newer todo call in the same turn: matches
/// [StepHeader.fontSize] with no leading icon or `Todos x/y` prefix, opening
/// into the numbered snapshot on click.
class TodoMilestoneRow extends StatelessWidget {
  const TodoMilestoneRow({
    super.key,
    required this.todos,
    required this.expanded,
    this.target = '',
    this.onToggle,
  });

  final List<TodoItem> todos;
  final bool expanded;
  final String target;
  final VoidCallback? onToggle;

  String _title(AppLocalizations l10n) {
    for (final todo in todos) {
      if (todo.status == 'in_progress' && todo.content.trim().isNotEmpty) {
        return todo.content;
      }
    }
    if (target.trim().isNotEmpty) return target;
    for (final todo in todos) {
      if (todo.status == 'failed' && todo.content.trim().isNotEmpty) {
        return todo.content;
      }
    }
    for (var i = todos.length - 1; i >= 0; i--) {
      if (isTodoResolved(todos[i].status) &&
          todos[i].content.trim().isNotEmpty) {
        return todos[i].content;
      }
    }
    return todos.isNotEmpty ? todos.first.content : l10n.todoAllDone;
  }

  @override
  Widget build(BuildContext context) {
    final title = _title(context.l10n);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HoverBuilder(
          cursor: onToggle == null
              ? MouseCursor.defer
              : SystemMouseCursors.click,
          builder: (context, hovered) {
            final row = Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hovered || expanded
                            ? AppColors.text
                            : AppColors.textMuted,
                        fontSize: StepHeader.fontSize,
                      ),
                    ),
                  ),
                  if (onToggle != null) ...[
                    const SizedBox(width: 2),
                    ChatUnselectable(
                      child: Opacity(
                        opacity: hovered || expanded ? 1 : 0,
                        child: AnimatedRotation(
                          turns: expanded ? 0.25 : 0,
                          duration: const Duration(milliseconds: 150),
                          child: Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: hovered
                                ? AppColors.text
                                : AppColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
            if (onToggle == null) return row;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggle,
              child: row,
            );
          },
        ),
        if (expanded) StepBody(child: TodoNumberedList(todos: todos)),
      ],
    );
  }
}
