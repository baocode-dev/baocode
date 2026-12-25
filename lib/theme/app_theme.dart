import 'package:flutter/material.dart';

import '../chat/marked_message_hue.dart';
import '../ide/terminal/terminal_colors.dart';
import '../platform/app_platform.dart';
import 'code_font.dart';
import 'linux_code_fonts.dart';
import 'theme_surface_style.dart';
import 'window_blur.dart';
import 'workbench_theme.dart' hide ColorScheme;

/// Cached derived color snapshot for a given ([WorkbenchColors],
/// [AppColors.usesSystemMaterial]) pair, eliminating per-frame map lookups,
/// alpha blends, and luminance `pow` calculations on hot widget builds.
final class _AppColorsCache {
  _AppColorsCache(this.colors)
    : background = colors['sideBar.background'],
      code = colors['editor.background'],
      surface = colors['editorWidget.background'],
      surfaceRaised = colors['menu.background'],
      border = colors['panel.border'],
      borderStrong = _firstColor(colors, const [
        'input.border',
        'dropdown.border',
      ]),
      hover = colors['list.hoverBackground'],
      textPrimary = colors['settings.headerForeground'],
      text = colors['foreground'],
      textMuted = colors['descriptionForeground'],
      textFaint = colors['disabledForeground'],
      accent = _resolveAccent(colors),
      added = colors['gitDecoration.addedResourceForeground'],
      addedBackground = _firstColor(colors, const [
        'diffEditor.insertedLineBackground',
        'diffEditor.insertedTextBackground',
      ]),
      removed = colors['gitDecoration.deletedResourceForeground'],
      removedBackground = _firstColor(colors, const [
        'diffEditor.removedLineBackground',
        'diffEditor.removedTextBackground',
      ]),
      caution = colors['editorWarning.foreground'] {
    final sidebarTint = AppPlatform.isWindows11 ? 0.96 : 0.8;
    final conversationTint = AppPlatform.isWindows11 ? 0.98 : 0.9;
    sidebarMaterialSurface = background.withValues(
      alpha: background.a * sidebarTint,
    );
    conversationMaterialSurface = code.withValues(
      alpha: code.a * conversationTint,
    );
    unfocusedConversationMaterialSurface = background.withValues(
      alpha: background.a * conversationTint,
    );

    final editorFg = colors['editor.foreground'];
    final line = _firstColor(colors, const [
      'sideBar.border',
      'surface.border',
      'panel.border',
    ]);
    partBorder = (_stands(line, background) && _stands(line, code))
        ? line
        : editorFg.withValues(alpha: editorFg.a * 0.1);

    bubbleFill = Color.alphaBlend(colors['agentsChatInput.background'], code);
    bubbleHover = editorFg.withValues(alpha: 0.07);
    final opaqueFg = editorFg.withValues(alpha: 1);
    final opaqueAccent = accent.withValues(alpha: 1);
    bubbleBorderNormal = Color.lerp(
      Color.lerp(bubbleFill, opaqueFg, 0.12)!,
      opaqueAccent,
      0.03,
    )!;
    bubbleBorderFocused = Color.lerp(bubbleBorderNormal, opaqueAccent, 0.2)!;
    textSelection = seeThroughSelection(
      colors['editor.selectionBackground'],
      code,
    );
    final codePalette = _resolveInlineCodeColors(colors);
    inlineCode = codePalette.foreground;
    inlineCodeBackground = codePalette.background;
    inlineCodeBorder = codePalette.border;
  }

  final WorkbenchColors colors;
  final Color background;
  final Color code;
  final Color surface;
  final Color surfaceRaised;
  final Color border;
  final Color borderStrong;
  final Color hover;
  final Color textPrimary;
  final Color text;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  late final Color inlineCode;
  late final Color inlineCodeBackground;
  late final Color inlineCodeBorder;
  final Color added;
  final Color addedBackground;
  final Color removed;
  final Color removedBackground;
  final Color caution;
  final Map<MarkedMessageHue, Color> _marks = {};
  late final Color sidebarMaterialSurface;
  late final Color conversationMaterialSurface;
  late final Color unfocusedConversationMaterialSurface;
  late final Color partBorder;
  late final Color bubbleFill;
  late final Color bubbleHover;
  late final Color bubbleBorderNormal;
  late final Color bubbleBorderFocused;
  late final Color textSelection;

  static Color _firstColor(WorkbenchColors colors, List<String> ids) {
    for (final id in ids) {
      if (colors.get(id) case final color?) return color;
    }
    return const Color(0x00000000);
  }

  static Color _resolveAccent(WorkbenchColors colors) {
    for (final id in const ['textLink.foreground', 'focusBorder']) {
      if (colors.theme.defines(id)) return colors[id];
    }
    return colors['textLink.foreground'];
  }

  /// The theme's [accent] turned by [degrees] around the hue wheel, vivid
  /// enough and kept at least 3:1 against [background]: the color a message
  /// marked for review shows in, distinct from the accent the other
  /// messages' marks use, in every theme.
  static Color markColor(Color accent, Color background, int degrees) {
    final base = HSLColor.fromColor(accent);
    final saturated = base.saturation < 0.65 ? base.withSaturation(0.65) : base;
    var color = saturated.withHue((base.hue + degrees) % 360).toColor();
    final dark = background.computeLuminance() < 0.5;
    for (var i = 0; i < 24 && _contrast(color, background) < 3.0; i++) {
      final hsl = HSLColor.fromColor(color);
      final lightness = dark ? hsl.lightness + 0.04 : hsl.lightness - 0.04;
      if (lightness < 0 || lightness > 1) break;
      color = hsl.withLightness(lightness).toColor();
    }
    return color;
  }

  Color markColorFor(MarkedMessageHue hue) =>
      _marks.putIfAbsent(hue, () => markColor(accent, code, hue.degrees));

  static double _contrast(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final (light, dark) = la > lb ? (la, lb) : (lb, la);
    return (light + 0.05) / (dark + 0.05);
  }

  /// Inline-code foreground, subtle translucent chip fill, and hairline border:
  /// keeps the theme's own primary accent hue (like links, but muted and
  /// desaturated) so inline code reads as part of the theme's palette rather
  /// than an unrelated hue. Themes with a near-neutral accent keep neutral
  /// prose. Both fill and border stay low-contrast and theme-harmonized, and
  /// foreground contrast is guarded against the blended chip surface (>= 4.5:1).
  static ({Color foreground, Color background, Color border})
  _resolveInlineCodeColors(WorkbenchColors colors) {
    final text = colors['foreground'];
    final bg = colors['editor.background'];
    final isLight = bg.computeLuminance() > 0.35;
    final accent = HSLColor.fromColor(_resolveAccent(colors));
    final tinted = accent.saturation >= 0.12;
    final Color anchor;
    if (tinted) {
      anchor = HSLColor.fromAHSL(
        1,
        accent.hue,
        (accent.saturation * 0.5).clamp(
          isLight ? 0.34 : 0.24,
          isLight ? 0.46 : 0.40,
        ),
        isLight ? 0.34 : 0.72,
      ).toColor();
    } else {
      anchor = text;
    }
    final contrastedAnchor = terminalContrast(anchor, bg, ratio: 4.5);
    final blendedFg = tinted
        ? (Color.lerp(text, contrastedAnchor, isLight ? 0.68 : 0.50) ?? text)
        : text;
    final chipTint = (Color.lerp(text, blendedFg, 0.28) ?? text).withValues(
      alpha: 1,
    );
    final background = chipTint.withValues(alpha: isLight ? 0.068 : 0.095);
    final border = chipTint.withValues(alpha: isLight ? 0.095 : 0.115);
    final surface = Color.alphaBlend(background, bg.withValues(alpha: 1));
    final foreground = terminalContrast(blendedFg, surface, ratio: 4.5);
    return (foreground: foreground, background: background, border: border);
  }

  static bool _stands(Color line, Color background) {
    final over = Color.alphaBlend(line, background).computeLuminance();
    final under = background.computeLuminance();
    final (light, dark) = over > under ? (over, under) : (under, over);
    // Contrast ratio: Light 2026's line on its side bar is 1.08.
    return (light + 0.05) / (dark + 0.05) >= 1.05;
  }
}

final class _SyntaxColorsCache {
  _SyntaxColorsCache(this.theme, this.code)
    : command = terminalContrast(theme.ansi[3], code),
      string = terminalContrast(theme.ansi[5], code),
      option = terminalContrast(theme.ansi[6], code);

  final TerminalColorTheme theme;
  final Color code;
  final Color command;
  final Color string;
  final Color option;
}

/// The app's colors, from the workbench's color theme: each is a VS Code
/// color id's (see [WorkbenchThemeService]), so they follow the theme the
/// user picks as VS Code's workbench does.
abstract final class AppColors {
  static _AppColorsCache? _cache;
  static _SyntaxColorsCache? _syntaxCache;
  static bool _hookRegistered = false;
  static bool _syntaxHookRegistered = false;

  static void _invalidate() {
    _cache = null;
    _syntaxCache = null;
  }

  static void _invalidateSyntax() {
    _syntaxCache = null;
  }

  /// Whether the window has the system's material under it, to show
  /// through the sidebar and the conversation: macOS (see
  /// MainFlutterWindow.swift) and Windows 11 (see win32_window.cpp), once
  /// Settings → Appearance turns it on ([WindowBlur]).
  static bool get usesSystemMaterial =>
      WindowBlur.available && WindowBlur.enabled.value;

  static _AppColorsCache get _snap {
    final current = _cache;
    if (current != null) return current;
    if (!_hookRegistered) {
      _hookRegistered = true;
      WorkbenchThemeService.registerActiveThemeHook(_invalidate);
    }
    return _cache = _AppColorsCache(WorkbenchThemeService.instance.colors);
  }

  static _SyntaxColorsCache get _syntax {
    final current = _syntaxCache;
    if (current != null) return current;
    if (!_syntaxHookRegistered) {
      _syntaxHookRegistered = true;
      terminalColorTheme.addListener(_invalidateSyntax);
    }
    return _syntaxCache = _SyntaxColorsCache(
      terminalColorTheme.value,
      _snap.code,
    );
  }

  /// `sideBar.background`: the side bar's color; the window's, the
  /// agents' window's about its cards too.
  static Color get background => _snap.background;

  /// Under everything: the material itself where there is one. All but the
  /// sidebar cover it (see Workbench).
  static Color get windowCanvas =>
      usesSystemMaterial ? Colors.transparent : _snap.background;

  /// The sidebar's: [background] as a tint over the material, or opaque.
  static Color get sidebarSurface =>
      usesSystemMaterial ? _snap.sidebarMaterialSurface : _snap.background;

  /// The conversation's: `editor.background`, as VS Code's agent sessions
  /// window has it; over the material a denser tint than the sidebar's.
  static Color get conversationSurface =>
      usesSystemMaterial ? _snap.conversationMaterialSurface : _snap.code;

  /// An unfocused conversation's, of several side by side, to tell them
  /// apart: [background] (`sideBar.background`), over
  /// [conversationSurface] as dense as that is over the material.
  static Color get unfocusedConversationSurface => usesSystemMaterial
      ? _snap.unfocusedConversationMaterialSurface
      : _snap.background;

  /// `editorWidget.background`: cards and panels.
  static Color get surface => _snap.surface;

  /// `menu.background`: menus and popups over the rest.
  static Color get surfaceRaised => _snap.surfaceRaised;

  /// `editor.background`: code and terminal output.
  static Color get code => _snap.code;

  /// `panel.border`.
  static Color get border => _snap.border;

  /// Between the window's parts, the IDE's line between its side bar, editor
  /// and chat: `sideBar.border`, else the Modern UI's `surface.border`
  /// (which every theme has). Sashes and dividers, not cards' outlines.
  ///
  /// Many themes' `surface.border` is no line without Modern UI's gaps:
  /// transparent (Red, Kimbie Dark…) or a background's own color (Dark+).
  /// Then the editor's foreground, faintly, as Cursor's strokes.
  static Color get partBorder => _snap.partBorder;

  /// The chat's message bubbles and its input: their fill ([bubbleFill]) a
  /// step towards the editor's text, so it stands out from them however far
  /// they are from the page, tinged with [accent]; the input's when typed
  /// into, a step on towards [accent]. Not the theme's border, which may be
  /// of another hue (Solarized Dark's violet around its teal).
  static Color bubbleBorder({bool focused = false}) =>
      focused ? _snap.bubbleBorderFocused : _snap.bubbleBorderNormal;

  /// The chat's message bubbles and its input, typed into or not, in the
  /// agents' window and the IDE alike: `agentsChatInput.background` over
  /// [code].
  static Color get bubbleFill => _snap.bubbleFill;

  /// A row hovered on a [bubbleFill] panel: the text's color faintly over
  /// it, lighter on a dark one, darker on a light one, of its hue (a
  /// theme's `list.hoverBackground` is the side bar's, maybe darker than
  /// the panel and of another hue).
  static Color get bubbleHover => _snap.bubbleHover;

  /// `input.border`, else `dropdown.border`.
  static Color get borderStrong => _snap.borderStrong;

  /// `list.hoverBackground`.
  static Color get hover => _snap.hover;

  /// `settings.headerForeground`: titles and what stands out.
  static Color get textPrimary => _snap.textPrimary;

  /// `foreground`.
  static Color get text => _snap.text;

  /// `descriptionForeground`.
  static Color get textMuted => _snap.textMuted;

  /// `disabledForeground`.
  static Color get textFaint => _snap.textFaint;

  /// The theme's own `textLink.foreground`, else its `focusBorder`: links
  /// in the theme's color, not the registry's blue, in a theme that sets
  /// none (Kimbie Dark, Solarized Light). The registry's link color in
  /// neither.
  static Color get accent => _snap.accent;

  /// Claude's terracotta: its spark while it thinks. Not the theme's.
  static const claude = Color(0xFFD97857);

  /// Inline-code foreground: a theme-adapted muted warm sand / copper-brown
  /// (or slate-teal on warm-link themes) guaranteed >= 4.5:1 over its chip.
  static Color get inlineCode => _snap.inlineCode;

  /// Subtle translucent chip background for inline code, harmonized with the
  /// active theme instead of raw opaque `textPreformat.background`.
  static Color get inlineCodeBackground => _snap.inlineCodeBackground;

  /// Ultra-subtle hairline border framing inline-code chips.
  static Color get inlineCodeBorder => _snap.inlineCodeBorder;

  /// Selected text's background: `editor.selectionBackground`, see-through
  /// (see [seeThroughSelection]), for editors that may paint it over the
  /// text rather than under.
  static Color get textSelection => _snap.textSelection;

  /// `gitDecoration.addedResourceForeground`.
  static Color get added => _snap.added;

  /// `diffEditor.insertedLineBackground`, else the inserted text's.
  static Color get addedBackground => _snap.addedBackground;

  /// `gitDecoration.deletedResourceForeground`.
  static Color get removed => _snap.removed;

  /// `diffEditor.removedLineBackground`, else the removed text's.
  static Color get removedBackground => _snap.removedBackground;

  /// `editorWarning.foreground`: a risky choice, e.g. running with no
  /// permission checks.
  static Color get caution => _snap.caution;

  /// A message marked for review on the conversation minimap: [accent]'s
  /// hue turned by [MarkedMessageHue] (150° split complementary by default),
  /// clear on the conversation's background in every theme (see
  /// [_AppColorsCache.markColor]).
  static Color get mark => _snap.markColorFor(MarkedMessageHue.current.value);

  // Shell commands, in the terminal's colors: the program run, quoted
  // strings, options. As the terminal resolves them ([terminalColorTheme]):
  // the registry has no `terminal.ansi*` defaults, so a theme that sets none
  // (Dark 2026, Dark Modern…) would leave them transparent. And as the
  // terminal draws them on [code]: at its minimum contrast, or a light
  // theme's yellow would hardly show.
  static Color get syntaxCommand => _syntax.command; // yellow
  static Color get syntaxString => _syntax.string; // magenta
  static Color get syntaxOption => _syntax.option; // cyan
}

/// Window chrome shared by the sidebar and the chat, so their edges line up.
abstract final class AppMetrics {
  /// The Flutter-drawn title bar, the native traffic lights moved down to
  /// its middle (see [nativeTitleBarHeight]): a row of the window's color
  /// over the cards (see Islands), a part's tabs at its foot.
  static const titleBarHeight = 30.0;

  /// The title bar AppKit lays the traffic lights out in, unmoved: their
  /// middle half that down.
  static const nativeTitleBarHeight = 28.0;

  /// From the title bar to the first content under it (the sidebar's New
  /// Agent button, the chat's stuck message).
  static const contentInset = 8.0;

  /// Room the native macOS traffic lights take at the left of the title
  /// bar (none on the web, and none on Windows, whose title bar is the
  /// system's own, above the content).
  static double get trafficLightsWidth => AppPlatform.isMacOS ? 78 : 0;

  /// The header the Windows app draws itself, over everything: the menu
  /// bar, the session's tools and the window buttons (see
  /// workspace/window_header/). macOS keeps the 30 above.
  static const headerHeight = 32.0;

  /// One of the header's window buttons: the width Windows gives them.
  static const windowButtonWidth = 46.0;

  /// The glyph one of those buttons shows, at the size Windows draws it (the
  /// system's own font; see [AppFonts.icons]).
  static const windowButtonGlyph = 10.0;
}

abstract final class AppFonts {
  /// The font code, paths and commands are drawn in: the first of
  /// [CodeFont.families], which the user may change; on Linux the first
  /// installed, as loaded ([LinuxCodeFonts.resolved]).
  static String get mono =>
      LinuxCodeFonts.resolved.value?.first ?? CodeFont.families.value.first;

  /// What code falls back on, in order: the families after [mono], then on
  /// Windows [windowsFallbacks]. A family not installed is passed over. On
  /// Linux the rest as loaded, [LinuxCodeFonts.fallbacks] among them, or
  /// while they are not, by their names, followed by any resolved CJK UI
  /// fallback so Chinese/Japanese/Korean glyphs in code stay readable.
  static List<String> get monoFallbacks => [
    ...(LinuxCodeFonts.resolved.value?.skip(1) ??
        CodeFont.families.value.skip(1)),
    if (AppPlatform.isWindows) ...windowsFallbacks,
    if (AppPlatform.isLinux && LinuxCodeFonts.resolved.value == null)
      ...LinuxCodeFonts.fallbacks,
    if (AppPlatform.isLinux) ...?LinuxCodeFonts.resolvedUiFallbacks.value,
  ];

  /// What Linux UI text falls back on for CJK glyphs: installed preferred
  /// families and the Fontconfig-resolved font loaded under a private alias
  /// once [LinuxCodeFonts.loadUiFallbacks] finishes, or [LinuxCodeFonts.uiFallbacks]
  /// before then (#1632).
  static List<String> get linuxFallbacks =>
      LinuxCodeFonts.resolvedUiFallbacks.value ?? LinuxCodeFonts.uiFallbacks;

  /// A style for code drawn at [size], as the code's size is moved (see
  /// [CodeFont.sized]), in [mono] with [monoFallbacks], and with ligatures
  /// as [CodeFont.features] says. The caller adds the color and the height.
  /// For an editor or a file's view, zoomed with the window as the rest is
  /// (13 at 120% looks 15.6); code among the window's own text takes
  /// [uiCodeStyle].
  static TextStyle codeStyle(double size) => TextStyle(
    fontFamily: mono,
    fontFamilyFallback: monoFallbacks,
    fontFeatures: CodeFont.features,
    fontSize: CodeFont.sized(size),
  );

  /// [codeStyle] for code among the window's own text (the chat's code
  /// blocks, commands and diffs, a panel's paths): sized as the window's
  /// text is ([CodeFont.uiSized]), not by the code's size.
  static TextStyle uiCodeStyle(double size) => TextStyle(
    fontFamily: mono,
    fontFamilyFallback: monoFallbacks,
    fontFeatures: CodeFont.features,
    fontSize: CodeFont.uiSized(size),
  );

  /// What Windows falls back on. Set once, for all text, by the theme there
  /// (see [buildAppTheme]): a family the text names comes first, so this
  /// catches only what that family has not got.
  ///
  /// The monospaced families come first for [mono], which Windows has not
  /// got by default: code would otherwise be drawn in the proportional
  /// default.
  ///
  /// [Microsoft YaHei UI] is after them, for Chinese, which nothing above it
  /// carries: Segoe UI, Consolas and Cascadia Mono have no Han glyphs at all,
  /// and Skia's own choice where they run out is DengXian, whose Han sit
  /// smaller on the body than the rest of Windows draws them. Windows answers
  /// this one itself — its FontLink table (SystemLink, in the registry) points
  /// Segoe UI at Microsoft YaHei UI — so naming it here is the same answer,
  /// and the same shapes, as every other app on the machine.
  ///
  /// It must stay after the monospaced families, which is the one order that
  /// leaves them to [mono] and still reaches YaHei for Han: put it first and
  /// it would answer for the Latin in code as well.
  static const windowsFallbacks = <String>[
    'Consolas',
    'Cascadia Mono',
    'Microsoft YaHei UI',
    'monospace',
  ];

  /// The window's own buttons — minimize, maximize, restore, close — drawn in
  /// the font the system draws them in, so they keep the sizes and the shapes
  /// Windows gives them (see window_header/window_buttons.dart).
  static const icons = 'Segoe Fluent Icons';

  /// What to fall back on where [icons] is not installed: Windows 10 names it
  /// differently, and has the same glyphs at the same code points.
  static const iconFallbacks = <String>['Segoe MDL2 Assets'];
}

ThemeData buildAppTheme() {
  final colors = WorkbenchThemeService.instance.colors;
  final brightness = colors.dark ? Brightness.dark : Brightness.light;
  final surfaceStyle = ThemeSurfaceStyle.current;
  return ThemeData(
    brightness: brightness,
    fontFamilyFallback: AppPlatform.isWindows
        ? AppFonts.windowsFallbacks
        : AppPlatform.isLinux
        ? AppFonts.linuxFallbacks
        : null,
    // The conversation's own color is under it (see Workbench).
    scaffoldBackgroundColor: AppColors.windowCanvas,
    colorScheme: ColorScheme.fromSeed(
      seedColor: colors['button.background'],
      brightness: brightness,
      surface: AppColors.surface,
    ),
    dividerColor: AppColors.partBorder,
    visualDensity: VisualDensity.compact,
    tooltipTheme: surfaceStyle == null
        ? null
        : TooltipThemeData(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  surfaceStyle.popoverSurfaceTop,
                  surfaceStyle.popoverSurfaceBottom,
                ],
              ),
              borderRadius: const BorderRadius.all(Radius.circular(6)),
              border: Border.all(
                color: colors.highContrast
                    ? colors['contrastBorder']
                    : const Color(0x22FFFFFF),
              ),
              boxShadow: colors.highContrast ? null : surfaceStyle.elev2Shadows,
            ),
            textStyle: TextStyle(
              color: colors['editorHoverWidget.foreground'],
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w400,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          ),
    textSelectionTheme: TextSelectionThemeData(
      selectionColor: AppColors.textSelection,
      cursorColor: colors['editorCursor.foreground'],
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(colors['scrollbarSlider.background']),
      trackColor: const WidgetStatePropertyAll(Colors.transparent),
      trackBorderColor: const WidgetStatePropertyAll(Colors.transparent),
      thickness: const WidgetStatePropertyAll(7),
      radius: const Radius.circular(4),
      // Against the edge, as VS Code's (Material's desktop default is 2px
      // in).
      crossAxisMargin: 0,
      minThumbLength: 48,
    ),
  );
}

/// [selection] at most [maxAlpha] opaque, so text under it keeps its color
/// all but a little: many themes' are opaque (the default dark one's,
/// `#264F78`), or nearly. Over [background] it looks as the theme's own as
/// near as that allows.
Color seeThroughSelection(
  Color selection,
  Color background, {
  double maxAlpha = 0.3,
}) {
  if (selection.a <= maxAlpha) return selection;
  // The theme's color as shown over the background, and the one that, as
  // see-through, shows so.
  double channel(double color, double under) {
    final shown = color * selection.a + under * (1 - selection.a);
    return ((shown - under * (1 - maxAlpha)) / maxAlpha).clamp(0.0, 1.0);
  }

  return Color.from(
    alpha: maxAlpha,
    red: channel(selection.r, background.r),
    green: channel(selection.g, background.g),
    blue: channel(selection.b, background.b),
  );
}
