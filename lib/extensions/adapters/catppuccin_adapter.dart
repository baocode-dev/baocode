// Pure-Dart adapter for `Catppuccin.catppuccin-vsc`: translates
// `catppuccin.*` settings into workbench color and TextMate token overrides.

import 'theme_extension_adapter.dart';

class CatppuccinThemeAdapter implements ThemeExtensionAdapter {
  const CatppuccinThemeAdapter();

  @override
  String get extensionId => 'Catppuccin.catppuccin-vsc';

  @override
  bool get handlesCode => true;

  @override
  Set<String> get handledContributions => const {'configuration'};

  static const _defaultAccent = 'mauve';

  static const _colorNames = [
    'rosewater',
    'flamingo',
    'pink',
    'mauve',
    'red',
    'maroon',
    'peach',
    'yellow',
    'green',
    'teal',
    'sky',
    'sapphire',
    'blue',
    'lavender',
    'text',
    'subtext1',
    'subtext0',
    'overlay2',
    'overlay1',
    'overlay0',
    'surface2',
    'surface1',
    'surface0',
    'base',
    'mantle',
    'crust',
  ];

  static const _flavors = <String, List<String>>{
    'latte': [
      '#dc8a78',
      '#dd7878',
      '#ea76cb',
      '#8839ef',
      '#d20f39',
      '#e64553',
      '#fe640b',
      '#df8e1d',
      '#40a02b',
      '#179299',
      '#04a5e5',
      '#209fb5',
      '#1e66f5',
      '#7287fd',
      '#4c4f69',
      '#5c5f77',
      '#6c6f85',
      '#7c7f93',
      '#8c8fa1',
      '#9ca0b0',
      '#acb0be',
      '#bcc0cc',
      '#ccd0da',
      '#eff1f5',
      '#e6e9ef',
      '#dce0e8',
    ],
    'frappe': [
      '#f2d5cf',
      '#eebebe',
      '#f4b8e4',
      '#ca9ee6',
      '#e78284',
      '#ea999c',
      '#ef9f76',
      '#e5c890',
      '#a6d189',
      '#81c8be',
      '#99d1db',
      '#85c1dc',
      '#8caaee',
      '#babbf1',
      '#c6d0f5',
      '#b5bfe2',
      '#a5adce',
      '#949cbb',
      '#838ba7',
      '#737994',
      '#626880',
      '#51576d',
      '#414559',
      '#303446',
      '#292c3c',
      '#232634',
    ],
    'macchiato': [
      '#f4dbd6',
      '#f0c6c6',
      '#f5bde6',
      '#c6a0f6',
      '#ed8796',
      '#ee99a0',
      '#f5a97f',
      '#eed49f',
      '#a6da95',
      '#8bd5ca',
      '#91d7e3',
      '#7dc4e4',
      '#8aadf4',
      '#b7bdf8',
      '#cad3f5',
      '#b8c0e0',
      '#a5adcb',
      '#939ab7',
      '#8087a2',
      '#6e738d',
      '#5b6078',
      '#494d64',
      '#363a4f',
      '#24273a',
      '#1e2030',
      '#181926',
    ],
    'mocha': [
      '#f5e0dc',
      '#f2cdcd',
      '#f5c2e7',
      '#cba6f7',
      '#f38ba8',
      '#eba0ac',
      '#fab387',
      '#f9e2af',
      '#a6e3a1',
      '#94e2d5',
      '#89dceb',
      '#74c7ec',
      '#89b4fa',
      '#b4befe',
      '#cdd6f4',
      '#bac2de',
      '#a6adc8',
      '#9399b2',
      '#7f849c',
      '#6c7086',
      '#585b70',
      '#45475a',
      '#313244',
      '#1e1e2e',
      '#181825',
      '#11111b',
    ],
  };

  static const _accentKeys = [
    'focusBorder',
    'icon.foreground',
    'sash.hoverBorder',
    'textSeparator.foreground',
    'activityBar.foreground',
    'activityBarBadge.background',
    'activityBarTop.foreground',
    'breadcrumb.activeSelectionForeground',
    'breadcrumb.focusForeground',
    'button.background',
    'checkbox.foreground',
    'dropdown.border',
    'debugExceptionWidget.border',
    'debugTokenExpression.boolean',
    'debugIcon.stepOverForeground',
    'testing.runAction',
    'testing.peekBorder',
    'testing.messagePeekBorder',
    'testing.coverCountBadgeForeground',
    'editorGutter.commentGlyphForeground',
    'editorLineNumber.activeForeground',
    'editorLink.activeForeground',
    'editorSuggestWidget.highlightForeground',
    'extensionButton.prominentBackground',
    'gitDecoration.conflictingResourceForeground',
    'scmGraph.historyItemRemoteRefColor',
    'scmGraph.foreground4',
    'inputOption.activeBorder',
    'list.highlightForeground',
    'notificationCenter.border',
    'notificationToast.border',
    'notifications.border',
    'peekView.border',
    'pickerGroup.border',
    'pickerGroup.foreground',
    'progressBar.background',
    'tab.activeBorderTop',
    'textBlockQuote.border',
  ];

  static const _accentAlphaKeys = {
    'selection.background': '66',
    'activityBar.dropBorder': '33',
    'activityBarTop.dropBorder': '33',
    'editorGroup.dropBackground': '33',
    'list.dropBackground': '33',
    'minimapSlider.background': '33',
    'minimapSlider.hoverBackground': '66',
    'minimapSlider.activeBackground': '99',
  };

  static const _workbenchChromeKeys = [
    'activityBar.background',
    'sideBar.background',
    'sideBarSectionHeader.background',
    'statusBar.background',
    'statusBar.noFolderBackground',
    'panel.background',
    'titleBar.activeBackground',
    'titleBar.inactiveBackground',
    'tab.inactiveBackground',
  ];

  static const _extraBorderKeys = [
    'activityBar.border',
    'sideBar.border',
    'statusBar.border',
    'panel.border',
    'titleBar.border',
    'tab.border',
  ];

  static String? _flavorOf(String themeId, String themeLabel) {
    final name = '$themeId $themeLabel'.toLowerCase();
    if (name.contains('latte')) return 'latte';
    if (name.contains('frappé') || name.contains('frappe')) return 'frappe';
    if (name.contains('macchiato')) return 'macchiato';
    if (name.contains('mocha')) return 'mocha';
    return null;
  }

  @override
  ThemeCustomizations resolve({
    required String themeId,
    required String themeLabel,
    required Map<String, Object?> settings,
  }) {
    final flavor = _flavorOf(themeId, themeLabel);
    if (flavor == null) return ThemeCustomizations.empty;

    final palette = Map<String, String>.fromIterables(
      _colorNames,
      _flavors[flavor]!,
    );
    _applySections(settings['catppuccin.colorOverrides'], flavor, (k, v) {
      if (v.startsWith('#')) palette[k] = v;
    });

    final colors = <String, String>{};
    final accent = switch (settings['catppuccin.accentColor']) {
      final String s when palette.containsKey(s) => s,
      _ => _defaultAccent,
    };
    if (accent != _defaultAccent ||
        settings['catppuccin.colorOverrides'] is Map) {
      final hex = palette[accent]!;
      for (final key in _accentKeys) {
        colors[key] = hex;
      }
      for (final MapEntry(:key, :value) in _accentAlphaKeys.entries) {
        colors[key] = '$hex$value';
      }
    }

    final mode = settings['catppuccin.workbenchMode'];
    if (mode == 'flat' || mode == 'minimal') {
      final shade = palette[mode == 'flat' ? 'mantle' : 'base']!;
      for (final key in _workbenchChromeKeys) {
        colors[key] = shade;
      }
      if (mode == 'minimal') colors['editorGroupHeader.tabsBackground'] = shade;
    }

    if (settings['catppuccin.extraBordersEnabled'] == true) {
      final border = palette['surface0']!;
      for (final key in _extraBorderKeys) {
        colors[key] = border;
      }
    }

    _applySections(settings['catppuccin.customUIColors'], flavor, (k, v) {
      final resolved = palette[v] ?? (v.startsWith('#') ? v : null);
      if (resolved != null) colors[k] = resolved;
    });

    final tokenColors = _resolveTokenColors(settings);
    return colors.isEmpty && tokenColors.isEmpty
        ? ThemeCustomizations.empty
        : ThemeCustomizations(colors: colors, tokenColors: tokenColors);
  }

  static void _applySections(
    Object? raw,
    String flavor,
    void Function(String key, String value) apply,
  ) {
    if (raw is! Map<Object?, Object?>) return;
    for (final name in ['all', flavor]) {
      if (raw[name] case final Map<Object?, Object?> section) {
        for (final MapEntry(:key, :value) in section.entries) {
          if (key is String && value is String) apply(key, value);
        }
      }
    }
  }

  static List<Object?> _resolveTokenColors(Map<String, Object?> settings) {
    final boldKeywords = settings['catppuccin.boldKeywords'] != false;
    final italicKeywords = settings['catppuccin.italicKeywords'] != false;
    final italicComments = settings['catppuccin.italicComments'] != false;
    if (boldKeywords && italicKeywords && italicComments) return const [];
    final keywordStyle = [
      if (boldKeywords) 'bold',
      if (italicKeywords) 'italic',
    ].join(' ');
    return [
      if (!boldKeywords || !italicKeywords)
        {
          'scope': ['keyword', 'storage', 'storage.type', 'storage.modifier'],
          'settings': {'fontStyle': keywordStyle},
        },
      if (!italicComments)
        {
          'scope': ['comment', 'punctuation.definition.comment'],
          'settings': {'fontStyle': ''},
        },
    ];
  }
}
