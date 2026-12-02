import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../base/step_clock.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_surface_style.dart';

/// Claude's spark while it thinks, as Claude Code draws it: a star that
/// blooms from a dot and folds back (· ✢ ✳ ✶ ✻ ✽ ✻ ✶ ✳ ✢), a shape every
/// [frameTime], as it slowly turns. Drawn rather than set in a font: every
/// shape sits on the same center, and looks the same everywhere. Still, in
/// bloom, where motion is turned down.
class ThinkingSpark extends StatefulWidget {
  const ThinkingSpark({
    super.key,
    this.size = 14,
    this.color = AppColors.claude,
  });

  final double size;
  final Color color;

  /// How long each shape shows.
  static const frameTime = Duration(milliseconds: 120);

  /// Once round: 30° a second.
  static const turn = Duration(seconds: 12);

  /// Its shapes, from the dot to full bloom.
  static const shapes = 6;

  /// The shape [elapsed] in: up from the dot, and back down.
  static int shapeAt(Duration elapsed) {
    const bounce = shapes * 2 - 2;
    final step = elapsed.inMicroseconds ~/ frameTime.inMicroseconds % bounce;
    return step < shapes ? step : bounce - step;
  }

  @override
  State<ThinkingSpark> createState() => _ThinkingSparkState();
}

class _ThinkingSparkState extends State<ThinkingSpark> {
  // A step each shape: drawn only as it changes, not at every vsync.
  final StepClock _clock = StepClock(ThinkingSpark.frameTime);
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
    final style = ThemeSurfaceStyle.current;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: style != null
              ? _DotMatrixSparkPainter(_clock, style, still: _still)
              : _SparkPainter(_clock, widget.color, still: _still),
        ),
      ),
    );
  }
}

/// 5x5 diamond micro dot-matrix pulse shown when [ThemeSurfaceStyle] is active.
/// Shares the same [StepClock] and freezes cleanly when animations are disabled.
class _DotMatrixSparkPainter extends CustomPainter {
  _DotMatrixSparkPainter(this.clock, this.style, {required this.still})
    : super(repaint: clock);

  final StepClock clock;
  final ThemeSurfaceStyle style;
  final bool still;

  static const _periodMicros = 1440000; // 1.44s smooth breathing cycle

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    final cell = side / 5.0;
    final dot = cell * 0.66;
    final pad = (cell - dot) / 2.0;
    final phase = still
        ? 0.25
        : (clock.time.inMicroseconds % _periodMicros) / _periodMicros;
    final center = Offset(size.width / 2, size.height / 2);

    // Subtle soft radial halo behind the center core (same-hue transparent stop).
    canvas.drawCircle(
      center,
      side * 0.46,
      Paint()
        ..shader = RadialGradient(
          colors: [
            style.sparkOuterColor.withValues(alpha: still ? 0.28 : 0.34),
            style.sparkOuterColor.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: side * 0.46)),
    );

    final wavePhase = still ? 0.55 : (math.sin(phase * 2 * math.pi) + 1) / 2;
    final paint = Paint()..style = PaintingStyle.fill;
    for (var r = 0; r < 5; r++) {
      for (var c = 0; c < 5; c++) {
        final dist = (r - 2).abs() + (c - 2).abs();
        if (dist > 2) continue;

        final double alpha;
        final Color base;
        if (dist == 0) {
          base = style.sparkCoreColor;
          alpha = still
              ? 1.0
              : (1.0 - (dist - wavePhase * 2.2).abs() * 0.46).clamp(0.92, 1.0);
        } else if (dist == 1) {
          base = style.sparkMidColor;
          alpha = still
              ? 0.78
              : (1.0 - (dist - wavePhase * 2.2).abs() * 0.46).clamp(0.28, 1.0);
        } else {
          base = style.sparkOuterColor;
          alpha = still
              ? 0.45
              : (1.0 - (dist - wavePhase * 2.2).abs() * 0.46).clamp(0.20, 0.92);
        }

        paint.color = base.withValues(alpha: alpha);
        final rect = Rect.fromLTWH(c * cell + pad, r * cell + pad, dot, dot);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(dot * 0.28)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_DotMatrixSparkPainter old) =>
      old.style != style || old.still != still;
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.clock, this.color, {required this.still})
    : super(repaint: clock);

  final StepClock clock;
  final Color color;
  final bool still;

  @override
  void paint(Canvas canvas, Size size) {
    final time = clock.time;
    final shape = still ? 4 : ThinkingSpark.shapeAt(time);
    final turned =
        time.inMicroseconds %
        ThinkingSpark.turn.inMicroseconds /
        ThinkingSpark.turn.inMicroseconds;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..rotate(still ? 0 : turned * 2 * math.pi)
      // Drawn at a radius of 1.
      ..scale(size.shortestSide / 2);
    final paint = Paint()..color = color;
    switch (shape) {
      // ·
      case 0:
        canvas.drawCircle(Offset.zero, 0.2, paint);
      // ✢
      case 1:
        _petals(canvas, paint, 4, length: 0.9, bulb: 0.2, neck: 0.05);
      // ✳
      case 2:
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.16
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 8; i++) {
          final angle = i * math.pi / 4;
          canvas.drawLine(
            Offset.zero,
            Offset(math.cos(angle), math.sin(angle)) * 0.8,
            paint,
          );
        }
      // ✶
      case 3:
        final star = Path();
        for (var i = 0; i < 12; i++) {
          final angle = i * math.pi / 6 - math.pi / 2;
          final radius = i.isEven ? 0.88 : 0.46;
          final point = Offset(math.cos(angle), math.sin(angle)) * radius;
          i == 0
              ? star.moveTo(point.dx, point.dy)
              : star.lineTo(point.dx, point.dy);
        }
        // Its points rounded off: filled, and outlined with round joins.
        canvas.drawPath(
          star..close(),
          paint
            ..style = PaintingStyle.fill
            ..strokeWidth = 0.18
            ..strokeJoin = StrokeJoin.round,
        );
        canvas.drawPath(star, paint..style = PaintingStyle.stroke);
      // ✻
      case 4:
        _petals(canvas, paint, 6, length: 0.98, bulb: 0.19, neck: 0.04);
      // ✽
      default:
        _petals(canvas, paint, 6, length: 0.97, bulb: 0.29, neck: 0.07);
    }
    canvas.restore();
  }

  /// [count] teardrops about the center, the first straight up: a stem
  /// [neck] wide swelling to a round [bulb] at [length] out.
  static void _petals(
    Canvas canvas,
    Paint paint,
    int count, {
    required double length,
    required double bulb,
    required double neck,
  }) {
    final c = length - bulb;
    final petal = Path()
      ..moveTo(0, 0)
      ..cubicTo(-neck, -c * 0.45, -bulb, -c * 0.7, -bulb, -c)
      ..arcTo(
        Rect.fromCircle(center: Offset(0, -c), radius: bulb),
        math.pi,
        math.pi,
        false,
      )
      ..cubicTo(bulb, -c * 0.7, neck, -c * 0.45, 0, 0)
      ..close();
    // Where the stems meet.
    canvas.drawCircle(Offset.zero, neck * 2, paint);
    for (var i = 0; i < count; i++) {
      canvas
        ..save()
        ..rotate(i * 2 * math.pi / count)
        ..drawPath(petal, paint)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.color != color || old.still != still;
}
