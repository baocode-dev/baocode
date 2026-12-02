import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../base/step_clock.dart';
import 'theme_surface_style.dart';
import 'workbench_theme.dart' show themeColors;

/// Paints [shadows] strictly outside [innerPath] (matching CSS outset
/// `box-shadow`) using an even-odd clip so translucent glass fills never get
/// darkened or muddied by inner shadow fill.
void paintOpticalOutsetPathShadows(
  Canvas canvas,
  Path innerPath,
  Rect bounds,
  List<BoxShadow> shadows, {
  Path Function(BoxShadow shadow)? shadowPathBuilder,
}) {
  if (shadows.isEmpty || bounds.isEmpty) return;
  var maxExtent = 4.0;
  for (final shadow in shadows) {
    final extent =
        shadow.blurRadius * 2.6 +
        shadow.spreadRadius.abs() +
        math.max(shadow.offset.dx.abs(), shadow.offset.dy.abs()) +
        4.0;
    if (extent > maxExtent) maxExtent = extent;
  }
  final clipPath = Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(bounds.inflate(maxExtent))
    ..addPath(innerPath, Offset.zero);
  canvas.save();
  canvas.clipPath(clipPath);
  for (final shadow in shadows) {
    final paint = shadow.toPaint();
    if (shadowPathBuilder != null) {
      canvas.drawPath(shadowPathBuilder(shadow), paint);
    } else {
      canvas.drawPath(innerPath.shift(shadow.offset), paint);
    }
  }
  canvas.restore();
}

/// Paints [shadows] strictly outside a rounded rectangle or circle so
/// translucent glass surfaces remain luminous and clean.
void paintOpticalOutsetShadows(
  Canvas canvas,
  Size size, {
  required BorderRadius borderRadius,
  required List<BoxShadow> shadows,
  BoxShape shape = BoxShape.rectangle,
}) {
  if (shadows.isEmpty || size.isEmpty) return;
  final rect = Offset.zero & size;
  final isCircle = shape == BoxShape.circle;
  final innerPath = Path();
  if (isCircle) {
    final d = math.min(size.width, size.height);
    innerPath.addOval(
      Rect.fromCenter(center: rect.center, width: d, height: d),
    );
  } else {
    innerPath.addRRect(borderRadius.toRRect(rect));
  }

  var maxExtent = 4.0;
  for (final shadow in shadows) {
    final extent =
        shadow.blurRadius * 2.6 +
        shadow.spreadRadius.abs() +
        math.max(shadow.offset.dx.abs(), shadow.offset.dy.abs()) +
        4.0;
    if (extent > maxExtent) maxExtent = extent;
  }
  final clipPath = Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(rect.inflate(maxExtent))
    ..addPath(innerPath, Offset.zero);

  canvas.save();
  canvas.clipPath(clipPath);
  for (final shadow in shadows) {
    final shifted = rect.shift(shadow.offset).inflate(shadow.spreadRadius);
    if (shifted.width <= 0 || shifted.height <= 0) continue;
    final paint = shadow.toPaint();
    if (isCircle) {
      final d = math.min(shifted.width, shifted.height);
      canvas.drawOval(
        Rect.fromCenter(center: shifted.center, width: d, height: d),
        paint,
      );
    } else {
      canvas.drawRRect(borderRadius.toRRect(shifted), paint);
    }
  }
  canvas.restore();
}

/// Renders CSS-accurate outset shadows strictly outside [borderRadius] so
/// translucent glass containers stay clear and bright inside.
class OpticalOutsetShadow extends StatelessWidget {
  const OpticalOutsetShadow({
    super.key,
    required this.borderRadius,
    required this.shadows,
    required this.child,
    this.shape = BoxShape.rectangle,
  });

  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;
  final BoxShape shape;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (shadows.isEmpty) return child;
    return CustomPaint(
      painter: _OpticalOutsetShadowPainter(
        borderRadius: borderRadius,
        shadows: shadows,
        shape: shape,
      ),
      child: child,
    );
  }
}

class _OpticalOutsetShadowPainter extends CustomPainter {
  const _OpticalOutsetShadowPainter({
    required this.borderRadius,
    required this.shadows,
    required this.shape,
  });

  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;
  final BoxShape shape;

  @override
  void paint(Canvas canvas, Size size) {
    paintOpticalOutsetShadows(
      canvas,
      size,
      borderRadius: borderRadius,
      shadows: shadows,
      shape: shape,
    );
  }

  @override
  bool shouldRepaint(_OpticalOutsetShadowPainter old) =>
      old.borderRadius != borderRadius ||
      old.shadows != shadows ||
      old.shape != shape;
}

/// Paints a static, multi-point elliptical atmospheric wash behind the
/// workbench shell when [ThemeSurfaceStyle.current] is active. Zero animation
/// frames at rest, cached inside its own [RepaintBoundary] layer.
class OpticalAmbientBackdrop extends StatelessWidget {
  const OpticalAmbientBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    if (style == null) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(painter: _AmbientBackdropPainter(style)),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _AmbientBackdropPainter extends CustomPainter {
  const _AmbientBackdropPainter(this.style);

  final ThemeSurfaceStyle style;

  void _drawEllipticalGlow(
    Canvas canvas, {
    required Offset center,
    required double rx,
    required double ry,
    required Color color,
    required double fadeStop,
  }) {
    if (rx <= 0 || ry <= 0 || color.a <= 0) return;
    // Fade toward same-hue zero-alpha to avoid dark premultiplied muddying.
    final clearSameHue = color.withValues(alpha: 0.0);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(1.0, ry / rx);
    final shaderRect = Rect.fromCircle(center: Offset.zero, radius: rx);
    final paint = Paint()
      ..shader = RadialGradient(
        center: Alignment.center,
        radius: 0.5,
        stops: [0.0, fadeStop, 1.0],
        colors: [color, clearSameHue, clearSameHue],
      ).createShader(shaderRect);
    canvas.drawRect(shaderRect, paint);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Subtle top-center atmospheric wash matching the dark shell horizon.
    _drawEllipticalGlow(
      canvas,
      center: Offset(size.width * 0.50, -48.0),
      rx: math.max(size.width * 0.56, 460.0),
      ry: math.max(size.height * 0.44, 320.0),
      color: const Color(0x14808FFF),
      fadeStop: 0.74,
    );
    // Primary 3-point elliptical depth pools across the workbench shell.
    _drawEllipticalGlow(
      canvas,
      center: Offset(size.width * 0.14, size.height * 0.08),
      rx: math.max(size.width * 0.42, 460.0),
      ry: math.max(size.height * 0.48, 320.0),
      color: style.ambientPrimary,
      fadeStop: 0.72,
    );
    _drawEllipticalGlow(
      canvas,
      center: Offset(size.width * 0.84, size.height * 0.12),
      rx: math.max(size.width * 0.44, 480.0),
      ry: math.max(size.height * 0.50, 340.0),
      color: style.ambientSecondary,
      fadeStop: 0.74,
    );
    _drawEllipticalGlow(
      canvas,
      center: Offset(size.width * 0.52, size.height * 0.96),
      rx: math.max(size.width * 0.36, 400.0),
      ry: math.max(size.height * 0.42, 280.0),
      color: style.ambientTertiary,
      fadeStop: 0.74,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AmbientBackdropPainter old) => old.style != style;
}

/// Paints the layered obsidian surface gradient and soft top indigo aura inside
/// island cards and side panels. Cached in its own [RepaintBoundary] layer so
/// scrolling or hover interactions never rasterize the static card gradient.
class OpticalCardSurface extends StatelessWidget {
  const OpticalCardSurface({
    super.key,
    required this.style,
    this.frosted = true,
    required this.child,
  });

  final ThemeSurfaceStyle style;
  final bool frosted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _OpticalCardSurfacePainter(
                  style: style,
                  frosted: frosted,
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _OpticalCardSurfacePainter extends CustomPainter {
  const _OpticalCardSurfacePainter({
    required this.style,
    required this.frosted,
  });

  final ThemeSurfaceStyle style;
  final bool frosted;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;

    // 1. Vertical obsidian surface depth gradient.
    final basePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: frosted ? const [0.0, 0.40, 1.0] : const [0.0, 0.35, 1.0],
        colors: frosted
            ? [
                style.cardFrostedTop,
                style.cardFrostedMid,
                style.cardFrostedBottom,
              ]
            : [
                style.cardSurfaceTop,
                style.cardSurfaceMid,
                style.cardSurfaceBottom,
              ],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // 2. Soft top-center elliptical indigo inner aura (same-hue transparent
    //    endpoint to prevent dark premultiplied banding).
    final rx = math.max(size.width * 0.66, 160.0);
    const ry = 170.0;
    final auraCenter = Offset(size.width * 0.5, -28.0);
    final clearSameHue = style.cardTopAuraColor.withValues(alpha: 0.0);
    canvas.save();
    canvas.clipRect(rect);
    canvas.translate(auraCenter.dx, auraCenter.dy);
    canvas.scale(1.0, ry / rx);
    final auraRect = Rect.fromCircle(center: Offset.zero, radius: rx);
    final auraPaint = Paint()
      ..shader = RadialGradient(
        center: Alignment.center,
        radius: 0.5,
        stops: const [0.0, 0.74, 1.0],
        colors: [style.cardTopAuraColor, clearSameHue, clearSameHue],
      ).createShader(auraRect);
    canvas.drawRect(auraRect, auraPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OpticalCardSurfacePainter old) =>
      old.style != style || old.frosted != frosted;
}

/// Real translucent frosted-glass container for floating popovers, menus,
/// bubbles, and docked composer shells when [ThemeSurfaceStyle.current] is
/// active. Clips to [borderRadius], paints optional CSS-accurate outset
/// [shadows] strictly outside the glass, and applies a bounded Gaussian
/// backdrop blur at 0 fps when idle.
class OpticalFrostedSurface extends StatelessWidget {
  const OpticalFrostedSurface({
    super.key,
    required this.borderRadius,
    required this.topColor,
    required this.bottomColor,
    required this.child,
    this.blurSigma = 18.0,
    this.enableBlur = true,
    this.shadows,
  });

  final BorderRadius borderRadius;
  final Color topColor;
  final Color bottomColor;
  final double blurSigma;
  final bool enableBlur;
  final List<BoxShadow>? shadows;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topColor, bottomColor],
        ),
      ),
      child: child,
    );
    final useBlur = enableBlur && blurSigma > 0 && !themeColors.highContrast;
    final clipped = ClipRRect(
      borderRadius: borderRadius,
      child: useBlur
          ? BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: blurSigma,
                sigmaY: blurSigma,
                tileMode: TileMode.clamp,
              ),
              child: surface,
            )
          : surface,
    );
    final activeShadows = shadows;
    if (activeShadows == null || activeShadows.isEmpty) return clipped;
    return OpticalOutsetShadow(
      borderRadius: borderRadius,
      shadows: activeShadows,
      child: clipped,
    );
  }
}

/// Shared frosted obsidian glass shell for modal dialogs, command palettes,
/// notification cards, and stacked floating panels when
/// [ThemeSurfaceStyle.current] is active.
///
/// Combines CSS-accurate outset shadows ([OpticalOutsetShadow]), bounded
/// backdrop blur ([OpticalFrostedSurface]), an optional subtle top indigo
/// ambient aura, and a single vertical-fading hairline rim with inner crown
/// highlight. Runs at 0 fps when idle and degrades cleanly in high-contrast
/// mode.
class OpticalDialogSurface extends StatelessWidget {
  const OpticalDialogSurface({
    super.key,
    required this.style,
    required this.child,
    this.width,
    this.height,
    this.constraints,
    this.padding,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.blurSigma = 20.0,
    this.enableBlur = true,
    this.showTopHighlight = true,
    this.showTopAura = true,
    this.highlighted = false,
    this.withMaterial = false,
    this.enableHoverRim = true,
    this.topColor,
    this.bottomColor,
    this.shadows,
  });

  final ThemeSurfaceStyle style;
  final Widget child;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  final BorderRadius borderRadius;
  final double blurSigma;
  final bool enableBlur;
  final bool showTopHighlight;
  final bool showTopAura;
  final bool highlighted;
  final bool withMaterial;
  final bool enableHoverRim;
  final Color? topColor;
  final Color? bottomColor;
  final List<BoxShadow>? shadows;

  /// Wraps [child] in an [OpticalDialogSurface] when
  /// [ThemeSurfaceStyle.current] is active; otherwise invokes [fallback] with
  /// [child] so all other themes preserve their exact original widget tree.
  static Widget wrap({
    required Widget child,
    required Widget Function(Widget child) fallback,
    double? width,
    double? height,
    BoxConstraints? constraints,
    EdgeInsetsGeometry? padding,
    BorderRadius borderRadius = const BorderRadius.all(Radius.circular(12)),
    double blurSigma = 20.0,
    bool enableBlur = true,
    bool showTopHighlight = true,
    bool showTopAura = true,
    bool highlighted = false,
    bool withMaterial = false,
    bool enableHoverRim = true,
    Color? topColor,
    Color? bottomColor,
    List<BoxShadow>? shadows,
  }) {
    final style = ThemeSurfaceStyle.current;
    if (style == null) return fallback(child);
    return OpticalDialogSurface(
      style: style,
      width: width,
      height: height,
      constraints: constraints,
      padding: padding,
      borderRadius: borderRadius,
      blurSigma: blurSigma,
      enableBlur: enableBlur,
      showTopHighlight: showTopHighlight,
      showTopAura: showTopAura,
      highlighted: highlighted,
      withMaterial: withMaterial,
      enableHoverRim: enableHoverRim,
      topColor: topColor,
      bottomColor: bottomColor,
      shadows: shadows,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseShadows = shadows ?? style.elev3Shadows;
    final activeShadows = themeColors.highContrast
        ? null
        : highlighted
        ? [style.focusedGlowShadow, ...baseShadows]
        : baseShadows;
    Widget content = padding == null
        ? child
        : Padding(padding: padding!, child: child);
    if (withMaterial) {
      content = Material(type: MaterialType.transparency, child: content);
    }
    if (showTopAura && !themeColors.highContrast) {
      content = Stack(
        fit: StackFit.passthrough,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _OpticalTopAuraPainter(style.cardTopAuraColor),
              ),
            ),
          ),
          content,
        ],
      );
    }
    Widget shell = OpticalHoverRim(
      scale: SpecularScale.surface,
      borderRadius: borderRadius,
      enabled: enableHoverRim && !themeColors.highContrast,
      showStaticRim: true,
      staticRimTopColor: highlighted
          ? style.focusedRingTopColor
          : style.composerRimTop,
      staticRimBottomColor: highlighted
          ? style.focusedRingBottomColor
          : style.composerRimBottom,
      showTopHighlight: showTopHighlight && !highlighted,
      showInnerTopHighlight: true,
      innerTopHighlightColor: highlighted
          ? style.composerFocusedInnerHighlight
          : style.innerTopHighlightColor,
      outsetShadows: activeShadows,
      child: OpticalFrostedSurface(
        borderRadius: borderRadius,
        topColor: topColor ?? style.popoverSurfaceTop,
        bottomColor: bottomColor ?? style.popoverSurfaceBottom,
        blurSigma: blurSigma,
        enableBlur: enableBlur,
        child: content,
      ),
    );
    if (constraints != null) {
      shell = ConstrainedBox(constraints: constraints!, child: shell);
    }
    if (width != null || height != null) {
      shell = SizedBox(width: width, height: height, child: shell);
    }
    return shell;
  }
}

/// Recessed obsidian glass field shell for text inputs and search bars when
/// [ThemeSurfaceStyle.current] is active.
///
/// Replaces stark solid outlines with a vertical hairline rim, subtle cursor
/// specular refraction on hover, and a soft indigo (or error) focus halo at
/// 0 fps when idle.
class OpticalInputSurface extends StatelessWidget {
  const OpticalInputSurface({
    super.key,
    required this.style,
    required this.focused,
    required this.child,
    this.hasError = false,
    this.borderRadius = const BorderRadius.all(Radius.circular(6)),
  });

  final ThemeSurfaceStyle style;
  final bool focused;
  final bool hasError;
  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final errorColor = hasError
        ? themeColors['inputValidation.errorBorder']
        : null;
    final topColor = focused
        ? Color.lerp(
            style.composerSurfaceBottom,
            style.composerSurfaceTop,
            0.45,
          )!
        : style.composerSurfaceBottom;
    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topColor, style.cardSurfaceMid],
        ),
        borderRadius: borderRadius,
      ),
      child: child,
    );
    return OpticalHoverRim(
      scale: SpecularScale.compact,
      borderRadius: borderRadius,
      selected: focused,
      enabled: !themeColors.highContrast,
      showStaticRim: true,
      staticRimTopColor: errorColor != null
          ? errorColor.withValues(alpha: focused ? 0.78 : 0.56)
          : focused
          ? style.focusedRingTopColor
          : const Color(0x28FFFFFF),
      staticRimBottomColor: errorColor != null
          ? errorColor.withValues(alpha: focused ? 0.40 : 0.26)
          : focused
          ? style.focusedRingBottomColor
          : const Color(0x12FFFFFF),
      showInnerTopHighlight: focused && errorColor == null,
      innerTopHighlightColor: style.composerFocusedInnerHighlight,
      semanticTint: errorColor,
      outsetShadows: themeColors.highContrast
          ? null
          : errorColor != null && focused
          ? [
              BoxShadow(
                color: errorColor.withValues(alpha: 0.26),
                blurRadius: 12,
                spreadRadius: -3,
              ),
            ]
          : focused
          ? const [
              BoxShadow(
                color: Color(0x2E808FFF),
                blurRadius: 12,
                spreadRadius: -3,
              ),
            ]
          : null,
      child: body,
    );
  }
}

/// Compact frosted popup surface for floating toolbars, hovers, suggest lists,
/// and inline popovers under themes that opt into [ThemeSurfaceStyle].
class OpticalPopupSurface extends StatelessWidget {
  const OpticalPopupSurface({
    super.key,
    required this.style,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.padding,
    this.blurSigma = 18.0,
    this.scale = SpecularScale.compact,
  });

  final ThemeSurfaceStyle style;
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blurSigma;
  final SpecularScale scale;

  @override
  Widget build(BuildContext context) {
    final hc = themeColors.highContrast;
    final body = padding != null
        ? Padding(padding: padding!, child: child)
        : child;
    return OpticalHoverRim(
      scale: scale,
      borderRadius: borderRadius,
      enabled: !hc,
      showStaticRim: true,
      showInnerTopHighlight: true,
      outsetShadows: hc ? null : style.elev2Shadows,
      child: OpticalFrostedSurface(
        borderRadius: borderRadius,
        topColor: style.popoverSurfaceTop,
        bottomColor: style.popoverSurfaceBottom,
        blurSigma: blurSigma,
        child: body,
      ),
    );
  }
}

/// Visual weight tier for theme-scoped interactive controls.
enum OpticalControlTier {
  /// Primary call-to-action button (accent gradient + soft outset shadow).
  primary,

  /// Destructive primary action button (error gradient + warm glow + tint).
  destructive,

  /// Secondary glass button or compact interactive card.
  glass,

  /// Flat menu trigger: transparent and borderless at rest, soft hover wash
  /// with specular rim, subtle indigo tint when open or active.
  menuTrigger,

  /// Ghost button or toolbar micro icon: transparent at rest, subtle surface
  /// lift and specular rim on hover.
  ghost,

  /// Filter pill or segmented chip: hairline rim at rest, indigo accent tint
  /// and glow when selected, specular rim in both states.
  chip,

  /// Interactive list, menu, or disclosure row: flat at rest, soft wash +
  /// specular rim on hover, subtle indigo fill (or optional left arc) when
  /// selected.
  row,
}

/// Reusable theme-scoped optical surface for interactive controls.
///
/// Renders nothing extra when [ThemeSurfaceStyle.current] is null.
class OpticalControlSurface extends StatefulWidget {
  const OpticalControlSurface({
    super.key,
    required this.tier,
    required this.child,
    this.hovered = false,
    this.selected = false,
    this.enabled = true,
    this.pressed = false,
    this.borderRadius = const BorderRadius.all(Radius.circular(6)),
    this.scale,
    this.shape = BoxShape.rectangle,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.semanticTint,
    this.showLeftSelectionArc = false,
  });

  final OpticalControlTier tier;
  final Widget child;
  final bool hovered;
  final bool selected;
  final bool enabled;
  final bool pressed;
  final BorderRadius borderRadius;
  final SpecularScale? scale;
  final BoxShape shape;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final Color? semanticTint;
  final bool showLeftSelectionArc;

  @override
  State<OpticalControlSurface> createState() => _OpticalControlSurfaceState();
}

class _OpticalControlSurfaceState extends State<OpticalControlSurface> {
  static const _curve = Cubic(0.25, 0.46, 0.45, 0.94);

  bool _localPressed = false;

  bool get _supportsPressScale =>
      widget.tier == OpticalControlTier.primary ||
      widget.tier == OpticalControlTier.destructive ||
      widget.tier == OpticalControlTier.glass;

  @override
  void deactivate() {
    _localPressed = false;
    super.deactivate();
  }

  @override
  void didUpdateWidget(OpticalControlSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _localPressed) _localPressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    if (style == null) return widget.child;
    final hc = themeColors.highContrast;
    final tier = widget.tier;
    final hovered = widget.hovered;
    final selected = widget.selected;
    final enabled = widget.enabled;
    final borderRadius = widget.borderRadius;
    final shape = widget.shape;
    final semanticTint = widget.semanticTint;
    final showLeftSelectionArc = widget.showLeftSelectionArc;
    final lit = hovered && enabled;
    final effectiveScale =
        widget.scale ??
        (tier == OpticalControlTier.ghost
            ? SpecularScale.micro
            : SpecularScale.compact);
    final dangerBase = themeColors['errorForeground'];

    Gradient? gradient;
    Color? color;
    var showStaticRim = false;
    Color? rimTop;
    Color? rimBottom;
    var showInnerTop = false;
    Color? innerTopColor;
    List<BoxShadow>? shadows;
    Color? tint = semanticTint;

    switch (tier) {
      case OpticalControlTier.primary:
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: lit
              ? [
                  Color.lerp(style.sendButtonTop, Colors.white, 0.18)!,
                  Color.lerp(style.sendButtonBottom, Colors.white, 0.12)!,
                ]
              : [style.sendButtonTop, style.sendButtonBottom],
        );
        showInnerTop = true;
        innerTopColor = style.sendButtonInnerHighlight;
        shadows = hc
            ? null
            : lit
            ? [
                const BoxShadow(
                  color: Color(0x47000000),
                  blurRadius: 3,
                  offset: Offset(0, 1),
                ),
                BoxShadow(
                  color: style.sendButtonTop.withValues(alpha: 0.56),
                  blurRadius: 14,
                  spreadRadius: -2,
                  offset: const Offset(0, 3),
                ),
              ]
            : style.sendButtonShadows;
        tint ??= style.sendButtonTop;
      case OpticalControlTier.destructive:
        final top = Color.lerp(dangerBase, Colors.white, lit ? 0.16 : 0.02)!;
        final bottom = Color.lerp(dangerBase, Colors.black, lit ? 0.06 : 0.22)!;
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, bottom],
        );
        showInnerTop = true;
        innerTopColor = const Color(0x38FFFFFF);
        shadows = hc
            ? null
            : [
                BoxShadow(
                  color: dangerBase.withValues(alpha: lit ? 0.44 : 0.10),
                  blurRadius: lit ? 16 : 6,
                  spreadRadius: lit ? -1 : -2,
                ),
                const BoxShadow(
                  color: Color(0x52000000),
                  offset: Offset(0, 2),
                  blurRadius: 6,
                  spreadRadius: -1,
                ),
              ];
        tint ??= dangerBase;
      case OpticalControlTier.glass:
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: lit
              ? [style.glassButtonHoverTop, style.glassButtonHoverBottom]
              : [style.glassButtonTop, style.glassButtonBottom],
        );
        showStaticRim = true;
        rimTop = selected ? style.selectedOutlineTop : null;
        rimBottom = selected ? style.selectedOutlineBottom : null;
        showInnerTop = true;
        shadows = hc ? null : style.elev1Shadows;
      case OpticalControlTier.menuTrigger:
        if (selected) {
          gradient = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              style.selectedFillStart.withValues(alpha: 0.16),
              style.selectedFillEnd.withValues(alpha: 0.04),
            ],
          );
          showStaticRim = true;
          rimTop = style.selectedOutlineTop;
          rimBottom = style.selectedOutlineBottom;
          showInnerTop = true;
        } else if (lit) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [style.rowHoverTop, style.rowHoverBottom],
          );
        }
      case OpticalControlTier.ghost:
        if (selected) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              style.selectedFillStart.withValues(alpha: 0.18),
              style.selectedFillEnd.withValues(alpha: 0.06),
            ],
          );
          showStaticRim = true;
          rimTop = style.selectedOutlineTop;
          rimBottom = style.selectedOutlineBottom;
          tint ??= style.sendButtonTop;
        } else if (lit) {
          if (effectiveScale == SpecularScale.micro) {
            gradient = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [style.iconButtonHoverTop, style.iconButtonHoverBottom],
            );
          } else {
            gradient = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [style.rowHoverTop, style.rowHoverBottom],
            );
          }
        }
      case OpticalControlTier.chip:
        if (selected) {
          final base = semanticTint ?? style.selectedFillStart;
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              base.withValues(alpha: lit ? 0.28 : 0.22),
              base.withValues(alpha: lit ? 0.12 : 0.08),
            ],
          );
          showStaticRim = true;
          rimTop = semanticTint != null
              ? semanticTint.withValues(alpha: 0.56)
              : style.selectedOutlineTop;
          rimBottom = semanticTint != null
              ? semanticTint.withValues(alpha: 0.22)
              : style.selectedOutlineBottom;
          showInnerTop = true;
          shadows = hc ? null : style.elev1Shadows;
          tint ??= style.sendButtonTop;
        } else {
          if (lit) {
            gradient = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [style.rowHoverTop, style.rowHoverBottom],
            );
          }
          showStaticRim = true;
          rimTop = const Color(0x1CFFFFFF);
          rimBottom = const Color(0x09FFFFFF);
        }
      case OpticalControlTier.row:
        if (selected) {
          gradient = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: showLeftSelectionArc
                ? [style.selectedFillStart, style.selectedFillEnd]
                : [
                    style.selectedFillStart.withValues(alpha: 0.11),
                    style.selectedFillEnd.withValues(alpha: 0.025),
                  ],
          );
          if (!showLeftSelectionArc) {
            showStaticRim = true;
            rimTop = style.selectedOutlineTop.withValues(alpha: 0.55);
            rimBottom = style.selectedOutlineBottom.withValues(alpha: 0.35);
          }
          showInnerTop = lit;
        } else if (lit) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [style.rowHoverTop, style.rowHoverBottom],
          );
          showInnerTop = true;
        }
    }

    Widget surface = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      curve: _curve,
      width: widget.width,
      height: widget.height,
      constraints: widget.constraints,
      padding: widget.padding,
      alignment: widget.alignment,
      decoration: BoxDecoration(
        color: color,
        gradient: gradient,
        shape: shape,
        borderRadius: shape == BoxShape.circle ? null : borderRadius,
      ),
      child: widget.child,
    );

    surface = OpticalHoverRim(
      scale: effectiveScale,
      shape: shape,
      borderRadius: shape == BoxShape.circle ? BorderRadius.zero : borderRadius,
      selected: selected,
      enabled: enabled && !hc,
      showStaticRim: showStaticRim,
      staticRimTopColor: rimTop,
      staticRimBottomColor: rimBottom,
      showInnerTopHighlight: showInnerTop,
      innerTopHighlightColor: innerTopColor,
      showLeftSelectionArc: showLeftSelectionArc,
      showLeftSelectionGlow: showLeftSelectionArc,
      outsetShadows: shadows,
      semanticTint: tint,
      child: surface,
    );

    if (!enabled &&
        (tier == OpticalControlTier.primary ||
            tier == OpticalControlTier.destructive)) {
      surface = Opacity(opacity: 0.5, child: surface);
    }

    if (_supportsPressScale) {
      final isPressed =
          (widget.pressed || _localPressed) &&
          enabled &&
          !MediaQuery.disableAnimationsOf(context);
      surface = Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: enabled
            ? (_) {
                if (!_localPressed) setState(() => _localPressed = true);
              }
            : null,
        onPointerUp: (_) {
          if (_localPressed) setState(() => _localPressed = false);
        },
        onPointerCancel: (_) {
          if (_localPressed) setState(() => _localPressed = false);
        },
        child: AnimatedScale(
          scale: isPressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 90),
          curve: _curve,
          child: surface,
        ),
      );
    }

    if (widget.margin != null) {
      surface = Padding(padding: widget.margin!, child: surface);
    }
    return surface;
  }
}

class _OpticalTopAuraPainter extends CustomPainter {
  const _OpticalTopAuraPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rx = math.max(size.width * 0.62, 140.0);
    const ry = 120.0;
    final clear = color.withValues(alpha: 0.0);
    canvas.save();
    canvas.clipRect(rect);
    canvas.translate(size.width * 0.5, -24.0);
    canvas.scale(1.0, ry / rx);
    final auraRect = Rect.fromCircle(center: Offset.zero, radius: rx);
    canvas.drawRect(
      auraRect,
      Paint()
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.5,
          stops: const [0.0, 0.72, 1.0],
          colors: [color, clear, clear],
        ).createShader(auraRect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OpticalTopAuraPainter old) => old.color != color;
}

/// Paints a 1px horizontal optical divider that fades smoothly to transparent
/// at both edges.
class OpticalFadeDivider extends StatelessWidget {
  const OpticalFadeDivider({super.key, this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final lineColor = color ?? style?.cardHeaderDividerColor;
    if (lineColor == null) return const SizedBox.shrink();
    final clear = lineColor.withValues(alpha: 0.0);
    return SizedBox(
      height: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            stops: const [0.0, 0.14, 0.86, 1.0],
            colors: [clear, lineColor, lineColor, clear],
          ),
        ),
      ),
    );
  }
}

/// Shared pointer & eased hover-opacity state exposed by [OpticalSyncScope]
/// so adjacent parts (e.g. a tabbed island card and its active tab) render one
/// continuous cursor-tracked specular rim across their seam.
class OpticalSyncData {
  const OpticalSyncData({required this.globalPointer, required this.opacity});

  final ValueListenable<Offset?> globalPointer;
  final Animation<double> opacity;
}

class _OpticalSyncInherited extends InheritedWidget {
  const _OpticalSyncInherited({required this.data, required super.child});

  final OpticalSyncData data;

  @override
  bool updateShouldNotify(_OpticalSyncInherited old) => old.data != data;
}

/// Coordinates a shared cursor-tracked specular glow across its descendants
/// (such as [IslandTabbedCard]'s active [IslandTab] and [Island] body).
/// Consumes 0 fps when idle.
class OpticalSyncScope extends StatefulWidget {
  const OpticalSyncScope({super.key, required this.child});

  final Widget child;

  static OpticalSyncData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OpticalSyncInherited>()?.data;

  @override
  State<OpticalSyncScope> createState() => _OpticalSyncScopeState();
}

class _OpticalSyncScopeState extends State<OpticalSyncScope>
    with SingleTickerProviderStateMixin {
  static const _fadeDuration = Duration(milliseconds: 180);
  static const _minMoveSquared = 0.56; // ~0.75 logical px jitter filter

  final ValueNotifier<Offset?> _globalPointer = ValueNotifier<Offset?>(null);
  bool _hovered = false;
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: _fadeDuration,
  )..addStatusListener(_onStatus);
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final OpticalSyncData _data = OpticalSyncData(
    globalPointer: _globalPointer,
    opacity: _opacity,
  );

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_hovered) {
      _globalPointer.value = null;
    }
  }

  void _handlePointer(Offset globalPosition, {required bool enter}) {
    final prev = _globalPointer.value;
    if (!enter &&
        _hovered &&
        prev != null &&
        (globalPosition - prev).distanceSquared < _minMoveSquared) {
      return;
    }
    _hovered = true;
    _globalPointer.value = globalPosition;
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      _fade.value = 1.0;
    } else if (_fade.status != AnimationStatus.forward &&
        _fade.status != AnimationStatus.completed) {
      _fade.forward();
    }
  }

  void _handleExit() {
    _hovered = false;
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      _fade.value = 0.0;
      _globalPointer.value = null;
      return;
    }
    // Reverse even when value == 0.0 if forward() was just triggered on the
    // same frame — prevents fast pointer sweeps from getting stuck at 1.0.
    if (_fade.status == AnimationStatus.forward ||
        _fade.status == AnimationStatus.completed ||
        _fade.value > 0.0) {
      _fade.reverse();
    } else {
      _globalPointer.value = null;
    }
  }

  @override
  void deactivate() {
    _hovered = false;
    _fade.stop();
    _fade.value = 0.0;
    _globalPointer.value = null;
    super.deactivate();
  }

  @override
  void dispose() {
    _fade.removeStatusListener(_onStatus);
    _fade.dispose();
    _globalPointer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ThemeSurfaceStyle.current == null) return widget.child;
    return MouseRegion(
      opaque: false,
      onEnter: (event) => _handlePointer(event.position, enter: true),
      onHover: (event) => _handlePointer(event.position, enter: false),
      onExit: (_) => _handleExit(),
      child: _OpticalSyncInherited(data: _data, child: widget.child),
    );
  }
}

/// Cursor-tracked 1px specular border and optional static hairline / outset
/// shadow / rounded selection arc / elliptical left selection glow overlay for
/// [ThemeSurfaceStyle]-enabled themes.
///
/// Static layers (outset shadow, static rim, selection arc) are separated from
/// the dynamic cursor specular layer, and large [SpecularScale.surface]
/// containers isolate their [child] in a [RepaintBoundary] plus edge-proximity
/// culling so moving the cursor across a card never repaints its contents or
/// child [BackdropFilter]s.
class OpticalHoverRim extends StatefulWidget {
  const OpticalHoverRim({
    super.key,
    required this.child,
    this.scale = SpecularScale.compact,
    this.borderRadius = BorderRadius.zero,
    this.shape = BoxShape.rectangle,
    this.selected = false,
    this.showStaticRim = false,
    this.showTopHighlight = false,
    this.showInnerTopHighlight = false,
    this.showLeftSelectionArc = false,
    this.showLeftSelectionGlow = false,
    this.leftSelectionGlowAlphaScale = 1.0,
    this.innerTopHighlightColor,
    this.staticRimTopColor,
    this.staticRimBottomColor,
    this.outsetShadows,
    this.enabled = true,
    this.syncWithScope = false,
    this.semanticTint,
  });

  final Widget child;
  final SpecularScale scale;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final bool selected;
  final bool showStaticRim;
  final bool showTopHighlight;
  final bool showInnerTopHighlight;
  final bool showLeftSelectionArc;

  /// Paints the exact 64px × 100% elliptical indigo radial glow anchored at the
  /// left center edge behind [child] when [selected] is true.
  final bool showLeftSelectionGlow;

  /// Multiplier applied to [ThemeSurfaceStyle.selectedRadialGlow] (e.g. dimmed
  /// slightly for unfocused list selections).
  final double leftSelectionGlowAlphaScale;
  final Color? innerTopHighlightColor;
  final Color? staticRimTopColor;
  final Color? staticRimBottomColor;

  /// Optional CSS-accurate outset shadows painted strictly outside
  /// [borderRadius] so translucent glass backgrounds stay clean and bright.
  final List<BoxShadow>? outsetShadows;
  final bool enabled;

  /// When true, subscribes to the nearest [OpticalSyncScope] so the rim tracks
  /// a shared cursor position across adjacent surfaces (e.g. active IslandTab +
  /// Island card).
  final bool syncWithScope;

  /// Optional accent tint for small semantic buttons (e.g., primary or stop
  /// buttons) so micro specular hover complements rather than replaces their
  /// original color identity.
  final Color? semanticTint;

  @override
  State<OpticalHoverRim> createState() => _OpticalHoverRimState();
}

class _OpticalHoverRimState extends State<OpticalHoverRim>
    with SingleTickerProviderStateMixin {
  static const _fadeDuration = Duration(milliseconds: 165);
  static const _minMoveSquared = 0.56; // ~0.75 logical px jitter filter

  final ValueNotifier<Offset?> _localPointer = ValueNotifier<Offset?>(null);
  bool _hovered = false;
  bool _lastInSurfaceDeadZone = false;

  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: _fadeDuration,
  )..addStatusListener(_onStatus);
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Listenable _localRepaint = Listenable.merge([
    _localPointer,
    _opacity,
  ]);

  OpticalSyncData? _cachedSync;
  Listenable? _cachedSyncRepaint;

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_hovered) {
      _localPointer.value = null;
      _lastInSurfaceDeadZone = false;
    }
  }

  /// For large [SpecularScale.surface] containers whose specular effect only
  /// illuminates the 1px perimeter (no interior surface wash), pointer motion
  /// deep inside the interior (> radius + margin from all four edges) has zero
  /// visual effect and can skip repainting completely.
  bool _isInSurfaceDeadZone(Offset localPos) {
    if (widget.scale != SpecularScale.surface) return false;
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return false;
    final size = ro.size;
    final radius = (size.shortestSide * 0.48).clamp(165.0, 215.0) + 12.0;
    return localPos.dx > radius &&
        size.width - localPos.dx > radius &&
        localPos.dy > radius &&
        size.height - localPos.dy > radius;
  }

  void _handlePointer(Offset localPosition, {required bool enter}) {
    final inDeadZone = _isInSurfaceDeadZone(localPosition);
    final prev = _localPointer.value;
    if (!enter && _hovered) {
      if (inDeadZone && _lastInSurfaceDeadZone) return;
      if (prev != null &&
          (localPosition - prev).distanceSquared < _minMoveSquared) {
        return;
      }
    }
    _lastInSurfaceDeadZone = inDeadZone;
    _hovered = true;
    _localPointer.value = localPosition;
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      _fade.value = 1.0;
    } else if (_fade.status != AnimationStatus.forward &&
        _fade.status != AnimationStatus.completed) {
      _fade.forward();
    }
  }

  void _handleExit() {
    _hovered = false;
    _lastInSurfaceDeadZone = false;
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      _fade.value = 0.0;
      _localPointer.value = null;
      return;
    }
    // Always reverse if forward() was started (even when value is still 0.0 on
    // the same frame) so quick pointer sweeps never leave stuck hover rims.
    if (_fade.status == AnimationStatus.forward ||
        _fade.status == AnimationStatus.completed ||
        _fade.value > 0.0) {
      _fade.reverse();
    } else {
      _localPointer.value = null;
    }
  }

  Offset? _resolveLocalCursor(OpticalSyncData? sync) {
    if (sync != null) {
      final global = sync.globalPointer.value;
      if (global == null) return null;
      final ro = context.findRenderObject();
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        return ro.globalToLocal(global);
      }
      return null;
    }
    return _localPointer.value;
  }

  Listenable _repaintFor(OpticalSyncData? sync) {
    if (sync == null) return _localRepaint;
    if (!identical(sync, _cachedSync)) {
      _cachedSync = sync;
      _cachedSyncRepaint = Listenable.merge([sync.globalPointer, sync.opacity]);
    }
    return _cachedSyncRepaint!;
  }

  @override
  void didUpdateWidget(OpticalHoverRim oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _hovered = false;
      _lastInSurfaceDeadZone = false;
      _fade.stop();
      _fade.value = 0.0;
      _localPointer.value = null;
    }
  }

  @override
  void deactivate() {
    _hovered = false;
    _lastInSurfaceDeadZone = false;
    _fade.stop();
    _fade.value = 0.0;
    _localPointer.value = null;
    super.deactivate();
  }

  @override
  void dispose() {
    _fade.removeStatusListener(_onStatus);
    _fade.dispose();
    _localPointer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    if (style == null) return widget.child;

    final sync = widget.syncWithScope
        ? OpticalSyncScope.maybeOf(context)
        : null;
    final hasBase =
        (widget.outsetShadows != null && widget.outsetShadows!.isNotEmpty) ||
        (widget.showLeftSelectionGlow && widget.selected);
    final hasStaticForeground =
        widget.showStaticRim ||
        widget.showInnerTopHighlight ||
        widget.showTopHighlight ||
        (widget.showLeftSelectionArc && widget.selected);

    // Isolate heavy subtrees inside large surface cards / composer so dynamic
    // border specular repaints reuse the child's cached layer without
    // repainting chat history, editors, or BackdropFilters.
    Widget content = widget.scale == SpecularScale.surface
        ? RepaintBoundary(child: widget.child)
        : widget.child;

    if (hasBase || hasStaticForeground) {
      content = CustomPaint(
        painter: hasBase
            ? _OpticalBasePainter(
                style: style,
                borderRadius: widget.borderRadius,
                shape: widget.shape,
                outsetShadows: widget.outsetShadows,
                showLeftSelectionGlow:
                    widget.showLeftSelectionGlow && widget.selected,
                leftSelectionGlowAlphaScale: widget.leftSelectionGlowAlphaScale,
              )
            : null,
        foregroundPainter: hasStaticForeground
            ? _OpticalStaticRimPainter(
                style: style,
                borderRadius: widget.borderRadius,
                shape: widget.shape,
                selected: widget.selected,
                showStaticRim: widget.showStaticRim,
                showTopHighlight: widget.showTopHighlight,
                showInnerTopHighlight: widget.showInnerTopHighlight,
                showLeftSelectionArc: widget.showLeftSelectionArc,
                innerTopHighlightColor: widget.innerTopHighlightColor,
                staticRimTopColor: widget.staticRimTopColor,
                staticRimBottomColor: widget.staticRimBottomColor,
              )
            : null,
        child: content,
      );
      if (widget.scale == SpecularScale.surface) {
        content = RepaintBoundary(child: content);
      }
    }

    if (!widget.enabled && sync == null) return content;

    final dynamicPainted = CustomPaint(
      foregroundPainter: _OpticalDynamicSpecularPainter(
        style: style,
        repaintListenable: _repaintFor(sync),
        resolveCursor: () => _resolveLocalCursor(sync),
        resolveOpacity: () =>
            sync != null ? sync.opacity.value : _opacity.value,
        scale: widget.scale,
        borderRadius: widget.borderRadius,
        shape: widget.shape,
        selected: widget.selected,
        semanticTint: widget.semanticTint,
      ),
      child: content,
    );

    if (sync != null) return dynamicPainted;

    return MouseRegion(
      opaque: false,
      onEnter: (event) => _handlePointer(event.localPosition, enter: true),
      onHover: (event) => _handlePointer(event.localPosition, enter: false),
      onExit: (_) => _handleExit(),
      child: dynamicPainted,
    );
  }
}

/// Static background layer: CSS-accurate outset shadows + optional 64px × 100%
/// elliptical indigo left selection glow. Never repaints during pointer motion.
class _OpticalBasePainter extends CustomPainter {
  const _OpticalBasePainter({
    required this.style,
    required this.borderRadius,
    required this.shape,
    required this.outsetShadows,
    required this.showLeftSelectionGlow,
    required this.leftSelectionGlowAlphaScale,
  });

  final ThemeSurfaceStyle style;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final List<BoxShadow>? outsetShadows;
  final bool showLeftSelectionGlow;
  final double leftSelectionGlowAlphaScale;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final shadows = outsetShadows;
    if (shadows != null && shadows.isNotEmpty) {
      paintOpticalOutsetShadows(
        canvas,
        size,
        borderRadius: borderRadius,
        shadows: shadows,
        shape: shape,
      );
    }

    if (showLeftSelectionGlow && leftSelectionGlowAlphaScale > 0) {
      final rect = Offset.zero & size;
      final clip = borderRadius.toRRect(rect);
      const rx = 64.0;
      final ry = math.max(size.height, 16.0);
      final center = Offset(0, size.height / 2);

      canvas.save();
      canvas.clipRRect(clip);
      canvas.translate(center.dx, center.dy);
      canvas.scale(1.0, ry / rx);
      final shaderRect = Rect.fromCircle(center: Offset.zero, radius: rx);
      final glowColor = style.selectedRadialGlow.withValues(
        alpha: (style.selectedRadialGlow.a * leftSelectionGlowAlphaScale).clamp(
          0.0,
          1.0,
        ),
      );
      final clearSameHue = glowColor.withValues(alpha: 0.0);
      canvas.drawRect(
        shaderRect,
        Paint()
          ..shader = RadialGradient(
            center: Alignment.center,
            radius: 0.5,
            stops: const [0.0, 0.55, 1.0],
            colors: [
              glowColor,
              glowColor.withValues(alpha: glowColor.a * 0.30),
              clearSameHue,
            ],
          ).createShader(shaderRect),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_OpticalBasePainter old) =>
      old.style != style ||
      old.borderRadius != borderRadius ||
      old.shape != shape ||
      old.outsetShadows != outsetShadows ||
      old.showLeftSelectionGlow != showLeftSelectionGlow ||
      old.leftSelectionGlowAlphaScale != leftSelectionGlowAlphaScale;
}

/// Static foreground layer: hairline rim, subtle top bezel highlight, card top
/// specular filament, and continuous left corner-wrapping selection arc.
/// Zero repaints during pointer motion.
class _OpticalStaticRimPainter extends CustomPainter {
  const _OpticalStaticRimPainter({
    required this.style,
    required this.borderRadius,
    required this.shape,
    required this.selected,
    required this.showStaticRim,
    required this.showTopHighlight,
    required this.showInnerTopHighlight,
    required this.showLeftSelectionArc,
    required this.innerTopHighlightColor,
    required this.staticRimTopColor,
    required this.staticRimBottomColor,
  });

  final ThemeSurfaceStyle style;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final bool selected;
  final bool showStaticRim;
  final bool showTopHighlight;
  final bool showInnerTopHighlight;
  final bool showLeftSelectionArc;
  final Color? innerTopHighlightColor;
  final Color? staticRimTopColor;
  final Color? staticRimBottomColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final isCircle = shape == BoxShape.circle;

    RRect rrectFor(double stroke) {
      final inset = stroke / 2;
      if (isCircle) {
        final d = math.min(size.width, size.height);
        final circleRect = Rect.fromCenter(
          center: rect.center,
          width: math.max(0, d - stroke),
          height: math.max(0, d - stroke),
        );
        return RRect.fromRectAndRadius(circleRect, Radius.circular(d / 2));
      }
      return borderRadius.toRRect(rect).deflate(inset);
    }

    // 1. Static vertical-fading 1px hairline rim.
    if (showStaticRim) {
      final rrect = rrectFor(1.0);
      final top = staticRimTopColor ?? style.rimTopColor;
      final bottom = staticRimBottomColor ?? style.rimBottomColor;
      final hasCustomStops =
          staticRimTopColor != null || staticRimBottomColor != null;
      final rimPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: hasCustomStops ? const [0.0, 1.0] : const [0.0, 0.38, 1.0],
          colors: hasCustomStops
              ? [top, bottom]
              : [top, style.rimMidColor, bottom],
        ).createShader(rect);
      canvas.drawRRect(rrect, rimPaint);
    }

    // 1b. Subtle 1px inner top bezel highlight (inset 0 1px 0).
    if (showInnerTopHighlight && !isCircle && size.width > 12) {
      final leftInset = math.max(borderRadius.topLeft.x * 0.7, 3.0);
      final rightInset = math.max(borderRadius.topRight.x * 0.7, 3.0);
      if (size.width - leftInset - rightInset > 4) {
        final innerColor =
            innerTopHighlightColor ?? style.innerTopHighlightColor;
        canvas.drawLine(
          Offset(leftInset, 1.25),
          Offset(size.width - rightInset, 1.25),
          Paint()
            ..color = innerColor
            ..strokeWidth = 1.0,
        );
      }
    }

    // 2. Soft elongated top-edge specular filament on primary island cards.
    if (showTopHighlight && !isCircle && size.width > 48) {
      final leftInset = math.max(borderRadius.topLeft.x, size.width * 0.05);
      final rightInset = math.max(borderRadius.topRight.x, size.width * 0.05);
      final span = size.width - leftInset - rightInset;
      if (span > 16) {
        final lineRect = Rect.fromLTWH(leftInset, 0.5, span, 1.0);
        final clearFlank = style.topHighlightFlankColor.withValues(alpha: 0.0);
        final topPaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..shader = LinearGradient(
            stops: const [0.0, 0.24, 0.50, 0.76, 1.0],
            colors: [
              clearFlank,
              style.topHighlightFlankColor,
              style.topHighlightColor,
              style.topHighlightFlankColor,
              clearFlank,
            ],
          ).createShader(lineRect);
        canvas.drawLine(
          Offset(leftInset, 0.5),
          Offset(size.width - rightInset, 0.5),
          topPaint,
        );
      }
    }

    // 3. Continuous rounded left-edge selection arc + receding indigo outline.
    if (showLeftSelectionArc && selected && !isCircle) {
      final outlineRRect = rrectFor(1.0);
      final outlinePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [style.selectedOutlineTop, style.selectedOutlineBottom],
        ).createShader(rect);
      canvas.drawRRect(outlineRRect, outlinePaint);

      final arcRRect = rrectFor(1.6);
      const rx = 28.0;
      final ry = math.max(size.height * 0.92, 18.0);
      final arcCenter = Offset(0, size.height / 2);
      final scaleY = ry / rx;
      final shaderMatrix = Matrix4.identity()
        ..translateByDouble(arcCenter.dx, arcCenter.dy, 0.0, 1.0)
        ..scaleByDouble(1.0, scaleY, 1.0, 1.0)
        ..translateByDouble(-arcCenter.dx, -arcCenter.dy, 0.0, 1.0);
      final arcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.5,
          stops: const [0.0, 0.28, 0.62, 0.86, 1.0],
          colors: [
            style.selectedArcCore,
            style.selectedArcMid,
            style.selectedArcOuter,
            style.selectedArcEdge,
            const Color(0x00808FFF),
          ],
          transform: _MatrixGradientTransform(shaderMatrix),
        ).createShader(Rect.fromCircle(center: arcCenter, radius: rx));
      canvas.drawRRect(arcRRect, arcPaint);
    }
  }

  @override
  bool shouldRepaint(_OpticalStaticRimPainter old) =>
      old.style != style ||
      old.borderRadius != borderRadius ||
      old.shape != shape ||
      old.selected != selected ||
      old.showStaticRim != showStaticRim ||
      old.showTopHighlight != showTopHighlight ||
      old.showInnerTopHighlight != showInnerTopHighlight ||
      old.showLeftSelectionArc != showLeftSelectionArc ||
      old.innerTopHighlightColor != innerTopHighlightColor ||
      old.staticRimTopColor != staticRimTopColor ||
      old.staticRimBottomColor != staticRimBottomColor;
}

/// Dynamic foreground layer: paints only the cursor-tracked specular rim and
/// subtle surface sheen while hovered or fading out. Completely idle at rest.
class _OpticalDynamicSpecularPainter extends CustomPainter {
  _OpticalDynamicSpecularPainter({
    required this.style,
    required Listenable repaintListenable,
    required this.resolveCursor,
    required this.resolveOpacity,
    required this.scale,
    required this.borderRadius,
    required this.shape,
    required this.selected,
    required this.semanticTint,
  }) : super(repaint: repaintListenable);

  final ThemeSurfaceStyle style;
  final Offset? Function() resolveCursor;
  final double Function() resolveOpacity;
  final SpecularScale scale;
  final BorderRadius borderRadius;
  final BoxShape shape;
  final bool selected;
  final Color? semanticTint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final opacity = resolveOpacity();
    if (opacity <= 0.001) return;
    final cursor = resolveCursor();
    if (cursor == null) return;

    final metrics = SpecularMetrics.resolve(scale, size, selected: selected);
    // Early-out for large surface cards when the cursor is beyond the specular
    // radius of all four perimeter edges (zero visible pixels to draw).
    if (scale == SpecularScale.surface && metrics.surfaceGlowAlpha <= 0) {
      final reach = metrics.radius + 4.0;
      if (cursor.dx > reach &&
          size.width - cursor.dx > reach &&
          cursor.dy > reach &&
          size.height - cursor.dy > reach) {
        return;
      }
      if (cursor.dx < -reach ||
          cursor.dx > size.width + reach ||
          cursor.dy < -reach ||
          cursor.dy > size.height + reach) {
        return;
      }
    }

    final rect = Offset.zero & size;
    final isCircle = shape == BoxShape.circle;

    RRect rrectFor(double stroke) {
      final inset = stroke / 2;
      if (isCircle) {
        final d = math.min(size.width, size.height);
        final circleRect = Rect.fromCenter(
          center: rect.center,
          width: math.max(0, d - stroke),
          height: math.max(0, d - stroke),
        );
        return RRect.fromRectAndRadius(circleRect, Radius.circular(d / 2));
      }
      return borderRadius.toRRect(rect).deflate(inset);
    }

    final peakBase = semanticTint != null
        ? Color.lerp(style.specularPeakColor, semanticTint, 0.35)!
        : style.specularPeakColor;
    final midBase = semanticTint ?? style.specularMidColor;
    final clearMid = midBase.withValues(alpha: 0.0);

    // Gentle clipped inner surface wash for compact & micro items.
    if (metrics.surfaceGlowAlpha > 0) {
      final clipRRect = rrectFor(0);
      final washTint = semanticTint ?? style.surfaceGlowColor;
      canvas.save();
      canvas.clipRRect(clipRRect);
      final washRadius =
          metrics.radius * (scale == SpecularScale.micro ? 1.1 : 1.05);
      final washPaint = Paint()
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.5,
          stops: const [0.0, 0.56, 1.0],
          colors: [
            washTint.withValues(alpha: metrics.surfaceGlowAlpha * opacity),
            Color.fromRGBO(255, 255, 255, 0.022 * opacity),
            washTint.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: cursor, radius: washRadius));
      canvas.drawRect(rect, washPaint);
      canvas.restore();
    }

    final borderRRect = rrectFor(metrics.strokeWidth);

    // Optional subtle vertical glass rim for unselected compact rows/buttons.
    if (metrics.restRimAlpha > 0) {
      final restPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = metrics.strokeWidth
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFFFFFFFF)
                .withValues(alpha: metrics.restRimAlpha * opacity),
            const Color(0xFFFFFFFF)
                .withValues(alpha: metrics.restRimAlpha * 0.35 * opacity),
          ],
        ).createShader(rect);
      canvas.drawRRect(borderRRect, restPaint);
    }

    // Directional cursor-tracked refraction along the 1px rim (same-hue
    // transparent fade for silky falloff).
    final rimGlowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = metrics.strokeWidth
      ..shader = RadialGradient(
        center: Alignment.center,
        radius: 0.5,
        stops: const [0.0, 0.42, 0.74, 1.0],
        colors: [
          peakBase.withValues(alpha: metrics.peakAlpha * opacity),
          midBase.withValues(alpha: metrics.midAlpha * opacity),
          clearMid,
          clearMid,
        ],
      ).createShader(Rect.fromCircle(center: cursor, radius: metrics.radius));
    canvas.drawRRect(borderRRect, rimGlowPaint);
  }

  @override
  bool shouldRepaint(_OpticalDynamicSpecularPainter old) =>
      old.style != style ||
      old.scale != scale ||
      old.borderRadius != borderRadius ||
      old.shape != shape ||
      old.selected != selected ||
      old.semanticTint != semanticTint;
}

class _MatrixGradientTransform extends GradientTransform {
  const _MatrixGradientTransform(this.matrix);

  final Matrix4 matrix;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) => matrix;
}

/// 135-degree silky smooth running light beam (core filament + soft blurred
/// halo) along the 1px border of the chat composer while an agent is actively
/// running.
///
/// Maps true arc-length color stops onto a normalized GPU [ui.Gradient.sweep]
/// so the beam orbits at uniform perimeter velocity with pixel-smooth
/// hardware interpolation (zero segment steps, zero overlap seams, and only 2
/// `drawRRect` calls per frame). Isolates [child] inside a [RepaintBoundary]
/// so running ticks never repaint the editor or composer [BackdropFilter].
class OpticalRunningBorder extends StatefulWidget {
  const OpticalRunningBorder({
    super.key,
    required this.running,
    required this.focused,
    required this.borderRadius,
    required this.child,
  });

  final bool running;
  final bool focused;
  final BorderRadius borderRadius;
  final Widget child;

  /// One full sweep around the composer perimeter (3.8s calm orbit).
  static const period = Duration(milliseconds: 3800);

  @override
  State<OpticalRunningBorder> createState() => _OpticalRunningBorderState();
}

class _OpticalRunningBorderState extends State<OpticalRunningBorder> {
  final StepLoop _loop = StepLoop(OpticalRunningBorder.period);
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncLoop();
  }

  @override
  void didUpdateWidget(OpticalRunningBorder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      _syncLoop();
    }
  }

  void _syncLoop() {
    _still = MediaQuery.disableAnimationsOf(context);
    final active = widget.running && ThemeSurfaceStyle.current != null;
    if (active) {
      if (!_loop.isGoing) {
        _loop.start(context);
      } else {
        _loop.keepTo(context);
      }
    } else if (_loop.isGoing) {
      _loop.stop();
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    _syncLoop();
    if (style == null) return widget.child;
    return RepaintBoundary(
      child: CustomPaint(
        foregroundPainter: _RunningBorderPainter(
          style: style,
          loop: _loop,
          running: widget.running,
          focused: widget.focused,
          still: _still,
          borderRadius: widget.borderRadius,
        ),
        child: RepaintBoundary(child: widget.child),
      ),
    );
  }
}

class _RunningBorderPainter extends CustomPainter {
  _RunningBorderPainter({
    required this.style,
    required this.loop,
    required this.running,
    required this.focused,
    required this.still,
    required this.borderRadius,
  }) : super(repaint: running && !still ? loop : null);

  final ThemeSurfaceStyle style;
  final StepLoop loop;
  final bool running;
  final bool focused;
  final bool still;
  final BorderRadius borderRadius;

  static const _beamFraction = 0.375; // 135 / 360 of perimeter
  static const _haloFraction = 0.32;
  static const _twoPi = math.pi * 2.0;

  // Normalized arc-length stop positions matching the v10 135° beam profile.
  static const _beamArcFractions = <double>[
    0.0,
    0.22,
    0.48,
    0.72,
    0.85,
    0.94,
    0.985,
    1.0,
  ];
  static const _haloArcFractions = <double>[0.0, 0.45, 0.78, 0.92, 1.0];

  Size? _cachedSize;
  BorderRadius? _cachedRadius;
  ui.PathMetric? _cachedMetric;

  ui.PathMetric? _metricFor(Size size, RRect rrect) {
    if (_cachedSize == size &&
        _cachedRadius == borderRadius &&
        _cachedMetric != null) {
      return _cachedMetric;
    }
    final path = Path()..addRRect(rrect);
    final iter = path.computeMetrics().iterator;
    _cachedSize = size;
    _cachedRadius = borderRadius;
    _cachedMetric = iter.moveNext() ? iter.current : null;
    return _cachedMetric;
  }

  /// Polar angle of perimeter arc offset [s] in aspect-normalized square space
  /// (strictly monotonic clockwise in Flutter's Y-down coordinates).
  double _normalizedAngleAt(
    ui.PathMetric metric,
    double total,
    double s,
    double cx,
    double cy,
    double aspectY,
  ) {
    final pos =
        metric.getTangentForOffset(s % total)?.position ?? Offset(cx, 0);
    return math.atan2((pos.dy - cy) * aspectY, pos.dx - cx);
  }

  /// Builds a hardware-interpolated sweep shader whose color stops are placed
  /// at exact perimeter arc-length offsets [arcFractions].
  ui.Shader _buildArcSweepShader({
    required Size size,
    required ui.PathMetric metric,
    required double total,
    required double tailOffset,
    required double spanLength,
    required List<double> arcFractions,
    required List<Color> arcColors,
  }) {
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final aspectY = size.width / size.height;

    final tailAngle = _normalizedAngleAt(
      metric,
      total,
      tailOffset,
      cx,
      cy,
      aspectY,
    );

    final stops = List<double>.filled(arcFractions.length + 1, 1.0);
    final colors = List<Color>.filled(arcColors.length + 1, arcColors.last);

    var prevStop = 0.0;
    stops[0] = 0.0;
    colors[0] = arcColors[0];
    for (var i = 1; i < arcFractions.length; i++) {
      final angle = _normalizedAngleAt(
        metric,
        total,
        tailOffset + spanLength * arcFractions[i],
        cx,
        cy,
        aspectY,
      );
      final delta = (angle - tailAngle) % _twoPi;
      final normalized = (delta / _twoPi).clamp(prevStop, 0.999);
      stops[i] = normalized;
      colors[i] = arcColors[i];
      prevStop = normalized;
    }
    stops[arcFractions.length] = 1.0;
    colors[arcColors.length] = arcColors.last;

    // Local matrix M = T(cx, cy) * S(1, H/W) * R(tailAngle) so Skia maps
    // P_shader = R(-tailAngle) * S(1, W/H) * T(-cx, -cy) * P_canvas.
    final matrix = Matrix4.identity()
      ..translateByDouble(cx, cy, 0.0, 1.0)
      ..scaleByDouble(1.0, size.height / size.width, 1.0, 1.0)
      ..rotateZ(tailAngle);

    return ui.Gradient.sweep(
      Offset.zero,
      colors,
      stops,
      TileMode.clamp,
      0.0,
      _twoPi,
      matrix.storage,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect).deflate(0.6);

    if (running) {
      // Static calm accent hairline when animations are disabled.
      if (still) {
        final staticPaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              style.focusedRingTopColor.withValues(alpha: 0.42),
              style.focusedRingBottomColor.withValues(alpha: 0.18),
            ],
          ).createShader(rect);
        canvas.drawRRect(rrect, staticPaint);
        return;
      }

      // Faint glass base track so the remaining perimeter never disappears.
      final basePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [style.composerRimTop, style.composerRimBottom],
        ).createShader(rect);
      canvas.drawRRect(rrect, basePaint);

      final metric = _metricFor(size, rrect);
      if (metric == null || metric.length <= 0) return;
      final total = metric.length;
      final headPos = loop.value * total;
      const clearIndigo = Color(0x00808FFF);

      // 1. Continuous soft blurred ambient halo (.composer-beam-halo): 1 draw.
      final haloLen = total * _haloFraction;
      final haloTail = (headPos - haloLen) % total;
      final haloPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.8)
        ..shader = _buildArcSweepShader(
          size: size,
          metric: metric,
          total: total,
          tailOffset: haloTail,
          spanLength: haloLen,
          arcFractions: _haloArcFractions,
          arcColors: [
            clearIndigo,
            style.runningBeamHaloTail.withValues(alpha: 0.14),
            style.runningBeamHaloTail,
            style.runningBeamHaloMid,
            clearIndigo,
          ],
        );
      canvas.drawRRect(rrect, haloPaint);

      // 2. Silky continuous 1.3px 135° core filament (.composer-beam): 1 draw.
      final beamLen = total * _beamFraction;
      final beamTail = (headPos - beamLen) % total;
      final beamPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..shader = _buildArcSweepShader(
          size: size,
          metric: metric,
          total: total,
          tailOffset: beamTail,
          spanLength: beamLen,
          arcFractions: _beamArcFractions,
          arcColors: [
            clearIndigo,
            style.runningBeamTail.withValues(alpha: 0.11),
            style.runningBeamTail,
            style.runningBeamMid,
            style.runningBeamCore,
            style.runningBeamMid.withValues(alpha: 0.56),
            style.runningBeamTail.withValues(alpha: 0.14),
            clearIndigo,
          ],
        );
      canvas.drawRRect(rrect, beamPaint);
      return;
    }

    if (focused) {
      final focusPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [style.focusedRingTopColor, style.focusedRingBottomColor],
        ).createShader(rect);
      canvas.drawRRect(rrect, focusPaint);
    }
  }

  @override
  bool shouldRepaint(_RunningBorderPainter old) =>
      old.style != style ||
      old.running != running ||
      old.focused != focused ||
      old.still != still ||
      old.borderRadius != borderRadius;
}
