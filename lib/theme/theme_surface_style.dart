import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'workbench_theme.dart';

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
        peakAlpha: selected ? 0.28 : 0.24,
        midAlpha: selected ? 0.14 : 0.11,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: 0.045,
      ),
      SpecularScale.compact => SpecularMetrics(
        radius: (l * 0.56).clamp(84.0, 148.0),
        strokeWidth: 1.0,
        peakAlpha: selected ? 0.52 : 0.38,
        midAlpha: selected ? 0.28 : 0.22,
        restRimAlpha: selected ? 0.0 : 0.09,
        surfaceGlowAlpha: selected ? 0.088 : 0.075,
      ),
      SpecularScale.surface => SpecularMetrics(
        radius: (s * 0.48).clamp(165.0, 215.0),
        strokeWidth: 1.0,
        peakAlpha: 0.40,
        midAlpha: 0.24,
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
  static const _w12 = Color(0x12FFFFFF);
  static const _w14 = Color(0x14FFFFFF);

  final String themeId = ThemeSettingDefaults.colorThemeObsidianIndigo;

  // Rim, specular, and card surfaces.
  final rimColors = const [
    Color(0x18FFFFFF),
    Color(0x0BFFFFFF),
    Color(0x05FFFFFF),
  ];
  final topHighlightColor = const Color(0x26E1E6FF);
  final topHighlightFlankColor = const Color(0x1C808FFF);
  final innerTopHighlightColor = _w12;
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
  final cardTopAuraColor = const Color(0x1E808FFF);
  final cardHeaderDividerColor = const Color(0x0DFFFFFF);
  Color get rimTopColor => rimColors[0];
  Color get specularMidColor => _indigo;
  Color get cardSurfaceTop => cardSurfaceColors[0];
  Color get cardSurfaceMid => cardSurfaceColors[1];
  Color get cardFrostedTop => cardFrostedColors[0];
  Color get cardFrostedBottom => cardFrostedColors[2];

  // Tabs, composer, popovers, and bubbles.
  final tabTopGlowCore = const Color(0x6BD7DEFF);
  final tabTopGlowFlank = const Color(0x36808FFF);
  final tabActiveRimTop = const Color(0x1FFFFFFF);
  final tabActiveRimBottom = _w12;
  final composerSurfaceTop = const Color(0xFF1B1F2A);
  final composerSurfaceBottom = const Color(0xFF151822);
  final composerFrostedTop = const Color(0xB8191F2E);
  final composerFrostedBottom = const Color(0xC7121521);
  final composerRimTop = const Color(0x1EFFFFFF);
  final composerRimBottom = const Color(0x0AFFFFFF);
  final composerFocusedInnerHighlight = const Color(0x17FFFFFF);
  final focusedRingTopColor = const Color(0x59A7B2FF);
  final focusedRingBottomColor = const Color(0x26808FFF);
  final BoxShadow focusedGlowShadow = _sh(0x3D808FFF, 24, -6);
  final BoxShadow runningBeamHaloShadow = _sh(0x2B808FFF, 24, -8);
  final popoverSurfaceTop = const Color(0xD9181C28);
  final popoverSurfaceBottom = const Color(0xE611141E);
  final bubbleSurfaceTop = const Color(0xEB1C212E);
  final bubbleSurfaceBottom = const Color(0xF0161A25);
  final bubbleRimTop = const Color(0x1AFFFFFF);
  final bubbleRimBottom = const Color(0x09FFFFFF);

  // Interactive controls, selection, and accents.
  final glassButtonTop = _w14;
  final glassButtonBottom = const Color(0x0CFFFFFF);
  final glassButtonHoverTop = const Color(0x1CFFFFFF);
  final glassButtonHoverBottom = const Color(0x11FFFFFF);
  final iconButtonHoverTop = _w14;
  final iconButtonHoverBottom = const Color(0x0BFFFFFF);
  final activeTabTop = const Color(0x16FFFFFF);
  final activeTabBottom = const Color(0x0EFFFFFF);
  final rowHoverTop = _w12;
  final rowHoverBottom = const Color(0x09FFFFFF);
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
  final sendButtonTop = const Color(0xFF6E7AE2);
  final sendButtonBottom = const Color(0xFF5E6AD2);
  final sendButtonInnerHighlight = const Color(0x38FFFFFF);
  final List<BoxShadow> sendButtonShadows = List.unmodifiable([
    _sh(0x3D000000, 2, 0, 1),
    _sh(0x6B808FFF, 10, -2, 3),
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
  // Top obsidian scrim over the full-bleed backdrop: anchors the header in
  // deep `titleBar.activeBackground` (#06070A) so the conversation island card
  // pops below it, then cosine-eases to transparent with zero seam.
  double get backdropTopScrimHeight => 120.0;
  List<Color> get backdropTopScrimColors => const [
    Color(0xFF06070A),
    Color(0xF106070A),
    Color(0xDA06070A),
    Color(0xA706070A),
    Color(0x6C06070A),
    Color(0x2E06070A),
    Color(0x0906070A),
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

  // Elevation shadows.
  final List<BoxShadow> elev1Shadows = List.unmodifiable([
    _sh(0x80000000, 1, 0, 1),
    _sh(0x7A000000, 9, -2, 3),
  ]);
  final List<BoxShadow> elev2Shadows = List.unmodifiable([
    _sh(0x94000000, 2, 0, 1),
    _sh(0x99000000, 20, -4, 8),
    _sh(0xB300020A, 38, -10, 18),
  ]);
  final List<BoxShadow> elev3Shadows = List.unmodifiable([
    _sh(0x6B000000, 0, 1),
    _sh(0x8F000000, 4, 0, 2),
    _sh(0x94000000, 26, -6, 10),
    _sh(0xC201030C, 52, -12, 24),
  ]);

  static final obsidianIndigo = ThemeSurfaceStyle._();
  static const shimmerSweepDuration = Duration(milliseconds: 2400);

  LinearGradient shimmerGradient(
    Duration elapsed, {
    required Color base,
    required bool still,
  }) {
    if (still) return LinearGradient(colors: [base, base]);
    final p = shimmerSweepDuration.inMicroseconds;
    final k = -0.35 + ((elapsed.inMicroseconds % p) / p) * 1.90;
    return LinearGradient(
      colors: [base, _indigo, _indigo, shimmerPeakColor, base],
      stops: [k - 0.55, k - 0.24, k - 0.13, k, k + 0.36],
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
