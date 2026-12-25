import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/monaco/vs/workbench/services/themes/common/color_theme_data.dart';
import 'package:baocode/extensions/adapters/theme_extension_adapter.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('starts in the kept theme and loads it', () async {
    final kept = WorkbenchThemeService()..restore(setting: 'Bao Dark');
    await kept.initialize();
    final themes = WorkbenchThemeService()
      ..restore(setting: 'Bao Dark', data: kept.colorTheme.toStorage());
    expect(themes.colorThemeId, 'Bao Dark');
    expect(themes.colors.dark, isTrue);
    expect(themes.colors.get('editor.background'), isNotNull);
    final restored = themes.colorTheme;
    expect(restored.isLoaded, isFalse);

    await themes.initialize();
    expect(themes.colorTheme.isLoaded, isTrue);
    expect(themes.colorTheme.settingsId, 'Bao Dark');
    expect(
      themes.colors['editor.background'],
      WorkbenchColors(restored)['editor.background'],
    );
    final ids = [for (final theme in themes.colorThemes) theme.id];
    expect(ids, containsAll(['Bao Dark', 'Bao Light', 'Dark Modern']));
    // Not listed: the Bao themes' bases and the themes they replace.
    for (final gone in [
      'Dark 2026',
      'Light 2026',
      'Visual Studio Dark',
      'Monokai',
      'Abyss',
      'Quiet Light',
    ]) {
      expect(ids, isNot(contains(gone)));
    }
    expect(
      themes.colorThemes.firstWhere((t) => t.id == 'Bao Light').type,
      ColorScheme.light,
    );
  });

  test('extensions\' contributed colors resolve with their defaults, and go '
      'with them', () async {
    final themes = WorkbenchThemeService()..restore(setting: 'Bao Dark');
    await themes.initialize();
    var notified = 0;
    themes.addListener(() => notified++);
    final before = themes.colors;
    themes.setExtensionColors([
      [
        {
          'id': 'acme.errorForeground',
          'description': 'Error text.',
          'defaults': {'dark': '#ff6464', 'light': '#e45454'},
        },
        {
          'id': 'acme.linkForeground',
          'description': 'A link.',
          'defaults': {'dark': 'editorError.foreground', 'light': '#000000'},
        },
      ],
    ]);
    expect(notified, 1);
    expect(identical(themes.colors, before), isFalse);
    expect(themes.colors.get('acme.errorForeground'), const Color(0xffff6464));
    expect(
      themes.colors.get('acme.linkForeground'),
      themes.colors.get('editorError.foreground'),
    );
    // The same contributions again change nothing.
    themes.setExtensionColors([
      [
        {
          'id': 'acme.errorForeground',
          'description': 'Error text.',
          'defaults': {'dark': '#ff6464', 'light': '#e45454'},
        },
        {
          'id': 'acme.linkForeground',
          'description': 'A link.',
          'defaults': {'dark': 'editorError.foreground', 'light': '#000000'},
        },
      ],
    ]);
    expect(notified, 1);
    themes.setExtensionColors(const []);
    expect(themes.colors.get('acme.errorForeground'), isNull);
  });

  test('the initial colors paint until the theme loads', () async {
    final themes = WorkbenchThemeService()..restore(setting: 'Bao Light');
    expect(themes.colorThemeId, 'Bao Light');
    expect(
      themes.colors['editor.background'],
      const Color(0xFFFFFFFF),
      reason: 'COLOR_THEME_LIGHT_INITIAL_COLORS',
    );
    await themes.initialize();
    expect(themes.colorTheme.settingsId, 'Bao Light');
    expect(themes.colors.dark, isFalse);
  });

  test('links are in the theme\'s color: its link color, else its focus '
      'border\'s', () async {
    final kept = WorkbenchThemeService.instance;
    addTearDown(() => WorkbenchThemeService.instance = kept);
    Future<Color> accent(String setting) async {
      final themes = WorkbenchThemeService()..restore(setting: setting);
      await themes.initialize();
      WorkbenchThemeService.instance = themes;
      return AppColors.accent;
    }

    // Neither sets a link color: their focus borders'.
    expect(await accent('Kimbie Dark'), const Color(0xFFA57A4C));
    expect(await accent('Solarized Light'), const Color(0xFFB49471));
    expect(
      await accent('Bao Dark'),
      WorkbenchThemeService.instance.colors['textLink.foreground'],
    );
  });

  test('the chat input\'s outline is a step from its fill towards the '
      'text, of its hue, not the theme\'s border', () async {
    final kept = WorkbenchThemeService.instance;
    addTearDown(() => WorkbenchThemeService.instance = kept);
    final themes = WorkbenchThemeService()..restore(setting: 'Solarized Dark');
    await themes.initialize();
    WorkbenchThemeService.instance = themes;
    final line = HSVColor.fromColor(AppColors.bubbleBorder());
    final fill = HSVColor.fromColor(AppColors.bubbleFill);
    expect(AppColors.bubbleBorder(), isNot(AppColors.border));
    expect((line.hue - fill.hue).abs(), lessThan(15));
    expect(line.value, greaterThan(fill.value));
  });

  test('the line between the parts is the theme\'s, else where it would not '
      'show, the editor\'s foreground faintly', () async {
    final kept = WorkbenchThemeService.instance;
    addTearDown(() => WorkbenchThemeService.instance = kept);
    Future<Color> line(String setting) async {
      final themes = WorkbenchThemeService()..restore(setting: setting);
      await themes.initialize();
      WorkbenchThemeService.instance = themes;
      return AppColors.partBorder;
    }

    // Its side bar's border, as the theme has it.
    expect(await line('Dark Modern'), const Color(0xFF2B2B2B));
    // Its `surface.border`, apart from both backgrounds.
    expect(await line('Solarized Light'), const Color(0xFFDDD6C1));
    // Transparent.
    expect(await line('Red'), const Color(0xFFF8F8F8).withValues(alpha: 0.1));
    expect(
      await line('Tomorrow Night Blue'),
      const Color(0xFFFFFFFF).withValues(alpha: 0.1),
    );
  });

  test('a theme gone falls back to the default', () async {
    final themes = WorkbenchThemeService()..restore(setting: 'No Such Theme');
    await themes.initialize();
    expect(themes.colorTheme.settingsId, 'Bao Dark');
  });

  test('with no theme kept, Bao Dark is the default', () async {
    final themes = WorkbenchThemeService()..restore();
    expect(themes.colorThemeId, 'Bao Dark');
    await themes.initialize();
    expect(themes.colorTheme.settingsId, 'Bao Dark');
    expect(themes.colors.dark, isTrue);
  });

  test(
    'a kept theme no longer bundled falls back to its type\'s default',
    () async {
      // What an earlier build kept for Light (Visual Studio).
      const data =
          '{"id":"vs vscode-theme-defaults-themes-light_vs-json",'
          '"label":"Light (Visual Studio)","settingsId":"Visual Studio Light",'
          '"themeTokenColors":[],"semanticTokenRules":[],'
          '"extensionData":{"_extensionId":"vscode.theme-defaults"},'
          '"themeSemanticHighlighting":false,'
          '"colorMap":{"editor.background":"#ffffff"},"watch":false}';
      final themes = WorkbenchThemeService()
        ..restore(setting: 'Visual Studio Light', data: data);
      expect(themes.colorTheme.type, ColorScheme.light);
      await themes.initialize();
      expect(themes.colorTheme.settingsId, 'Bao Light');
    },
  );

  test('a kept theme since removed gives way to the Bao theme of its '
      'scheme', () async {
    // What an earlier build kept for Quiet Light, then its default.
    const data =
        '{"id":"vs vscode-theme-quietlight-themes-quietlight-color-theme-json",'
        '"label":"Quiet Light","settingsId":"Quiet Light",'
        '"themeTokenColors":[],"semanticTokenRules":[],'
        '"extensionData":{"_extensionId":"vscode.theme-quietlight"},'
        '"themeSemanticHighlighting":true,'
        '"colorMap":{"editor.background":"#f5f5f5"},"watch":false}';
    final light = WorkbenchThemeService()
      ..restore(setting: 'Quiet Light', data: data);
    expect(light.colorThemeId, 'Bao Light');
    await light.initialize();
    expect(light.colorTheme.settingsId, 'Bao Light');
    expect(light.colors.dark, isFalse);

    final dark = WorkbenchThemeService()..restore(setting: 'Monokai');
    await dark.initialize();
    expect(dark.colorTheme.settingsId, 'Bao Dark');
  });

  test('old setting ids are migrated', () {
    expect(migrateThemeSettingsId('Default Dark Modern'), 'Dark Modern');
    expect(migrateThemeSettingsId('VS Code Light'), 'Bao Light');
    expect(migrateThemeSettingsId('Light 2026'), 'Bao Light');
    expect(migrateThemeSettingsId('Quiet Light'), 'Bao Light');
    for (final dark in [
      'VS Code Dark',
      'Dark 2026',
      'Visual Studio Dark',
      'Monokai',
      'Abyss',
    ]) {
      expect(migrateThemeSettingsId(dark), 'Bao Dark');
    }
    expect(migrateThemeSettingsId('Kimbie Dark'), 'Kimbie Dark');
  });

  test('a choice is kept and restored on the next start', () async {
    final store = MemoryPreferenceStore({'kernel': 'kept'});
    final workspace = Workspace(preferences: store);
    await workspace.load();
    final themes = WorkbenchThemeService.instance..storage = workspace;
    var changes = 0;
    themes.addListener(() => changes++);

    // A preview shows the theme without keeping it.
    await themes.setColorTheme('Bao Light', preview: true);
    expect(themes.colorThemeId, 'Bao Light');
    expect(changes, 1);
    expect(store.preferences['colorTheme'], isNull);

    await themes.setColorTheme('Kimbie Dark');
    await pumpEventQueue();
    expect(themes.colorThemeId, 'Kimbie Dark');
    expect(store.preferences['colorTheme'], 'Kimbie Dark');
    expect(store.preferences['colorThemeData'], isA<String>());
    expect(store.preferences['kernel'], isNotNull);

    // The next run paints with it before reading any theme file.
    final next = Workspace(preferences: store);
    await next.load();
    final restarted = WorkbenchThemeService()
      ..restore(setting: next.colorThemeSetting, data: next.colorThemeData);
    expect(restarted.colorThemeId, 'Kimbie Dark');
    expect(restarted.colorTheme.isLoaded, isFalse);
    expect(
      restarted.colors['editor.background'],
      themes.colors['editor.background'],
    );
    expect(restarted.colorTheme.tokenColors, isNotEmpty);

    // Its type too: the window and Monarch's theme follow it.
    await themes.setColorTheme('Bao Light');
    await pumpEventQueue();
    final light = WorkbenchThemeService()
      ..restore(
        setting: store.preferences['colorTheme'] as String?,
        data: store.preferences['colorThemeData'] as String?,
      );
    expect(light.colorTheme.type, ColorScheme.light);
    expect(light.colors.dark, isFalse);
    workspace.dispose();
    next.dispose();
  });

  test('a theme kept before the preferences are read is not lost', () async {
    final store = MemoryPreferenceStore({'layout': 'ide'});
    final workspace = Workspace(preferences: store);
    final loading = workspace.load();
    workspace.storeColorTheme(setting: 'Dark Modern');
    await loading;
    await pumpEventQueue();
    expect(store.preferences['layout'], 'ide');
    expect(store.preferences['colorTheme'], 'Dark Modern');
    expect(workspace.colorThemeSetting, 'Dark Modern');
    workspace.dispose();
  });

  testWidgets('the scope rebuilds everything on a change', (tester) async {
    final themes = WorkbenchThemeService.instance;
    await tester.runAsync(themes.initialize);
    final seen = <Color>[];
    await tester.pumpWidget(
      WorkbenchThemeScope(builder: (_) => const _Probe()),
    );
    seen.add(_Probe.last!);
    await tester.runAsync(() => themes.setColorTheme('Bao Light'));
    await tester.pump();
    seen.add(_Probe.last!);
    expect(seen.first, isNot(seen.last));
    expect(seen.last, themes.colors['editor.background']);
  });

  testWidgets('so it does as what restyles notifies: a page a navigator '
      'keeps as well', (tester) async {
    final font = ValueNotifier(0);
    addTearDown(font.dispose);
    var builds = 0;
    await tester.pumpWidget(
      WorkbenchThemeScope(
        restyle: font,
        builder: (_) => MaterialApp(
          home: Builder(
            builder: (_) {
              builds++;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final before = builds;
    font.value++;
    await tester.pump();
    expect(builds, greaterThan(before));
  });

  test('refreshCustomizations publishes a new ColorThemeData snapshot on '
      'changes and is a no-op when unchanged', () async {
    final themes = WorkbenchThemeService()..restore(setting: 'Bao Dark');
    await themes.initialize();
    addTearDown(themes.dispose);

    final baseBg = themes.colors['editor.background'];
    final baseTheme = themes.colorTheme;
    var notifications = 0;
    themes.addListener(() => notifications++);

    var overrides = ThemeCustomizations.empty;
    themes.customizationsResolver = (_) => overrides;

    // Unchanged (empty -> empty): no notification, same objects.
    final cachedColors = themes.colors;
    themes.refreshCustomizations();
    expect(notifications, 0);
    expect(identical(themes.colorTheme, baseTheme), isTrue);
    expect(identical(themes.colors, cachedColors), isTrue);

    // Changing overrides produces a distinct ColorThemeData snapshot.
    overrides = const ThemeCustomizations(
      colors: {'editor.background': '#102030', 'focusBorder': 'invalid-hex'},
    );
    themes.refreshCustomizations();
    expect(notifications, 1);
    final customizedTheme = themes.colorTheme;
    expect(identical(customizedTheme, baseTheme), isFalse);
    expect(themes.colors['editor.background'], const Color(0xFF102030));
    expect(themes.colors['focusBorder'], isNot(const Color(0xFFFF0000)));

    // Calling refresh with equal overrides (different instances) is a no-op.
    overrides = ThemeCustomizations(
      colors: {'focusBorder': 'invalid-hex', 'editor.background': '#102030'},
    );
    final customColors = themes.colors;
    themes.refreshCustomizations();
    expect(notifications, 1);
    expect(identical(themes.colorTheme, customizedTheme), isTrue);
    expect(identical(themes.colors, customColors), isTrue);

    // Clearing overrides restores the base theme (distinct from snapshot).
    overrides = ThemeCustomizations.empty;
    themes.refreshCustomizations();
    expect(notifications, 2);
    expect(identical(themes.colorTheme, customizedTheme), isFalse);
    expect(identical(themes.colorTheme, baseTheme), isTrue);
    expect(themes.colors['editor.background'], baseBg);
  });

  test('missing focusBorder falls back to a saturated theme accent and '
      'derives a matching translucent selection background', () {
    final theme = ColorThemeData.createUnloadedThemeForThemeType(
      ColorScheme.light,
      {
        'sideBar.background': '#fcfcfc',
        'button.background': '#ff8a00',
        'textLink.foreground': '#ffb45b',
        'list.activeSelectionBackground': '#e7e5e4',
        'list.activeSelectionForeground': '#292524',
        'list.activeSelectionIconForeground': '#ffffff',
        'list.hoverBackground': '#e8e8e8',
      },
    );
    final colors = WorkbenchColors(theme);
    expect(colors.theme.defines('focusBorder'), isFalse);
    expect(colors['focusBorder'], const Color(0xFFFF8A00));
    expect(colors['list.focusOutline'], const Color(0xFFFF8A00));
    expect(colors['agentsChatInput.focusBorder'], const Color(0xFFFF8A00));
    // Active selection background is a clean luminous tint of the orange outline.
    final selBg = colors['list.activeSelectionBackground'];
    final selHsv = HSVColor.fromColor(selBg.withValues(alpha: 1));
    expect(selHsv.hue, closeTo(32.5, 2.0));
    expect(selHsv.value, greaterThanOrEqualTo(0.95));
    expect(selBg.a, closeTo(0.105, 0.02));
    // White icon on light selection surface is guarded to readable foreground.
    expect(
      colors['list.activeSelectionIconForeground'],
      const Color(0xFF292524),
    );
  });

  test('near-invisible hover and inactive selection surfaces are lifted and '
      'low-contrast inactive foregrounds fall back to readable text', () {
    final faintTheme = ColorThemeData.createUnloadedThemeForThemeType(
      ColorScheme.light,
      {
        'sideBar.background': '#fcfcfc',
        'foreground': '#292524',
        'list.hoverBackground': '#00000005',
        'list.inactiveSelectionBackground': '#f9f9f9',
      },
    );
    final colors = WorkbenchColors(faintTheme);
    expect(colors['list.hoverBackground'], isNot(const Color(0x05000000)));
    expect(
      colors['list.inactiveSelectionBackground'],
      isNot(const Color(0xFFF9F9F9)),
    );

    final lowContrastInactiveFg =
        ColorThemeData.createUnloadedThemeForThemeType(ColorScheme.light, {
          'sideBar.background': '#fbf1c7',
          'foreground': '#3c3836',
          'list.inactiveSelectionBackground': '#ebdbb280',
          'list.inactiveSelectionForeground': '#eee8d5',
        });
    expect(
      WorkbenchColors(
        lowContrastInactiveFg,
      )['list.inactiveSelectionForeground'],
      const Color(0xFF3C3836),
    );
  });

  test('selection background derives from the outline hue while preserving '
      'hand-tuned translucent themes and readable text', () {
    // Light Modern: keeps its #005FB8 outline and tints its grey fill to match.
    final lightModern = ColorThemeData.createUnloadedThemeForThemeType(
      ColorScheme.light,
      {
        'sideBar.background': '#f8f8f8',
        'foreground': '#3b3b3b',
        'focusBorder': '#005fb8',
        'list.focusAndSelectionOutline': '#005fb8',
        'list.activeSelectionBackground': '#e8e8e8',
        'list.activeSelectionForeground': '#000000',
        'list.hoverBackground': '#f2f2f2',
      },
    );
    final lmColors = WorkbenchColors(lightModern);
    expect(lmColors['list.focusAndSelectionOutline'], const Color(0xFF005FB8));
    final lmBg = lmColors['list.activeSelectionBackground'];
    final lmHsv = HSVColor.fromColor(lmBg.withValues(alpha: 1));
    // Light Modern lifts dark ink #005FB8 before blending so the blue channel
    // stays airy over #F8F8F8 instead of dragging down into grey-blue mud.
    expect(lmHsv.hue, closeTo(209.0, 2.0));
    expect(lmHsv.value, greaterThanOrEqualTo(0.95));
    expect(lmBg.a, closeTo(0.105, 0.02));
    final lmSurface = Color.alphaBlend(lmBg, const Color(0xFFF8F8F8));
    expect(lmSurface.b, greaterThanOrEqualTo(0xF8 / 255));
    expect(lmColors['list.activeSelectionForeground'], const Color(0xFF000000));

    // Hand-tuned translucent theme (Bao Light style) stays untouched.
    final baoLight = ColorThemeData.createUnloadedThemeForThemeType(
      ColorScheme.light,
      {
        'sideBar.background': '#f3f3f1',
        'foreground': '#292927',
        'focusBorder': '#c4975a',
        'list.focusOutline': '#e2b373',
        'list.activeSelectionBackground': '#e2b37338',
        'list.activeSelectionForeground': '#292927',
        'list.hoverBackground': '#25231e14',
      },
    );
    expect(
      WorkbenchColors(baoLight)['list.activeSelectionBackground'],
      const Color(0x38E2B373),
    );

    // Light pastel theme with white selection text guards text to dark fg.
    final oranji = ColorThemeData.createUnloadedThemeForThemeType(
      ColorScheme.light,
      {
        'sideBar.background': '#fafafa',
        'foreground': '#333333',
        'focusBorder': '#ff9940cc',
        'list.focusOutline': '#ff9940',
        'list.activeSelectionBackground': '#ff994099',
        'list.activeSelectionForeground': '#fffffd',
        'list.hoverBackground': '#ff994033',
      },
    );
    expect(
      WorkbenchColors(oranji)['list.activeSelectionForeground'],
      const Color(0xFF333333),
    );
  });

  test(
    'light resting selection outline softens harsh ink borders while keeping '
    'keyboard focus, Bao Light, and dark themes intact',
    () async {
      double contrast(Color a, Color b) {
        final la = a.computeLuminance();
        final lb = b.computeLuminance();
        final hi = la > lb ? la : lb;
        final lo = la > lb ? lb : la;
        return (hi + 0.05) / (lo + 0.05);
      }

      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()..restore(setting: 'Light Modern');
      WorkbenchThemeService.instance = themes;
      addTearDown(() {
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await themes.initialize();

      // Light Modern: keyboard focus keeps #005FB8; resting selection softens
      // from ~5.9:1 down to a crisp ~1.8:1 hairline over #F8F8F8.
      expect(
        IdeListColors.selectionOutline(focused: true),
        const Color(0xFF005FB8),
      );
      final lmResting = IdeListColors.selectionOutline(focused: false)!;
      final lmBg = themes.colors['sideBar.background'].withValues(alpha: 1);
      final lmRatio = contrast(Color.alphaBlend(lmResting, lmBg), lmBg);
      expect(lmRatio, inInclusiveRange(1.65, 2.0));

      // Bao Light's soft pastel border (#E2B373, ~1.73:1) stays untouched.
      await themes.setColorTheme('Bao Light');
      expect(
        IdeListColors.selectionOutline(focused: false),
        const Color(0xFFE2B373),
      );

      // Dark Modern keeps its outline unchanged in both states.
      await themes.setColorTheme('Dark Modern');
      expect(
        IdeListColors.selectionOutline(focused: false),
        IdeListColors.selectionOutline(focused: true),
      );
    },
  );
}

/// A const widget, which only an explicit rebuild builds again.
class _Probe extends StatelessWidget {
  const _Probe();

  static Color? last;

  @override
  Widget build(BuildContext context) {
    last = WorkbenchThemeService.instance.colors['editor.background'];
    return const SizedBox();
  }
}
