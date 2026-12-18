import 'dart:ui' show ImageByteFormat, PointerDeviceKind;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart'
    show RenderCustomPaint, RenderRepaintBoundary;

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart' show ModelSettingChoice;
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/panels/interaction_panel.dart';
import 'package:baocode/chat/panels/panel_card.dart';
import 'package:baocode/chat/panels/queue_panel.dart';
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
import 'package:baocode/ide/ide_tab_bar.dart';
import 'package:baocode/ide/ide_workbench.dart';
import 'package:baocode/ide/ide_workspace.dart';
import 'package:baocode/ide/markdown/markdown_task_box.dart';
import 'package:baocode/ide/selection_bubble.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelChoiceKind;
import 'package:baocode/kernel/kernel_types.dart';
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
import 'package:baocode/stash/stash_controller.dart';
import 'package:baocode/stash/stash_disk.dart';
import 'package:baocode/stash/stash_panel_view.dart';
import 'package:baocode/stash/stash_store.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/workspace/window_header/header_menu.dart';
import 'package:baocode/workspace/window_header/header_menu_bar.dart';
import 'package:baocode/workspace/window_header/window_header.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:baocode/workspace/workspace_page_header.dart';
import 'package:flutter/material.dart' hide ColorScheme;
import 'package:flutter_test/flutter_test.dart';

import '../ide/workbench/fake_files.dart' show TreeFiles;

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
      expect(style.backdropTopScrimHeight, 84.0);
      expect(
        style.backdropTopScrimColors.length,
        style.backdropTopScrimStops.length,
      );
      expect(style.backdropTopScrimColors.first, const Color(0x9406070A));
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
      // Softened translucent top scrim (84px) lets subtle indigo light through
      // the header while transitioning smoothly into the upper ambient glow.
      expect(blueAt(x, 2), greaterThan(0x0A));
      expect(blueAt(x, 2), lessThanOrEqualTo(0x28));
      expect((blueAt(x, 31) - blueAt(x, 29)).abs(), lessThanOrEqualTo(2));
      expect(lumaAt(x, 60), greaterThan(lumaAt(x, 28)));
      expect(lumaAt(x, 60), greaterThan(lumaAt(x, 2)));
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

  testWidgets(
    'Obsidian Indigo foreground palette, elevation shadow stacks, zero-layer '
    'idle running border, inline code outset, and nested menu hierarchy',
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

      // 1. Calibrated foreground hierarchy.
      expect(themes.colors['tab.activeForeground'], const Color(0xFFE6EAF4));
      expect(
        themes.colors['textPreformat.foreground'],
        const Color(0xFFDFE6FA),
      );
      expect(themes.colors['foreground'], const Color(0xFFD4D8E3));
      expect(themes.colors['editor.foreground'], const Color(0xFFD4D8E3));
      expect(themes.colors['sideBar.foreground'], const Color(0xFFD4D8E3));
      expect(themes.colors['descriptionForeground'], const Color(0xFFA7AFBF));
      expect(themes.colors['tab.inactiveForeground'], const Color(0xFFA7AFBF));
      expect(themes.colors['disabledForeground'], const Color(0xFF747B8E));
      expect(
        themes.colors['activityBar.inactiveForeground'],
        const Color(0xFF8A92A6),
      );
      expect(
        themes.colors['editorCodeLens.foreground'],
        const Color(0xFF8A92A6),
      );

      // 2. Elevation shadow stacks and highlighted shadow caching.
      final style = ThemeSurfaceStyle.current!;
      expect(style.elev3Shadows.map((s) => s.blurRadius), [6.0, 24.0]);
      expect(style.menuShadows.map((s) => s.blurRadius), [4.0, 16.0]);
      expect(style.islandShadows.map((s) => s.blurRadius), [2.0, 14.0]);
      expect(style.elev2Shadows.map((s) => s.blurRadius), [2.0, 10.0]);
      expect(style.elev1Shadows.map((s) => s.blurRadius), [1.0]);
      expect(style.composerIdleShadows.map((s) => s.blurRadius), [2.0, 12.0]);
      expect(style.composerFocusedShadows.map((s) => s.blurRadius), [
        style.focusedGlowShadow.blurRadius,
        4.0,
        16.0,
      ]);
      expect(style.composerRunningShadows.map((s) => s.blurRadius), [
        style.runningBeamHaloShadow.blurRadius,
        2.0,
        12.0,
      ]);
      expect(
        identical(
          style.highlightedShadowsFor(style.elev3Shadows),
          style.highlightedShadowsFor(style.elev3Shadows),
        ),
        isTrue,
      );
      expect(
        identical(
          style.highlightedShadowsFor(style.menuShadows),
          style.highlightedShadowsFor(style.menuShadows),
        ),
        isTrue,
      );
      expect(
        identical(
          style.highlightedShadowsFor(style.elev2Shadows),
          style.highlightedShadowsFor(style.elev2Shadows),
        ),
        isTrue,
      );

      // 3. List rows keep zero outset shadow, idle running border enables zero
      // composited repaint boundaries and no active painter, and InlineCodeText
      // expands vertically under Obsidian Indigo only.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                IdeListRow(
                  selected: true,
                  builder: (_, _) => const Text('Selected'),
                ),
                OpticalRunningBorder(
                  key: const ValueKey('idle-runner'),
                  running: false,
                  focused: false,
                  borderRadius: BorderRadius.circular(14),
                  child: const SizedBox(width: 120, height: 40),
                ),
                const InlineCodeText(
                  InlineCodeSpan(text: 'code', style: TextStyle(fontSize: 13)),
                  key: ValueKey('inline-code'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('secondary-row'),
                  tier: OpticalControlTier.row,
                  hovered: true,
                  selected: true,
                  enableHoverRim: false,
                  showSelectedOutline: false,
                  child: const Text('Secondary'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listRim = tester.widget<OpticalHoverRim>(
        find.descendant(
          of: find.byType(IdeListRow),
          matching: find.byType(OpticalHoverRim),
        ),
      );
      expect(listRim.outsetShadows, isNull);

      final idleRunnerRo = tester.renderObject(
        find.byKey(const ValueKey('idle-runner')),
      );
      expect(_countActiveRepaintBoundaries(idleRunnerRo), 0);
      final idlePaint = tester.renderObject<RenderCustomPaint>(
        find.descendant(
          of: find.byKey(const ValueKey('idle-runner')),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(idlePaint.foregroundPainter, isNull);

      final codeBackdrop = tester.renderObject<RenderInlineCodeBackdrop>(
        find.descendant(
          of: find.byKey(const ValueKey('inline-code')),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_InlineCodeBackdrop',
          ),
        ),
      );
      expect(codeBackdrop.verticalOutset, 1.25);

      final secondaryRowRim = tester.widget<OpticalHoverRim>(
        find.descendant(
          of: find.byKey(const ValueKey('secondary-row')),
          matching: find.byType(OpticalHoverRim),
        ),
      );
      expect(secondaryRowRim.enabled, isFalse);
      expect(secondaryRowRim.showStaticRim, isFalse);

      // 4. Nested IdeMenu opened inside OpticalDialogSurface downgrades to
      // elev2Shadows and disables row hover rim.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: OpticalDialogSurface(
                style: style,
                width: 240,
                height: 120,
                child: Builder(
                  builder: (ctx) => TextButton(
                    onPressed: () {
                      showIdeMenu(
                        ctx,
                        position: const Offset(100, 100),
                        entries: [
                          IdeMenuAction(
                            'Opt A',
                            checked: true,
                            onSelected: () {},
                          ),
                        ],
                      );
                    },
                    child: const Text('Open Nested Menu'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Nested Menu'));
      await tester.pumpAndSettle();

      final nestedMenuSurfaces = tester
          .widgetList<OpticalDialogSurface>(find.byType(OpticalDialogSurface))
          .toList();
      expect(nestedMenuSurfaces.length, 2);
      expect(nestedMenuSurfaces.last.shadows, same(style.elev2Shadows));
      final nestedMenuRow = tester.widget<OpticalControlSurface>(
        find.byType(OpticalControlSurface).first,
      );
      expect(nestedMenuRow.enableHoverRim, isFalse);
      expect(nestedMenuRow.showSelectedOutline, isFalse);

      // Dismiss menu before switching theme.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      // 5. Bao Dark keeps verticalOutset at 0.0 (zero penetration).
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: InlineCodeText(
              InlineCodeSpan(text: 'code', style: TextStyle(fontSize: 13)),
              key: ValueKey('inline-code-dark'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final darkBackdrop = tester.renderObject<RenderInlineCodeBackdrop>(
        find.descendant(
          of: find.byKey(const ValueKey('inline-code-dark')),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_InlineCodeBackdrop',
          ),
        ),
      );
      expect(darkBackdrop.verticalOutset, 0.0);
    },
  );

  testWidgets(
    'OpticalRunningBorder preserves child identity across idle/focused/running '
    'transitions and toggles composited repaint boundaries dynamically',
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

      var inits = 0;
      var disposes = 0;

      Widget buildHost({required bool running, required bool focused}) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: OpticalRunningBorder(
                key: const ValueKey('runner'),
                running: running,
                focused: focused,
                borderRadius: BorderRadius.circular(12),
                child: OpticalHoverRim(
                  scale: SpecularScale.compact,
                  borderRadius: BorderRadius.circular(12),
                  child: _LifecycleProbe(
                    onInit: () => inits++,
                    onDispose: () => disposes++,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildHost(running: false, focused: false));
      final runnerRo = tester.renderObject(
        find.byKey(const ValueKey('runner')),
      );
      final initialRimRo = tester.renderObject(find.byType(OpticalHoverRim));
      expect(inits, 1);
      expect(disposes, 0);
      expect(_countActiveRepaintBoundaries(runnerRo), 0);

      // Idle -> Focused: zero child rebuild, zero composited boundaries.
      await tester.pumpWidget(buildHost(running: false, focused: true));
      await tester.pump();
      expect(inits, 1);
      expect(disposes, 0);
      expect(
        identical(
          tester.renderObject(find.byType(OpticalHoverRim)),
          initialRimRo,
        ),
        isTrue,
      );
      expect(_countActiveRepaintBoundaries(runnerRo), 0);

      // Focused -> Running: same child instance, both boundaries active.
      await tester.pumpWidget(buildHost(running: true, focused: true));
      await tester.pump(const Duration(milliseconds: 32));
      expect(inits, 1);
      expect(disposes, 0);
      expect(
        identical(
          tester.renderObject(find.byType(OpticalHoverRim)),
          initialRimRo,
        ),
        isTrue,
      );
      expect(_countActiveRepaintBoundaries(runnerRo), 2);

      // Running -> Focused -> Idle: child still preserved, boundaries released.
      await tester.pumpWidget(buildHost(running: false, focused: true));
      await tester.pump();
      expect(_countActiveRepaintBoundaries(runnerRo), 0);
      await tester.pumpWidget(buildHost(running: false, focused: false));
      await tester.pump();
      expect(inits, 1);
      expect(disposes, 0);
      expect(
        identical(
          tester.renderObject(find.byType(OpticalHoverRim)),
          initialRimRo,
        ),
        isTrue,
      );
      expect(_countActiveRepaintBoundaries(runnerRo), 0);
    },
  );

  testWidgets(
    'Synchronized specular highlights clear cleanly when activated under '
    'pointer and moved into dead zone or exited (animated and reduced motion)',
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

      Future<int> perimeterBrightness(GlobalKey boundaryKey) async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await tester.runAsync(() => boundary.toImage());
        final bytes = await tester.runAsync(
          () => image!.toByteData(format: ImageByteFormat.rawRgba),
        );
        final w = image!.width;
        final h = image.height;
        image.dispose();
        final data = bytes!.buffer.asUint8List();
        var sum = 0;
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final onEdge = x < 4 || x >= w - 4 || y < 4 || y >= h - 4;
            if (!onEdge) continue;
            final idx = (y * w + x) * 4;
            sum += data[idx] + data[idx + 1] + data[idx + 2];
          }
        }
        return sum;
      }

      for (final disableAnimations in [false, true]) {
        final tabActive = ValueNotifier<bool>(false);
        final cardEnabled = ValueNotifier<bool>(false);
        final tabKey = GlobalKey();
        final cardKey = GlobalKey();
        addTearDown(tabActive.dispose);
        addTearDown(cardEnabled.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Scaffold(
                body: ColoredBox(
                  color: const Color(0xFF0E1015),
                  child: SizedBox(
                    width: 800,
                    height: 600,
                    child: OpticalSyncScope(
                      key: ValueKey(disableAnimations),
                      child: Stack(
                        children: [
                          Positioned(
                            left: 20,
                            top: 20,
                            width: 120,
                            height: 30,
                            child: RepaintBoundary(
                              key: tabKey,
                              child: ColoredBox(
                                color: const Color(0xFF0E1015),
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: tabActive,
                                  builder: (_, active, _) =>
                                      IslandActiveTabPaint(
                                        active: active,
                                        fill: style.cardFrostedTop,
                                        line: style.tabActiveRimTop,
                                        topAuraColor: style.cardTopAuraColor,
                                        specularPeak: style.specularPeakColor,
                                        specularMid: style.specularMidColor,
                                        child: const Text('Tab'),
                                      ),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 20,
                            top: 80,
                            width: 120,
                            height: 60,
                            child: RepaintBoundary(
                              key: cardKey,
                              child: ColoredBox(
                                color: const Color(0xFF0E1015),
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: cardEnabled,
                                  builder: (_, enabled, _) => OpticalHoverRim(
                                    key: const ValueKey('sync-card'),
                                    syncWithScope: true,
                                    enabled: enabled,
                                    scale: SpecularScale.surface,
                                    borderRadius: BorderRadius.circular(8),
                                    child: const SizedBox.expand(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Record cold baseline brightness with both active/enabled and no pointer.
        tabActive.value = true;
        cardEnabled.value = true;
        await tester.pump();
        final coldTabBrightness = await perimeterBrightness(tabKey);
        final coldCardBrightness = await perimeterBrightness(cardKey);

        // Reset to inactive/disabled before bringing pointer in.
        tabActive.value = false;
        cardEnabled.value = false;
        await tester.pump();

        // Move mouse onto the inactive tab and advance multiple frames so
        // OpticalSyncScope fades all the way to opacity == 1.0 even when
        // animations are enabled.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(60, 35));
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pump(const Duration(milliseconds: 16));

        // Activate tab & enable sync card while pointer is already hot nearby.
        tabActive.value = true;
        cardEnabled.value = true;
        await tester.pump();
        final hotTabBrightness = await perimeterBrightness(tabKey);
        final hotCardBrightness = await perimeterBrightness(cardKey);
        expect(
          hotTabBrightness,
          greaterThan(coldTabBrightness),
          reason: 'Tab must paint synchronized specular rim on first hot frame',
        );
        expect(
          hotCardBrightness,
          greaterThan(coldCardBrightness),
          reason:
              'Card must paint synchronized specular rim on first hot frame',
        );

        // Jump pointer straight past the 194px dead-zone radius: both rims must
        // clear cleanly back to cold baseline without getting stuck lit.
        await mouse.moveTo(const Offset(650, 500));
        await tester.pump(const Duration(milliseconds: 16));
        final deadZoneTabBrightness = await perimeterBrightness(tabKey);
        final deadZoneCardBrightness = await perimeterBrightness(cardKey);
        expect(deadZoneTabBrightness, equals(coldTabBrightness));
        expect(deadZoneCardBrightness, equals(coldCardBrightness));

        // Re-hover near card rim, then disable cardEnabled directly: bilateral
        // dirty marking must clear the highlight back to cold baseline.
        await mouse.moveTo(const Offset(60, 82));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          await perimeterBrightness(cardKey),
          greaterThan(coldCardBrightness),
        );
        cardEnabled.value = false;
        await tester.pump();
        expect(
          await perimeterBrightness(cardKey),
          lessThanOrEqualTo(coldCardBrightness),
        );

        await mouse.moveTo(const Offset(900, 700));
        await mouse.removePointer();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'RenderInlineCodeBackdrop updates cached geometry on textAlign change '
    'under tight constraints and clears cache on detach',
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

      const sharedSpan = TextSpan(
        style: TextStyle(fontSize: 13.5, height: 1.6, color: Color(0xFFD4D8E3)),
        children: [InlineCodeSpan(text: 'code')],
      );
      final shotKey = GlobalKey();
      final align = ValueNotifier<TextAlign>(TextAlign.left);
      addTearDown(align.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: const Color(0xFF0E1015),
            body: RepaintBoundary(
              key: shotKey,
              child: ColoredBox(
                color: const Color(0xFF0E1015),
                child: SizedBox(
                  width: 240,
                  height: 40,
                  child: ValueListenableBuilder<TextAlign>(
                    valueListenable: align,
                    builder: (_, a, _) => DefaultTextStyle.merge(
                      textAlign: a,
                      child: const InlineCodeText(sharedSpan),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      Future<int> litPixelsInXRange(int x0, int x1) async {
        final boundary =
            shotKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await tester.runAsync(() => boundary.toImage());
        final data = await tester.runAsync(
          () => image!.toByteData(format: ImageByteFormat.rawRgba),
        );
        final bytes = data!.buffer.asUint8List();
        final w = image!.width;
        final h = image.height;
        var count = 0;
        for (var y = 0; y < h; y++) {
          for (var x = x0; x < x1 && x < w; x++) {
            final idx = (y * w + x) * 4;
            if ((bytes[idx] - 0x0E).abs() > 4 ||
                (bytes[idx + 1] - 0x10).abs() > 4 ||
                (bytes[idx + 2] - 0x15).abs() > 4) {
              count++;
            }
          }
        }
        image.dispose();
        return count;
      }

      final leftBefore = await litPixelsInXRange(0, 100);
      final rightBefore = await litPixelsInXRange(140, 240);
      expect(leftBefore, greaterThan(20));
      expect(rightBefore, 0);

      align.value = TextAlign.right;
      await tester.pump();
      final leftAfter = await litPixelsInXRange(0, 100);
      final rightAfter = await litPixelsInXRange(140, 240);
      expect(leftAfter, 0);
      expect(rightAfter, greaterThan(20));

      // Detach cleanly releases cached references without throwing.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'IDE header & standalone IdeWorkbench cross-platform backdrop and '
    'StashPanelView optical restoration respect theme gating',
    (tester) async {
      final previous = WorkbenchThemeService.instance;
      final themes = WorkbenchThemeService()
        ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
      WorkbenchThemeService.instance = themes;
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await tester.pumpWidget(const SizedBox.shrink());
        WorkbenchThemeService.instance = previous;
        themes.dispose();
      });
      await tester.runAsync(themes.initialize);
      final style = ThemeSurfaceStyle.current!;

      // 1. Windows WindowHeader in IDE mode becomes optically transparent.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WindowHeader(
              workspace: workspace,
              sidebarShown: false,
              onToggleSidebar: () {},
              pinned: false,
              onTogglePin: (_) {},
              onOpenFolder: () async {},
              onToggleContextPanel: () {},
              ide: true,
            ),
          ),
        ),
      );
      await tester.pump();
      final headerMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(WindowHeader),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(headerMaterial.type, MaterialType.transparency);
      expect(headerMaterial.color, isNull);

      // 2. Windows standalone IdeWorkbench falls back to its own backdrop,
      // while nested inside OpticalAmbientBackdrop avoids double-layering.
      final ideWorkspace = IdeWorkspace('/tmp/test_ide', files: TreeFiles({}));
      addTearDown(ideWorkspace.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: IdeWorkbench(
            nativeEditorEnabled: false,
            workspace: ideWorkspace,
            project: Project.at('/tmp/test_ide'),
            visible: true,
            chat: const SizedBox(),
            onBack: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(OpticalAmbientBackdrop), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: OpticalAmbientBackdrop(
            child: IdeWorkbench(
              nativeEditorEnabled: false,
              workspace: ideWorkspace,
              project: Project.at('/tmp/test_ide'),
              visible: true,
              chat: const SizedBox(),
              onBack: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(OpticalAmbientBackdrop), findsOneWidget);

      debugDefaultTargetPlatformOverride = null;

      // 3. StashPanelView restores optical surfaces under Obsidian Indigo and
      // yields zero optical chrome under Bao Dark.
      final store = StashStore(MemoryStashDisk());
      final stashController = StashController(
        store: store,
        workspace: workspace,
      );
      addTearDown(stashController.dispose);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
            child: StashPanelView(controller: stashController, viewId: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OpticalAmbientBackdrop), findsOneWidget);
      expect(find.byType(OpticalCardSurface), findsAtLeastNWidgets(1));
      final stashIslandRim = tester
          .widgetList<OpticalHoverRim>(find.byType(OpticalHoverRim))
          .where((r) => identical(r.outsetShadows, style.islandShadows));
      expect(stashIslandRim, isNotEmpty);

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
            child: StashPanelView(controller: stashController, viewId: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OpticalCardSurface), findsNothing);
      expect(find.byType(OpticalHoverRim), findsNothing);
    },
  );

  testWidgets(
    'ComposerPicker menuTrigger/secondary panel, ActivityStrip & QueuePanel '
    'card rim suppression, flat IdeEditorTab gap, and secondary menus',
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

      const optA = KernelOption('a', 'Agent', Codicons.hubot, 'Agent mode');
      const optB = KernelOption('b', 'Ask', Codicons.comment, 'Ask mode');
      const effLow = KernelOption('low', 'Low', Codicons.dash, 'Low');
      const effHigh = KernelOption('high', 'High', Codicons.flame, 'High');

      // 1. ComposerPicker emphasized trigger uses menuTrigger, primary menu
      // uses menuShadows, and secondary settings panel downgrades to
      // elev2Shadows with hover rim disabled on rows.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ComposerPicker(
                  key: const ValueKey('agent-picker'),
                  options: const [optA, optB],
                  selected: optA,
                  emphasized: true,
                  onSelected: (_) {},
                  settingsOf: (_) => [
                    ModelSettingChoice(
                      kind: KernelChoiceKind.effort,
                      options: const [effLow, effHigh],
                      selected: effHigh,
                      onSelected: (_) {},
                    ),
                  ],
                ),
                ActivityStrip(
                  tasks: const [],
                  changes: const [
                    FileChange(path: 'lib/a.dart', added: 3, removed: 1),
                  ],
                  onKeep: () {},
                ),
                QueuePanel(
                  messages: const [('m1', UserMessageItem(text: 'Queued msg'))],
                  onMove: (_, _) {},
                  onEdit: (_) {},
                  onSendNow: (_) {},
                  onRemove: (_) {},
                ),
                IdeTabStrip(
                  flat: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IdeEditorTab(
                        icon: const Icon(Codicons.file, size: 14),
                        label: 'flat.dart',
                        active: true,
                        onSelect: () {},
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // ComposerPicker trigger is borderless menuTrigger.
      final pickerControl = tester.widget<OpticalControlSurface>(
        find.descendant(
          of: find.byKey(const ValueKey('agent-picker')),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(pickerControl.tier, OpticalControlTier.menuTrigger);

      // ActivityStrip & QueuePanel outer cards disable hover rim.
      final stripRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(ActivityStrip),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(stripRim.enabled, isFalse);
      final queueRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(QueuePanel),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(queueRim.enabled, isFalse);

      // Flat IdeEditorTab places flatGap Padding outside OpticalHoverRim.
      final tabRimFinder = find.descendant(
        of: find.byType(IdeEditorTab),
        matching: find.byType(OpticalHoverRim),
      );
      expect(tabRimFinder, findsOneWidget);
      final gapPadding = tester.widget<Padding>(
        find.ancestor(of: tabRimFinder, matching: find.byType(Padding)).first,
      );
      expect(
        gapPadding.padding,
        const EdgeInsets.only(right: IdeTabStrip.flatGap),
      );

      // Open ComposerPicker to verify primary menuShadows and secondary panel.
      await tester.tap(find.byKey(const ValueKey('agent-picker')));
      await tester.pumpAndSettle();
      final pickerMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await pickerMouse.addPointer(location: Offset.zero);
      await pickerMouse.moveTo(tester.getCenter(find.text('Ask').last));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      final pickerDialogs = tester
          .widgetList<OpticalDialogSurface>(find.byType(OpticalDialogSurface))
          .toList();
      expect(
        pickerDialogs.any((d) => identical(d.shadows, style.menuShadows)),
        isTrue,
      );
      expect(
        pickerDialogs.any((d) => identical(d.shadows, style.elev2Shadows)),
        isTrue,
      );
      final settingRowControl = tester.widget<OpticalControlSurface>(
        find.ancestor(
          of: find.text('High'),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(settingRowControl.enableHoverRim, isFalse);
      await pickerMouse.removePointer();
      await tester.tapAt(const Offset(750, 550));
      await tester.pumpAndSettle();

      // 2. Non-nested IdeMenu level > 0 submenu downgrades to elev2Shadows and
      // disables hover rim & selected outline.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () {
                  showIdeMenu(
                    ctx,
                    position: const Offset(40, 40),
                    entries: [
                      IdeMenuAction(
                        'More',
                        submenu: [
                          IdeMenuAction(
                            'Leaf',
                            checked: true,
                            onSelected: () {},
                          ),
                        ],
                      ),
                    ],
                  );
                },
                child: const Text('Open Root Menu'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Root Menu'));
      await tester.pumpAndSettle();
      final menuMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await menuMouse.addPointer(location: Offset.zero);
      await menuMouse.moveTo(tester.getCenter(find.text('More')));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      final ideMenus = tester
          .widgetList<OpticalDialogSurface>(find.byType(OpticalDialogSurface))
          .toList();
      expect(ideMenus.length, 2);
      expect(ideMenus.first.shadows, same(style.menuShadows));
      expect(ideMenus.last.shadows, same(style.elev2Shadows));
      final leafRow = tester.widget<OpticalControlSurface>(
        find.ancestor(
          of: find.text('Leaf'),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(leafRow.enableHoverRim, isFalse);
      expect(leafRow.showSelectedOutline, isFalse);
      await menuMouse.removePointer();
      await tester.tapAt(const Offset(750, 550));
      await tester.pumpAndSettle();

      // 3. HeaderMenuBar compact secondary submenu downgrades to elev2Shadows
      // and suppresses row hover rim & selected outline.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: HeaderMenuBar(
                compact: true,
                items: (_) => [
                  HeaderMenuItem('Command X', checked: true, onSelected: () {}),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(HeaderMenuBar));
      await tester.pumpAndSettle();
      final barMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await barMouse.addPointer(location: Offset.zero);
      await barMouse.moveTo(tester.getCenter(find.text('File')));
      await tester.pumpAndSettle();
      final barPanels = tester
          .widgetList<OpticalDialogSurface>(find.byType(OpticalDialogSurface))
          .toList();
      expect(barPanels.length, 2);
      expect(barPanels.first.shadows, same(style.menuShadows));
      expect(barPanels.last.shadows, same(style.elev2Shadows));
      final cmdRow = tester.widget<OpticalControlSurface>(
        find.ancestor(
          of: find.text('Command X'),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(cmdRow.enableHoverRim, isFalse);
      expect(cmdRow.showSelectedOutline, isFalse);
      await barMouse.removePointer();
      await tester.tapAt(const Offset(750, 550));
      await tester.pumpAndSettle();

      // 4. Dropdown menus opened inside SettingsDialog (which uses a PopupRoute
      // without an OpticalDialogSurface ancestor) and via SettingsDropdown must
      // downgrade to elev2Shadows and suppress row hover rim & selected outline.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () {
                  showSettingsDialog(
                    ctx,
                    pageBuilder: (_, _) => Center(
                      child: SettingsDropdown(
                        current: 'Alpha',
                        semanticLabel: 'Theme Choice',
                        entries: () => [
                          IdeMenuAction(
                            'Alpha',
                            checked: true,
                            onSelected: () {},
                          ),
                          IdeMenuAction('Beta', onSelected: () {}),
                        ],
                      ),
                    ),
                  );
                },
                child: const Text('Open Settings'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SettingsDropdown));
      await tester.pumpAndSettle();
      final settingsMenuPanel = tester.widget<OpticalDialogSurface>(
        find.byType(OpticalDialogSurface).last,
      );
      expect(settingsMenuPanel.shadows, same(style.elev2Shadows));
      final settingsMenuRow = tester.widget<OpticalControlSurface>(
        find.ancestor(
          of: find.text('Beta'),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(settingsMenuRow.enableHoverRim, isFalse);
      expect(settingsMenuRow.showSelectedOutline, isFalse);
    },
  );

  testWidgets(
    'flat IdeEditorTab insets close button under Obsidian Indigo without affecting default theme',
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
      expect(ThemeSurfaceStyle.current, isNotNull);

      Widget buildFlatTab() => MaterialApp(
        home: Scaffold(
          body: IdeTabStrip(
            flat: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                IdeEditorTab(
                  icon: const Icon(Codicons.file, size: 14),
                  label: 'flat.dart',
                  active: true,
                  closeTooltip: 'Close',
                  onSelect: () {},
                  onClose: () {},
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildFlatTab());
      final closeIconFinder = find.byIcon(Codicons.close);
      expect(closeIconFinder, findsOneWidget);
      final obsidianCloseRect = tester.getRect(
        find
            .ancestor(of: closeIconFinder, matching: find.byType(SizedBox))
            .first,
      );
      final obsidianTabRect = tester.getRect(find.byType(OpticalHoverRim));
      expect(obsidianTabRect.height, IslandSegment.height);
      expect(obsidianCloseRect.size, const Size(18, 18));
      expect(
        obsidianCloseRect.top - obsidianTabRect.top,
        greaterThanOrEqualTo(3),
      );
      expect(
        obsidianTabRect.bottom - obsidianCloseRect.bottom,
        greaterThanOrEqualTo(3),
      );
      expect(tester.widget<Icon>(closeIconFinder).size, 12);

      // Default theme keeps the original 22x22 close button untouched.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      expect(ThemeSurfaceStyle.current, isNull);
      await tester.pumpWidget(buildFlatTab());
      final defaultCloseBox = tester.getSize(
        find
            .ancestor(of: closeIconFinder, matching: find.byType(SizedBox))
            .first,
      );
      expect(defaultCloseBox, const Size(22, 22));
      expect(tester.widget<Icon>(closeIconFinder).size, 14);
    },
  );
}

int _countActiveRepaintBoundaries(RenderObject root) {
  var count = 0;
  void visit(RenderObject node) {
    if (node.isRepaintBoundary) count++;
    node.visitChildren(visit);
  }

  visit(root);
  return count;
}

class _LifecycleProbe extends StatefulWidget {
  const _LifecycleProbe({required this.onInit, required this.onDispose});
  final VoidCallback onInit;
  final VoidCallback onDispose;

  @override
  State<_LifecycleProbe> createState() => _LifecycleProbeState();
}

class _LifecycleProbeState extends State<_LifecycleProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(width: 120, height: 40);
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
