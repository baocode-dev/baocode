import 'package:bao_editor/monaco/vs/base/common/color.dart' as vs;
import 'package:bao_editor/monaco/vs/workbench/services/themes/common/color_theme_data.dart';
import 'package:baocode/extensions/adapters/theme_extension_adapter.dart';
import 'package:baocode/extensions/capabilities/capability_analysis.dart';
import 'package:baocode/extensions/vsix/extension_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeThemeAdapter implements ThemeExtensionAdapter {
  const _FakeThemeAdapter();

  @override
  String get extensionId => 'Example.theme-ext';

  @override
  bool get handlesCode => true;

  @override
  Set<String> get handledContributions => const {'configuration'};

  @override
  ThemeCustomizations resolve({
    required String themeId,
    required String themeLabel,
    required Map<String, Object?> settings,
  }) => ThemeCustomizations(
    colors: {
      if (settings['example.accent'] case final String hex) 'focusBorder': hex,
    },
  );
}

void main() {
  group('ThemeCustomizations.fromUserSettings', () {
    test(
      'merges global and theme-scoped color, token, and semantic overrides',
      () {
        final customizations = ThemeCustomizations.fromUserSettings(
          {
            'workbench.colorCustomizations': {
              'editor.background': '#111111',
              'statusBar.background': '#222222',
              '[Test Theme]': {'editor.background': '#333333'},
              '[Other Theme]': {'editor.background': '#444444'},
            },
            'editor.tokenColorCustomizations': {
              'textMateRules': [
                {
                  'scope': 'comment',
                  'settings': {'fontStyle': ''},
                },
              ],
              '[Test Theme]': {
                'textMateRules': [
                  {
                    'scope': 'keyword',
                    'settings': {'fontStyle': 'bold'},
                  },
                ],
              },
            },
            'editor.semanticTokenColorCustomizations': {
              'rules': {'variable.readonly': '#abcdef'},
              '[Test Theme]': {
                'rules': {'function': '#fedcba'},
              },
            },
          },
          themeId: 'Test Theme',
          themeLabel: 'Test Theme',
        );

        expect(customizations.colors, {
          'editor.background': '#333333',
          'statusBar.background': '#222222',
        });
        expect(customizations.tokenColors, hasLength(2));
        expect(customizations.semanticTokenColors, {
          'variable.readonly': '#abcdef',
          'function': '#fedcba',
        });
      },
    );
  });

  group('ColorThemeData customizations', () {
    test('overlays colors and tokens without mutating base theme', () {
      final theme = ColorThemeData.createLoadedEmptyTheme(
        'vs-dark test',
        'Test Theme',
      );
      theme.setCustomizations(
        colors: {'editor.background': '#123456'},
        tokenColors: [
          {
            'scope': 'comment',
            'settings': {'foreground': '#654321'},
          },
        ],
        semanticTokenColors: {'variable': '#abcdef'},
      );

      expect(theme.defines('editor.background'), isTrue);
      expect(
        theme.getColor('editor.background')?.toString(),
        vs.Color.fromHex('#123456').toString(),
      );
      expect(theme.colors['editor.background'], '#123456');
      expect(theme.tokenColors.any((r) => r.scope == 'comment'), isTrue);
      expect(theme.semanticTokenColors, hasLength(1));

      theme.clearCustomizations();
      expect(theme.defines('editor.background'), isFalse);
      expect(theme.semanticTokenColors, isEmpty);
    });

    test('ignores invalid hex color strings and falls back to base theme', () {
      final base = ColorThemeData.fromStorageData(
        '{"id":"vs-dark test","label":"Test Theme","settingsId":"Test Theme",'
        '"themeTokenColors":[],"semanticTokenRules":[],'
        '"themeSemanticHighlighting":false,'
        '"colorMap":{"editor.background":"#1e1e1e"},"watch":false}',
      )!;
      final baseBg = base.getColor('editor.background')!;

      base.setCustomizations(
        colors: {
          'editor.background': 'not-a-hex',
          'sideBar.background': '#gggggg',
          'panel.background': '',
          'statusBar.background': '#12',
          'focusBorder': '#00ffaa',
        },
        semanticTokenColors: {
          'variable': 'not-a-hex',
          'function': {'foreground': '#zzzzzz'},
          'keyword': {'foreground': 'invalid', 'bold': true},
          'type': '#112233',
        },
      );

      // Base theme color preserved (never Color.red).
      expect(base.defines('editor.background'), isTrue);
      expect(base.getColor('editor.background')?.toString(), baseBg.toString());
      expect(
        base.getColor('editor.background')?.toString(),
        isNot(vs.Color.red.toString()),
      );

      // Invalid custom-only colors are not reported as defined and never red.
      expect(base.defines('sideBar.background'), isFalse);
      expect(base.defines('panel.background'), isFalse);
      expect(base.defines('statusBar.background'), isFalse);
      expect(base.getColor('sideBar.background', useDefault: false), isNull);
      expect(base.colors.containsKey('sideBar.background'), isFalse);

      // Valid custom colors still apply.
      expect(base.defines('focusBorder'), isTrue);
      expect(
        base.getColor('focusBorder')?.toString(),
        vs.Color.fromHex('#00ffaa').toString(),
      );

      // Invalid semantic foregrounds are ignored rather than turning red.
      expect(base.semanticTokenColors.map((r) => r.selector), [
        'keyword',
        'type',
      ]);
      expect(base.semanticTokenColors.first.foreground, isNull);
      expect(
        base.semanticTokenColors.last.foreground?.toString(),
        vs.Color.fromHex('#112233').toString(),
      );
    });

    test(
      'withCustomizations returns a distinct snapshot without mutating base',
      () {
        final base = ColorThemeData.createLoadedEmptyTheme(
          'vs-dark test',
          'Test Theme',
        );
        final customized = base.withCustomizations(
          colors: {'editor.background': '#123456'},
        );

        expect(identical(base, customized), isFalse);
        expect(base.defines('editor.background'), isFalse);
        expect(customized.defines('editor.background'), isTrue);
        expect(
          customized.getColor('editor.background')?.toString(),
          vs.Color.fromHex('#123456').toString(),
        );
      },
    );
  });

  group('ThemeCustomizations equality', () {
    test('compares colors, tokenColors, and semanticTokenColors by value', () {
      const a = ThemeCustomizations(
        colors: {'editor.background': '#111111', 'focusBorder': '#222222'},
        tokenColors: [
          {
            'scope': ['comment', 'punctuation.definition.comment'],
            'settings': {'foreground': '#888888', 'fontStyle': 'italic'},
          },
        ],
        semanticTokenColors: {
          'variable': '#abcdef',
          'function': {'foreground': '#fedcba', 'bold': true},
        },
      );
      final b = ThemeCustomizations(
        colors: {'focusBorder': '#222222', 'editor.background': '#111111'},
        tokenColors: [
          {
            'scope': ['comment', 'punctuation.definition.comment'],
            'settings': {'fontStyle': 'italic', 'foreground': '#888888'},
          },
        ],
        semanticTokenColors: {
          'function': {'bold': true, 'foreground': '#fedcba'},
          'variable': '#abcdef',
        },
      );
      const different = ThemeCustomizations(
        colors: {'editor.background': '#999999'},
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(different)));
    });
  });

  group('ThemeExtensionAdapterRegistry', () {
    test('resolves overrides and upgrades capability analysis to full', () {
      final registry = ThemeExtensionAdapterRegistry([
        const _FakeThemeAdapter(),
      ]);
      final resolved = registry.resolve(
        extensionId: 'example.theme-ext',
        themeId: 'Example Dark',
        themeLabel: 'Example Dark',
        settings: {'example.accent': '#89b4fa'},
      );
      expect(resolved.colors, {'focusBorder': '#89b4fa'});

      final manifest = ExtensionManifestInfo.fromSource(
        ExtensionManifestSource(
          manifest: {
            'name': 'theme-ext',
            'publisher': 'Example',
            'version': '1.0.0',
            'main': 'dist/main.cjs',
            'contributes': {
              'themes': [
                {
                  'label': 'Example Dark',
                  'uiTheme': 'vs-dark',
                  'path': './themes/dark.json',
                },
              ],
              'configuration': {
                'title': 'Example',
                'properties': {
                  'example.accent': {'type': 'string', 'default': '#89b4fa'},
                },
              },
            },
          },
        ),
      );

      expect(
        analyzeExtensionCapabilities(
          manifest,
          adapters: ThemeExtensionAdapterRegistry(),
        ).level,
        ExtensionCapabilityLevel.partial,
      );
      expect(
        analyzeExtensionCapabilities(manifest, adapters: registry).level,
        ExtensionCapabilityLevel.full,
      );
    });
  });
}
