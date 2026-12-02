import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../selection/chat_selection.dart';
import 'hover_builder.dart';
import 'step_header.dart' show StepBody, StepHeader;
import 'tool_call_row.dart'
    show TodoItem, todoDoingIcon, todoDoneIcon, todoOpenIcon;

/// Extracts the single display glyph for a todo item. Kept exported for
/// compatibility with callers/tests.
String todoInitial(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return '·';
  final first = trimmed.characters.first;
  final upper = first.toUpperCase();
  return upper.characters.length == 1 ? upper : first;
}

/// Compact circular progress ring painted for both the latest-todo card header
/// and standalone todo rows.
class TodoProgressRing extends StatelessWidget {
  const TodoProgressRing({
    super.key,
    required this.done,
    required this.total,
    this.hasInProgress = false,
    this.size = 15.0,
  });

  final int done;
  final int total;
  final bool hasInProgress;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TodoRingPainter(
          done: done,
          total: total,
          hasInProgress: hasInProgress,
          trackColor: AppColors.text.withValues(alpha: 0.16),
          doneColor: themeColors['charts.green'],
          activeColor: themeColors['charts.blue'],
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
    required this.doneColor,
    required this.activeColor,
  });

  final int done;
  final int total;
  final bool hasInProgress;
  final Color trackColor;
  final Color doneColor;
  final Color activeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width >= 15.0 ? 1.8 : 1.65;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - stroke) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawCircle(center, radius, trackPaint);

    if (total <= 0) return;

    final doneFrac = (done / total).clamp(0.0, 1.0);
    if (done >= total) {
      final fullPaint = Paint()
        ..color = doneColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke;
      canvas.drawCircle(center, radius, fullPaint);
      return;
    }

    const startAngle = -math.pi / 2;
    final doneSweep = 2 * math.pi * doneFrac;

    if (hasInProgress) {
      final remaining = (1.0 - doneFrac).clamp(0.0, 1.0);
      final activeFrac = math.min(
        remaining,
        math.max(1.0 / math.max(total, 4), 0.16),
      );
      if (activeFrac > 0) {
        final activePaint = Paint()
          ..color = activeColor.withValues(alpha: 0.9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round;
        canvas.drawArc(
          rect,
          startAngle + doneSweep,
          2 * math.pi * activeFrac,
          false,
          activePaint,
        );
      }
    }

    if (done > 0) {
      final donePaint = Paint()
        ..color = doneColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, startAngle, doneSweep, false, donePaint);
    }
  }

  @override
  bool shouldRepaint(_TodoRingPainter old) =>
      old.done != done ||
      old.total != total ||
      old.hasInProgress != hasInProgress ||
      old.trackColor != trackColor ||
      old.doneColor != doneColor ||
      old.activeColor != activeColor;
}

/// Leading icon for a standalone or non-list [ToolKind.todo] step: a subtle
/// progress ring when [todos] is non-empty, or the standard checklist icon
/// otherwise. Keeps a fixed 15px height so toggling never shifts layout.
class TodoStepLeading extends StatelessWidget {
  const TodoStepLeading({
    super.key,
    required this.todos,
    required this.expanded,
  });

  final List<TodoItem>? todos;
  final bool expanded;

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
    final done = items.where((t) => t.status == 'completed').length;
    final hasInProgress = items.any((t) => t.status == 'in_progress');
    return ChatUnselectable(
      child: SizedBox(
        width: _iconSize,
        height: _iconSize,
        child: Center(
          child: TodoProgressRing(
            key: const ValueKey('todo_ring'),
            done: done,
            total: items.length,
            hasInProgress: hasInProgress,
            size: 14.0,
          ),
        ),
      ),
    );
  }
}

/// Native BaoCode card for the latest todo step of a turn: follows the same
/// flat 8px-radius `AppColors.surface` + `AppColors.partBorder` surface
/// language as [AgentStep] and [PlanCard], with a unified surface across header
/// and numbered checklist body.
class TodoStepCard extends StatelessWidget {
  const TodoStepCard({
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

  static const _radius = 8.0;
  static const minWidth = 260.0;
  static const maxWidth = 560.0;

  static const _headerTextHeight = TextHeightBehavior(
    applyHeightToFirstAscent: false,
    applyHeightToLastDescent: false,
    leadingDistribution: TextLeadingDistribution.even,
  );

  String _headline(AppLocalizations l10n) {
    for (final todo in todos) {
      if (todo.status == 'in_progress' && todo.content.trim().isNotEmpty) {
        return todo.content;
      }
    }
    final done = todos.where((t) => t.status == 'completed').length;
    if (done == todos.length && todos.isNotEmpty) {
      return l10n.todoAllDone;
    }
    if (target.trim().isNotEmpty) return target;
    return todos.first.content;
  }

  /// Measures the card's natural width across both its header and every todo
  /// row so collapsing/expanding never jumps horizontally, clamped to
  /// `[minWidth, maxWidth]`.
  double _desiredWidth(
    BuildContext context, {
    required String headline,
    required String countText,
    required TextStyle headerStyle,
    required TextStyle countStyle,
  }) {
    final baseStyle = DefaultTextStyle.of(context).style;
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);

    double measure(String text, TextStyle style, TextScaler scaler) {
      if (text.isEmpty) return 0;
      final painter = TextPainter(
        text: TextSpan(text: text, style: baseStyle.merge(style)),
        maxLines: 1,
        textDirection: textDirection,
        textScaler: scaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    // Border (2) + header padding (12+10) + ring (15) + gap (8) +
    // breathing gap before counter (24) + optional chevron (4+16).
    final headerChrome =
        2.0 + 22.0 + 15.0 + 8.0 + 24.0 + (onToggle != null ? 20.0 : 0.0);
    var needed =
        headerChrome +
        measure(headline, headerStyle, textScaler) +
        measure(countText, countStyle, TextScaler.noScaling);

    // Border (2) + body padding (12+12) + index + gap (6) + icon (14) +
    // gap (8) + right breathing room (16).
    final numWidth = todos.length >= 100 ? 24.0 : 18.0;
    final rowChrome = 2.0 + 24.0 + numWidth + 6.0 + 14.0 + 8.0 + 16.0;
    for (final todo in todos) {
      final active = todo.status == 'in_progress';
      final itemStyle = TextStyle(
        fontSize: StepHeader.fontSize,
        fontWeight: active ? FontWeight.w500 : FontWeight.normal,
        height: 1.55,
      );
      for (final line in todo.content.split('\n')) {
        final width = rowChrome + measure(line, itemStyle, textScaler);
        if (width > needed) needed = width;
        if (needed >= maxWidth) return maxWidth;
      }
    }

    return needed.ceilToDouble().clamp(minWidth, maxWidth).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final done = todos.where((t) => t.status == 'completed').length;
    final total = todos.length;
    final allDone = total > 0 && done == total;
    final hasInProgress = todos.any((t) => t.status == 'in_progress');
    final headline = _headline(l10n);
    final countText = '$done/$total';
    final line = AppColors.partBorder;
    final green = themeColors['charts.green'];
    final headerStyle = TextStyle(
      color: AppColors.textPrimary,
      fontSize: StepHeader.fontSize,
      fontWeight: FontWeight.w500,
      height: 1.15,
    );
    final countStyle = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallbacks,
      fontSize: 11.5,
      height: 1.15,
      fontWeight: allDone ? FontWeight.w600 : FontWeight.w500,
      color: allDone ? green : AppColors.textFaint,
    );
    final desiredWidth = _desiredWidth(
      context,
      headline: headline,
      countText: countText,
      headerStyle: headerStyle,
      countStyle: countStyle,
    );

    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1.0,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: desiredWidth),
        child: Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: 4, bottom: 6),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(_radius),
            border: Border.all(color: line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HoverBuilder(
                cursor: onToggle == null
                    ? MouseCursor.defer
                    : SystemMouseCursors.click,
                builder: (context, hovered) {
                  final headerFill = hovered && onToggle != null
                      ? AppColors.hover.withValues(
                          alpha: AppColors.hover.a * 0.5,
                        )
                      : Colors.transparent;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onToggle,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      color: headerFill,
                      padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          ChatUnselectable(
                            child: TodoProgressRing(
                              done: done,
                              total: total,
                              hasInProgress: hasInProgress,
                              size: 15,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textHeightBehavior: _headerTextHeight,
                              style: headerStyle,
                            ),
                          ),
                          const SizedBox(width: 10),
                          ChatUnselectable(
                            child: Text(
                              countText,
                              textScaler: TextScaler.noScaling,
                              textHeightBehavior: _headerTextHeight,
                              style: countStyle,
                            ),
                          ),
                          if (onToggle != null) ...[
                            const SizedBox(width: 4),
                            ChatUnselectable(
                              child: AnimatedRotation(
                                turns: expanded ? 0.5 : 0,
                                duration: const Duration(milliseconds: 150),
                                curve: Curves.easeOutCubic,
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 16,
                                  color: hovered
                                      ? AppColors.text
                                      : AppColors.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 170),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: expanded
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Divider(height: 1, thickness: 1, color: line),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 240),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
                              child: TodoNumberedList(todos: todos),
                            ),
                          ),
                        ],
                      )
                    : const SizedBox(width: double.infinity, height: 0),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Numbered todo list (`01`, `02`, …) shared by [TodoStepCard] and expanded
/// standalone todo rows.
class TodoNumberedList extends StatelessWidget {
  const TodoNumberedList({super.key, required this.todos});

  final List<TodoItem> todos;

  @override
  Widget build(BuildContext context) {
    final numWidth = todos.length >= 100 ? 24.0 : 18.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < todos.length; i++) ...[
          if (i > 0) const SizedBox(height: 3),
          _item(i, todos[i], numWidth),
        ],
      ],
    );
  }

  Widget _item(int index, TodoItem todo, double numWidth) {
    final done = todo.status == 'completed';
    final active = todo.status == 'in_progress';
    final (icon, color) = switch (todo.status) {
      'completed' => (todoDoneIcon, themeColors['charts.green']),
      'in_progress' => (todoDoingIcon, themeColors['charts.blue']),
      _ => (todoOpenIcon, AppColors.textMuted),
    };
    final indexText = '${index + 1}'.padLeft(2, '0');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChatUnselectable(
          child: SizedBox(
            width: numWidth,
            child: Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Text(
                indexText,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: 11,
                  height: 1.55,
                  color: done
                      ? AppColors.textFaint.withValues(alpha: 0.6)
                      : active
                      ? AppColors.textMuted
                      : AppColors.textFaint,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        ChatUnselectable(
          child: Padding(
            padding: const EdgeInsets.only(top: 3.5),
            child: SvgPicture.asset(
              icon,
              width: 14,
              height: 14,
              colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            todo.content,
            style: TextStyle(
              color: done
                  ? AppColors.textFaint
                  : active
                  ? AppColors.textPrimary
                  : AppColors.textMuted,
              fontSize: StepHeader.fontSize,
              fontWeight: active ? FontWeight.w500 : FontWeight.normal,
              height: 1.55,
              decoration: done ? TextDecoration.lineThrough : null,
              decorationColor: AppColors.textFaint,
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
    for (var i = todos.length - 1; i >= 0; i--) {
      if (todos[i].status == 'completed' &&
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
                  if (onToggle != null && (hovered || expanded)) ...[
                    const SizedBox(width: 2),
                    ChatUnselectable(
                      child: AnimatedRotation(
                        turns: expanded ? 0.25 : 0,
                        duration: const Duration(milliseconds: 150),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: hovered ? AppColors.text : AppColors.textMuted,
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
