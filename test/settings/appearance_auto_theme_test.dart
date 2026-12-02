import 'package:baocode/ide/ide_color_theme_picker.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/settings/pages/appearance_page.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpAppearance(
    WidgetTester tester,
    _FakeAutoThemes themes,
  ) async {
    tester.view.physicalSize = const Size(900, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = _StubSettings();
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: AppearanceSettingsPage(
            themes: themes,
            changes: themes,
            settings: settings,
          ),
        ),
      ),
    );
  }

  testWidgets(
    'preferred light and dark dropdowns appear only in Auto mode and update preferences',
    (tester) async {
      final themes = _FakeAutoThemes();
      addTearDown(themes.dispose);
      await pumpAppearance(tester, themes);

      expect(find.text('Preferred Light Theme'), findsNothing);
      expect(find.text('Preferred Dark Theme'), findsNothing);

      await themes.setColorTheme(IdeColorThemeController.autoId);
      await tester.pumpAndSettle();

      expect(find.text('Preferred Light Theme'), findsOneWidget);
      expect(find.text('Preferred Dark Theme'), findsOneWidget);

      // Select Solarized Light as preferred light theme.
      await tester.tap(find.byType(SettingsDropdown).at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Solarized Light').last);
      await tester.pumpAndSettle();
      expect(themes.preferredLightColorTheme, 'Solarized Light');

      // Select Dark Modern as preferred dark theme.
      await tester.tap(find.byType(SettingsDropdown).at(2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark Modern').last);
      await tester.pumpAndSettle();
      expect(themes.preferredDarkColorTheme, 'Dark Modern');

      // Leaving Auto hides both rows again.
      await themes.setColorTheme('Bao Dark');
      await tester.pumpAndSettle();
      expect(find.text('Preferred Light Theme'), findsNothing);
      expect(find.text('Preferred Dark Theme'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );
}

class _StubSettings extends UserSettings {
  _StubSettings() : super('/unused/settings.json');

  @override
  Future<void> update(String key, Object? value) async {}
}

class _FakeAutoThemes extends ChangeNotifier
    implements IdeColorThemeController, AutoColorThemePreferences {
  String _currentId = 'Bao Dark';
  String _preferredLight = 'Bao Light';
  String _preferredDark = 'Bao Dark';

  @override
  List<IdeColorThemeEntry> get colorThemes => const [
    IdeColorThemeEntry(
      id: 'Bao Light',
      label: 'Bao Light',
      type: ColorScheme.light,
    ),
    IdeColorThemeEntry(
      id: 'Solarized Light',
      label: 'Solarized Light',
      type: ColorScheme.light,
    ),
    IdeColorThemeEntry(
      id: 'Bao Dark',
      label: 'Bao Dark',
      type: ColorScheme.dark,
    ),
    IdeColorThemeEntry(
      id: 'Dark Modern',
      label: 'Dark Modern',
      type: ColorScheme.dark,
    ),
  ];

  @override
  String get colorThemeId => _currentId;

  @override
  String get preferredLightColorTheme => _preferredLight;

  @override
  String get preferredDarkColorTheme => _preferredDark;

  @override
  Future<void> setColorTheme(String settingsId, {bool preview = false}) async {
    _currentId = settingsId;
    notifyListeners();
  }

  @override
  Future<void> restoreColorThemePreview() async {}

  @override
  Future<void> setPreferredLightColorTheme(String settingsId) async {
    _preferredLight = settingsId;
    notifyListeners();
  }

  @override
  Future<void> setPreferredDarkColorTheme(String settingsId) async {
    _preferredDark = settingsId;
    notifyListeners();
  }
}
