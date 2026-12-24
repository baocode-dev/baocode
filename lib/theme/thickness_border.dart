import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

/// A reusable rounded-rectangle [Decoration] with a 1px vertical 4-stop
/// gradient border plus a top-only outer dark hairline:
/// - `0%` (top edge): brighter than [color] (in both light and dark themes)
/// - bottom of upper corners: neutral side edge (darker on light, lighter on dark)
/// - top of lower corners: same neutral side edge
/// - `100%` (bottom edge): darker than [color] (in both light and dark themes)
///
/// Works directly inside [Container], [AnimatedContainer], or [DecoratedBox]
/// with full implicit animation support via [lerpFrom] / [lerpTo].
class ThicknessBorderDecoration extends Decoration {
  const ThicknessBorderDecoration({
    required this.color,
    required this.borderRadius,
    required this.topColor,
    required this.sideColor,
    required this.bottomColor,
    this.outerTopColor,
    this.strokeWidth = 1,
  });

  /// Lifted button/control fill derived from its surrounding [background]
  /// (e.g. the sidebar or title bar rail), matching the "New Chat" button in
  /// both dark and light themes.
  static Color controlSurface({
    required Color background,
    required bool isDark,
    bool hovered = false,
  }) {
    if (isDark) {
      return Color.alphaBlend(
        Colors.white.withValues(alpha: hovered ? 0.10 : 0.06),
        background,
      );
    }
    if (background.computeLuminance() > 0.95) {
      return Color.alphaBlend(
        Colors.black.withValues(alpha: hovered ? 0.06 : 0.035),
        background,
      );
    }
    return Color.alphaBlend(
      Colors.white.withValues(alpha: hovered ? 0.55 : 0.35),
      background,
    );
  }

  /// Derives the 4-stop thickness border and optional top-only outer hairline
  /// automatically from the widget's surface [color] and theme brightness.
  ///
  /// Set [emphasized] for hovered or focused states, and pass [tint] (e.g. the
  /// theme's focus/accent color) to softly infuse the edge without losing the
  /// top-lit thickness feel.
  factory ThicknessBorderDecoration.fromSurface({
    required Color color,
    required double borderRadius,
    required bool isDark,
    bool emphasized = false,
    Color? tint,
    double tintStrength = 0.28,
    double strokeWidth = 1,
    bool topOuterHairline = true,
    bool paintFill = true,
  }) {
    Color top;
    Color side;
    Color bottom;
    if (isDark) {
      top = Color.lerp(color, Colors.white, emphasized ? 0.22 : 0.18)!;
      side = Color.lerp(color, Colors.white, emphasized ? 0.08 : 0.06)!;
      bottom = Color.lerp(color, Colors.black, 0.35)!;
    } else {
      top = Colors.white;
      side = Color.lerp(color, Colors.black, emphasized ? 0.10 : 0.08)!;
      bottom = Color.lerp(color, Colors.black, emphasized ? 0.16 : 0.13)!;
    }

    if (tint != null) {
      final solidTint = tint.withValues(alpha: 1);
      final strength = tintStrength.clamp(0.0, 1.0);
      top = Color.lerp(top, solidTint, strength * 0.5)!;
      side = Color.lerp(side, solidTint, strength * 0.35)!;
      bottom = Color.lerp(bottom, solidTint, strength * 0.25)!;
    }

    final outerTopColor = !topOuterHairline
        ? null
        : isDark
        ? Colors.black.withValues(alpha: emphasized ? 0.52 : 0.42)
        : const Color(0xFF1F2430).withValues(alpha: emphasized ? 0.14 : 0.10);

    return ThicknessBorderDecoration(
      color: paintFill ? color : Colors.transparent,
      borderRadius: borderRadius,
      topColor: top,
      sideColor: side,
      bottomColor: bottom,
      outerTopColor: outerTopColor,
      strokeWidth: strokeWidth,
    );
  }

  /// Surface fill color. Pass [Colors.transparent] when painting only the edge
  /// as a `foregroundDecoration`.
  final Color color;

  /// Corner radius in logical pixels, clamped to half the shortest side.
  final double borderRadius;

  /// Border color along the top edge (`0%`).
  final Color topColor;

  /// Border color along the vertical straight sides.
  final Color sideColor;

  /// Border color along the bottom edge (`100%`).
  final Color bottomColor;

  /// Optional 1px dark hairline drawn directly outside the top edge and fading
  /// out before the straight sides begin.
  final Color? outerTopColor;

  /// Width of the main gradient border stroke.
  final double strokeWidth;

  @override
  EdgeInsetsGeometry get padding => EdgeInsets.all(strokeWidth);

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ThicknessBorderPainter(this);

  @override
  Decoration? lerpFrom(Decoration? a, double t) {
    if (a is ThicknessBorderDecoration) {
      return ThicknessBorderDecoration.lerp(a, this, t);
    }
    return super.lerpFrom(a, t);
  }

  @override
  Decoration? lerpTo(Decoration? b, double t) {
    if (b is ThicknessBorderDecoration) {
      return ThicknessBorderDecoration.lerp(this, b, t);
    }
    return super.lerpTo(b, t);
  }

  static ThicknessBorderDecoration? lerp(
    ThicknessBorderDecoration? a,
    ThicknessBorderDecoration? b,
    double t,
  ) {
    if (a == null && b == null) return null;
    if (a == null) return b;
    if (b == null) return a;
    if (t == 0.0) return a;
    if (t == 1.0) return b;
    return ThicknessBorderDecoration(
      color: Color.lerp(a.color, b.color, t)!,
      borderRadius: lerpDouble(a.borderRadius, b.borderRadius, t)!,
      topColor: Color.lerp(a.topColor, b.topColor, t)!,
      sideColor: Color.lerp(a.sideColor, b.sideColor, t)!,
      bottomColor: Color.lerp(a.bottomColor, b.bottomColor, t)!,
      outerTopColor: Color.lerp(a.outerTopColor, b.outerTopColor, t),
      strokeWidth: lerpDouble(a.strokeWidth, b.strokeWidth, t)!,
    );
  }

  @override
  bool hitTest(Size size, Offset position, {TextDirection? textDirection}) {
    final rect = Offset.zero & size;
    final radius = borderRadius.clamp(0.0, rect.shortestSide / 2);
    return RRect.fromRectAndRadius(
      rect,
      Radius.circular(radius),
    ).contains(position);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ThicknessBorderDecoration &&
          other.color == color &&
          other.borderRadius == borderRadius &&
          other.topColor == topColor &&
          other.sideColor == sideColor &&
          other.bottomColor == bottomColor &&
          other.outerTopColor == outerTopColor &&
          other.strokeWidth == strokeWidth;

  @override
  int get hashCode => Object.hash(
    color,
    borderRadius,
    topColor,
    sideColor,
    bottomColor,
    outerTopColor,
    strokeWidth,
  );
}

class _ThicknessBorderPainter extends BoxPainter {
  _ThicknessBorderPainter(this.decoration);

  final ThicknessBorderDecoration decoration;

  static final _fillPaint = Paint();
  static final _strokePaint = Paint()..style = PaintingStyle.stroke;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;

    final rect = offset & size;
    final clampedRadius = decoration.borderRadius.clamp(
      0.0,
      rect.shortestSide / 2,
    );

    // 1. Top-only outer dark hairline sitting directly outside the top edge
    // and fading to transparent by the bottom of the upper corners.
    if (decoration.outerTopColor case final outerTopColor?
        when outerTopColor.a > 0) {
      final outerRect = rect.inflate(0.5);
      final outerRadius = (clampedRadius + 0.5).clamp(
        0.0,
        outerRect.shortestSide / 2,
      );
      final outerTopStop = (outerRadius / outerRect.height).clamp(0.0, 0.5);
      final outerTopHold = (outerTopStop * 0.18).clamp(0.0, outerTopStop);
      final outerShader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          outerTopColor,
          outerTopColor,
          Colors.transparent,
          Colors.transparent,
        ],
        stops: [0.0, outerTopHold, outerTopStop, 1.0],
      ).createShader(outerRect);
      _strokePaint
        ..strokeWidth = 1
        ..shader = outerShader;
      try {
        canvas.drawRRect(
          RRect.fromRectAndRadius(outerRect, Radius.circular(outerRadius)),
          _strokePaint,
        );
      } finally {
        _strokePaint.shader = null;
        outerShader.dispose();
      }
    }

    // 2. Surface fill.
    if (decoration.color.a > 0) {
      _fillPaint.color = decoration.color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(clampedRadius)),
        _fillPaint,
      );
    }

    // 3. Main 1px 4-stop vertical gradient thickness border.
    final halfStroke = decoration.strokeWidth / 2;
    final strokeRect = rect.deflate(halfStroke);
    if (strokeRect.width <= 0 || strokeRect.height <= 0) return;

    final strokeRadius = (clampedRadius - halfStroke).clamp(
      0.0,
      strokeRect.shortestSide / 2,
    );
    final topStop = (strokeRadius / strokeRect.height).clamp(0.0, 0.5);
    final topHold = (topStop * 0.18).clamp(0.0, topStop);
    final bottomStop = (1.0 - topStop).clamp(0.5, 1.0);

    final strokeShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        decoration.topColor,
        decoration.topColor,
        decoration.sideColor,
        decoration.sideColor,
        decoration.bottomColor,
      ],
      stops: [0.0, topHold, topStop, bottomStop, 1.0],
    ).createShader(strokeRect);
    _strokePaint
      ..strokeWidth = decoration.strokeWidth
      ..shader = strokeShader;
    try {
      canvas.drawRRect(
        RRect.fromRectAndRadius(strokeRect, Radius.circular(strokeRadius)),
        _strokePaint,
      );
    } finally {
      _strokePaint.shader = null;
      strokeShader.dispose();
    }
  }
}
