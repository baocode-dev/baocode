// 曜石靛光（Obsidian Indigo）表面样式维护约定与修改风险提示：
// 改动本文件的颜色、边框、阴影或卡片渐变区间前，请先核对以下联动影响并确认改动风险：
// 1. 视觉联动平衡：前景色阶、0.5px 物理像素细边、分组磨砂卡片顶部 72px 定高柔光
//    （`frostedCardGradient`）、悬停微光透明度与两层阴影深度是整体配套调校的；单独修改
//    其中一项可能导致高矮卡片明暗跳变、边框叠粗或暗底对比度退化，请结合真实桌面渲染复核。
// 2. 作用域与退化兼容：保持 `ThemeSurfaceStyle.current == null` 严格短路，确保
//    Bao Dark / Bao Light 与第三方扩展主题不受影响，并保留减弱动态
//    （`MediaQuery.disableAnimations`）和高对比度模式退化。
// 3. 回归验证：任何修改后请运行 `flutter test test/theme/obsidian_indigo_theme_test.dart`
//    并在桌面端复核实际渲染效果。
//
// Maintenance invariants for the Obsidian Indigo surface style:
// Before modifying colors, rims, shadows, or gradient spans here, verify the
// cross-cutting trade-offs below and double-check visual/memory impact:
// 1. Visual balance: foreground contrast, 0.5px physical hairlines, the fixed
//    72px frosted-card top highlight (`frostedCardGradient`), specular alphas,
//    and two-layer shadow tiers are tuned together. Adjusting one token in
//    isolation can cause brightness jumps between short/tall cards, doubled
//    strokes, or contrast regressions—review real desktop captures first.
// 2. Scope & fallback: keep `ThemeSurfaceStyle.current == null` strictly
//    short-circuited so Bao Dark, Bao Light, and extension themes remain
//    unaffected, and preserve `MediaQuery.disableAnimations` and high-contrast
//    fallbacks.
// 3. Verification: run `flutter test test/theme/obsidian_indigo_theme_test.dart`
//    and verify real desktop rendering after any change.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'workbench_theme.dart';

/// Vertical linear gradient whose color transition finishes within a fixed
/// logical height [span] (clamped to the painted box height for short strips),
/// then clamps smoothly to the bottom color so short and tall cards share the
/// exact same body luminance.
@immutable
class _FixedSpanVerticalGradient extends LinearGradient {
  const _FixedSpanVerticalGradient({required super.colors, required this.span})
    : super(begin: Alignment.topCenter, end: Alignment.bottomCenter);

  final double span;

  @override
  ui.Shader createShader(Rect rect, {TextDirection? textDirection}) {
    final endY = math.min(rect.bottom, rect.top + span);
    if (rect.isEmpty || !endY.isFinite || endY <= rect.top) {
      return super.createShader(rect, textDirection: textDirection);
    }
    return ui.Gradient.linear(
      Offset(rect.left, rect.top),
      Offset(rect.left, endY),
      colors,
      stops,
      ui.TileMode.clamp,
    );
  }

  static _FixedSpanVerticalGradient? _lerpFixed(
    _FixedSpanVerticalGradient a,
    _FixedSpanVerticalGradient b,
    double t,
  ) {
    if (a.colors.length != b.colors.length) return null;
    return _FixedSpanVerticalGradient(
      colors: [
        for (var i = 0; i < a.colors.length; i++)
          Color.lerp(a.colors[i], b.colors[i], t)!,
      ],
      span: ui.lerpDouble(a.span, b.span, t) ?? b.span,
    );
  }

  @override
  Gradient? lerpFrom(Gradient? a, double t) => a is _FixedSpanVerticalGradient
      ? _lerpFixed(a, this, t)
      : super.lerpFrom(a, t);

  @override
  Gradient? lerpTo(Gradient? b, double t) => b is _FixedSpanVerticalGradient
      ? _lerpFixed(this, b, t)
      : super.lerpTo(b, t);

  @override
  bool operator ==(Object other) =>
      other is _FixedSpanVerticalGradient &&
      other.span == span &&
      super == other;

  @override
  int get hashCode => Object.hash(super.hashCode, span);
}

/// Size tier for cursor-tracked specular hover highlights.
enum SpecularScale { micro, compact, surface }

/// Resolved specular parameters for a given [SpecularScale], widget [Size],
/// and selection state.
@immutable
class SpecularMetrics {
  const SpecularMetrics({
    required this.radius,
    required this.strokeWidth,
    required this.peakAlpha,
    required this.midAlpha,
    required this.restRimAlpha,
    required this.surfaceGlowAlpha,
  });

  final double radius, strokeWidth, peakAlpha, midAlpha;
  final double restRimAlpha, surfaceGlowAlpha;

  factory SpecularMetrics.resolve(
    SpecularScale scale,
    Size size, {
    required bool selected,
  }) {
    final s = math.max(1.0, size.shortestSide);
    final l = math.max(1.0, size.longestSide);
    return switch (scale) {
      SpecularScale.micro => SpecularMetrics(
        radius: (s * 0.78).clamp(12.0, 22.0),
        strokeWidth: 0.85,
        peakAlpha: selected ? 0.22 : 0.18,
        midAlpha: selected ? 0.11 : 0.09,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: 0.035,
      ),
      SpecularScale.compact => SpecularMetrics(
        radius: (l * 0.56).clamp(84.0, 148.0),
        strokeWidth: 1.0,
        peakAlpha: selected ? 0.28 : 0.25,
        midAlpha: selected ? 0.15 : 0.13,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: selected ? 0.055 : 0.048,
      ),
      SpecularScale.surface => SpecularMetrics(
        radius: (s * 0.54).clamp(185.0, 240.0),
        strokeWidth: 1.0,
        peakAlpha: 0.48,
        midAlpha: 0.27,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: 0.0,
      ),
    };
  }
}

BoxShadow _sh(int c, [double b = 0, double sp = 0, double dy = 0]) => BoxShadow(
  color: Color(c),
  blurRadius: b,
  spreadRadius: sp,
  offset: Offset(0, dy),
);

/// Optional visual surface specification active only for themes that opt in.
///
/// For all other color themes, [current] returns `null` so shared UI
/// primitives short-circuit with zero extra paint or widget overhead.
@immutable
class ThemeSurfaceStyle {
  ThemeSurfaceStyle._();

  static const _indigo = Color(0xFF808FFF);
  static const _w14 = Color(0x14FFFFFF);

  final String themeId = ThemeSettingDefaults.colorThemeObsidianIndigo;

  // Rim, specular, and card surfaces.
  final double rimStrokeWidth = 0.5;
  final double selectedArcStrokeWidth = 1.2;
  double rimStrokeWidthFor(double devicePixelRatio) => rimStrokeWidth < 0.99
      ? (1.0 / (devicePixelRatio > 0 ? devicePixelRatio : 1.0)).clamp(
          rimStrokeWidth,
          1.0,
        )
      : rimStrokeWidth;

  final listFocusOutlineColor = const Color(0x78A7B2FF);
  final subtleStrokeColor = const Color(0x1EFFFFFF);
  final segmentedTrackTop = const Color(0x52080A10);
  final segmentedTrackBottom = const Color(0x660B0E16);
  final segmentedTrackRimTop = const Color(0x1CFFFFFF);
  final segmentedTrackRimBottom = const Color(0x0AFFFFFF);
  final compactPillHoverRimTop = const Color(0x0FA7B2FF);
  final compactPillHoverRimBottom = const Color(0x05808FFF);
  final compactPillSpecularPeakColor = const Color(0xFFC8D0FF);

  /// Focus outline border for list/completion rows: returns `null` for
  /// selected rows on optical non-high-contrast themes (so they keep the
  /// unified gradient hairline without an extra solid ring), switches to a
  /// refined hairline for unfocused-selection keyboard focus, and preserves
  /// [fallback] elsewhere.
  static Border? focusOutlineBorder(
    BuildContext context, {
    required Color fallback,
    required bool selected,
  }) {
    final s = current;
    if (s == null || themeColors.highContrast) {
      return Border.all(color: fallback);
    }
    if (selected) return null;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return Border.all(
      color: s.listFocusOutlineColor,
      width: s.rimStrokeWidthFor(dpr),
    );
  }

  /// Subtle hairline border for secondary tags, code wells, and preview boxes
  /// on optical non-high-contrast themes, preserving [fallback] elsewhere.
  static Border subtleOutlineBorder(
    BuildContext context, {
    required Color fallback,
  }) {
    final s = current;
    if (s == null || themeColors.highContrast) {
      return Border.all(color: fallback);
    }
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return Border.all(
      color: s.subtleStrokeColor,
      width: s.rimStrokeWidthFor(dpr),
    );
  }

  final rimColors = const [
    Color(0x24FFFFFF),
    Color(0x11FFFFFF),
    Color(0x07FFFFFF),
  ];
  final topHighlightColor = const Color(0x3CE1E6FF);
  final topHighlightFlankColor = const Color(0x2B808FFF);
  final innerTopHighlightColor = const Color(0x34E1E6FF);
  final specularPeakColor = const Color(0xFFF0F4FF);
  final surfaceGlowColor = const Color(0xFFA7B2FF);
  final cardSurfaceColors = const [
    Color(0xFF11141C),
    Color(0xFF0E1015),
    Color(0xFF0C0E13),
  ];
  final cardFrostedColors = const [
    Color(0xC2131722),
    Color(0xCF0E1017),
    Color(0xDB0C0E14),
  ];
  final frostedCardTop = const Color(0xC8121622);
  final frostedCardBody = const Color(0xD40F121B);
  final double frostedCardTopSpan = 72.0;
  final cardTopAuraColor = const Color(0x1E808FFF);
  final cardHeaderDividerColor = const Color(0x0DFFFFFF);
  Color get rimTopColor => rimColors[0];
  Color get specularMidColor => _indigo;
  Color get cardSurfaceMid => cardSurfaceColors[1];
  Color get cardFrostedTop => cardFrostedColors[0];
  Color get cardFrostedBottom => cardFrostedColors[2];

  late final LinearGradient _frostedCardRestGradient =
      _FixedSpanVerticalGradient(
        colors: [frostedCardTop, frostedCardBody],
        span: frostedCardTopSpan,
      );
  late final LinearGradient _frostedCardHoverGradient =
      _FixedSpanVerticalGradient(
        colors: [
          Color.alphaBlend(rowHoverTop, frostedCardTop),
          Color.alphaBlend(rowHoverBottom, frostedCardBody),
        ],
        span: frostedCardTopSpan,
      );

  /// Cached fixed-span top-to-body gradient for grouped frosted cards.
  LinearGradient frostedCardGradient({bool hovered = false}) =>
      hovered ? _frostedCardHoverGradient : _frostedCardRestGradient;

  // Tabs, composer, popovers, and bubbles.
  final tabTopGlowCore = const Color(0x6BD7DEFF);
  final tabTopGlowFlank = const Color(0x36808FFF);
  final tabActiveRimTop = const Color(0x30FFFFFF);
  final tabActiveRimBottom = const Color(0x24FFFFFF);
  final composerSurfaceTop = const Color(0xFF1B1F2A);
  final composerSurfaceBottom = const Color(0xFF151822);
  final composerFrostedTop = const Color(0xEB191F2E);
  final composerFrostedBottom = const Color(0xF2121521);
  final composerRimTop = const Color(0x2BFFFFFF);
  final composerRimBottom = const Color(0x10FFFFFF);
  final composerFocusedInnerHighlight = const Color(0x17FFFFFF);
  final focusedRingTopColor = const Color(0x59A7B2FF);
  final focusedRingBottomColor = const Color(0x26808FFF);
  final BoxShadow focusedGlowShadow = _sh(0x3D808FFF, 24, -6);
  final BoxShadow runningBeamHaloShadow = _sh(0x2B808FFF, 24, -8);
  final popoverSurfaceTop = const Color(0xFF181C28);
  final popoverSurfaceBottom = const Color(0xFF11141E);
  final popoverBlurredSurfaceTop = const Color(0xD1181C28);
  final popoverBlurredSurfaceBottom = const Color(0xDB11141E);
  final double popoverBlurSigma = 16.0;
  final bubbleSurfaceTop = const Color(0xEB1C212E);
  final bubbleSurfaceBottom = const Color(0xF0161A25);
  final bubbleRimTop = const Color(0x26FFFFFF);
  final bubbleRimBottom = const Color(0x0EFFFFFF);

  // Interactive controls, selection, and accents.
  final glassButtonTop = _w14;
  final glassButtonBottom = const Color(0x0CFFFFFF);
  final glassButtonHoverTop = const Color(0x1CFFFFFF);
  final glassButtonHoverBottom = const Color(0x11FFFFFF);
  final iconButtonHoverTop = _w14;
  final iconButtonHoverBottom = const Color(0x0BFFFFFF);
  final activeTabTop = const Color(0x16FFFFFF);
  final activeTabBottom = const Color(0x0EFFFFFF);
  final tabHoverTop = const Color(0x0CFFFFFF);
  final tabHoverBottom = const Color(0x06FFFFFF);
  final tabHoverRimTop = const Color(0x18FFFFFF);
  final tabHoverRimBottom = const Color(0x0DFFFFFF);
  final rowHoverTop = const Color(0x0CE0E6FF);
  final rowHoverBottom = const Color(0x06C8D2FF);
  final hoverFillStart = const Color(0x16808FFF);
  final hoverFillEnd = const Color(0x09D8E0FF);
  final hoverRimTop = const Color(0x24A7B2FF);
  final hoverRimBottom = const Color(0x0F808FFF);
  final selectedArcColors = const [
    Color(0xF5F4F7FF),
    Color(0xC7B0BCFF),
    Color(0x5C808FFF),
    Color(0x12808FFF),
    Color(0x00808FFF),
  ];
  final selectedRadialGlow = const Color(0x36808FFF);
  final selectedFillStart = const Color(0x1F808FFF);
  final selectedFillEnd = const Color(0x08FFFFFF);
  final selectedOutlineTop = const Color(0x2BA7B2FF);
  final selectedOutlineBottom = const Color(0x12808FFF);
  final menuSelectedFillStart = const Color(0x1C808FFF);
  final menuSelectedFillEnd = const Color(0x07FFFFFF);
  final menuSelectedRimTop = const Color(0x2DA7B2FF);
  final menuSelectedRimBottom = const Color(0x12808FFF);
  final sendButtonTop = const Color(0xFF6E7AE2);
  final sendButtonBottom = const Color(0xFF5E6AD2);
  final sendButtonInnerHighlight = const Color(0x38FFFFFF);
  final List<BoxShadow> sendButtonShadows = List.unmodifiable([
    _sh(0x38000000, 1.5, 0, 1),
    _sh(0x33808FFF, 4.0, -1, 1.5),
  ]);
  final stopButtonFill = const Color(0x26F2727D);
  final stopButtonBorder = const Color(0x61F2727D);
  final stopButtonForeground = const Color(0xFFF2727D);
  final runningBeamColors = const [
    Color(0x00808FFF),
    Color(0x1C808FFF),
    Color(0x59808FFF),
    Color(0xB3A7B2FF),
    Color(0xD9E8EDFF),
    Color(0x8FA7B2FF),
    Color(0x24808FFF),
    Color(0x00808FFF),
  ];
  final sparkCoreColor = const Color(0xFFFFFFFF);
  final sparkMidColor = const Color(0xFFB5BFFF);
  final pixelLoaderColor = const Color(0xFF9AA6FF);
  final shimmerPeakColor = const Color(0xFFF4F6FA);
  final inlineCodeFillColor = const Color(0x17808FFF);
  final inlineCodeBorderColor = const Color(0x29808FFF);
  final statusWarnGlowColor = const Color(0x6BF2C063);
  final ambientColors = const [
    Color(0x14808FFF),
    Color(0x2E5E6AD2),
    Color(0x215698E8),
    Color(0x1A705CD2),
  ];
  // Light translucent top scrim over the full-bleed backdrop: anchors the
  // title bar with subtle darkening (#3D06070A across 64px) while letting the
  // ambient glow naturally bleed through, easing to transparent with zero seam.
  double get backdropTopScrimHeight => 64.0;
  List<Color> get backdropTopScrimColors => const [
    Color(0x3D06070A),
    Color(0x3906070A),
    Color(0x3206070A),
    Color(0x2706070A),
    Color(0x1906070A),
    Color(0x0B06070A),
    Color(0x0206070A),
    Color(0x0006070A),
  ];
  List<double> get backdropTopScrimStops => const [
    0.00,
    0.15,
    0.25,
    0.40,
    0.55,
    0.72,
    0.88,
    1.00,
  ];
  Color get selectedTimeColor => _indigo;
  Color get sparkOuterColor => _indigo;
  Color get shimmerAccentColor => _indigo;

  // Elevation shadows (tight contact + near ambient stacks by surface role).
  // Inline embedded cards, flat tabs, and secondary glass buttons: 1px seam.
  final List<BoxShadow> elev1Shadows = List.unmodifiable([
    _sh(0x6B000000, 1, 0, 1),
  ]);
  // Compact popups, nested/secondary menus, bubbles, and floating panel cards.
  final List<BoxShadow> elev2Shadows = List.unmodifiable([
    _sh(0x61000000, 2, 0, 1),
    _sh(0x6B00020A, 10, -2, 4),
  ]);
  // Primary workspace island cards.
  final List<BoxShadow> islandShadows = List.unmodifiable([
    _sh(0x73000000, 2, 0, 1),
    _sh(0x7800020A, 14, -3, 6),
  ]);
  // Top-level popovers and primary menus.
  final List<BoxShadow> menuShadows = List.unmodifiable([
    _sh(0x6E000000, 4, 0, 1),
    _sh(0x7A00020A, 16, -3, 8),
  ]);
  // Modal dialogs and full-screen overlays.
  final List<BoxShadow> elev3Shadows = List.unmodifiable([
    _sh(0x78000000, 6, 0, 2),
    _sh(0x8C00020A, 24, -4, 12),
  ]);
  // Floating chat composer idle, focused, and streaming states.
  late final List<BoxShadow> composerIdleShadows = List.unmodifiable([
    _sh(0x6B000000, 2, 0, 1),
    _sh(0x7500020A, 12, -2, 5),
  ]);
  late final List<BoxShadow> composerFocusedShadows = List.unmodifiable([
    focusedGlowShadow,
    _sh(0x73000000, 4, 0, 2),
    _sh(0x8000020A, 16, -3, 8),
  ]);
  late final List<BoxShadow> composerRunningShadows = List.unmodifiable([
    runningBeamHaloShadow,
    _sh(0x6B000000, 2, 0, 1),
    _sh(0x7500020A, 12, -2, 5),
  ]);
  late final List<BoxShadow> _elev2HighlightedShadows = List.unmodifiable([
    focusedGlowShadow,
    ...elev2Shadows,
  ]);
  late final List<BoxShadow> _menuHighlightedShadows = List.unmodifiable([
    focusedGlowShadow,
    ...menuShadows,
  ]);
  late final List<BoxShadow> _elev3HighlightedShadows = List.unmodifiable([
    focusedGlowShadow,
    ...elev3Shadows,
  ]);

  /// Returns a cached [focusedGlowShadow]-prefixed copy for built-in tiers so
  /// highlighted dialog/menu rebuilds avoid per-frame shadow list allocations.
  List<BoxShadow> highlightedShadowsFor(List<BoxShadow> base) {
    if (identical(base, elev3Shadows)) return _elev3HighlightedShadows;
    if (identical(base, menuShadows)) return _menuHighlightedShadows;
    if (identical(base, elev2Shadows)) return _elev2HighlightedShadows;
    return [focusedGlowShadow, ...base];
  }

  static final obsidianIndigo = ThemeSurfaceStyle._();
  static const shimmerSweepDuration = Duration(milliseconds: 2400);
  // Constant stop positions so Skia reuses a single cached 5-stop gradient LUT
  // across frames instead of uploading a new texture every tick; the sweep
  // position moves purely via begin/end Alignment (uniform matrix).
  static const _shimmerStops = [
    0.0,
    0.31 / 0.91,
    0.42 / 0.91,
    0.55 / 0.91,
    1.0,
  ];

  LinearGradient shimmerGradient(
    Duration elapsed, {
    required Color base,
    required bool still,
  }) {
    if (still) return LinearGradient(colors: [base, base]);
    final p = shimmerSweepDuration.inMicroseconds;
    final k = -0.35 + ((elapsed.inMicroseconds % p) / p) * 1.90;
    return LinearGradient(
      begin: Alignment(-1.0 + 2.0 * (k - 0.55), 0.0),
      end: Alignment(-1.0 + 2.0 * (k + 0.36), 0.0),
      colors: [base, _indigo, _indigo, shimmerPeakColor, base],
      stops: _shimmerStops,
    );
  }

  static bool _cacheValid = false, _hookRegistered = false;
  static ThemeSurfaceStyle? _cachedStyle;

  /// Active surface style for the current theme, invalidated on theme switch.
  static ThemeSurfaceStyle? get current {
    if (_cacheValid) return _cachedStyle;
    if (!_hookRegistered) {
      _hookRegistered = true;
      WorkbenchThemeService.registerActiveThemeHook(() => _cacheValid = false);
    }
    _cacheValid = true;
    return _cachedStyle = forThemeId(
      WorkbenchThemeService.instance.colorTheme.settingsId,
    );
  }

  static ThemeSurfaceStyle? forThemeId(String themeId) =>
      themeId == obsidianIndigo.themeId ? obsidianIndigo : null;
}
