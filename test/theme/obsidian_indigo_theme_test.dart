import 'package:baocode/ide/ide_color_theme_picker.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/settings/pages/appearance_page.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Obsidian Indigo loads as a dark color theme with expected palette tokens',
    () async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeDark);
      WorkbenchThemeService.instance = themes;
      addTearDown(() {
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await themes.initialize();

      final baoDarkEditorBg = themes.colors['editor.background'];

      await themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo);
      expect(themes.colorTheme.isLoaded, isTrue);
      expect(themes.colorTheme.settingsId, 'Obsidian Indigo');
      expect(themes.colorTheme.type, ColorScheme.dark);
      expect(themes.colors.dark, isTrue);

      expect(themes.colors['sideBar.background'], const Color(0xFF06070A));
      expect(themes.colors['statusBar.background'], const Color(0xFF06070A));
      expect(themes.colors['editor.background'], const Color(0xFF0E1015));
      expect(themes.colors['editor.foreground'], const Color(0xFFDCDEE6));
      expect(themes.colors['terminal.background'], const Color(0xFF0E1015));
      expect(themes.colors['button.background'], const Color(0xFF5E6AD2));
      expect(themes.colors['focusBorder'], const Color(0xB3808FFF));
      expect(
        themes.colors['textCodeBlock.background'],
        const Color(0xC7090B10),
      );
      expect(
        themes.colors['textPreformat.background'],
        const Color(0x17808FFF),
      );
      expect(themes.colors['chat.requestBorder'], const Color(0x12FFFFFF));

      await themes.setColorTheme(ThemeSettingDefaults.colorThemeDark);
      expect(themes.colorTheme.settingsId, ThemeSettingDefaults.colorThemeDark);
      expect(themes.colors['editor.background'], baoDarkEditorBg);
    },
  );

  test(
    'localizedColorThemeLabel and ideColorThemePick localize Obsidian Indigo',
    () async {
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      addTearDown(themes.dispose);
      await themes.initialize();

      final entry = themes.colorThemes.firstWhere(
        (item) => item.id == ThemeSettingDefaults.colorThemeObsidianIndigo,
      );
      expect(entry.label, 'Obsidian Indigo');
      expect(entry.type, ColorScheme.dark);

      expect(
        localizedColorThemeLabel(entry, AppLocalizationsEn()),
        'Obsidian Indigo (Alpha)',
      );
      expect(
        localizedColorThemeLabel(entry, AppLocalizationsZh()),
        '曜石靛光 (Alpha)',
      );

      final baoDarkEntry = themes.colorThemes.firstWhere(
        (item) => item.id == ThemeSettingDefaults.colorThemeDark,
      );
      expect(
        localizedColorThemeLabel(baoDarkEntry, AppLocalizationsEn()),
        'Bao Dark',
      );
      expect(
        localizedColorThemeLabel(baoDarkEntry, AppLocalizationsZh()),
        'Bao Dark',
      );

      final enPick = ideColorThemePick(themes, l10n: AppLocalizationsEn());
      final enItem = enPick.items.whereType<IdeQuickPickItem>().firstWhere(
        (item) => item.label == 'Obsidian Indigo (Alpha)',
      );
      expect(enItem.description, 'Obsidian Indigo');
      expect(enPick.activeItems?.single.label, 'Obsidian Indigo (Alpha)');

      final zhPick = ideColorThemePick(themes, l10n: AppLocalizationsZh());
      final zhItem = zhPick.items.whereType<IdeQuickPickItem>().firstWhere(
        (item) => item.label == '曜石靛光 (Alpha)',
      );
      expect(zhItem.description, 'Obsidian Indigo');
      expect(zhPick.activeItems?.single.label, '曜石靛光 (Alpha)');
    },
  );

  testWidgets(
    'AppearanceSettingsPage shows localized Obsidian Indigo display name',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(
          setting: ThemeSettingDefaults.colorThemeDark,
          brightness: Brightness.dark,
        );
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AppearanceSettingsPage(themes: themes, changes: themes),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Bao Dark'), findsOneWidget);

      await tester.runAsync(
        () =>
            themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      await tester.pumpAndSettle();

      expect(find.text('曜石靛光 (Alpha)'), findsOneWidget);
      expect(themes.colorTheme.settingsId, 'Obsidian Indigo');

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AppearanceSettingsPage(themes: themes, changes: themes),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Obsidian Indigo (Alpha)'), findsOneWidget);
    },
  );
}
