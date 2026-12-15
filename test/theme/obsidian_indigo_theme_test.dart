import 'dart:ui' show ImageByteFormat, PointerDeviceKind;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

import 'package:baocode/chat/panels/interaction_panel.dart';
import 'package:baocode/chat/panels/panel_card.dart';
import 'package:baocode/chat/panels/reply_suggestion_bar.dart';
import 'package:baocode/chat/widgets/activity_row.dart';
import 'package:baocode/chat/widgets/inline_code.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/chat/widgets/step_header.dart';
import 'package:baocode/chat/widgets/thinking_spark.dart';
import 'package:baocode/ide/ide_back_button.dart';
import 'package:baocode/ide/ide_breadcrumbs.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_color_theme_picker.dart';
import 'package:baocode/ide/ide_command_center.dart';
import 'package:baocode/ide/ide_dialog.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_list.dart';
import 'package:baocode/ide/ide_menu.dart';
import 'package:baocode/ide/ide_modal.dart';
import 'package:baocode/ide/ide_quick_input.dart';
import 'package:baocode/ide/ide_speed_search.dart';
import 'package:baocode/ide/ide_status_bar.dart';
import 'package:baocode/ide/ide_step_slider.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/ide/markdown/markdown_task_box.dart';
import 'package:baocode/ide/selection_bubble.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/settings/pages/appearance_page.dart';
import 'package:baocode/settings/pages/model_dialogs.dart';
import 'package:baocode/settings/pages/models_page.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:baocode/settings/pages/settings_widgets.dart';
import 'package:baocode/settings/settings_dialog.dart';
import 'package:baocode/sidebar/sidebar_menu.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/workspace/workspace_page_header.dart';
import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Obsidian Indigo loads, localizes name, and scopes surface style',
    () async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()..restore(setting: 'Bao Dark');
      WorkbenchThemeService.instance = themes;
      addTearDown(() {
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await themes.initialize();

      expect(ThemeSurfaceStyle.current, isNull);

      await themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo);
      expect(themes.colorTheme.settingsId, 'Obsidian Indigo');
      expect(themes.colorTheme.type, ColorScheme.dark);
      expect(themes.colors['sideBar.background'], const Color(0xFF06070A));
      expect(themes.colors['editor.background'], const Color(0xFF0E1015));
      expect(ThemeSurfaceStyle.current, same(ThemeSurfaceStyle.obsidianIndigo));

      final entry = themes.colorThemes.firstWhere(
        (item) => item.id == ThemeSettingDefaults.colorThemeObsidianIndigo,
      );
      expect(
        localizedColorThemeLabel(entry, AppLocalizationsZh()),
        '曜石靛光 (Alpha)',
      );
      expect(
        localizedColorThemeLabel(entry, AppLocalizationsEn()),
        'Obsidian Indigo (Alpha)',
      );

      // Switching away immediately short-circuits optional surface style.
      await themes.setColorTheme(ThemeSettingDefaults.colorThemeDark);
      expect(ThemeSurfaceStyle.current, isNull);
    },
  );

  test('SpecularMetrics scales down tightly for micro controls', () {
    final micro = SpecularMetrics.resolve(
      SpecularScale.micro,
      const Size(23, 22),
      selected: false,
    );
    final compact = SpecularMetrics.resolve(
      SpecularScale.compact,
      const Size(220, 26),
      selected: false,
    );
    final selectedCompact = SpecularMetrics.resolve(
      SpecularScale.compact,
      const Size(220, 26),
      selected: true,
    );
    final surface = SpecularMetrics.resolve(
      SpecularScale.surface,
      const Size(640, 480),
      selected: false,
    );

    // Micro controls stay tight so edge glow remains directional and subtle.
    expect(micro.radius, lessThan(22));
    expect(micro.radius, greaterThanOrEqualTo(12));
    expect(micro.strokeWidth, lessThan(compact.strokeWidth));
    expect(micro.peakAlpha, lessThan(compact.peakAlpha));
    expect(micro.restRimAlpha, 0.0);

    // Selected compact rows suppress static rest rim to prevent border thickening.
    expect(selectedCompact.restRimAlpha, 0.0);
    expect(selectedCompact.peakAlpha, greaterThan(compact.peakAlpha));

    // Surface cards get wider soft specular sweep.
    expect(surface.radius, greaterThan(compact.radius));
  });

  testWidgets('OpticalHoverRim measures and positions its padded child', (
    tester,
  ) async {
    const surfaceKey = ValueKey('surface');
    const childKey = ValueKey('child');
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: IntrinsicWidth(
            child: OpticalHoverRim(
              key: surfaceKey,
              height: 50,
              alignment: AlignmentDirectional.topEnd,
              padding: const EdgeInsetsDirectional.fromSTEB(7, 10, 13, 4),
              child: const SizedBox(key: childKey, width: 40, height: 24),
            ),
          ),
        ),
      ),
    );

    final surfaceFinder = find.byKey(surfaceKey);
    final childFinder = find.byKey(childKey);
    final surface = tester.renderObject<RenderOpticalBox>(surfaceFinder);
    expect(surface.getMinIntrinsicWidth(double.infinity), 60);
    expect(surface.getMaxIntrinsicHeight(60), 50);
    expect(surface.getDryLayout(const BoxConstraints()), const Size(60, 50));
    expect(tester.getSize(surfaceFinder), const Size(60, 50));
    expect(tester.getSize(childFinder), const Size(40, 24));
    expect(
      tester.getTopLeft(childFinder) - tester.getTopLeft(surfaceFinder),
      const Offset(13, 10),
    );
  });

  testWidgets('Obsidian Indigo outlines a focused row without selection', (
    tester,
  ) async {
    final previous = WorkbenchThemeService.instance;
    final themes = WorkbenchThemeService()
      ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
    WorkbenchThemeService.instance = themes;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await tester.runAsync(themes.initialize);

    Future<void> pumpRow({required bool focused}) => tester.pumpWidget(
      MaterialApp(
        home: IdeListRow(
          selected: false,
          focusedItem: true,
          focused: focused,
          builder: (_, _) => const Text('File'),
        ),
      ),
    );
    final focusColor = themes.colors.get('list.focusOutline');
    expect(focusColor, isNotNull);
    final outline = find.descendant(
      of: find.byType(IdeListRow),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.position == DecorationPosition.foreground &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border ==
                Border.all(color: focusColor!),
      ),
    );
    await pumpRow(focused: true);
    expect(outline, findsOneWidget);
    await pumpRow(focused: false);
    expect(outline, findsNothing);
  });

  testWidgets(
    'shared modal and workspace search use the active optical style',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      final controller = TextEditingController();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
        controller.dispose();
      });
      await tester.runAsync(themes.initialize);

      var closed = false;
      Future<void> pumpModal() => tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: IdeModal(
            title: 'Workspace',
            onClose: () => closed = true,
            actions: [TextButton(onPressed: () {}, child: const Text('Apply'))],
            child: WorkspaceSearchField(
              controller: controller,
              placeholder: 'Find',
            ),
          ),
        ),
      );
      await pumpModal();
      expect(find.byType(OpticalDialogSurface), findsOneWidget);
      expect(find.byType(OpticalInputSurface), findsOneWidget);
      expect(find.text('Apply'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pumpAndSettle();
      expect(controller.text, 'needle');
      final searchRim = find.descendant(
        of: find.byType(OpticalInputSurface),
        matching: find.byType(OpticalHoverRim),
      );
      expect(tester.widget<OpticalHoverRim>(searchRim).selected, isTrue);
      await tester.tap(find.byType(IdeModalCloseButton));
      expect(closed, isTrue);

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await pumpModal();
      expect(find.byType(OpticalDialogSurface), findsNothing);
      expect(find.byType(OpticalInputSurface), findsNothing);
    },
  );

  testWidgets(
    'OpticalHoverRim paints without rebuilding child and OpticalRunningBorder '
    'is idle at rest and under reduced motion',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      var builds = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: OpticalHoverRim(
              scale: SpecularScale.micro,
              borderRadius: BorderRadius.circular(5),
              child: Builder(
                builder: (context) {
                  builds++;
                  return const SizedBox(width: 24, height: 24);
                },
              ),
            ),
          ),
        ),
      );
      expect(builds, 1);

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      await pointer.moveTo(tester.getCenter(find.byType(OpticalHoverRim)));
      await tester.pump();
      await pointer.moveTo(
        tester.getCenter(find.byType(OpticalHoverRim)) + const Offset(6, 2),
      );
      await tester.pump();
      await pointer.removePointer();
      await tester.pumpAndSettle();
      // Hover tracking must not rebuild child widgets, and settles to 0 fps.
      expect(builds, 1);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Running border at rest schedules no animation frames.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: false),
            child: OpticalRunningBorder(
              running: false,
              focused: true,
              borderRadius: BorderRadius.circular(12),
              child: const SizedBox(width: 200, height: 60),
            ),
          ),
        ),
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Under disableAnimations, running border and 5x5 spark both stay still.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Column(
              children: [
                OpticalRunningBorder(
                  running: true,
                  focused: false,
                  borderRadius: BorderRadius.circular(12),
                  child: const SizedBox(width: 200, height: 60),
                ),
                const ThinkingSpark(size: 15),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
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
    },
  );

  testWidgets(
    'Optical surface widgets and themed chat details render cleanly across '
    'Obsidian Indigo and Bao Dark',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      // Verify updated Obsidian Indigo token overrides are loaded.
      expect(
        themes.colors['textCodeBlock.background'],
        const Color(0xC7090B10),
      );
      expect(
        themes.colors['textPreformat.background'],
        const Color(0x17808FFF),
      );
      expect(themes.colors['chat.requestBorder'], const Color(0x12FFFFFF));

      final style = ThemeSurfaceStyle.current!;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: false),
            child: OpticalAmbientBackdrop(
              child: OpticalCardSurface(
                style: style,
                frosted: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const OpticalFadeDivider(),
                    OpticalHoverRim(
                      scale: SpecularScale.compact,
                      selected: true,
                      showLeftSelectionArc: true,
                      borderRadius: BorderRadius.circular(8),
                      child: const SizedBox(width: 180, height: 28),
                    ),
                    OpticalRunningBorder(
                      running: true,
                      focused: false,
                      borderRadius: BorderRadius.circular(12),
                      child: const SizedBox(width: 240, height: 64),
                    ),
                    const InlineCodeText(
                      TextSpan(
                        children: [
                          TextSpan(text: 'Check '),
                          InlineCodeSpan(text: 'optical_rim.dart'),
                        ],
                      ),
                    ),
                    const ShimmerText('思考中'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);

      // Switch to Bao Dark and verify clean fallback without throwing.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: OpticalAmbientBackdrop(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                OpticalFadeDivider(),
                InlineCodeText(
                  TextSpan(
                    children: [InlineCodeSpan(text: 'plain_theme.dart')],
                  ),
                ),
                ShimmerText('Thinking'),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(ThemeSurfaceStyle.current, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SettingsDialog switches sections and ModelsSettingsPage adds providers '
    'cleanly under Obsidian Indigo',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      final providers = ModelProviders.memory();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        providers.dispose();
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsDialog(
            section: SettingsSection.appearance,
            pageBuilder: (context, section) => switch (section) {
              SettingsSection.appearance => AppearanceSettingsPage(
                themes: themes,
                changes: themes,
              ),
              SettingsSection.models => ModelsSettingsPage(
                providers: providers,
                featured: Future.value(const []),
              ),
              _ => Center(child: Text(section.name)),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Models section via the optical nav item.
      await tester.tap(find.text('模型'));
      await tester.pumpAndSettle();
      expect(find.byType(ModelsSettingsPage), findsOneWidget);

      // Click Add Provider button and verify provider detail page opens.
      final l10n = AppLocalizationsZh();
      final addButton = find.text(l10n.modelsAddProvider).last;
      await tester.ensureVisible(addButton);
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(providers.providers.length, 1);
      expect(find.byType(ProviderSettingsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'IslandTabbedCard sync scope, OpticalFrostedSurface, PixelLoader, and '
    'upstream floating bars work cleanly under Obsidian Indigo and short-circuit '
    'on Bao Dark',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      expect(
        PixelLoader.defaultColor,
        ThemeSurfaceStyle.obsidianIndigo.pixelLoaderColor,
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: IslandTabbedCard(
                    tabsHeight: 34,
                    color: const Color(0xFF0E1015),
                    tabs: Row(
                      children: [
                        IslandTab(
                          active: true,
                          atStart: true,
                          color: const Color(0xFF0E1015),
                          onTap: () {},
                          builder: (context, fg) => Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text('Files', style: TextStyle(color: fg)),
                          ),
                        ),
                        IslandTab(
                          active: false,
                          color: const Color(0xFF0E1015),
                          onTap: () {},
                          builder: (context, fg) => Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text('Changes', style: TextStyle(color: fg)),
                          ),
                        ),
                      ],
                    ),
                    body: const Center(child: Text('Tree')),
                  ),
                ),
                SelectionBubble(
                  children: [
                    SelectionBubbleButton(
                      icon: Icons.copy,
                      label: 'Copy',
                      onTap: () {},
                    ),
                  ],
                ),
                ReplySuggestionBar(
                  suggestions: const ['Continue', 'Verify tests'],
                  picked: const ['Continue'],
                  onPick: (_) {},
                  onToggle: (_) {},
                  onSend: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Frosted backdrop filter is active on floating bars in Obsidian Indigo.
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byType(OpticalSyncScope), findsOneWidget);

      // Move pointer across synced tabbed card and exit; settle back to 0 fps.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('Files')));
      await tester.pump(const Duration(milliseconds: 220));
      await mouse.moveTo(tester.getCenter(find.text('Changes')));
      await tester.pump(const Duration(milliseconds: 220));
      await mouse.moveTo(const Offset(1, 1));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Switch back to Bao Dark: PixelLoader & SelectionBubble short-circuit.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      expect(
        PixelLoader.defaultColor,
        isNot(ThemeSurfaceStyle.obsidianIndigo.pixelLoaderColor),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionBubble(
              children: [
                SelectionBubbleButton(
                  icon: Icons.copy,
                  label: 'Copy',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Fast same-frame pointer sweep across OpticalHoverRim rows leaves zero '
    'stuck hover glow pixels',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      final boundaryKey = GlobalKey();
      const bgColor = Color(0xFF0E1015);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: bgColor,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 3; i++)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: OpticalHoverRim(
                            key: ValueKey('row-$i'),
                            scale: SpecularScale.compact,
                            borderRadius: BorderRadius.circular(6),
                            child: const SizedBox(width: 180, height: 24),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<List<int>> snapshotBytes() async {
        final ro =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await tester.runAsync(() => ro.toImage());
        final data = await tester.runAsync(
          () => image!.toByteData(format: ImageByteFormat.rawRgba),
        );
        image!.dispose();
        return data!.buffer.asUint8List().toList();
      }

      final baseline = await snapshotBytes();

      // Rapidly sweep across all 3 rows without pumping between enter & exit
      // (reproduces the same-frame value==0.0 stuck-fade regression).
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      for (var i = 0; i < 3; i++) {
        await mouse.moveTo(tester.getCenter(find.byKey(ValueKey('row-$i'))));
      }
      await mouse.moveTo(const Offset(1, 1));
      await mouse.removePointer();
      // Advance well past the 165ms fade duration to verify nothing ran up to 1.0.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(tester.binding.hasScheduledFrame, isFalse);
      final afterSweep = await snapshotBytes();
      expect(afterSweep, equals(baseline));
    },
  );

  testWidgets('OpticalOutsetShadow keeps translucent interiors un-darkened, '
      'surface OpticalHoverRim isolates child repaints, and sweep running '
      'border paints cleanly across all phases', (tester) async {
    final previous = WorkbenchThemeService.instance;
    final themes = WorkbenchThemeService()
      ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
    WorkbenchThemeService.instance = themes;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await tester.runAsync(themes.initialize);

    final style = ThemeSurfaceStyle.obsidianIndigo;

    // 1. Outset shadow must NEVER darken the interior of a transparent glass box.
    final shadowKey = GlobalKey();
    const backing = Color(0xFF222844);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: shadowKey,
            child: ColoredBox(
              color: backing,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: OpticalOutsetShadow(
                  borderRadius: BorderRadius.circular(10),
                  shadows: style.elev3Shadows,
                  child: const SizedBox(width: 80, height: 40),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final ro =
        shadowKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await tester.runAsync(() => ro.toImage());
    final byteData = await tester.runAsync(
      () => image!.toByteData(format: ImageByteFormat.rawRgba),
    );
    final w = image!.width;
    final h = image.height;
    image.dispose();
    final centerIdx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
    final pixels = byteData!.buffer.asUint8List();
    expect(pixels[centerIdx], 0x22);
    expect(pixels[centerIdx + 1], 0x28);
    expect(pixels[centerIdx + 2], 0x44);

    // 2. Moving cursor along a surface OpticalHoverRim must not repaint its child.
    var childPaints = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: OpticalHoverRim(
            scale: SpecularScale.surface,
            borderRadius: BorderRadius.circular(12),
            showStaticRim: true,
            child: SizedBox(
              width: 480,
              height: 360,
              child: CustomPaint(
                painter: _CountingPainter(() => childPaints++),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(childPaints, 1);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    final topLeft = tester.getTopLeft(find.byType(OpticalHoverRim));
    for (var step = 0; step < 5; step++) {
      await mouse.moveTo(topLeft + Offset(12.0 + step * 15, 6.0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await mouse.removePointer();
    await tester.pumpAndSettle();
    // Child stayed cached in its own RepaintBoundary throughout cursor motion.
    expect(childPaints, 1);

    // 3. Hardware sweep OpticalRunningBorder renders cleanly across phases.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Center(
            child: OpticalRunningBorder(
              running: true,
              focused: true,
              borderRadius: BorderRadius.circular(12),
              child: const SizedBox(width: 560, height: 96),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 650));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('Deep UI surfaces (OpticalDialogSurface, PanelCard, form controls, '
      'StepBody, IdeSpeedSearchField) adopt optical styling under Obsidian '
      'Indigo and short-circuit cleanly under Bao Dark', (tester) async {
    final previous = WorkbenchThemeService.instance;
    final themes = WorkbenchThemeService()
      ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
    WorkbenchThemeService.instance = themes;
    final inputController = TextEditingController(text: 'hello');
    addTearDown(() async {
      inputController.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await tester.runAsync(themes.initialize);

    Widget buildDeepSuite() => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OpticalDialogSurface.wrap(
                width: 360,
                padding: const EdgeInsets.all(12),
                withMaterial: true,
                fallback: (child) => Container(
                  key: const ValueKey('dialog-fallback'),
                  width: 360,
                  padding: const EdgeInsets.all(12),
                  child: child,
                ),
                child: const Text('Modal surface'),
              ),
              const SizedBox(height: 8),
              PanelCard(
                highlighted: true,
                header: const Text('Approval'),
                child: const Text('Run command'),
              ),
              const SizedBox(height: 8),
              IdeInputBox(
                controller: inputController,
                placeholder: 'Filter...',
                toggles: [
                  IdeInputToggle(
                    icon: Icons.text_fields,
                    tooltip: 'Case',
                    checked: true,
                    onChanged: (_) {},
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  IdeSwitch(
                    value: true,
                    onChanged: (_) {},
                    semanticLabel: 'Toggle',
                  ),
                  const SizedBox(width: 8),
                  SettingsDropdown(
                    current: 'Obsidian Indigo',
                    semanticLabel: 'Theme',
                    entries: () => const [IdeMenuAction('Obsidian Indigo')],
                  ),
                  const SizedBox(width: 8),
                  const IdeKeycap('⌘K'),
                ],
              ),
              const SizedBox(height: 8),
              IdeCheckbox(
                label: 'Remember choice',
                checked: true,
                onChanged: () {},
              ),
              IdeStepSlider(
                step: 2,
                count: 4,
                semanticLabel: 'Zoom',
                onChanged: (_) {},
              ),
              IdeSpeedSearchField(
                query: 'theme',
                found: 3,
                total: 10,
                onClear: () {},
              ),
              const StepBody(child: Text('Command output')),
            ],
          ),
        ),
      ),
    );

    // Obsidian Indigo: optical dialogs & frosted panels active, 0 fps at rest.
    await tester.pumpWidget(buildDeepSuite());
    await tester.pumpAndSettle();
    expect(find.byType(OpticalDialogSurface), findsNWidgets(2));
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    expect(find.byKey(const ValueKey('dialog-fallback')), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);

    // Switch to Bao Dark: zero OpticalDialogSurface, zero BackdropFilter, fallback used.
    await tester.runAsync(
      () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
    );
    await tester.pumpWidget(buildDeepSuite());
    await tester.pumpAndSettle();
    expect(find.byType(OpticalDialogSurface), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byKey(const ValueKey('dialog-fallback')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ActivityRow and ShimmerText share optical indigo shimmer under Obsidian '
    'Indigo, freeze under reduced motion, and short-circuit on Bao Dark',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      final grad = ThemeSurfaceStyle.obsidianIndigo.shimmerGradient(
        const Duration(milliseconds: 900),
        base: const Color(0xFF8C93A3),
        still: false,
      );
      expect(
        grad.colors,
        contains(ThemeSurfaceStyle.obsidianIndigo.shimmerAccentColor),
      );
      expect(
        grad.colors,
        contains(ThemeSurfaceStyle.obsidianIndigo.shimmerPeakColor),
      );

      Widget buildRow({required bool reducedMotion}) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reducedMotion),
          child: const Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ActivityRow(label: 'Planning next move'),
                ShimmerText('Thinking'),
              ],
            ),
          ),
        ),
      );

      // 1. Obsidian Indigo active: ActivityRow applies srcATop shimmer mask.
      await tester.pumpWidget(buildRow(reducedMotion: false));
      await tester.pump(const Duration(milliseconds: 400));
      final activityMasks = tester.widgetList<ShaderMask>(
        find.descendant(
          of: find.byType(ActivityRow),
          matching: find.byType(ShaderMask),
        ),
      );
      expect(activityMasks.length, 1);
      expect(activityMasks.single.blendMode, BlendMode.srcATop);
      expect(tester.takeException(), isNull);

      // 2. Reduced motion: ActivityRow degrades to static text with 0 fps.
      await tester.pumpWidget(buildRow(reducedMotion: true));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ActivityRow),
          matching: find.byType(ShaderMask),
        ),
        findsNothing,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 3. Bao Dark: ActivityRow short-circuits with zero ShaderMask.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildRow(reducedMotion: false));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
          of: find.byType(ActivityRow),
          matching: find.byType(ShaderMask),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Flat menu triggers, secondary dialogs, inputs, switches, and menus '
      'apply hierarchical optical speculars under Obsidian Indigo and '
      'short-circuit cleanly on Bao Dark', (tester) async {
    final previous = WorkbenchThemeService.instance;
    final themes = WorkbenchThemeService()
      ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
    WorkbenchThemeService.instance = themes;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await tester.runAsync(themes.initialize);

    final inputController = TextEditingController();
    addTearDown(inputController.dispose);

    Widget buildHierarchySuite() => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsDropdown(
                current: 'Obsidian Indigo',
                semanticLabel: 'Color Theme',
                width: 220,
                entries: () => [
                  IdeMenuAction('Obsidian Indigo', checked: true),
                  const IdeMenuAction('Bao Dark'),
                ],
              ),
              const SizedBox(height: 8),
              IdeSwitch(
                value: true,
                onChanged: (_) {},
                semanticLabel: 'Window Blur',
              ),
              const SizedBox(height: 8),
              IdeBackButton(label: 'Back', onTap: () {}),
              const SizedBox(height: 8),
              PanelButton(label: 'Allow', primary: true, onTap: () {}),
              const SizedBox(height: 8),
              IdeSpeedSearchField(
                query: 'qss',
                found: 0,
                total: 1,
                onClear: () {},
              ),
              const SizedBox(height: 8),
              SidebarMenu(
                items: () => [
                  SidebarMenuItem('Open', onSelected: () {}),
                  SidebarMenuItem(
                    'Delete',
                    destructive: true,
                    onSelected: () {},
                  ),
                ],
                builder: (context, menu) => GestureDetector(
                  onTap: menu.open,
                  child: const Text('Menu Trigger'),
                ),
              ),
              const SizedBox(height: 8),
              OpticalDialogSurface.wrap(
                width: 300,
                padding: const EdgeInsets.all(12),
                fallback: (child) => Container(
                  key: const ValueKey('sub-fallback'),
                  child: child,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Secondary Dialog'),
                    if (ThemeSurfaceStyle.current case final style?)
                      OpticalInputSurface(
                        style: style,
                        focused: true,
                        child: TextField(controller: inputController),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // 1. Obsidian Indigo active:
    await tester.pumpWidget(buildHierarchySuite());
    await tester.pumpAndSettle();

    // SettingsDropdown stays flat at rest (no static rim, inner highlight,
    // outset shadow, or filled container gradient) while keeping hover rim.
    final dropdownRim = tester.widget<OpticalHoverRim>(
      find.descendant(
        of: find.byType(SettingsDropdown),
        matching: find.byType(OpticalHoverRim),
      ),
    );
    expect(dropdownRim.enabled, isTrue);
    expect(dropdownRim.showStaticRim, isFalse);
    expect(dropdownRim.showInnerTopHighlight, isFalse);
    expect(dropdownRim.outsetShadows, isNull);
    final dropdownBox = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byType(SettingsDropdown),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final dropdownDeco = dropdownBox.decoration! as BoxDecoration;
    expect(dropdownDeco.gradient, isNull);
    expect(dropdownDeco.border, isNull);

    // Secondary OpticalDialogSurface enables surface-tier specular rim.
    final dialogRim = tester.widget<OpticalHoverRim>(
      find
          .descendant(
            of: find.byType(OpticalDialogSurface),
            matching: find.byType(OpticalHoverRim),
          )
          .first,
    );
    expect(dialogRim.enabled, isTrue);
    expect(dialogRim.scale, SpecularScale.surface);

    // IdeSwitch, IdeBackButton, PanelButton, IdeSpeedSearchField, and
    // OpticalInputSurface all mount enabled OpticalHoverRims at 0 fps rest.
    final switchRim = tester.widget<OpticalHoverRim>(
      find.descendant(
        of: find.byType(IdeSwitch),
        matching: find.byType(OpticalHoverRim),
      ),
    );
    expect(switchRim.enabled, isTrue);
    expect(switchRim.scale, SpecularScale.micro);
    expect(
      find.descendant(
        of: find.byType(IdeBackButton),
        matching: find.byType(OpticalHoverRim),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(PanelButton),
        matching: find.byType(OpticalHoverRim),
      ),
      findsOneWidget,
    );
    final speedRim = tester.widget<OpticalHoverRim>(
      find
          .descendant(
            of: find.byType(IdeSpeedSearchField),
            matching: find.byType(OpticalHoverRim),
          )
          .first,
    );
    expect(speedRim.enabled, isTrue);
    expect(speedRim.scale, SpecularScale.compact);
    expect(find.byType(OpticalInputSurface), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);

    // Open SidebarMenu and verify frosted surface + surface specular rim.
    await tester.tap(find.text('Menu Trigger'));
    await tester.pumpAndSettle();
    expect(find.byType(OpticalFrostedSurface), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    // Dismiss menu before switching themes.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // 2. Switch to Bao Dark: every optical rim/surface short-circuits cleanly.
    await tester.runAsync(
      () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
    );
    await tester.pumpWidget(buildHierarchySuite());
    await tester.pumpAndSettle();
    expect(find.byType(OpticalHoverRim), findsNothing);
    expect(find.byType(OpticalDialogSurface), findsNothing);
    expect(find.byType(OpticalInputSurface), findsNothing);
    expect(find.byType(OpticalFrostedSurface), findsNothing);
    expect(find.byKey(const ValueKey('sub-fallback')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'OpticalControlSurface covers all 7 tiers, press micro-scale respects '
    'reduced motion, newly covered controls render cleanly under Obsidian '
    'Indigo, and Bao Dark short-circuits with zero optical overhead',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      final nav = ValueNotifier((back: true, forward: false));
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        nav.dispose();
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      Widget buildCoverageSuite({required bool reducedMotion}) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reducedMotion),
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tier in OpticalControlTier.values)
                        OpticalControlSurface(
                          key: ValueKey('tier-${tier.name}'),
                          tier: tier,
                          hovered: tier == OpticalControlTier.destructive,
                          selected: tier == OpticalControlTier.chip,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          child: Text(tier.name),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      IdeButton(label: 'Apply', onPressed: () {}),
                      const SizedBox(width: 8),
                      ModelCheckbox(
                        checked: true,
                        onChanged: (_) {},
                        semanticLabel: 'Model check',
                      ),
                      const SizedBox(width: 8),
                      MarkdownTaskBox(checked: true, onChanged: (_) {}),
                    ],
                  ),
                  const SizedBox(height: 8),
                  IdeCheckbox(
                    label: 'Confirm',
                    checked: true,
                    onChanged: () {},
                  ),
                  const SizedBox(height: 10),
                  SettingsFolding(
                    title: 'Advanced',
                    open: true,
                    onToggle: () {},
                    children: [
                      SettingsRow(label: 'Clickable row', onTap: () {}),
                    ],
                  ),
                  const SizedBox(height: 10),
                  IdeCommandCenter(
                    label: 'baocode',
                    tooltip: 'Search baocode',
                    onSearch: () {},
                    navigation: nav,
                    onNavigate: (_) {},
                  ),
                  const SizedBox(height: 8),
                  IdeBreadcrumbs(
                    root: '/repo',
                    path: '/repo/lib/main.dart',
                    onReveal: (_) {},
                  ),
                  const SizedBox(height: 8),
                  IdeStatusBar(
                    left: [IdeStatusBarItem('main', onTap: () {})],
                    right: [IdeStatusBarItem('UTF-8', onTap: () {})],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1. Obsidian Indigo: all 7 tiers + covered controls mount OpticalHoverRim.
      await tester.pumpWidget(buildCoverageSuite(reducedMotion: false));
      await tester.pumpAndSettle();
      for (final tier in OpticalControlTier.values) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('tier-${tier.name}')),
            matching: find.byType(OpticalHoverRim),
          ),
          findsOneWidget,
          reason:
              'OpticalControlTier.${tier.name} should mount OpticalHoverRim',
        );
      }
      // Pressing a primary OpticalControlSurface shrinks scale to 0.97 via
      // RenderOpticalBox (zero idle AnimationController / AnimatedScale).
      final primaryFinder = find.byKey(const ValueKey('tier-primary'));
      final primaryRimFinder = find.descendant(
        of: primaryFinder,
        matching: find.byType(OpticalHoverRim),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(primaryFinder),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final pressedBox = tester.renderObject<RenderOpticalBox>(
        primaryRimFinder,
      );
      expect(pressedBox.targetPressScale, 0.97);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(pressedBox.targetPressScale, 1.0);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 2. Reduced motion: press keeps scale == 1.0 (no bounce).
      await tester.pumpWidget(buildCoverageSuite(reducedMotion: true));
      await tester.pumpAndSettle();
      final reducedGesture = await tester.startGesture(
        tester.getCenter(primaryFinder),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final reducedBox = tester.renderObject<RenderOpticalBox>(
        primaryRimFinder,
      );
      expect(reducedBox.targetPressScale, 1.0);
      await reducedGesture.up();
      await tester.pumpAndSettle();

      // 3. Bao Dark: zero OpticalHoverRim / zero OpticalInputSurface overhead.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildCoverageSuite(reducedMotion: false));
      await tester.pumpAndSettle();
      expect(find.byType(OpticalHoverRim), findsNothing);
      expect(find.byType(OpticalInputSurface), findsNothing);
      expect(find.byType(OpticalPopupSurface), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpticalAmbientBackdrop starts dark over the header band and transitions '
    'smoothly into ambient indigo glow below',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      final style = ThemeSurfaceStyle.current!;
      expect(style.backdropTopScrimHeight, greaterThan(32.0));
      expect(
        style.backdropTopScrimColors.length,
        style.backdropTopScrimStops.length,
      );
      expect(style.backdropTopScrimColors.first, const Color(0xFF06070A));
      expect(style.backdropTopScrimColors.last.a, 0.0);

      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: OverflowBox(
            maxWidth: 800,
            maxHeight: 800,
            child: RepaintBoundary(
              key: key,
              child: const SizedBox(
                width: 800,
                height: 800,
                child: ColoredBox(
                  color: Color(0xFF06070A),
                  child: OpticalAmbientBackdrop(child: SizedBox.expand()),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final ro =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await tester.runAsync(() => ro.toImage());
      final byteData = await tester.runAsync(
        () => image!.toByteData(format: ImageByteFormat.rawRgba),
      );
      final w = image!.width;
      image.dispose();
      final pixels = byteData!.buffer.asUint8List();

      int blueAt(int x, int y) => pixels[(y * w + x) * 4 + 2];
      int lumaAt(int x, int y) {
        final i = (y * w + x) * 4;
        return pixels[i] + pixels[i + 1] + pixels[i + 2];
      }

      const x = 112;
      expect(blueAt(x, 2), lessThanOrEqualTo(0x0C));
      expect(blueAt(x, 28), lessThanOrEqualTo(0x12));
      expect((blueAt(x, 31) - blueAt(x, 29)).abs(), lessThanOrEqualTo(2));
      expect(lumaAt(x, 60), greaterThan(lumaAt(x, 28)));
      expect(lumaAt(x, 120), greaterThan(lumaAt(x, 60)));
      expect(blueAt(x, 120), greaterThanOrEqualTo(0x20));
    },
  );

  testWidgets(
    'IslandTabbedCard fuses active IslandTab surface and aura seamlessly into '
    'the card below under Obsidian Indigo',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);

      final key = GlobalKey();
      const tabsHeight = 30.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 360,
                height: 220,
                child: ColoredBox(
                  color: const Color(0xFF06070A),
                  child: IslandTabbedCard(
                    tabsHeight: tabsHeight,
                    color: const Color(0xFF0E1015),
                    tabs: Row(
                      children: [
                        const SizedBox(width: 80),
                        IslandTab(
                          active: true,
                          color: const Color(0xFF0E1015),
                          onTap: () {},
                          builder: (context, _) =>
                              const SizedBox(width: 120, height: 26),
                        ),
                      ],
                    ),
                    body: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ro =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await tester.runAsync(() => ro.toImage());
      final byteData = await tester.runAsync(
        () => image!.toByteData(format: ImageByteFormat.rawRgba),
      );
      final w = image!.width;
      image.dispose();
      final pixels = byteData!.buffer.asUint8List();

      List<int> rgbAt(int x, int y) {
        final i = (y * w + x) * 4;
        return [pixels[i], pixels[i + 1], pixels[i + 2]];
      }

      // Sample horizontally inside the active tab (x = 140, middle of 80..200).
      const x = 140;
      final above = rgbAt(x, 26); // inside the active tab foot
      final seam = rgbAt(x, 30); // exact tab-to-card boundary
      final below = rgbAt(x, 34); // inside the frosted card top
      for (var c = 0; c < 3; c++) {
        expect((above[c] - below[c]).abs(), lessThanOrEqualTo(2));
        expect((seam[c] - below[c]).abs(), lessThanOrEqualTo(2));
      }
      // Outside the active tab (x = 260), the card's top rim stays visible.
      final rim = rgbAt(260, 30);
      final cardBody = rgbAt(260, 34);
      expect(rim[2], greaterThan(cardBody[2] + 6));
    },
  );
}

class _CountingPainter extends CustomPainter {
  const _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF0E1015),
    );
  }

  @override
  bool shouldRepaint(_CountingPainter old) => false;
}
