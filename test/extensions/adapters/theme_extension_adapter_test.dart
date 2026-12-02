import 'package:bao_editor/monaco/vs/base/common/color.dart' as vs;
import 'package:bao_editor/monaco/vs/workbench/services/themes/common/color_theme_data.dart';
import 'package:baocode/extensions/adapters/catppuccin_adapter.dart';
import 'package:baocode/extensions/adapters/theme_extension_adapter.dart';
import 'package:baocode/extensions/capabilities/capability_analysis.dart';
import 'package:baocode/extensions/vsix/extension_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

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
              '[Catppuccin Mocha]': {'editor.background': '#333333'},
              '[Other Theme]': {'editor.background': '#444444'},
            },
            'editor.tokenColorCustomizations': {
              'textMateRules': [
                {
                  'scope': 'comment',
                  'settings': {'fontStyle': ''},
                },
              ],
              '[Catppuccin Mocha]': {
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
              '[Catppuccin Mocha]': {
                'rules': {'function': '#fedcba'},
              },
            },
          },
          themeId: 'Catppuccin Mocha',
          themeLabel: 'Catppuccin Mocha',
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

  group('CatppuccinThemeAdapter & Registry', () {
    const adapter = CatppuccinThemeAdapter();

    test(
      'resolves accentColor, workbenchMode, extraBorders, and token styles',
      () {
        final result = adapter.resolve(
          themeId: 'Catppuccin Mocha',
          themeLabel: 'Catppuccin Mocha',
          settings: {
            'catppuccin.accentColor': 'blue',
            'catppuccin.workbenchMode': 'minimal',
            'catppuccin.extraBordersEnabled': true,
            'catppuccin.boldKeywords': false,
            'catppuccin.italicComments': false,
            'catppuccin.customUIColors': {
              'mocha': {'statusBar.foreground': 'peach'},
            },
          },
        );

        expect(result.colors['focusBorder'], '#89b4fa');
        expect(result.colors['selection.background'], '#89b4fa66');
        expect(result.colors['sideBar.background'], '#1e1e2e');
        expect(result.colors['sideBar.border'], '#313244');
        expect(result.colors['statusBar.foreground'], '#fab387');
        expect(result.tokenColors, hasLength(2));
      },
    );

    test('supports colorOverrides per flavor', () {
      final result = adapter.resolve(
        themeId: 'Catppuccin Frappé',
        themeLabel: 'Catppuccin Frappé',
        settings: {
          'catppuccin.colorOverrides': {
            'frappe': {'mauve': '#ff00ff'},
          },
        },
      );

      expect(result.colors['focusBorder'], '#ff00ff');
    });

    test('registry is pluggable and upgrades capability analysis to full', () {
      final manifest = ExtensionManifestInfo.fromSource(
        ExtensionManifestSource(
          manifest: {
            'name': 'catppuccin-vsc',
            'publisher': 'Catppuccin',
            'version': '3.19.0',
            'main': 'dist/main.cjs',
            'browser': 'dist/browser.cjs',
            'contributes': {
              'themes': [
                {
                  'label': 'Catppuccin Mocha',
                  'uiTheme': 'vs-dark',
                  'path': './themes/mocha.json',
                },
              ],
              'configuration': {
                'title': 'Catppuccin',
                'properties': {
                  'catppuccin.accentColor': {
                    'type': 'string',
                    'default': 'mauve',
                  },
                },
              },
            },
          },
        ),
      );

      final withoutAdapter = analyzeExtensionCapabilities(
        manifest,
        adapters: ThemeExtensionAdapterRegistry(),
      );
      expect(withoutAdapter.level, ExtensionCapabilityLevel.partial);

      final withAdapter = analyzeExtensionCapabilities(
        manifest,
        adapters: ThemeExtensionAdapterRegistry.withDefaults(),
      );
      expect(withAdapter.level, ExtensionCapabilityLevel.full);
      expect(withAdapter.findings, isEmpty);
    });
  });
}
