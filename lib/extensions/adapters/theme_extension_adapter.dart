// Pluggable theme extension adapters: maps extension settings and VS Code user
// customizations into `ColorThemeData` overrides without running extension JS.

import 'catppuccin_adapter.dart';

/// Color, TextMate token, and semantic token overrides applied on top of a
/// loaded [ColorThemeData].
class ThemeCustomizations {
  const ThemeCustomizations({
    this.colors = const {},
    this.tokenColors = const [],
    this.semanticTokenColors = const {},
  });

  static const empty = ThemeCustomizations();

  final Map<String, String> colors;
  final List<Object?> tokenColors;
  final Map<String, Object?> semanticTokenColors;

  bool get isEmpty =>
      colors.isEmpty && tokenColors.isEmpty && semanticTokenColors.isEmpty;

  ThemeCustomizations merge(ThemeCustomizations other) {
    if (isEmpty) return other;
    if (other.isEmpty) return this;
    return ThemeCustomizations(
      colors: {...colors, ...other.colors},
      tokenColors: [...tokenColors, ...other.tokenColors],
      semanticTokenColors: {
        ...semanticTokenColors,
        ...other.semanticTokenColors,
      },
    );
  }

  /// Extracts `workbench.colorCustomizations`, `editor.tokenColorCustomizations`,
  /// and `editor.semanticTokenColorCustomizations` from [settings], including
  /// `[themeId]` / `[themeLabel]` scoped sections.
  factory ThemeCustomizations.fromUserSettings(
    Map<String, Object?> settings, {
    required String themeId,
    required String themeLabel,
  }) {
    final colors = <String, String>{};
    _visitSections(
      settings['workbench.colorCustomizations'],
      themeId,
      themeLabel,
      (section) {
        for (final MapEntry(:key, :value) in section.entries) {
          if (key is String && !key.startsWith('[') && value is String) {
            colors[key] = value;
          }
        }
      },
    );

    final tokenColors = <Object?>[];
    _visitSections(
      settings['editor.tokenColorCustomizations'],
      themeId,
      themeLabel,
      (section) {
        if (section['textMateRules'] case final List<Object?> rules) {
          tokenColors.addAll(rules);
        }
      },
    );

    final semanticTokenColors = <String, Object?>{};
    _visitSections(
      settings['editor.semanticTokenColorCustomizations'],
      themeId,
      themeLabel,
      (section) {
        if (section['rules'] case final Map<Object?, Object?> rules) {
          for (final MapEntry(:key, :value) in rules.entries) {
            if (key is String) semanticTokenColors[key] = value;
          }
        }
      },
    );

    if (colors.isEmpty && tokenColors.isEmpty && semanticTokenColors.isEmpty) {
      return empty;
    }
    return ThemeCustomizations(
      colors: colors,
      tokenColors: tokenColors,
      semanticTokenColors: semanticTokenColors,
    );
  }

  static void _visitSections(
    Object? raw,
    String themeId,
    String themeLabel,
    void Function(Map<Object?, Object?> section) visit,
  ) {
    if (raw is! Map<Object?, Object?>) return;
    visit(raw);
    for (final MapEntry(:key, :value) in raw.entries) {
      if (key is String &&
          key.startsWith('[') &&
          key.endsWith(']') &&
          value is Map<Object?, Object?>) {
        final target = key.substring(1, key.length - 1);
        if (target == themeId || target == themeLabel) visit(value);
      }
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ThemeCustomizations &&
          _deepEquals(colors, other.colors) &&
          _deepEquals(tokenColors, other.tokenColors) &&
          _deepEquals(semanticTokenColors, other.semanticTokenColors);

  @override
  int get hashCode => Object.hash(
    _deepHash(colors),
    _deepHash(tokenColors),
    _deepHash(semanticTokenColors),
  );

  static bool _deepEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final MapEntry(:key, :value) in a.entries) {
        if (!b.containsKey(key) || !_deepEquals(value, b[key])) return false;
      }
      return true;
    }
    return a == b;
  }

  static int _deepHash(Object? value) {
    if (value is List) {
      return Object.hashAll([for (final item in value) _deepHash(item)]);
    }
    if (value is Map) {
      return Object.hashAllUnordered([
        for (final MapEntry(:key, :value) in value.entries)
          Object.hash(key, _deepHash(value)),
      ]);
    }
    return value.hashCode;
  }
}

/// Pluggable adapter translating an extension's settings into
/// [ThemeCustomizations] without executing extension JS.
abstract interface class ThemeExtensionAdapter {
  String get extensionId;
  bool get handlesCode => true;
  Set<String> get handledContributions => const {'configuration'};

  ThemeCustomizations resolve({
    required String themeId,
    required String themeLabel,
    required Map<String, Object?> settings,
  });
}

/// Registry of [ThemeExtensionAdapter]s keyed by lower-cased extension id.
class ThemeExtensionAdapterRegistry {
  ThemeExtensionAdapterRegistry([
    Iterable<ThemeExtensionAdapter> adapters = const [],
  ]) {
    for (final adapter in adapters) {
      register(adapter);
    }
  }

  /// Default registry pre-populated with BaoCode's built-in theme adapters.
  factory ThemeExtensionAdapterRegistry.withDefaults() =>
      ThemeExtensionAdapterRegistry([const CatppuccinThemeAdapter()]);

  static final instance = ThemeExtensionAdapterRegistry.withDefaults();

  final Map<String, ThemeExtensionAdapter> _adapters = {};

  void register(ThemeExtensionAdapter adapter) =>
      _adapters[adapter.extensionId.toLowerCase()] = adapter;

  void unregister(String extensionId) =>
      _adapters.remove(extensionId.toLowerCase());

  ThemeExtensionAdapter? adapterFor(String? extensionId) =>
      extensionId == null || extensionId.isEmpty
      ? null
      : _adapters[extensionId.toLowerCase()];

  ThemeCustomizations resolve({
    required String? extensionId,
    required String themeId,
    required String themeLabel,
    required Map<String, Object?> settings,
  }) =>
      adapterFor(extensionId)?.resolve(
        themeId: themeId,
        themeLabel: themeLabel,
        settings: settings,
      ) ??
      ThemeCustomizations.empty;
}
