import 'package:baocode/extensions/adapters/catppuccin_adapter.dart';
import 'package:baocode/extensions/adapters/theme_extension_adapter.dart';
import 'package:baocode/extensions/capabilities/capability_analysis.dart';
import 'package:baocode/extensions/vsix/extension_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CatppuccinThemeAdapter', () {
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

    test(
      'default registry upgrades Catppuccin capability analysis to full',
      () {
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

        expect(
          analyzeExtensionCapabilities(
            manifest,
            adapters: ThemeExtensionAdapterRegistry.withDefaults(),
          ).level,
          ExtensionCapabilityLevel.full,
        );
      },
    );
  });
}
