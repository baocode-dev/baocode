import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'workbench_theme.dart';

/// Size tier for cursor-tracked specular hover highlights.
///
/// Small controls need a proportionally tighter glow radius and lower edge
/// intensity so the highlight preserves their silhouette and icon detail
/// instead of flooding the entire perimeter.
enum SpecularScale {
  /// Compact icon buttons and circular action buttons (shortest side <= ~34px).
  micro,

  /// List rows, navigation rows, tabs, and compact pill buttons.
  compact,

  /// Large island cards, side panels, and floating input containers.
  surface,
}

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

  final double radius;
  final double strokeWidth;
  final double peakAlpha;
  final double midAlpha;
  final double restRimAlpha;
  final double surfaceGlowAlpha;

  /// Computes size-adaptive optical highlight metrics.
  factory SpecularMetrics.resolve(
    SpecularScale scale,
    Size size, {
    required bool selected,
  }) {
    final shortest = math.max(1.0, size.shortestSide);
    final longest = math.max(1.0, size.longestSide);
    return switch (scale) {
      SpecularScale.micro => SpecularMetrics(
        radius: (shortest * 0.78).clamp(12.0, 22.0),
        strokeWidth: 0.85,
        peakAlpha: selected ? 0.28 : 0.24,
        midAlpha: selected ? 0.14 : 0.11,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: 0.045,
      ),
      SpecularScale.compact => SpecularMetrics(
        radius: (longest * 0.56).clamp(84.0, 148.0),
        strokeWidth: 1.0,
        peakAlpha: selected ? 0.52 : 0.38,
        midAlpha: selected ? 0.28 : 0.22,
        restRimAlpha: selected ? 0.0 : 0.09,
        surfaceGlowAlpha: selected ? 0.088 : 0.075,
      ),
      SpecularScale.surface => SpecularMetrics(
        radius: (shortest * 0.48).clamp(165.0, 215.0),
        strokeWidth: 1.0,
        peakAlpha: 0.40,
        midAlpha: 0.24,
        restRimAlpha: 0.0,
        surfaceGlowAlpha: 0.0,
      ),
    };
  }
}

/// Optional visual surface specification active only for themes that opt in.
///
/// For all other color themes, [current] returns `null` so shared UI
/// primitives short-circuit with zero extra paint or widget overhead.
@immutable
class ThemeSurfaceStyle {
  const ThemeSurfaceStyle({
    required this.themeId,
    required this.rimTopColor,
    required this.rimMidColor,
    required this.rimBottomColor,
    required this.topHighlightColor,
    required this.topHighlightFlankColor,
    required this.innerTopHighlightColor,
    required this.specularPeakColor,
    required this.specularMidColor,
    required this.surfaceGlowColor,
    required this.cardSurfaceTop,
    required this.cardSurfaceMid,
    required this.cardSurfaceBottom,
    required this.cardFrostedTop,
    required this.cardFrostedMid,
    required this.cardFrostedBottom,
    required this.cardTopAuraColor,
    required this.cardHeaderDividerColor,
    required this.tabTopGlowCore,
    required this.tabTopGlowFlank,
    required this.tabActiveRimTop,
    required this.tabActiveRimBottom,
    required this.composerSurfaceTop,
    required this.composerSurfaceBottom,
    required this.composerFrostedTop,
    required this.composerFrostedBottom,
    required this.composerRimTop,
    required this.composerRimBottom,
    required this.composerFocusedInnerHighlight,
    required this.focusedRingTopColor,
    required this.focusedRingBottomColor,
    required this.focusedGlowShadow,
    required this.runningBeamHaloShadow,
    required this.popoverSurfaceTop,
    required this.popoverSurfaceBottom,
    required this.bubbleSurfaceTop,
    required this.bubbleSurfaceBottom,
    required this.bubbleRimTop,
    required this.bubbleRimBottom,
    required this.glassButtonTop,
    required this.glassButtonBottom,
    required this.glassButtonHoverTop,
    required this.glassButtonHoverBottom,
    required this.iconButtonHoverTop,
    required this.iconButtonHoverBottom,
    required this.iconButtonInnerHighlight,
    required this.activeTabTop,
    required this.activeTabBottom,
    required this.rowHoverTop,
    required this.rowHoverBottom,
    required this.selectedArcCore,
    required this.selectedArcMid,
    required this.selectedArcOuter,
    required this.selectedArcEdge,
    required this.selectedRadialGlow,
    required this.selectedFillStart,
    required this.selectedFillEnd,
    required this.selectedOutlineTop,
    required this.selectedOutlineBottom,
    required this.selectedTimeColor,
    required this.sendButtonTop,
    required this.sendButtonBottom,
    required this.sendButtonInnerHighlight,
    required this.sendButtonShadows,
    required this.stopButtonFill,
    required this.stopButtonBorder,
    required this.stopButtonForeground,
    required this.runningBeamCore,
    required this.runningBeamMid,
    required this.runningBeamTail,
    required this.runningBeamHaloMid,
    required this.runningBeamHaloTail,
    required this.sparkCoreColor,
    required this.sparkMidColor,
    required this.sparkOuterColor,
    required this.pixelLoaderColor,
    required this.shimmerAccentColor,
    required this.shimmerPeakColor,
    required this.inlineCodeFillColor,
    required this.inlineCodeBorderColor,
    required this.statusWarnGlowColor,
    required this.ambientPrimary,
    required this.ambientSecondary,
    required this.ambientTertiary,
    required this.elev1Shadows,
    required this.elev2Shadows,
    required this.elev3Shadows,
  });

  final String themeId;

  // Vertical fading hairline rim & soft top filament on cards and containers.
  final Color rimTopColor;
  final Color rimMidColor;
  final Color rimBottomColor;
  final Color topHighlightColor;
  final Color topHighlightFlankColor;
  final Color innerTopHighlightColor;

  // Cursor-tracked specular border & soft surface tint.
  final Color specularPeakColor;
  final Color specularMidColor;
  final Color surfaceGlowColor;

  // Island card & side-panel vertical surface gradient + subtle top aura.
  final Color cardSurfaceTop;
  final Color cardSurfaceMid;
  final Color cardSurfaceBottom;
  final Color cardFrostedTop;
  final Color cardFrostedMid;
  final Color cardFrostedBottom;
  final Color cardTopAuraColor;
  final Color cardHeaderDividerColor;

  // Active IslandTab top specular filament & hairline contour.
  final Color tabTopGlowCore;
  final Color tabTopGlowFlank;
  final Color tabActiveRimTop;
  final Color tabActiveRimBottom;

  // Floating composer surface (matte & frosted), inner highlight, and focus glow.
  final Color composerSurfaceTop;
  final Color composerSurfaceBottom;
  final Color composerFrostedTop;
  final Color composerFrostedBottom;
  final Color composerRimTop;
  final Color composerRimBottom;
  final Color composerFocusedInnerHighlight;
  final Color focusedRingTopColor;
  final Color focusedRingBottomColor;
  final BoxShadow focusedGlowShadow;
  final BoxShadow runningBeamHaloShadow;

  // Frosted popover / menu / floating bar glass surface.
  final Color popoverSurfaceTop;
  final Color popoverSurfaceBottom;

  // User message bubble vertical surface & subtle rim.
  final Color bubbleSurfaceTop;
  final Color bubbleSurfaceBottom;
  final Color bubbleRimTop;
  final Color bubbleRimBottom;

  // Subtle glass surfaces for secondary buttons, micro icon buttons, tabs, and row hover.
  final Color glassButtonTop;
  final Color glassButtonBottom;
  final Color glassButtonHoverTop;
  final Color glassButtonHoverBottom;
  final Color iconButtonHoverTop;
  final Color iconButtonHoverBottom;
  final Color iconButtonInnerHighlight;
  final Color activeTabTop;
  final Color activeTabBottom;
  final Color rowHoverTop;
  final Color rowHoverBottom;

  // Continuous rounded left-edge selection arc & subtle outline on list rows.
  final Color selectedArcCore;
  final Color selectedArcMid;
  final Color selectedArcOuter;
  final Color selectedArcEdge;
  final Color selectedRadialGlow;
  final Color selectedFillStart;
  final Color selectedFillEnd;
  final Color selectedOutlineTop;
  final Color selectedOutlineBottom;
  final Color selectedTimeColor;

  // Primary send button gradient/glow and semantic stop button ring.
  final Color sendButtonTop;
  final Color sendButtonBottom;
  final Color sendButtonInnerHighlight;
  final List<BoxShadow> sendButtonShadows;
  final Color stopButtonFill;
  final Color stopButtonBorder;
  final Color stopButtonForeground;

  // Running composer 135-degree smooth border beam + soft blurred halo.
  final Color runningBeamCore;
  final Color runningBeamMid;
  final Color runningBeamTail;
  final Color runningBeamHaloMid;
  final Color runningBeamHaloTail;

  // 5x5 dot-matrix pulse & 3x3 pixel loader colors.
  final Color sparkCoreColor;
  final Color sparkMidColor;
  final Color sparkOuterColor;
  final Color pixelLoaderColor;

  // Thinking text optical shimmer stops & inline code pill styling.
  final Color shimmerAccentColor;
  final Color shimmerPeakColor;
  final Color inlineCodeFillColor;
  final Color inlineCodeBorderColor;

  // Subtle ambient glow for sidebar awaiting-input indicator.
  final Color statusWarnGlowColor;

  // Three-point static ambient atmospheric wash on the root workbench canvas.
  final Color ambientPrimary;
  final Color ambientSecondary;
  final Color ambientTertiary;

  // 3-tier depth shadows matching small controls, elevated bubbles, and cards.
  final List<BoxShadow> elev1Shadows;
  final List<BoxShadow> elev2Shadows;
  final List<BoxShadow> elev3Shadows;

  /// Backwards-compatible aliases kept for callers and tests.
  Color get focusedRingColor => focusedRingTopColor;
  List<BoxShadow> get cardShadows => elev3Shadows;
  List<BoxShadow> get floatingShadows => elev2Shadows;

  /// Surface specification for the built-in Obsidian Indigo dark theme.
  static const obsidianIndigo = ThemeSurfaceStyle(
    themeId: ThemeSettingDefaults.colorThemeObsidianIndigo,
    rimTopColor: Color(0x18FFFFFF), // 0.095 — delicate single hairline
    rimMidColor: Color(0x0BFFFFFF), // 0.043
    rimBottomColor: Color(0x05FFFFFF), // 0.020
    topHighlightColor: Color(0x26E1E6FF), // 0.15 — gentle top filament
    topHighlightFlankColor: Color(0x1C808FFF), // 0.11
    innerTopHighlightColor: Color(0x12FFFFFF), // 0.07
    specularPeakColor: Color(0xFFF0F4FF),
    specularMidColor: Color(0xFF808FFF),
    surfaceGlowColor: Color(0xFFA7B2FF),
    cardSurfaceTop: Color(0xFF11141C),
    cardSurfaceMid: Color(0xFF0E1015),
    cardSurfaceBottom: Color(0xFF0C0E13),
    cardFrostedTop: Color(0xC2131722), // 0.76 — lets 3-point aurora breathe
    cardFrostedMid: Color(0xCF0E1017), // 0.81
    cardFrostedBottom: Color(0xDB0C0E14), // 0.86
    cardTopAuraColor: Color(0x1E808FFF), // 0.118 — matches frosted top aura
    cardHeaderDividerColor: Color(0x0DFFFFFF), // 0.05
    tabTopGlowCore: Color(0x6BD7DEFF), // 0.42
    tabTopGlowFlank: Color(0x36808FFF), // 0.21
    tabActiveRimTop: Color(0x1FFFFFFF), // 0.12
    tabActiveRimBottom: Color(0x12FFFFFF), // 0.07
    composerSurfaceTop: Color(0xFF1B1F2A),
    composerSurfaceBottom: Color(0xFF151822),
    composerFrostedTop: Color(0xB8191F2E), // ~0.72
    composerFrostedBottom: Color(0xC7121521), // ~0.78
    composerRimTop: Color(0x1EFFFFFF), // 0.118
    composerRimBottom: Color(0x0AFFFFFF), // 0.040
    composerFocusedInnerHighlight: Color(0x17FFFFFF), // 0.09
    focusedRingTopColor: Color(0x59A7B2FF), // 0.35 — refined, non-glaring
    focusedRingBottomColor: Color(0x26808FFF), // 0.15
    focusedGlowShadow: BoxShadow(
      color: Color(0x3D808FFF), // 0.24
      blurRadius: 24,
      spreadRadius: -6,
    ),
    runningBeamHaloShadow: BoxShadow(
      color: Color(0x2B808FFF), // 0.17
      blurRadius: 24,
      spreadRadius: -8,
    ),
    popoverSurfaceTop: Color(0xD9181C28), // ~0.85
    popoverSurfaceBottom: Color(0xE611141E), // ~0.90
    bubbleSurfaceTop: Color(0xEB1C212E), // 0.92
    bubbleSurfaceBottom: Color(0xF0161A25), // 0.94
    bubbleRimTop: Color(0x1AFFFFFF), // 0.10
    bubbleRimBottom: Color(0x09FFFFFF), // 0.035
    glassButtonTop: Color(0x14FFFFFF), // 0.078 — clear obsidian glass chip
    glassButtonBottom: Color(0x0CFFFFFF), // 0.047
    glassButtonHoverTop: Color(0x1CFFFFFF), // 0.110
    glassButtonHoverBottom: Color(0x11FFFFFF), // 0.067
    iconButtonHoverTop: Color(0x14FFFFFF), // 0.078
    iconButtonHoverBottom: Color(0x0BFFFFFF), // 0.043
    iconButtonInnerHighlight: Color(0x12FFFFFF), // 0.070
    activeTabTop: Color(0x16FFFFFF), // 0.086
    activeTabBottom: Color(0x0EFFFFFF), // 0.055
    rowHoverTop: Color(0x12FFFFFF), // 0.070
    rowHoverBottom: Color(0x09FFFFFF), // 0.036
    selectedArcCore: Color(0xF5F4F7FF), // 0.96
    selectedArcMid: Color(0xC7B0BCFF), // 0.78
    selectedArcOuter: Color(0x5C808FFF), // 0.36
    selectedArcEdge: Color(0x12808FFF), // 0.07
    selectedRadialGlow: Color(0x36808FFF), // 0.21 — vivid soft left mist
    selectedFillStart: Color(0x1F808FFF), // 0.12
    selectedFillEnd: Color(0x08FFFFFF), // 0.03
    selectedOutlineTop: Color(0x2BA7B2FF), // 0.17 — recedes behind left arc
    selectedOutlineBottom: Color(0x12808FFF), // 0.07
    selectedTimeColor: Color(0xFF808FFF),
    sendButtonTop: Color(0xFF6E7AE2),
    sendButtonBottom: Color(0xFF5E6AD2),
    sendButtonInnerHighlight: Color(0x38FFFFFF), // 0.22
    sendButtonShadows: [
      BoxShadow(color: Color(0x3D000000), blurRadius: 2, offset: Offset(0, 1)),
      BoxShadow(
        color: Color(0x6B808FFF), // 0.42
        blurRadius: 10,
        spreadRadius: -2,
        offset: Offset(0, 3),
      ),
    ],
    stopButtonFill: Color(0x26F2727D), // 0.15
    stopButtonBorder: Color(0x61F2727D), // 0.38
    stopButtonForeground: Color(0xFFF2727D),
    runningBeamCore: Color(0xD9E8EDFF), // 0.85
    runningBeamMid: Color(0xB3A7B2FF), // 0.70
    runningBeamTail: Color(0x59808FFF), // 0.35
    runningBeamHaloMid: Color(0x7AA7B2FF), // 0.48
    runningBeamHaloTail: Color(0x47808FFF), // 0.28
    sparkCoreColor: Color(0xFFFFFFFF),
    sparkMidColor: Color(0xFFB5BFFF),
    sparkOuterColor: Color(0xFF808FFF),
    pixelLoaderColor: Color(0xFF9AA6FF),
    shimmerAccentColor: Color(0xFF808FFF),
    shimmerPeakColor: Color(0xFFF4F6FA),
    inlineCodeFillColor: Color(0x17808FFF), // 0.09
    inlineCodeBorderColor: Color(0x29808FFF), // 0.16
    statusWarnGlowColor: Color(0x6BF2C063), // 0.42
    ambientPrimary: Color(0x2E5E6AD2), // 0.18 — compensates Skia non-saturate
    ambientSecondary: Color(0x215698E8), // 0.13
    ambientTertiary: Color(0x1A705CD2), // 0.10
    elev1Shadows: [
      BoxShadow(color: Color(0x80000000), blurRadius: 1, offset: Offset(0, 1)),
      BoxShadow(
        color: Color(0x7A000000),
        blurRadius: 9,
        spreadRadius: -2,
        offset: Offset(0, 3),
      ),
    ],
    elev2Shadows: [
      BoxShadow(color: Color(0x94000000), blurRadius: 2, offset: Offset(0, 1)),
      BoxShadow(
        color: Color(0x99000000),
        blurRadius: 20,
        spreadRadius: -4,
        offset: Offset(0, 8),
      ),
      BoxShadow(
        color: Color(0xB300020A),
        blurRadius: 38,
        spreadRadius: -10,
        offset: Offset(0, 18),
      ),
    ],
    elev3Shadows: [
      BoxShadow(color: Color(0x6B000000), spreadRadius: 1),
      BoxShadow(color: Color(0x8F000000), blurRadius: 4, offset: Offset(0, 2)),
      BoxShadow(
        color: Color(0x94000000),
        blurRadius: 26,
        spreadRadius: -6,
        offset: Offset(0, 10),
      ),
      BoxShadow(
        color: Color(0xC201030C),
        blurRadius: 52,
        spreadRadius: -12,
        offset: Offset(0, 24),
      ),
    ],
  );

  /// Duration of one full optical text shimmer sweep across thinking/status copy.
  static const shimmerSweepDuration = Duration(milliseconds: 2400);

  /// Horizontal indigo-to-bright-white optical shimmer gradient shared by
  /// [ShimmerText] and [ActivityRow]. Returns a flat [base] gradient when
  /// [still] is true (reduced motion).
  LinearGradient shimmerGradient(
    Duration elapsed, {
    required Color base,
    required bool still,
  }) {
    if (still) {
      return LinearGradient(colors: [base, base]);
    }
    final period = shimmerSweepDuration.inMicroseconds;
    final progress = (elapsed.inMicroseconds % period) / period;
    // Sweep peak smoothly from left edge entry to full right edge exit so the
    // indigo band and bright specular crest remain visible across the copy.
    final peak = -0.35 + progress * 1.90;
    return LinearGradient(
      colors: [
        base,
        shimmerAccentColor,
        shimmerAccentColor,
        shimmerPeakColor,
        base,
      ],
      stops: [peak - 0.55, peak - 0.24, peak - 0.13, peak, peak + 0.36],
    );
  }

  /// Active surface style for the current workbench theme, or `null` when
  /// the active theme uses standard rendering.
  static ThemeSurfaceStyle? get current {
    final id = WorkbenchThemeService.instance.colorTheme.settingsId;
    return forThemeId(id);
  }

  /// Surface style for [themeId], or `null` for standard themes.
  static ThemeSurfaceStyle? forThemeId(String themeId) =>
      themeId == obsidianIndigo.themeId ? obsidianIndigo : null;
}
