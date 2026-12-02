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
