/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See packages/bao_editor/lib/monaco/LICENSE.txt for license information.
 *--------------------------------------------------------------------------------------------*/
// The workbench's color theme (`workbench.colorTheme`): which bundled VS Code
// theme is current, its colors as widgets read them, and keeping the choice.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/workbench/services/themes/browser/workbenchThemeService.ts (the
// constructor's restore from storage, `setColorTheme`, `applyTheme`,
// `restoreColorTheme`) and common/workbenchThemeService.ts
// (`ThemeSettingDefaults`, `COLOR_THEME_*_INITIAL_COLORS`,
// `migrateThemeSettingsId`). The themes are the ones bundled under
// packages/bao_editor/assets/textmate (textmate_manifest.dart).
//
// Deviations: settings and storage are preference entries the app keeps
// (`ColorThemeStorage`), read once at startup; no customizations, transient
// colors, theme watching, telemetry, or file or product icon themes.
// Auto (`window.autoDetectColorScheme`) resolves to
// `workbench.preferredLightColorTheme` or `workbench.preferredDarkColorTheme`
// (falling back to Bao Light and Bao Dark) by the system's appearance.
// Widgets read colors through [WorkbenchThemeService.colors] and are all
// rebuilt when the theme changes ([WorkbenchThemeScope]), as a theme change
// restyles the whole workbench upstream.

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:bao_editor/monaco/vs/base/common/color.dart' as vs;
import 'package:bao_editor/monaco/vs/platform/theme/common/color_utils.dart';
import 'package:bao_editor/monaco/vs/platform/theme/common/theme.dart';
import 'package:bao_editor/monaco/vs/workbench/services/themes/common/color_theme_data.dart';
import 'package:bao_editor/monaco/vs/workbench/services/themes/common/workbench_theme_service.dart'
    show IThemeExtensionPoint;
import 'package:path/path.dart' as p;
import 'package:bao_editor/textmate/textmate_manifest.dart';
import 'package:bao_editor/textmate/textmate_syntax.dart'
    show TextMateThemeSource;
import 'package:bao_editor/textmate/textmate_worker.dart'
    show decodeTextMateResource;

import '../extensions/adapters/theme_extension_adapter.dart'
    show ThemeCustomizations;
import '../ide/ide_color_theme_picker.dart';
import '../platform/event_log.dart';
import 'workbench_theme_initial_colors.dart';

export 'package:bao_editor/monaco/vs/platform/theme/common/theme.dart'
    show
        ColorScheme,
        ThemeTypeSelector,
        getThemeTypeSelector,
        isDark,
        isHighContrast;

/// `ThemeSettingDefaults`: the default theme of each color scheme. Ours are
/// Bao Dark and Bao Light, not upstream's Dark 2026 and Light 2026.
abstract final class ThemeSettingDefaults {
  static const colorThemeDark = 'Bao Dark';
  static const colorThemeLight = 'Bao Light';
  static const colorThemeObsidianIndigo = 'Obsidian Indigo';
  static const colorThemeHcDark = 'Default High Contrast';
  static const colorThemeHcLight = 'Default High Contrast Light';
}

/// `migrateThemeSettingsId`: the current id of a theme once named
/// [settingsId]. Themes no longer bundled (our former defaults among them)
/// give way to the Bao theme of their color scheme.
String migrateThemeSettingsId(String settingsId) => switch (settingsId) {
  'Default Dark Modern' => 'Dark Modern',
  'Default Light Modern' => 'Light Modern',
  'Default Dark+' => 'Dark+',
  'Default Light+' => 'Light+',
  'Experimental Dark' ||
  'VS Code Dark' ||
  'Dark 2026' ||
  'Visual Studio Dark' ||
  'Monokai' ||
  'Abyss' => ThemeSettingDefaults.colorThemeDark,
  'Experimental Light' ||
  'VS Code Light' ||
  'Light 2026' ||
  'Quiet Light' => ThemeSettingDefaults.colorThemeLight,
  _ => settingsId,
};

/// Where the app keeps the theme between runs: the `workbench.colorTheme`
/// setting and the storage entry that restores it without reading the theme
/// file (`ColorThemeData.toStorage`).
abstract interface class ColorThemeStorage {
  String? get colorThemeSetting;
  String? get colorThemeData;

  /// Whether the theme follows the system's appearance (Auto).
  bool get autoDetectColorScheme;

  /// Preferred light theme when [autoDetectColorScheme] is enabled
  /// (`workbench.preferredLightColorTheme`).
  String? get preferredLightColorTheme;

  /// Preferred dark theme when [autoDetectColorScheme] is enabled
  /// (`workbench.preferredDarkColorTheme`).
  String? get preferredDarkColorTheme;

  /// Keeps [setting], whether it follows the system, optional preferred
  /// light/dark themes, and [data] (the colors' cache); [cacheOnly], the
  /// cache alone. Throws where it could not.
  Future<void> storeColorTheme({
    required String setting,
    String? data,
    bool autoDetectColorScheme = false,
    String? preferredLightColorTheme,
    String? preferredDarkColorTheme,
    bool cacheOnly = false,
  });
}

/// Optional interface for configuring preferred light and dark themes used
/// when Auto follows the system appearance.
abstract interface class AutoColorThemePreferences {
  String get preferredLightColorTheme;
  String get preferredDarkColorTheme;
  Future<void> setPreferredLightColorTheme(String settingsId);
  Future<void> setPreferredDarkColorTheme(String settingsId);
}

/// A color theme's colors as widgets read them: what the theme sets, else
/// the color registry's default for its type (`IColorTheme.getColor`).
class WorkbenchColors {
  WorkbenchColors(this.theme) : _effective = _EffectiveColorTheme(theme);

  final ColorThemeData theme;
  final _EffectiveColorTheme _effective;
  final Map<String, ui.Color?> _colors = {};

  ColorScheme get type => theme.type;
  bool get dark => isDark(type);
  bool get highContrast => isHighContrast(type);

  /// The color [id] names; null when neither the theme nor the registry
  /// gives it one.
  ui.Color? get(String id) => _colors.putIfAbsent(id, () {
    final color = _effective.getColor(id);
    return color == null ? null : toFlutterColor(color);
  });

  /// [get], else what the element would inherit upstream: a text color
  /// without one (`sideBar.foreground`, `list.hoverForeground`…) leaves CSS
  /// `color` inherited, ending at the workbench's `foreground`; any other
  /// color (a background, a border) is none, so transparent.
  ui.Color operator [](String id) =>
      get(id) ??
      (id != 'foreground' && id.endsWith('oreground')
          ? get('foreground')
          : null) ??
      const ui.Color(0x00000000);

  /// A VS Code color as Flutter paints it.
  static ui.Color toFlutterColor(vs.Color color) {
    final rgba = color.rgba;
    return ui.Color.fromARGB((rgba.a * 255).round(), rgba.r, rgba.g, rgba.b);
  }
}

/// Resolves theme colors with harmonious selection styling and guards for
/// incomplete or low-contrast third-party themes while leaving high-contrast
/// themes untouched:
/// - Missing `focusBorder` falls back to a saturated theme accent before the
///   registry's default blue (propagating to `ColorReference('focusBorder')`
///   tokens like `list.focusOutline` and `agentsChatInput.focusBorder`).
/// - Transparent or low-visibility `list.focusOutline` /
///   `list.focusAndSelectionOutline` resolves to a visible theme accent
///   outline so selected rows never lose their crisp border.
/// - `list.activeSelectionBackground` derives a clean translucent tint from
///   the selection outline color unless the theme already handcrafted a
///   harmonious translucent selection (such as Bao Light / Bao Dark /
///   Obsidian Indigo), keeping text and icons high-contrast over the tint.
final class _EffectiveColorTheme implements IColorTheme {
  _EffectiveColorTheme(this._base);

  final ColorThemeData _base;
  final Map<String, vs.Color?> _cache = {};

  static const _accentCandidates = [
    'button.background',
    'textLink.activeForeground',
    'textLink.foreground',
    'activityBar.activeBorder',
  ];

  static final _darkText = vs.Color(vs.RGBA(0x1F, 0x1F, 0x1F, 1));
  static final _lightText = vs.Color(vs.RGBA(0xFF, 0xFF, 0xFF, 1));
  static final _darkCanvas = vs.Color(vs.RGBA(0x1E, 0x1E, 0x1E, 1));
  static final _lightCanvas = vs.Color(vs.RGBA(0xFF, 0xFF, 0xFF, 1));

  @override
  ColorScheme get type => _base.type;

  @override
  bool defines(String color) => _base.defines(color);

  @override
  vs.Color? getColor(String colorId, {bool useDefault = true}) {
    if (!useDefault) {
      return _base.getColor(colorId, useDefault: false);
    }
    if (_cache.containsKey(colorId)) return _cache[colorId];
    return _cache[colorId] = _resolve(colorId);
  }

  vs.Color? _resolve(String colorId) {
    if (!isHighContrast(type)) {
      switch (colorId) {
        case 'focusBorder':
          return _resolveFocusBorder();
        case 'list.focusOutline':
          return _resolveSelectionOutline();
        case 'list.focusAndSelectionOutline':
          return _resolveFocusAndSelectionOutline();
        case 'list.hoverBackground':
          return _guardedHoverBackground();
        case 'list.activeSelectionBackground':
          return _resolveSelectionBackground();
        case 'list.activeSelectionForeground':
          return _guardedSelectionForeground();
        case 'list.activeSelectionIconForeground':
          return _guardedSelectionIconForeground();
        case 'list.inactiveSelectionBackground':
          return _guardedInactiveSelectionBackground();
        case 'list.inactiveSelectionForeground':
          return _guardedInactiveSelectionForeground();
      }
    }
    if (_base.defines(colorId)) {
      return _base.getColor(colorId, useDefault: false);
    }
    return getColorRegistry().resolveDefaultColor(colorId, this);
  }

  vs.Color? _resolveFocusBorder() {
    if (!_base.defines('focusBorder')) {
      if (_pickAccent() case final accent?) {
        return accent.rgba.a < 0.85
            ? vs.Color(
                vs.RGBA(accent.rgba.r, accent.rgba.g, accent.rgba.b, 0.85),
              )
            : accent;
      }
    }
    return _base.getColor('focusBorder');
  }

  vs.Color? _resolveFocusAndSelectionOutline() {
    if (!_base.defines('list.focusAndSelectionOutline')) return null;
    final raw = _base.getColor(
      'list.focusAndSelectionOutline',
      useDefault: false,
    );
    if (raw == null || raw.rgba.a < 0.25) return null;
    final sideBarBg = _opaqueSideBarBackground();
    if (raw.makeOpaque(sideBarBg).getContrastRatio(sideBarBg) < 1.65) {
      return null;
    }
    return raw;
  }

  vs.Color? _resolveSelectionOutline() {
    final sideBarBg = _opaqueSideBarBackground();
    bool visible(vs.Color? c) =>
        c != null &&
        c.rgba.a >= 0.25 &&
        c.makeOpaque(sideBarBg).getContrastRatio(sideBarBg) >= 1.65;

    if (_base.defines('list.focusOutline')) {
      final raw = _base.getColor('list.focusOutline', useDefault: false);
      if (visible(raw)) return raw;
    }
    final focus = getColor('focusBorder');
    if (visible(focus)) return focus;
    final accent = _pickAccent(against: sideBarBg);
    if (accent != null) {
      return vs.Color(
        vs.RGBA(
          accent.rgba.r,
          accent.rgba.g,
          accent.rgba.b,
          isDark(type) ? 0.72 : 0.85,
        ),
      );
    }
    final fg = _opaqueForeground(sideBarBg);
    return vs.Color(vs.RGBA(fg.rgba.r, fg.rgba.g, fg.rgba.b, 0.45));
  }

  vs.Color? _pickAccent({vs.Color? against}) {
    for (final id in _accentCandidates) {
      if (!_base.defines(id)) continue;
      final color = _base.getColor(id, useDefault: false);
      if (color == null || color.rgba.a < 0.35) continue;
      if (color.hsva.s < 0.18) continue;
      if (against != null &&
          color.makeOpaque(against).getContrastRatio(against) < 1.65) {
        continue;
      }
      return color;
    }
    return null;
  }

  vs.Color _opaqueCanvas() => isDark(type) ? _darkCanvas : _lightCanvas;

  vs.Color _opaqueSideBarBackground() {
    final raw = _base.getColor('sideBar.background') ?? _opaqueCanvas();
    return raw.isOpaque() ? raw : raw.makeOpaque(_opaqueCanvas());
  }

  vs.Color _opaqueForeground(vs.Color background) {
    final fg =
        _base.getColor('sideBar.foreground') ??
        _base.getColor('foreground') ??
        (isDark(type) ? _lightText : _darkText);
    return fg.makeOpaque(background);
  }

  vs.Color? _guardedHoverBackground() {
    final rawHover = _base.getColor('list.hoverBackground');
    if (rawHover == null) return null;
    final sideBarBg = _opaqueSideBarBackground();
    final effectiveHover = rawHover.makeOpaque(sideBarBg);
    final tooFaintAlpha = rawHover.rgba.a > 0 && rawHover.rgba.a < 0.04;
    if (!tooFaintAlpha && _rgbDistance(effectiveHover, sideBarBg) >= 0.035) {
      return rawHover;
    }
    final opaqueFg = _opaqueForeground(sideBarBg);
    return vs.Color(
      vs.RGBA(
        opaqueFg.rgba.r,
        opaqueFg.rgba.g,
        opaqueFg.rgba.b,
        isDark(type) ? 0.08 : 0.06,
      ),
    );
  }

  vs.Color? _resolveSelectionBackground() {
    final sideBarBg = _opaqueSideBarBackground();
    final outline =
        getColor('list.focusAndSelectionOutline') ??
        getColor('list.focusOutline') ??
        getColor('focusBorder');
    final rawSel = _base.getColor('list.activeSelectionBackground');
    if (outline == null) return rawSel;

    // Preserve themes that already hand-tuned a harmonious translucent
    // selection matching their outline (e.g. Bao Light, Bao Dark, Obsidian Indigo).
    if (_base.defines('list.activeSelectionBackground') && rawSel != null) {
      final a = rawSel.rgba.a;
      if (a >= 0.10 && a <= 0.40) {
        final effectiveSel = rawSel.makeOpaque(sideBarBg);
        final rawHover = getColor('list.hoverBackground');
        final effectiveHover = rawHover?.makeOpaque(sideBarBg);
        final distinctFromHover =
            effectiveHover == null ||
            _rgbDistance(effectiveSel, effectiveHover) >= 0.035;
        final distinctFromBg = _rgbDistance(effectiveSel, sideBarBg) >= 0.035;
        if (distinctFromHover &&
            distinctFromBg &&
            _isHarmoniousHue(rawSel, outline)) {
          return rawSel;
        }
      }
    }

    // Derive a translucent fill directly from the outline's hue so the border
    // and background read as one cohesive selection surface.
    if (isDark(type)) {
      return vs.Color(
        vs.RGBA(outline.rgba.r, outline.rgba.g, outline.rgba.b, 0.22),
      );
    }
    final hsv = outline.hsva;
    if (hsv.s < 0.15) {
      return vs.Color(
        vs.RGBA(outline.rgba.r, outline.rgba.g, outline.rgba.b, 0.10),
      );
    }
    // On light canvases, dark ink outlines (e.g. #005FB8) blended straight over
    // white drag the dominant channel down into muddy grey. Lift dark accents
    // toward a luminous pastel of the same hue (scaled by saturation so muted
    // earth tones stay authentic instead of turning neon).
    final targetV = math.min(
      1.0,
      math.max(hsv.v, 0.72 + 0.28 * math.min(1.0, hsv.s / 0.85)),
    );
    final tint = vs.Color.fromHSVA(
      vs.HSVA(hsv.h, math.min(hsv.s, 0.90), targetV, 1),
    );
    var alpha = hsv.s >= 0.65
        ? 0.105
        : hsv.s >= 0.45
        ? 0.14
        : 0.17;
    final candidate = vs.Color(
      vs.RGBA(tint.rgba.r, tint.rgba.g, tint.rgba.b, alpha),
    );
    if (_rgbDistance(candidate.makeOpaque(sideBarBg), sideBarBg) < 0.045) {
      alpha = math.min(0.24, alpha + 0.05);
    }
    return vs.Color(vs.RGBA(tint.rgba.r, tint.rgba.g, tint.rgba.b, alpha));
  }

  static bool _isHarmoniousHue(vs.Color a, vs.Color b) {
    final ha = a.hsva;
    final hb = b.hsva;
    if (ha.s < 0.15 && hb.s < 0.15) return true;
    if (ha.s < 0.15 || hb.s < 0.15) return false;
    final diff = (ha.h - hb.h).abs();
    return math.min(diff, 360 - diff) <= 40;
  }

  vs.Color? _guardedInactiveSelectionBackground() {
    final rawInactive = _base.getColor('list.inactiveSelectionBackground');
    if (rawInactive == null) return null;
    final sideBarBg = _opaqueSideBarBackground();
    final effectiveInactive = rawInactive.makeOpaque(sideBarBg);
    if (_rgbDistance(effectiveInactive, sideBarBg) >= 0.035) return rawInactive;
    final opaqueFg = _opaqueForeground(sideBarBg);
    return sideBarBg.mix(opaqueFg, 0.09);
  }

  vs.Color? _guardedInactiveSelectionForeground() {
    final rawFg = _base.getColor('list.inactiveSelectionForeground');
    final inactive = getColor('list.inactiveSelectionBackground');
    if (inactive == null) return rawFg;
    final surface = inactive.makeOpaque(_opaqueSideBarBackground());
    final candidate =
        rawFg ??
        _base.getColor('sideBar.foreground') ??
        _base.getColor('foreground');
    if (candidate == null) return null;
    if (candidate.makeOpaque(surface).getContrastRatio(surface) >= 3.5) {
      return rawFg;
    }
    return _readableForegroundOver(surface);
  }

  vs.Color? _guardedSelectionForeground() {
    final rawFg = _base.getColor('list.activeSelectionForeground');
    if (rawFg == null) return null;
    final selBg = _effectiveSelectionSurface();
    if (selBg == null) return rawFg;
    if (rawFg.makeOpaque(selBg).getContrastRatio(selBg) >= 3.5) return rawFg;
    return _readableForegroundOver(selBg);
  }

  vs.Color? _guardedSelectionIconForeground() {
    if (!_base.defines('list.activeSelectionIconForeground')) return null;
    final rawIcon = _base.getColor(
      'list.activeSelectionIconForeground',
      useDefault: false,
    );
    if (rawIcon == null) return null;
    final selBg = _effectiveSelectionSurface();
    if (selBg == null) return rawIcon;
    if (rawIcon.makeOpaque(selBg).getContrastRatio(selBg) >= 3.5) {
      return rawIcon;
    }
    return getColor('list.activeSelectionForeground') ??
        _readableForegroundOver(selBg);
  }

  vs.Color? _effectiveSelectionSurface() {
    final sel = getColor('list.activeSelectionBackground');
    if (sel == null) return null;
    return sel.makeOpaque(_opaqueSideBarBackground());
  }

  vs.Color _readableForegroundOver(vs.Color background) {
    final candidates = <vs.Color>[
      ?_base.getColor('sideBar.foreground'),
      ?_base.getColor('foreground'),
      _darkText,
      _lightText,
    ];
    vs.Color best = _darkText;
    var bestRatio = -1.0;
    for (final candidate in candidates) {
      final opaque = candidate.makeOpaque(background);
      final ratio = opaque.getContrastRatio(background);
      if (ratio >= 4.5) return opaque;
      if (ratio > bestRatio) {
        bestRatio = ratio;
        best = opaque;
      }
    }
    return best;
  }

  static double _rgbDistance(vs.Color a, vs.Color b) {
    final dr = (a.rgba.r - b.rgba.r) / 255.0;
    final dg = (a.rgba.g - b.rgba.g) / 255.0;
    final db = (a.rgba.b - b.rgba.b) / 255.0;
    return math.sqrt(dr * dr + dg * dg + db * db);
  }
}

/// The current color theme's colors, as widgets read them
/// ([WorkbenchThemeService.instance]'s).
WorkbenchColors get themeColors => WorkbenchThemeService.instance.colors;

/// The workbench's color theme service (upstream `IWorkbenchThemeService`,
/// color themes only). One per app: [instance]. Preferences: Color Theme
/// picks from it ([IdeColorThemeController]).
class WorkbenchThemeService extends ChangeNotifier
    implements
        IdeColorThemeController,
        AutoColorThemePreferences,
        TextMateThemeSource {
  WorkbenchThemeService({AssetBundle? bundle, ColorThemeData? initial})
    : this._(
        bundle: bundle,
        initial:
            initial ??
            ColorThemeData.createUnloadedThemeForThemeType(
              ColorScheme.dark,
              colorThemeDarkInitialColors,
            ),
      );

  WorkbenchThemeService._({this.bundle, required ColorThemeData initial})
    : _baseTheme = initial,
      _current = initial;

  /// The app's service; tests replace it.
  static WorkbenchThemeService _instance = WorkbenchThemeService();
  static WorkbenchThemeService get instance => _instance;
  static set instance(WorkbenchThemeService value) {
    _instance = value;
    _notifyActiveThemeChanged();
  }

  /// Internal hooks invalidated when the active theme instance or color theme
  /// changes, allowing [AppColors] and [ThemeSurfaceStyle] zero-check reads.
  static final List<VoidCallback> _activeThemeHooks = [];

  static void registerActiveThemeHook(VoidCallback hook) {
    _activeThemeHooks.add(hook);
  }

  static void _notifyActiveThemeChanged() {
    for (final hook in _activeThemeHooks) {
      hook();
    }
  }

  /// Where the themes are read; [rootBundle] when null.
  final AssetBundle? bundle;
  AssetBundle get _assets => bundle ?? rootBundle;

  ColorThemeData _baseTheme;
  ColorThemeData _current;
  ThemeCustomizations _appliedCustomizations = ThemeCustomizations.empty;
  WorkbenchColors? _colors;

  /// Where the choice is kept; none under test.
  ColorThemeStorage? storage;

  /// The `workbench.colorTheme` setting kept, apart from the theme Auto
  /// shows.
  String _setting = ThemeSettingDefaults.colorThemeDark;
  bool _automatic = false;
  String _preferredLight = ThemeSettingDefaults.colorThemeLight;
  String _preferredDark = ThemeSettingDefaults.colorThemeDark;
  ColorScheme _committedType = ColorScheme.dark;
  String? _preview;
  ui.Brightness _brightness = ui.PlatformDispatcher.instance.platformBrightness;
  int _request = 0;
  int _preferenceRevision = 0;

  /// The theme kept; Auto leaves it as it is.
  String get colorThemeSetting => _setting;

  /// Whether Auto is kept; a preview does not change it.
  bool get autoDetectColorScheme => _automatic;

  @override
  String get preferredLightColorTheme => _preferredLight;

  @override
  String get preferredDarkColorTheme => _preferredDark;

  bool get _followsSystem =>
      _preview == IdeColorThemeController.autoId ||
      (_preview == null && _automatic);
  String get _resolvedSetting => _followsSystem
      ? (_brightness == ui.Brightness.light ? _preferredLight : _preferredDark)
      : _preview ?? _setting;

  /// Shows a change of theme to [colors]: [apply] once, unless another
  /// came since. Only for one the system's appearance makes.
  void Function(WorkbenchColors colors, VoidCallback apply)? transition;

  /// The current theme: from storage or a type's initial colors until the
  /// theme file is loaded ([ColorThemeData.isLoaded]).
  @override
  ColorThemeData get colorTheme => _current;

  /// The choice as the picker has it: Auto's, or the theme's settings id.
  @override
  String get colorThemeId =>
      _preview ??
      (_automatic
          ? IdeColorThemeController.autoId
          : (_current.settingsId.startsWith('__')
                ? _setting
                : _current.settingsId));

  WorkbenchColors get colors => _colors ??= WorkbenchColors(_current);

  // --- The bundled themes -------------------------------------------------

  TextMateManifest? _manifest;
  final Map<String, ColorThemeData> _themes = {};

  Future<String> _read(String path) async {
    // An extension's theme: its file on disk.
    if (p.isAbsolute(path)) {
      return decodeTextMateResource(await File(path).readAsBytes());
    }
    final data = await _assets.load('$textMateAssetRoot/$path');
    return decodeTextMateResource(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }

  Future<TextMateManifest> _loadManifest() async =>
      _manifest ??= await TextMateManifest.load(_read);

  /// The installed themes (`getColorThemes`), by settings id, once
  /// [initialize] has read them.
  @override
  List<IdeColorThemeEntry> get colorThemes => [
    for (final theme
        in _manifest?.themes ?? const <TextMateThemeContribution>[])
      IdeColorThemeEntry(
        id: theme.id,
        label: theme.label,
        type: _themeData(theme).type,
      ),
    for (final theme in _extensionThemes.values)
      IdeColorThemeEntry(
        id: theme.settingsId,
        label: theme.label,
        type: theme.type,
        description: theme.description,
      ),
  ];

  // --- Extensions' colors (`contributes.colors`) ---------------------------

  /// The color ids the running extensions registered.
  final Set<String> _extensionColorIds = {};
  String? _extensionColorsKey;

  static final _colorIdPattern = RegExp(r'^\w+[.\w+]*$');

  /// The running extensions' `contributes.colors` (colorExtensionPoint.ts
  /// `ColorExtensionPoint`): each `{id, description, defaults}` registered
  /// in the color registry with its defaults, a '#' string a color and
  /// anything else the color it names; those no longer contributed are
  /// deregistered. [colors] are each extension's entries, in order.
  ///
  /// Deviation: an invalid entry skips the rest of its extension's
  /// (upstream it ends the whole delta's handling).
  void setExtensionColors(Iterable<List<Map<String, Object?>>> colors) {
    final key = jsonEncode(colors.toList());
    if (key == _extensionColorsKey) return;
    _extensionColorsKey = key;
    final registry = getColorRegistry();
    for (final id in _extensionColorIds) {
      registry.deregisterColor(id);
    }
    _extensionColorIds.clear();
    // `parseColorValue`: an empty value is an error, and red.
    ColorValue? value(String s) => s.isEmpty
        ? const ColorLiteral('#ff0000')
        : s.startsWith('#')
        ? (vs.ColorFormatCSS.parseHex(s) == null ? null : ColorLiteral(s))
        : ColorReference(s);
    for (final entries in colors) {
      for (final entry in entries) {
        final id = entry['id'];
        final defaults = entry['defaults'];
        if (id is! String || !_colorIdPattern.hasMatch(id)) break;
        if (entry['description'] is! String) break;
        if (defaults is! Map ||
            defaults['light'] is! String ||
            defaults['dark'] is! String) {
          break;
        }
        final highContrast = defaults['highContrast'];
        final highContrastLight = defaults['highContrastLight'];
        if (highContrast is! String? || highContrastLight is! String?) break;
        final light = defaults['light'] as String;
        final dark = defaults['dark'] as String;
        registry.registerColor(
          id,
          ColorDefaults(
            light: value(light),
            dark: value(dark),
            hcDark: value(highContrast ?? dark),
            hcLight: value(highContrastLight ?? light),
          ),
        );
        _extensionColorIds.add(id);
      }
    }
    // Colors are read again, through the registry's new defaults.
    _baseTheme.clearCaches();
    _current.clearCaches();
    _colors = null;
    if (identical(this, _instance)) _notifyActiveThemeChanged();
    notifyListeners();
  }

  // --- Extensions' themes (`contributes.themes`) ---------------------------

  /// The installed extensions' themes, by settings id.
  final Map<String, ColorThemeData> _extensionThemes = {};

  /// Whether the extensions' themes were told once: until then, a setting
  /// that is not a bundled theme may be one of theirs, and waits (where
  /// [waitsForExtensionThemes]).
  bool _extensionThemesKnown = false;

  /// Whether extensions will tell their themes ([setExtensionThemes]):
  /// the app with extensions.
  bool waitsForExtensionThemes = false;

  /// The installed extensions' `contributes.themes`: [themes] are each
  /// extension's id, its folder and its contribution (`id`, `label`,
  /// `uiTheme`, `path`). The setting's theme applies once it is among them.
  Future<void> setExtensionThemes(
    Iterable<
      ({String extensionId, String location, Map<String, Object?> theme})
    >
    themes,
  ) => _queue(() async {
    final next = <String, ColorThemeData>{};
    for (final (:extensionId, :location, :theme) in themes) {
      final path = theme['path'];
      if (path is! String || path.isEmpty) continue;
      final label = theme['label'] is String ? theme['label']! as String : null;
      final id = theme['id'] is String ? theme['id']! as String : label ?? path;
      final point = IThemeExtensionPoint(
        id: id,
        label: label,
        description: theme['description'] as String?,
        path: path,
        uiTheme: theme['uiTheme'] as String?,
      );
      final file = p.normalize(p.join(location, path)).replaceAll(r'\', '/');
      // Kept when unchanged: a loaded theme stays loaded.
      final kept = _extensionThemes[id];
      next[id] = kept != null && kept.location == file
          ? kept
          : ColorThemeData.fromExtensionTheme(
              point,
              file,
              extensionId: extensionId,
            );
    }
    _extensionThemes
      ..clear()
      ..addAll(next);
    _extensionThemesKnown = true;
    // The choice's theme again: an extension's updated or gone too; one
    // loaded is read once.
    await _loadCurrent(_request);
    notifyListeners();
  });

  String get _defaultSetting => _followsSystem
      ? (_brightness == ui.Brightness.light
            ? ThemeSettingDefaults.colorThemeLight
            : ThemeSettingDefaults.colorThemeDark)
      : (_committedType == ColorScheme.light
            ? ThemeSettingDefaults.colorThemeLight
            : ThemeSettingDefaults.colorThemeDark);

  ColorThemeData _themeData(TextMateThemeContribution theme) =>
      _themes[theme.id] ??= ColorThemeData.fromExtensionTheme(
        theme,
        theme.assetPath,
        extensionId: theme.extensionId,
      );

  // --- Startup ------------------------------------------------------------

  /// The constructor's restore: the kept theme, painted from storage when it
  /// is still the setting's, until [initialize] loads it.
  static String _normalizePreferred(String? id, String fallback) =>
      id != null && id.isNotEmpty ? migrateThemeSettingsId(id) : fallback;

  void restore({
    String? setting,
    String? data,
    bool autoDetectColorScheme = false,
    String? preferredLightColorTheme,
    String? preferredDarkColorTheme,
    ui.Brightness? brightness,
  }) {
    _request++;
    _preferenceRevision++;
    _preview = null;
    _automatic = autoDetectColorScheme;
    _preferredLight = _normalizePreferred(
      preferredLightColorTheme,
      ThemeSettingDefaults.colorThemeLight,
    );
    _preferredDark = _normalizePreferred(
      preferredDarkColorTheme,
      ThemeSettingDefaults.colorThemeDark,
    );
    _brightness =
        brightness ?? ui.PlatformDispatcher.instance.platformBrightness;
    if (setting != null && setting.isNotEmpty) {
      _setting = migrateThemeSettingsId(setting);
    }
    final id = _resolvedSetting;
    var theme = ColorThemeData.fromStorageData(data);
    if (theme != null && theme.settingsId != id) theme = null;
    theme ??= ColorThemeData.createUnloadedThemeForThemeType(
      id == ThemeSettingDefaults.colorThemeLight
          ? ColorScheme.light
          : ColorScheme.dark,
      switch (id) {
        ThemeSettingDefaults.colorThemeLight => colorThemeLightInitialColors,
        ThemeSettingDefaults.colorThemeDark => colorThemeDarkInitialColors,
        _ => null,
      },
    );
    _apply(theme, silent: true);
  }

  /// Reads the bundled themes and applies the setting's theme, loaded
  /// (`restoreColorTheme`); the default theme when it is gone.
  Future<void> initialize() {
    final request = _request;
    return _queue(() => _loadCurrent(request));
  }

  Future<ColorThemeData?> _loadTheme(String id) async {
    final theme = (await _loadManifest()).themeById(id);
    final data = theme != null ? _themeData(theme) : _extensionThemes[id];
    if (data != null) await data.ensureLoaded(_read);
    return data;
  }

  Future<void> _loadCurrent(int request, {bool force = false}) async {
    if (request != _request) return;
    var id = _resolvedSetting;
    var data = await _loadTheme(id);
    var fallback = false;
    if (request != _request || id != _resolvedSetting) return;
    if (data == null) {
      fallback = true;
      if (waitsForExtensionThemes && !_extensionThemesKnown) return;
      id = _defaultSetting;
      data = await _loadTheme(id);
      if (request != _request || data == null) return;
      if (_preview != null) {
        _preview = id;
      } else if (!_automatic) {
        try {
          await _keep(data, setting: id, automatic: false);
        } catch (error) {
          debugPrint('Fallback color theme not kept: $error');
        }
        if (request != _request) return;
      }
    }
    if (force || !identical(data, _baseTheme)) {
      _apply(data, preview: _preview != null, fallback: fallback);
    }
    if (_preview == null) await _remember(data);
  }

  Future<void> _remember(ColorThemeData theme) async {
    try {
      await storage?.storeColorTheme(
        setting: _setting,
        data: theme.toStorage(),
        autoDetectColorScheme: _automatic,
        cacheOnly: true,
      );
    } catch (error) {
      // Shown even so; a choice failing to be kept throws (see [_keep]).
      debugPrint('Color theme cache not kept: $error');
    }
  }

  /// The current theme, loaded; the setting's when none is.
  @override
  Future<ColorThemeData> loadedColorTheme() async {
    if (!_current.isLoaded) await initialize();
    return _current;
  }

  // --- Changing it ----------------------------------------------------------

  Future<void> _pending = Future.value();

  /// `colorThemeSequencer`: one change at a time, in order.
  Future<T> _queue<T>(Future<T> Function() change) {
    final result = _pending.then((_) => change());
    _pending = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// `setColorTheme(settingsId, preview ? 'preview' : 'auto')`: shows the
  /// theme; unless [preview], keeps it as the setting and in storage.
  @override
  Future<void> setColorTheme(String settingsId, {bool preview = false}) {
    final request = ++_request;
    return _queue(
      () => _setColorTheme(settingsId, preview: preview, request: request),
    );
  }

  /// Drops the preview: the choice kept shows again, Auto at the system's
  /// appearance now.
  @override
  Future<void> restoreColorThemePreview() {
    final request = ++_request;
    _preview = null;
    return _queue(() => _loadCurrent(request, force: true));
  }

  /// The settings file changed (by hand, say): its theme and Auto shown,
  /// nothing written back.
  Future<void> applyColorThemeSettings({
    required String setting,
    required bool autoDetectColorScheme,
    String? preferredLightColorTheme,
    String? preferredDarkColorTheme,
  }) {
    final request = ++_request;
    final revision = ++_preferenceRevision;
    final id = _setting = migrateThemeSettingsId(setting);
    _automatic = autoDetectColorScheme;
    if (preferredLightColorTheme != null) {
      _preferredLight = _normalizePreferred(
        preferredLightColorTheme,
        ThemeSettingDefaults.colorThemeLight,
      );
    }
    if (preferredDarkColorTheme != null) {
      _preferredDark = _normalizePreferred(
        preferredDarkColorTheme,
        ThemeSettingDefaults.colorThemeDark,
      );
    }
    _preview = null;
    return _queue(() async {
      final manifest = await _loadManifest();
      // The kept theme's type, for a fallback, even as a preview shows.
      if (revision == _preferenceRevision) {
        final theme = manifest.themeById(id);
        final data = theme != null ? _themeData(theme) : _extensionThemes[id];
        if (data != null) _committedType = data.type;
      }
      await _loadCurrent(request, force: true);
      if (request == _request) notifyListeners();
    });
  }

  /// Sets the preferred light theme used by Auto when the system is light.
  @override
  Future<void> setPreferredLightColorTheme(String settingsId) =>
      _setPreferredTheme(settingsId, dark: false);

  /// Sets the preferred dark theme used by Auto when the system is dark.
  @override
  Future<void> setPreferredDarkColorTheme(String settingsId) =>
      _setPreferredTheme(settingsId, dark: true);

  Future<void> _setPreferredTheme(String settingsId, {required bool dark}) {
    final request = ++_request;
    return _queue(() async {
      if (request != _request) return;
      final id = migrateThemeSettingsId(settingsId);
      final data = await _loadTheme(id);
      if (request != _request) return;
      if (data == null) {
        throw StateError('Color theme no longer available: $id');
      }
      final revision = _preferenceRevision;
      final store = storage;
      final appliesNow =
          _followsSystem &&
          (_brightness == ui.Brightness.dark) == dark &&
          _preview == null;
      await store?.storeColorTheme(
        setting: _setting,
        data: appliesNow ? data.toStorage() : _current.toStorage(),
        autoDetectColorScheme: _automatic,
        preferredLightColorTheme: dark ? null : id,
        preferredDarkColorTheme: dark ? id : null,
      );
      if (revision == _preferenceRevision) {
        final kept = dark
            ? store?.preferredDarkColorTheme
            : store?.preferredLightColorTheme;
        final resolved = _normalizePreferred(kept, id);
        if (dark) {
          _preferredDark = resolved;
        } else {
          _preferredLight = resolved;
        }
        _preferenceRevision++;
      }
      if (request != _request) return;
      if (appliesNow) {
        _apply(data, preview: false);
      } else {
        notifyListeners();
      }
    });
  }

  /// The system's appearance changed to [brightness]: shown under Auto
  /// (through [transition]), noted otherwise.
  Future<void> setPlatformBrightness(ui.Brightness brightness) {
    if (_brightness == brightness) return Future<void>.value();
    _brightness = brightness;
    if (!_followsSystem) return Future<void>.value();
    final request = _request;
    return _queue(() async {
      _bySystem = true;
      try {
        await _loadCurrent(request, force: true);
      } finally {
        _bySystem = false;
      }
    });
  }

  /// A theme shown as the system's appearance changed, not as one was
  /// picked: what [transition] is for. One picked, or previewed (moving
  /// through the picker), shows at once.
  bool _bySystem = false;

  Future<void> _setColorTheme(
    String settingsId, {
    required bool preview,
    required int request,
  }) async {
    if (request != _request) return;
    final automatic = settingsId == IdeColorThemeController.autoId;
    final id = automatic
        ? (_brightness == ui.Brightness.light
              ? _preferredLight
              : _preferredDark)
        : settingsId;
    try {
      var data = await _loadTheme(id);
      var fellBack = false;
      if (data == null && automatic) {
        final fallbackId = _brightness == ui.Brightness.light
            ? ThemeSettingDefaults.colorThemeLight
            : ThemeSettingDefaults.colorThemeDark;
        if (fallbackId != id) {
          data = await _loadTheme(fallbackId);
          fellBack = data != null;
        }
      }
      if (request != _request) return;
      if (data == null) {
        throw StateError('Color theme no longer available: $id');
      }
      if (preview) {
        _preview = settingsId;
      } else {
        await _keep(
          data,
          setting: automatic ? _setting : settingsId,
          automatic: automatic,
        );
        if (request != _request) return;
        _preview = null;
      }
      if (!fellBack && data.settingsId != _resolvedSetting) {
        await _loadCurrent(request, force: true);
      } else {
        _apply(data, preview: preview, fallback: fellBack);
      }
    } catch (_) {
      if (request == _request) {
        _preview = null;
        await _loadCurrent(request, force: true).catchError((Object error) {
          debugPrint('Color theme not restored: $error');
        });
      }
      rethrow;
    }
  }

  /// Resolves active color/token overrides (from extension adapters and
  /// `workbench.colorCustomizations` / `editor.tokenColorCustomizations`) for a
  /// theme before it is applied.
  ThemeCustomizations Function(ColorThemeData theme)? customizationsResolver;

  ThemeCustomizations _resolveCustomizations(ColorThemeData theme) =>
      customizationsResolver?.call(theme) ?? ThemeCustomizations.empty;

  ColorThemeData _withCustomizations(
    ColorThemeData base,
    ThemeCustomizations overrides,
  ) => overrides.isEmpty
      ? base
      : base.withCustomizations(
          colors: overrides.colors,
          tokenColors: overrides.tokenColors,
          semanticTokenColors: overrides.semanticTokenColors,
        );

  /// Re-evaluates [customizationsResolver] for the current theme and repaints
  /// only when the resolved overrides actually changed.
  void refreshCustomizations() {
    final next = _resolveCustomizations(_baseTheme);
    if (next == _appliedCustomizations) return;
    _appliedCustomizations = next;
    _current = _withCustomizations(_baseTheme, next);
    _colors = null;
    if (identical(this, _instance)) _notifyActiveThemeChanged();
    notifyListeners();
  }

  void _apply(
    ColorThemeData theme, {
    bool silent = false,
    bool preview = true,
    bool fallback = false,
  }) {
    final request = _request;
    void apply() {
      if (request != _request ||
          theme.settingsId != _resolvedSetting && !silent && !fallback) {
        return;
      }
      _current.clearCaches();
      _baseTheme = theme;
      final overrides = _resolveCustomizations(theme);
      _appliedCustomizations = overrides;
      _current = _withCustomizations(theme, overrides);
      if (silent || !preview) _committedType = theme.type;
      _colors = null;
      if (identical(this, _instance)) _notifyActiveThemeChanged();
      appEvent(
        'theme',
        '${theme.settingsId} (${theme.type.name}'
            '${theme.isLoaded ? '' : ', not loaded'}'
            '${silent
                ? ', restored'
                : preview
                ? ', preview'
                : ''})',
      );
      if (!silent) notifyListeners();
    }

    final animate = transition;
    if (!silent &&
        _bySystem &&
        animate != null &&
        _current.isLoaded &&
        theme.isLoaded) {
      final previewTheme = _withCustomizations(
        theme,
        _resolveCustomizations(theme),
      );
      animate(WorkbenchColors(previewTheme), apply);
    } else {
      apply();
    }
  }

  Future<void> _keep(
    ColorThemeData theme, {
    required String setting,
    required bool automatic,
  }) async {
    final revision = _preferenceRevision;
    final store = storage;
    await store?.storeColorTheme(
      setting: setting,
      data: theme.toStorage(),
      autoDetectColorScheme: automatic,
    );
    // Kept, whatever previews since; not over settings changed meanwhile.
    if (revision == _preferenceRevision) {
      _setting = store == null
          ? setting
          : migrateThemeSettingsId(
              store.colorThemeSetting ?? ThemeSettingDefaults.colorThemeDark,
            );
      _automatic = store?.autoDetectColorScheme ?? automatic;
      _committedType = theme.type;
      _preferenceRevision++;
    }
  }

  @override
  void dispose() {
    _request++;
    transition = null;
    customizationsResolver = null;
    super.dispose();
  }
}

/// Rebuilds everything under it when the workbench theme changes, as a
/// theme change restyles the whole workbench upstream: widgets read colors
/// from [WorkbenchThemeService.instance] without depending on it. So, too,
/// when [restyle] notifies.
class WorkbenchThemeScope extends StatefulWidget {
  const WorkbenchThemeScope({
    super.key,
    this.service,
    this.restyle,
    required this.builder,
  });

  /// [WorkbenchThemeService.instance] when null.
  final WorkbenchThemeService? service;

  /// What else restyles everything (the code's font), read as widgets
  /// build without depending on it.
  final Listenable? restyle;

  final WidgetBuilder builder;

  /// Counts the times everything was restyled (a color theme, the code's
  /// font): what a widget keeping what it built (read from the theme's
  /// colors without depending on them) builds anew on.
  static int get restyles => _restyles;
  static int _restyles = 0;

  @override
  State<WorkbenchThemeScope> createState() => _WorkbenchThemeScopeState();
}

class _WorkbenchThemeScopeState extends State<WorkbenchThemeScope> {
  late WorkbenchThemeService _service =
      widget.service ?? WorkbenchThemeService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_changed);
    widget.restyle?.addListener(_changed);
  }

  @override
  void didUpdateWidget(WorkbenchThemeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final service = widget.service ?? WorkbenchThemeService.instance;
    if (!identical(service, _service)) {
      _service.removeListener(_changed);
      _service = service..addListener(_changed);
    }
    if (!identical(widget.restyle, oldWidget.restyle)) {
      oldWidget.restyle?.removeListener(_changed);
      widget.restyle?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _service.removeListener(_changed);
    widget.restyle?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    WorkbenchThemeScope._restyles++;
    void rebuild(Element element) {
      element.markNeedsBuild();
      element.visitChildren(rebuild);
    }

    (context as Element).visitChildren(rebuild);
    setState(() {});
    // Painters may keep the colors they were made with.
    void repaint(RenderObject object) {
      object.markNeedsPaint();
      object.visitChildren(repaint);
    }

    for (final view in WidgetsBinding.instance.renderViews) {
      repaint(view);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
