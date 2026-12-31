import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui show ImageByteFormat, PictureRecorder;
import 'dart:ui' show ImageByteFormat, PointerDeviceKind;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart'
    show RenderCustomPaint, RenderRepaintBoundary, ShaderMaskLayer;

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart'
    show ChatSession, ComposerMessage, ModelSettingChoice;
import 'package:baocode/chat/composer/composer.dart' show ChatComposer;
import 'package:baocode/chat/composer/composer_embeds.dart' show ComposerImages;
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/panels/goal_panel.dart';
import 'package:baocode/chat/panels/interaction_panel.dart';
import 'package:baocode/chat/panels/panel_card.dart';
import 'package:baocode/chat/panels/queue_panel.dart';
import 'package:baocode/chat/panels/reply_suggestion_bar.dart';
import 'package:baocode/chat/panels/todo_panel.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart'
    show ChatLayout;
import 'package:baocode/chat/widgets/activity_row.dart';
import 'package:baocode/chat/widgets/context_meter.dart';
import 'package:baocode/chat/widgets/fade_curve.dart';
import 'package:baocode/chat/widgets/inline_code.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/chat/widgets/step_header.dart';
import 'package:baocode/chat/widgets/thinking_spark.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart'
    show debugTailedBubblePath, debugTailedBubbleShadowShape;
import 'package:baocode/customize/agent_plugins_pane.dart' show PluginGridCard;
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
import 'package:baocode/ide/ide_spinning.dart';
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
import 'package:baocode/theme/app_theme.dart' show buildAppTheme;
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/window_blur.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/usage/ui/usage_charts.dart';
import 'package:baocode/usage/ui/usage_filters.dart';
import 'package:baocode/workbench.dart' show Workbench;
import 'package:baocode/workspace/islands.dart';
import 'package:baocode/workspace/thread_status_mark.dart';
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
        '曜石靛光 (Beta)',
      );
      expect(
        localizedColorThemeLabel(entry, AppLocalizationsEn()),
        'Obsidian Indigo (Beta)',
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

    Future<void> pumpRow({required bool focused, bool selected = false}) =>
        tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 2.0),
            child: MaterialApp(
              home: IdeListRow(
                selected: selected,
                focusedItem: true,
                focused: focused,
                builder: (_, _) => const Text('File'),
              ),
            ),
          ),
        );
    final style = ThemeSurfaceStyle.current!;
    final focusColor = themes.colors.get('list.focusOutline');
    expect(focusColor, isNotNull);
    Finder outlineFor(Border expected) => find.descendant(
      of: find.byType(IdeListRow),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.position == DecorationPosition.foreground &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border == expected,
      ),
    );
    await pumpRow(focused: true);
    expect(
      outlineFor(Border.all(color: style.listFocusOutlineColor, width: 0.5)),
      findsOneWidget,
    );
    await pumpRow(focused: true, selected: true);
    expect(
      find.descendant(
        of: find.byType(IdeListRow),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.position == DecorationPosition.foreground &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).border != null,
        ),
      ),
      findsNothing,
    );
    final focusedRim = tester.widget<OpticalHoverRim>(
      find.descendant(
        of: find.byType(IdeListRow),
        matching: find.byType(OpticalHoverRim),
      ),
    );
    await pumpRow(focused: false, selected: true);
    final unfocusedRim = tester.widget<OpticalHoverRim>(
      find.descendant(
        of: find.byType(IdeListRow),
        matching: find.byType(OpticalHoverRim),
      ),
    );
    expect(unfocusedRim.backgroundGradient, focusedRim.backgroundGradient);
    expect(
      unfocusedRim.leftSelectionGlowAlphaScale,
      focusedRim.leftSelectionGlowAlphaScale,
    );
    expect(focusedRim.leftSelectionGlowAlphaScale, 1.0);
    await pumpRow(focused: false);
    expect(
      find.descendant(
        of: find.byType(IdeListRow),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.position == DecorationPosition.foreground &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).border != null,
        ),
      ),
      findsNothing,
    );

    await tester.runAsync(
      () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
    );
    final darkFocusColor = themes.colors.get('list.focusOutline')!;
    await pumpRow(focused: true);
    expect(outlineFor(Border.all(color: darkFocusColor)), findsOneWidget);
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

      expect(find.text('曜石靛光 (Beta)'), findsOneWidget);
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

      // Floating bars use opaque optical gradient surfaces with zero local
      // BackdropFilter blur passes under Obsidian Indigo.
      expect(find.byType(BackdropFilter), findsNothing);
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
    await mouse.moveTo(topLeft + const Offset(12.0, 6.0));
    await tester.pump(const Duration(milliseconds: 16));
    final paintsAfterEdgeEnter = childPaints;
    for (var step = 1; step < 8; step++) {
      await mouse.moveTo(topLeft + Offset(12.0 + step * 15, 6.0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Child stayed cached in its dynamic RepaintBoundary throughout edge motion
    // (0 additional child paints across all edge sweep frames).
    expect(childPaints, paintsAfterEdgeEnter);
    await mouse.removePointer();
    await tester.pumpAndSettle();
    // Exiting releases the dynamic boundary back to 0 GPU layer overhead.
    expect(
      _countActiveRepaintBoundaries(
        tester.renderObject(find.byType(OpticalHoverRim)),
      ),
      0,
    );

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

  testWidgets(
    'Deep UI surfaces (OpticalDialogSurface, PanelCard, form controls, '
    'StepBody, IdeSpeedSearchField) adopt optical styling under Obsidian '
    'Indigo and short-circuit cleanly under Bao Dark',
    (tester) async {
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

      // Obsidian Indigo: optical dialogs & frosted panels active, zero local
      // BackdropFilter passes, 0 fps at rest.
      await tester.pumpWidget(buildDeepSuite());
      await tester.pumpAndSettle();
      expect(find.byType(OpticalDialogSurface), findsNWidgets(2));
      expect(find.byType(BackdropFilter), findsNothing);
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
    },
  );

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

      // 1. Obsidian Indigo active: ActivityRow applies repaint-only srcATop
      //    OpticalShimmerMask with a composited ShaderMaskLayer.
      await tester.pumpWidget(buildRow(reducedMotion: false));
      await tester.pump(const Duration(milliseconds: 400));
      final activityMaskFinder = find.descendant(
        of: find.byType(ActivityRow),
        matching: find.byType(OpticalShimmerMask),
      );
      final activityMasks = tester.widgetList<OpticalShimmerMask>(
        activityMaskFinder,
      );
      expect(activityMasks.length, 1);
      expect(activityMasks.single.blendMode, BlendMode.srcATop);
      final maskRo = tester.renderObject<RenderOpticalShimmerMask>(
        activityMaskFinder,
      );
      expect(maskRo.debugMaskLayer, isA<ShaderMaskLayer>());
      expect(tester.takeException(), isNull);

      // 2. Reduced motion: ActivityRow degrades to static text with 0 fps.
      await tester.pumpWidget(buildRow(reducedMotion: true));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ActivityRow),
          matching: find.byType(OpticalShimmerMask),
        ),
        findsNothing,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      // 3. Bao Dark: ActivityRow short-circuits with zero shimmer mask.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildRow(reducedMotion: false));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
          of: find.byType(ActivityRow),
          matching: find.byType(OpticalShimmerMask),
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

    // SettingsDropdown stays flat at rest and enables subtle hover rim.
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
    expect(dropdownRim.backgroundGradient, isNull);
    expect(
      find.descendant(
        of: find.byType(SettingsDropdown),
        matching: find.byType(AnimatedContainer),
      ),
      findsNothing,
    );

    // Secondary OpticalDialogSurface disables dynamic hover rim by default.
    final dialogRim = tester.widget<OpticalHoverRim>(
      find
          .descendant(
            of: find.byType(OpticalDialogSurface),
            matching: find.byType(OpticalHoverRim),
          )
          .first,
    );
    expect(dialogRim.enabled, isFalse);
    expect(dialogRim.scale, SpecularScale.surface);

    // IdeSwitch, IdeBackButton, PanelButton, and IdeSpeedSearchField suppress
    // dynamic specular rims at 0 fps rest while preserving clean optical chrome.
    final switchRim = tester.widget<OpticalHoverRim>(
      find.descendant(
        of: find.byType(IdeSwitch),
        matching: find.byType(OpticalHoverRim),
      ),
    );
    expect(switchRim.enabled, isFalse);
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
    expect(speedRim.enabled, isFalse);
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
      expect(style.backdropTopScrimHeight, 64.0);
      expect(
        style.backdropTopScrimColors.length,
        style.backdropTopScrimStops.length,
      );
      expect(style.backdropTopScrimColors.first, const Color(0x3D06070A));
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
      expect(themes.colors['tab.activeForeground'], const Color(0xFFD6DCEB));
      expect(
        themes.colors['textPreformat.foreground'],
        const Color(0xFFCFD7EE),
      );
      expect(themes.colors['foreground'], const Color(0xFFC3C9D8));
      expect(themes.colors['editor.foreground'], const Color(0xFFC3C9D8));
      expect(themes.colors['sideBar.foreground'], const Color(0xFFC3C9D8));
      expect(themes.colors['descriptionForeground'], const Color(0xFF98A0B2));
      expect(themes.colors['tab.inactiveForeground'], const Color(0xFF98A0B2));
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
      expect(nestedMenuRow.enableHoverRim, isNull);
      expect(nestedMenuRow.showSelectedOutline, isTrue);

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

      // Collapsed single-row ActivityStrip and QueuePanel dock card enable
      // optical hover rims in Obsidian Indigo.
      final stripRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(ActivityStrip),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(stripRim.enabled, isTrue);
      final queueRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(QueuePanel),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(queueRim.enabled, isTrue);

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
      expect(settingRowControl.enableHoverRim, isNull);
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
      expect(leafRow.enableHoverRim, isNull);
      expect(leafRow.showSelectedOutline, isTrue);
      await menuMouse.removePointer();
      await tester.tapAt(const Offset(750, 550));
      await tester.pumpAndSettle();

      // 3. HeaderMenuBar compact secondary submenu downgrades to elev2Shadows,
      // inherits row hover rim, and keeps crisp static selection outline.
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
      expect(cmdRow.enableHoverRim, isNull);
      expect(cmdRow.showSelectedOutline, isTrue);
      await barMouse.removePointer();
      await tester.tapAt(const Offset(750, 550));
      await tester.pumpAndSettle();

      // 4. Dropdown menus opened inside SettingsDialog (which uses a PopupRoute
      // without an OpticalDialogSurface ancestor) and via SettingsDropdown must
      // downgrade to elev2Shadows, inherit row hover rim, and keep static
      // selection outline.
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
      expect(settingsMenuRow.enableHoverRim, isNull);
      expect(settingsMenuRow.showSelectedOutline, isTrue);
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

  testWidgets('sliced GPU outset shadow cache matches even-odd reference across '
      '8-slice, 4-slice, pills, circles, fractional sizes, real tailed bubbles, '
      'and UI-zoom DPRs', (tester) async {
    await _mountObsidianTheme(tester);
    final style = ThemeSurfaceStyle.obsidianIndigo;

    final rectCases =
        <
          ({
            String name,
            Size size,
            BorderRadius br,
            BoxShape shape,
            List<BoxShadow> sw,
            double dpr,
          })
        >[
          (
            name: '8-slice symmetric island @2x',
            size: const Size(620, 380),
            br: const BorderRadius.all(Radius.circular(14)),
            shape: BoxShape.rectangle,
            sw: style.islandShadows,
            dpr: 2.0,
          ),
          (
            name: '8-slice asymmetric topLeft=0 island @2x',
            size: const Size(620, 380),
            br: const BorderRadius.only(
              topRight: Radius.circular(14),
              bottomLeft: Radius.circular(14),
              bottomRight: Radius.circular(14),
            ),
            shape: BoxShape.rectangle,
            sw: style.islandShadows,
            dpr: 2.0,
          ),
          (
            name: '8-slice composer focused @2x',
            size: const Size(520, 128),
            br: const BorderRadius.all(Radius.circular(12)),
            shape: BoxShape.rectangle,
            sw: style.composerFocusedShadows,
            dpr: 2.0,
          ),
          (
            name: '8-slice composer running @1.5x',
            size: const Size(480, 132),
            br: const BorderRadius.all(Radius.circular(12)),
            shape: BoxShape.rectangle,
            sw: style.composerRunningShadows,
            dpr: 1.5,
          ),
          (
            name: '8-slice UI-zoom 110% @2.2x',
            size: const Size(500, 180),
            br: const BorderRadius.all(Radius.circular(12)),
            shape: BoxShape.rectangle,
            sw: style.menuShadows,
            dpr: 2.2,
          ),
          (
            name: '8-slice Windows @1.25x',
            size: const Size(440, 220),
            br: const BorderRadius.all(Radius.circular(14)),
            shape: BoxShape.rectangle,
            sw: style.elev3Shadows,
            dpr: 1.25,
          ),
          (
            name: '8-slice elev3 modal @1x',
            size: const Size(420, 300),
            br: const BorderRadius.all(Radius.circular(14)),
            shape: BoxShape.rectangle,
            sw: style.elev3Shadows,
            dpr: 1.0,
          ),
          (
            name: 'h4-slice short focused composer @2x',
            size: const Size(480, 76),
            br: const BorderRadius.all(Radius.circular(12)),
            shape: BoxShape.rectangle,
            sw: style.composerFocusedShadows,
            dpr: 2.0,
          ),
          (
            name: 'h4-slice fractional 41.25px bubble @1x',
            size: const Size(220, 41.25),
            br: const BorderRadius.all(Radius.circular(10)),
            shape: BoxShape.rectangle,
            sw: style.elev2Shadows,
            dpr: 1.0,
          ),
          (
            name: 'h4-slice fractional 41.25px bubble @2x',
            size: const Size(220, 41.25),
            br: const BorderRadius.all(Radius.circular(10)),
            shape: BoxShape.rectangle,
            sw: style.elev2Shadows,
            dpr: 2.0,
          ),
          (
            name: 'v4-slice tall narrow rail @2x',
            size: const Size(36, 260),
            br: const BorderRadius.all(Radius.circular(10)),
            shape: BoxShape.rectangle,
            sw: style.elev2Shadows,
            dpr: 2.0,
          ),
          (
            name: 'exact circle send button @2x',
            size: const Size(28, 28),
            br: BorderRadius.zero,
            shape: BoxShape.circle,
            sw: style.sendButtonShadows,
            dpr: 2.0,
          ),
        ];

    for (final tc in rectCases) {
      final delta = await _maxChannelDelta(
        tester,
        size: tc.size,
        dpr: tc.dpr,
        pad: 60,
        drawRef: (c) => _drawEvenOddRefRect(c, tc.size, tc.br, tc.shape, tc.sw),
        drawTest: (c) => paintOpticalOutsetShadows(
          c,
          tc.size,
          borderRadius: tc.br,
          shadows: tc.sw,
          shape: tc.shape,
          devicePixelRatio: tc.dpr,
        ),
      );
      final isExactIntGrid =
          tc.dpr == tc.dpr.roundToDouble() &&
          (tc.size.width * tc.dpr) ==
              (tc.size.width * tc.dpr).roundToDouble() &&
          (tc.size.height * tc.dpr) ==
              (tc.size.height * tc.dpr).roundToDouble();
      final baseline = isExactIntGrid
          ? 1
          : math.max(
              1,
              await _skiaShiftBaseline(
                tester,
                tc.size,
                tc.br,
                tc.shape,
                tc.sw,
                tc.dpr,
              ),
            );
      expect(baseline, lessThanOrEqualTo(4));
      expect(
        delta,
        lessThanOrEqualTo(baseline),
        reason: '${tc.name} exceeded Skia baseline $baseline/255 (got $delta)',
      );
    }

    // Semicircular pills (BorderRadius.circular(999)) stay within Skia's own
    // integer-pixel translation variance.
    for (final pill in const [
      (name: 'h4-slice pill @2x', size: Size(240, 32), dpr: 2.0),
      (name: 'exact tiny pill @3x', size: Size(44, 24), dpr: 3.0),
    ]) {
      final br = BorderRadius.circular(999);
      final baseline = math.max(
        1,
        await _skiaShiftBaseline(
          tester,
          pill.size,
          br,
          BoxShape.rectangle,
          style.elev2Shadows,
          pill.dpr,
        ),
      );
      final delta = await _maxChannelDelta(
        tester,
        size: pill.size,
        dpr: pill.dpr,
        pad: 60,
        drawRef: (c) => _drawEvenOddRefRect(
          c,
          pill.size,
          br,
          BoxShape.rectangle,
          style.elev2Shadows,
        ),
        drawTest: (c) => paintOpticalOutsetShadows(
          c,
          pill.size,
          borderRadius: br,
          shadows: style.elev2Shadows,
          devicePixelRatio: pill.dpr,
        ),
      );
      expect(
        delta,
        lessThanOrEqualTo(baseline),
        reason: '${pill.name} exceeded Skia baseline $baseline (got $delta)',
      );
    }

    // Fractional 8-slice sizes align directly to exact sz (zero bottom/right
    // seam gap) while keeping every full interior pixel strictly alpha == 0.
    {
      const fracSz = Size(280.35, 124.75);
      const br = BorderRadius.all(Radius.circular(12));
      const dpr = 2.0;
      const pad = 52.0;
      final wPx = ((fracSz.width + pad * 2) * dpr).ceil();
      final hPx = ((fracSz.height + pad * 2) * dpr).ceil();
      final refPx = await _rasterizeRgba(
        tester,
        wPx: wPx,
        hPx: hPx,
        dpr: dpr,
        pad: pad,
        draw: (c) => _drawEvenOddRefRect(
          c,
          fracSz,
          br,
          BoxShape.rectangle,
          style.menuShadows,
        ),
      );
      final testPx = await _rasterizeRgba(
        tester,
        wPx: wPx,
        hPx: hPx,
        dpr: dpr,
        pad: pad,
        draw: (c) => paintOpticalOutsetShadows(
          c,
          fracSz,
          borderRadius: br,
          shadows: style.menuShadows,
          devicePixelRatio: dpr,
        ),
      );
      // Bilinear 2x2 resampling of a subpixel-shifted corner arc has a max
      // support radius of 1.5 physical px (0.75pt @2x, strictly beneath the
      // 1pt border rim); every full interior pixel on straight edges stays
      // strictly 0 starting at 0.5 physical px inward.
      final strictInnerRR = br.toRRect(Offset.zero & fracSz).deflate(1.5 / dpr);
      var maxInteriorAlpha = 0;
      var worstInnerInfo = '';
      var maxStraightInnerAlpha = 0;
      var worstStraightInfo = '';
      var maxStraightDiff = 0;
      var worstStraightDiffInfo = '';
      for (var y = 0; y < hPx; y++) {
        final ly = (y + 0.5) / dpr - pad;
        for (var x = 0; x < wPx; x++) {
          final lx = (x + 0.5) / dpr - pad;
          final idx = (y * wPx + x) * 4;
          if (strictInnerRR.contains(Offset(lx, ly))) {
            if (testPx[idx + 3] > maxInteriorAlpha) {
              maxInteriorAlpha = testPx[idx + 3];
              worstInnerInfo =
                  'at ($lx,$ly) testA=${testPx[idx + 3]} refA=${refPx[idx + 3]}';
            }
          }
          final insideStraightX =
              lx >= 0.5 / dpr &&
              lx <= fracSz.width - 0.5 / dpr &&
              ly >= 20 &&
              ly <= fracSz.height - 20;
          final insideStraightY =
              ly >= 0.5 / dpr &&
              ly <= fracSz.height - 0.5 / dpr &&
              lx >= 20 &&
              lx <= fracSz.width - 20;
          if (insideStraightX || insideStraightY) {
            if (testPx[idx + 3] > maxStraightInnerAlpha) {
              maxStraightInnerAlpha = testPx[idx + 3];
              worstStraightInfo =
                  'at ($lx,$ly) testA=${testPx[idx + 3]} refA=${refPx[idx + 3]}';
            }
          }
          // On fractional sizes (560.7 x 249.5 px), only the single pixel
          // straddling the subpixel outline differs between non-AA blit and
          // even-odd AA clip; every exterior shadow pixel >= 0.5 physical px
          // outside must match the direct reference without seam gaps.
          final onStraightSpan =
              (lx >= 20 && lx <= fracSz.width - 20) ||
              (ly >= 20 && ly <= fracSz.height - 20);
          final outsideOutline =
              lx <= -0.5 / dpr ||
              lx >= fracSz.width + 0.5 / dpr ||
              ly <= -0.5 / dpr ||
              ly >= fracSz.height + 0.5 / dpr;
          if (onStraightSpan && outsideOutline) {
            for (var k = 0; k < 4; k++) {
              final d = (refPx[idx + k] - testPx[idx + k]).abs();
              if (d > maxStraightDiff) {
                maxStraightDiff = d;
                worstStraightDiffInfo =
                    'at ($lx,$ly) ch=$k test=${testPx[idx + k]} ref=${refPx[idx + k]}';
              }
            }
          }
        }
      }
      expect(maxInteriorAlpha, 0, reason: worstInnerInfo);
      expect(maxStraightInnerAlpha, 0, reason: worstStraightInfo);
      expect(
        maxStraightDiff,
        lessThanOrEqualTo(2),
        reason:
            'fractional 8-slice straight seam diverged by $maxStraightDiff ($worstStraightDiffInfo)',
      );
    }

    // Real production tailed bubble path (_MessageShape._path with bottom+0.5
    // bezier control point) across 8-slice, h4-slice, exact small, 1x & 2x.
    final realTailedShape = debugTailedBubbleShadowShape;
    for (final dpr in const [1.0, 2.0]) {
      for (final sz in const [
        Size(280, 140),
        Size(220, 41.25),
        Size(54, 41.25),
      ]) {
        final rect = Offset.zero & sz;
        final inner = debugTailedBubblePath(rect);
        final delta = await _maxChannelDelta(
          tester,
          size: sz,
          dpr: dpr,
          pad: 32,
          drawRef: (c) => paintOpticalOutsetPathShadows(
            c,
            inner,
            rect,
            style.elev2Shadows,
            shadowPathBuilder: (s) => realTailedShape.shadowPath(s, rect),
          ),
          drawTest: (c) => paintOpticalOutsetPathShadows(
            c,
            inner,
            rect,
            style.elev2Shadows,
            sliceShape: realTailedShape,
            devicePixelRatio: dpr,
          ),
        );
        expect(
          delta,
          lessThanOrEqualTo(1),
          reason: 'real tailed bubble $sz @${dpr}x delta=$delta',
        );
      }
    }

    // Multiple distinct large sizes share ONE 8-slice texture entry.
    debugClearOpticalShadowCache(flush: true);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    for (final sz in const [Size(400, 300), Size(813, 763), Size(2315, 1282)]) {
      paintOpticalOutsetShadows(
        canvas,
        sz,
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        shadows: style.islandShadows,
        devicePixelRatio: 2.0,
      );
    }
    rec.endRecording().dispose();
    final reuseStats = debugOpticalShadowCacheStats();
    expect(reuseStats.sliceEntries, 1);
    expect(reuseStats.sizedEntries, 0);
    expect(reuseStats.totalBytes, lessThan(600 * 1024));
  });

  testWidgets(
    'outset shadow cache guards degenerate inputs, isolates animated radii, '
    'enforces LRU and 16MB budget, distinguishes custom shapes, and clears on '
    'theme switch',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;

      // Non-finite sizes/DPR/shadows and sub-pixel positive sizes must never throw.
      {
        final rec = ui.PictureRecorder();
        final c = Canvas(rec);
        for (final badSz in const [
          Size(double.nan, 100),
          Size(100, double.infinity),
          Size(double.infinity, double.infinity),
          Size(0.00004, 0.00004),
          Size(200, 0.00004),
        ]) {
          paintOpticalOutsetShadows(
            c,
            badSz,
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            shadows: style.elev2Shadows,
            devicePixelRatio: 2.0,
          );
        }
        for (final badDpr in const [double.nan, double.infinity, 0.0, -2.0]) {
          paintOpticalOutsetShadows(
            c,
            const Size(120, 48),
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            shadows: style.elev2Shadows,
            devicePixelRatio: badDpr,
          );
        }
        paintOpticalOutsetShadows(
          c,
          const Size(120, 48),
          borderRadius: const BorderRadius.all(Radius.circular(12)),
          shadows: const [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 8,
              spreadRadius: double.nan,
            ),
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 8,
              offset: Offset(double.infinity, 0),
            ),
          ],
          devicePixelRatio: 2.0,
        );
        paintOpticalOutsetPathShadows(
          c,
          Path(),
          const Rect.fromLTWH(double.nan, 0, 100, 50),
          style.elev2Shadows,
          sliceShape: debugTailedBubbleShadowShape,
          devicePixelRatio: 2.0,
        );
        rec.endRecording().dispose();
      }

      // Mutating a caller-owned BoxShadow list must not reuse a stale spec.
      debugClearOpticalShadowCache(flush: true);
      {
        final mutable = <BoxShadow>[
          const BoxShadow(
            color: Color(0xCC000000),
            blurRadius: 4,
            offset: Offset(0, 2),
          ),
        ];
        final before = await _rasterizeRgba(
          tester,
          wPx: 200,
          hPx: 120,
          dpr: 1.0,
          pad: 20,
          draw: (c) => paintOpticalOutsetShadows(
            c,
            const Size(160, 80),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
            shadows: mutable,
            devicePixelRatio: 1.0,
          ),
        );
        mutable[0] = const BoxShadow(
          color: Color(0x22000000),
          blurRadius: 12,
          offset: Offset(0, 6),
        );
        final after = await _rasterizeRgba(
          tester,
          wPx: 200,
          hPx: 120,
          dpr: 1.0,
          pad: 20,
          draw: (c) => paintOpticalOutsetShadows(
            c,
            const Size(160, 80),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
            shadows: mutable,
            devicePixelRatio: 1.0,
          ),
        );
        var maxDiff = 0;
        for (var i = 0; i < before.length; i++) {
          final d = (before[i] - after[i]).abs();
          if (d > maxDiff) maxDiff = d;
        }
        expect(maxDiff, greaterThan(40));
      }

      // Custom shapes sharing a tag with distinct insets do not collide.
      debugClearOpticalShadowCache(flush: true);
      {
        final shapeA = OpticalShadowShape(
          tag: #sharedCustomTag,
          cornerInsets: const EdgeInsets.all(8),
          innerPath: (r) => Path()
            ..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(8))),
          shadowPath: (s, r) => Path()
            ..addRRect(
              RRect.fromRectAndRadius(
                r.shift(s.offset).inflate(s.spreadRadius),
                const Radius.circular(8),
              ),
            ),
        );
        final shapeB = OpticalShadowShape(
          tag: #sharedCustomTag,
          cornerInsets: const EdgeInsets.all(16),
          innerPath: shapeA.innerPath,
          shadowPath: shapeA.shadowPath,
        );
        final rec = ui.PictureRecorder();
        final c = Canvas(rec);
        const rect = Rect.fromLTWH(0, 0, 240, 120);
        paintOpticalOutsetPathShadows(
          c,
          shapeA.innerPath(rect),
          rect,
          style.elev2Shadows,
          sliceShape: shapeA,
          devicePixelRatio: 2.0,
        );
        paintOpticalOutsetPathShadows(
          c,
          shapeB.innerPath(rect),
          rect,
          style.elev2Shadows,
          sliceShape: shapeB,
          devicePixelRatio: 2.0,
        );
        rec.endRecording().dispose();
        expect(debugOpticalShadowCacheStats().sliceEntries, 2);
      }

      // Animated interpolated radii (e.g. lerpDouble(0, 12, t)) go into
      // _sizedCache so they never evict core static 8-slice entries.
      debugClearOpticalShadowCache(flush: true);
      {
        final rec = ui.PictureRecorder();
        final c = Canvas(rec);
        paintOpticalOutsetShadows(
          c,
          const Size(300, 200),
          borderRadius: const BorderRadius.all(Radius.circular(14)),
          shadows: style.islandShadows,
          devicePixelRatio: 2.0,
        );
        for (var i = 1; i <= 40; i++) {
          paintOpticalOutsetShadows(
            c,
            const Size(300, 200),
            borderRadius: BorderRadius.circular(12.0 * (i / 41.0)),
            shadows: style.elev2Shadows,
            devicePixelRatio: 2.0,
          );
        }
        rec.endRecording().dispose();
        final stats = debugOpticalShadowCacheStats();
        expect(stats.sliceEntries, 1);
        expect(stats.sizedEntries, 40);
      }

      // Trigger LRU evictions during an active frame's paint phase so retired
      // textures are deferred to post-frame disposal rather than freed mid-frame.
      debugClearOpticalShadowCache(flush: true);
      var inFramePending = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 300,
            height: 200,
            child: CustomPaint(
              painter: _ShadowOverflowPainter(
                style.elev1Shadows,
                onPainted: () => inFramePending =
                    debugOpticalShadowCacheStats().pendingDisposals,
              ),
            ),
          ),
        ),
      );

      final over = debugOpticalShadowCacheStats();
      expect(over.sliceEntries, 32);
      expect(over.sizedEntries, 48);
      expect(over.totalBytes, lessThanOrEqualTo(16 * 1024 * 1024));
      expect(inFramePending, greaterThan(0));
      expect(over.pendingDisposals, 0);

      // Switching theme clears every cached shadow texture immediately.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pump();
      final cleared = debugOpticalShadowCacheStats();
      expect(cleared.sliceEntries, 0);
      expect(cleared.sizedEntries, 0);
      expect(cleared.totalBytes, 0);
      expect(cleared.pendingDisposals, 0);
    },
  );

  testWidgets(
    'RenderOpticalBox toggles dynamic RepaintBoundary only during active edge '
    'hover, skips dead-zone work, expands paintBounds for outset shadows, and '
    'guards topBorderGap',
    (tester) async {
      await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;

      // 1. OpticalHoverRim.card starts with 0 active RepaintBoundary at rest.
      final cardKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: KeyedSubtree(
              key: cardKey,
              child: OpticalHoverRim.card(
                child: const SizedBox(width: 160, height: 60),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        _countActiveRepaintBoundaries(
          cardKey.currentContext!.findRenderObject()!,
        ),
        0,
      );

      // 2. Large surface island: 0 boundaries at rest and in center dead zone;
      //    2 boundaries during active edge hover isolating parent backdrop and
      //    child subtree (0 child/parent repaints on edge motion & parent rebuild);
      //    0 boundaries again after pointer exits and fade settles.
      var bgPaints = 0;
      var childPaints = 0;
      final rootKey = GlobalKey();
      final rimKey = GlobalKey();
      late StateSetter rebuildHost;
      var tickCount = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(900, 700),
              devicePixelRatio: 2.0,
            ),
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuildHost = setState;
                return SizedBox(
                  key: rootKey,
                  width: 900,
                  height: 700,
                  child: CustomPaint(
                    painter: _CountingPainter(() => bgPaints++),
                    child: Center(
                      child: OpticalHoverRim(
                        key: rimKey,
                        scale: SpecularScale.surface,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(14),
                        ),
                        showStaticRim: true,
                        outsetShadows: style.islandShadows,
                        width: 720,
                        height: 560,
                        child: CustomPaint(
                          painter: _CountingPainter(() => childPaints++),
                          child: SizedBox.expand(child: Text('$tickCount')),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      final rimRo =
          rimKey.currentContext!.findRenderObject()! as RenderOpticalBox;
      expect(_countActiveRepaintBoundaries(rimRo), 0);
      // paintBounds must expand outside local size to keep outset shadows unclipped.
      expect(rimRo.paintBounds.left, lessThan(-10));
      expect(rimRo.paintBounds.bottom, greaterThan(560 + 20));

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: const Offset(4, 4));
      await tester.pump();

      // Move inside center dead zone (> 227px from every edge): 0 boundaries,
      // 0 extra animations, 0 parent/child repaints.
      final rect = tester.getRect(find.byKey(rimKey));
      final bgBeforeDead = bgPaints;
      final childBeforeDead = childPaints;
      await pointer.moveTo(rect.center);
      await tester.pump();
      await pointer.moveTo(rect.center + const Offset(15, -10));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_countActiveRepaintBoundaries(rimRo), 0);
      expect(bgPaints, bgBeforeDead);
      expect(childPaints, childBeforeDead);

      // Move into edge specular band: activates 2 dynamic boundaries.
      await pointer.moveTo(rect.topLeft + const Offset(20, 16));
      await tester.pump();
      expect(_countActiveRepaintBoundaries(rimRo), 2);
      await tester.pump(const Duration(milliseconds: 300));
      final bgAtEdge = bgPaints;
      final childAtEdge = childPaints;

      // Subsequent sweeps along edge must not repaint parent backdrop or child.
      for (var dx = 40.0; dx <= 160.0; dx += 30.0) {
        await pointer.moveTo(rect.topLeft + Offset(dx, 16));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(bgPaints, bgAtEdge);
      expect(childPaints, childAtEdge);

      // Parent widget rebuild during active hover must NOT reset _AutoOpticalBoundary.
      rebuildHost(() => tickCount++);
      await tester.pump();
      expect(_countActiveRepaintBoundaries(rimRo), 2);

      // Exit and wait for 165ms fade-out: both boundaries release back to 0.
      await pointer.moveTo(const Offset(2, 2));
      await pointer.removePointer();
      await tester.pumpAndSettle();
      expect(_countActiveRepaintBoundaries(rimRo), 0);

      // 3. topBorderGap hardware difference clip removes only [40, 120] and
      //    ignores non-finite gap values safely.
      final gap = ValueNotifier<({double left, double right})?>((
        left: 40.0,
        right: 120.0,
      ));
      addTearDown(gap.dispose);

      final shotKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1.0),
            child: Center(
              child: RepaintBoundary(
                key: shotKey,
                child: ColoredBox(
                  color: const Color(0xFF000000),
                  child: OpticalHoverRim(
                    scale: SpecularScale.surface,
                    borderRadius: const BorderRadius.all(Radius.circular(14)),
                    showStaticRim: true,
                    showTopHighlight: true,
                    showInnerTopHighlight: true,
                    staticRimTopColor: const Color(0xFFFFFFFF),
                    staticRimBottomColor: const Color(0xFFFFFFFF),
                    innerTopHighlightColor: const Color(0xFFFFFFFF),
                    topBorderGap: gap,
                    child: const SizedBox(width: 240, height: 100),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final ro =
          shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1.0));
      final bd = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final w = img!.width;
      img.dispose();
      final px = bd!.buffer.asUint8List();

      int maxLumaAtX(int x) {
        var best = 0;
        for (var y = 0; y <= 2; y++) {
          final i = (y * w + x) * 4;
          final luma = math.max(px[i], math.max(px[i + 1], px[i + 2]));
          if (luma > best) best = luma;
        }
        return best;
      }

      expect(maxLumaAtX(80), 0);
      expect(maxLumaAtX(24), greaterThan(100));
      expect(maxLumaAtX(180), greaterThan(100));

      gap.value = (left: double.nan, right: double.infinity);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'real OpticalFrostedSurface, ChatComposer blur-free surfaces, OpticalAmbientBackdrop, '
    'and OpticalRunningBorder dynamic boundaries preserve visuals and isolation',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;

      // 1. OpticalAmbientBackdrop adds zero RepaintBoundary.
      final bgProbe = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            key: bgProbe,
            width: 320,
            height: 200,
            child: const OpticalAmbientBackdrop(child: SizedBox.expand()),
          ),
        ),
      );
      expect(
        _countActiveRepaintBoundaries(
          bgProbe.currentContext!.findRenderObject()!,
        ),
        0,
      );

      // 2. Real OpticalFrostedSurface renders opaque gradient surface without
      //    any per-widget BackdropFilter pass.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 320,
              height: 80,
              child: OpticalFrostedSurface(
                borderRadius: const BorderRadius.all(Radius.circular(12)),
                topColor: style.composerFrostedTop,
                bottomColor: style.composerFrostedBottom,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);

      // 3. Real ChatComposer: both docked and inline edit omit BackdropFilter,
      //    and non-optical theme adds zero RepaintBoundary around ComposerImages.
      final session = ChatSession(historyCount: 0);
      addTearDown(session.dispose);

      Widget composerHost({ValueChanged<ComposerMessage>? onSubmit}) =>
          MaterialApp(
            theme: buildAppTheme(),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 520,
                  child: ChatComposer(
                    session: session,
                    draft: session.draft,
                    onSubmit: onSubmit,
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(composerHost());
      await tester.pump();
      expect(find.byType(OpticalFrostedSurface), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        tester
            .renderObject(find.byType(ComposerImages))
            .parent!
            .isRepaintBoundary,
        isTrue,
      );

      await tester.pumpWidget(composerHost(onSubmit: (_) {}));
      await tester.pump();
      expect(find.byType(OpticalFrostedSurface), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(composerHost());
      await tester.pump();
      final imagesRo = tester.renderObject(find.byType(ComposerImages));
      expect(imagesRo.parent!.isRepaintBoundary, isFalse);

      // 4. Real OpticalRunningBorder toggles 2 dynamic boundaries only while
      //    animating and expands paintBounds to keep shadows + blur halo unclipped.
      await tester.runAsync(
        () =>
            themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      final runKey = GlobalKey();
      var inits = 0, disposes = 0;

      Widget runHost({required bool running, required bool focused}) =>
          Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(disableAnimations: false),
              child: Center(
                child: SizedBox(
                  key: runKey,
                  width: 320,
                  height: 84,
                  child: OpticalRunningBorder(
                    running: running,
                    focused: focused,
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    child: _LifecycleProbe(
                      onInit: () => inits++,
                      onDispose: () => disposes++,
                    ),
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(runHost(running: false, focused: true));
      await tester.pump();
      final runRo = runKey.currentContext!.findRenderObject()!;
      expect(_countActiveRepaintBoundaries(runRo), 0);

      await tester.pumpWidget(runHost(running: true, focused: false));
      await tester.pump();
      expect(_countActiveRepaintBoundaries(runRo), 2);
      final boundaries = <RenderObject>[];
      void collect(RenderObject n) {
        if (n.isRepaintBoundary) boundaries.add(n);
        n.visitChildren(collect);
      }

      collect(runRo);
      for (final b in boundaries) {
        expect(b.paintBounds.left, lessThanOrEqualTo(-14));
        expect(b.paintBounds.bottom, greaterThanOrEqualTo(84 + 14));
      }

      await tester.pumpWidget(runHost(running: false, focused: false));
      await tester.pump();
      expect(_countActiveRepaintBoundaries(runRo), 0);
      expect(inits, 1);
      expect(disposes, 0);
    },
  );

  testWidgets('OpticalRRectClip matches asymmetric ClipRRect pixel-for-pixel, '
      'HeadedIsland(0,0) avoids ClipPath, shimmerGradient reuses constant stops, '
      'and high-frequency StepClock widgets isolate repaints', (tester) async {
    await _mountObsidianTheme(tester);
    final style = ThemeSurfaceStyle.obsidianIndigo;

    // 1. OpticalRRectClip with square top-left (topLeft: 0, others: 16) uses
    //    two nested kSimple ClipRRects and matches direct ClipRRect pixels.
    final asymRadius = Island.radiusOf(topLeft: 0);
    Future<Uint8List> renderClipped(Widget clipper) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 160,
                height: 96,
                child: ColoredBox(
                  color: const Color(0xFF06070A),
                  child: clipper,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final ro =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = (await tester.runAsync(() => ro.toImage(pixelRatio: 2.0)))!;
      final bd = (await tester.runAsync(
        () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      img.dispose();
      return bd.buffer.asUint8List();
    }

    const fillSample = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF5E6AD2), Color(0xFF1F273B)],
        ),
      ),
    );
    final refPixels = await renderClipped(
      ClipRRect(borderRadius: asymRadius, child: fillSample),
    );
    final optPixels = await renderClipped(
      OpticalRRectClip(borderRadius: asymRadius, child: fillSample),
    );
    expect(find.byType(OpticalRRectClip), findsOneWidget);
    expect(find.byType(ClipPath), findsNothing);
    var maxClipDiff = 0;
    for (var i = 0; i < refPixels.length; i++) {
      final d = (refPixels[i] - optPixels[i]).abs();
      if (d > maxClipDiff) maxClipDiff = d;
    }
    expect(
      maxClipDiff,
      lessThanOrEqualTo(1),
      reason: 'OpticalRRectClip diverged from ClipRRect by $maxClipDiff/255',
    );

    // Composited child (needsCompositing == true) also matches pixel-for-pixel.
    final compPixels = await renderClipped(
      OpticalRRectClip(
        borderRadius: asymRadius,
        child: const RepaintBoundary(child: fillSample),
      ),
    );
    var maxCompDiff = 0;
    for (var i = 0; i < refPixels.length; i++) {
      final d = (refPixels[i] - compPixels[i]).abs();
      if (d > maxCompDiff) maxCompDiff = d;
    }
    expect(
      maxCompDiff,
      lessThanOrEqualTo(1),
      reason:
          'Composited OpticalRRectClip diverged from ClipRRect by $maxCompDiff/255',
    );

    // Corner radius animation across topLeft 0 <-> 16 never unmounts child.
    var clipInits = 0, clipDisposes = 0;
    Widget buildAnimClip(BorderRadius br, {Clip clip = Clip.antiAlias}) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 160,
              height: 96,
              child: OpticalRRectClip(
                borderRadius: br,
                clipBehavior: clip,
                child: _LifecycleProbe(
                  onInit: () => clipInits++,
                  onDispose: () => clipDisposes++,
                ),
              ),
            ),
          ),
        );
    await tester.pumpWidget(buildAnimClip(Island.radiusOf(topLeft: 0)));
    await tester.pumpWidget(buildAnimClip(Island.radiusOf(topLeft: 6)));
    await tester.pumpWidget(buildAnimClip(Island.radiusOf(topLeft: 16)));
    await tester.pumpWidget(buildAnimClip(BorderRadius.zero));
    await tester.pumpWidget(
      buildAnimClip(Island.radiusOf(topLeft: 0), clip: Clip.none),
    );
    await tester.pumpWidget(buildAnimClip(Island.radiusOf(topLeft: 0)));
    expect(clipInits, 1);
    expect(clipDisposes, 0);

    // Degenerate tiny box (< 2*r) and inset variants render without error.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: OpticalRRectClip(
              borderRadius: asymRadius,
              inset: const EdgeInsets.all(1),
              child: fillSample,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 2. HeadedIsland(header: 0, footer: 0) uses OpticalRRectClip, not ClipPath.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: IslandStyle(
          on: true,
          child: SizedBox(
            width: 220,
            height: 160,
            child: HeadedIsland(
              header: 0,
              color: const Color(0xFF0E1017),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ClipPath), findsNothing);
    expect(find.byType(OpticalRRectClip), findsOneWidget);

    // 3. shimmerGradient keeps constant stops across ticks (no LUT rebuild).
    const base = Color(0xFFA7AFBF);
    final g1 = style.shimmerGradient(
      const Duration(milliseconds: 200),
      base: base,
      still: false,
    );
    final g2 = style.shimmerGradient(
      const Duration(milliseconds: 900),
      base: base,
      still: false,
    );
    expect(identical(g1.stops, g2.stops), isTrue);
    expect(g1.begin, isNot(g2.begin));
    expect(g1.end, isNot(g2.end));

    // 4. High-frequency StepClock animation widgets isolate repaints.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(
          body: Column(
            children: [
              IdeSpinning(SizedBox(width: 14, height: 14)),
              ShimmerText('Thinking'),
              PixelLoader.agent(size: 16),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(IdeSpinning),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ShimmerText),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(PixelLoader),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );

    // 5. OpticalRunningBorder stays active while unfocused (inactive) and
    //    renders cleanly across multiple frames without MaskFilter blur.
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(disableAnimations: false),
          child: Center(
            child: SizedBox(
              width: 360,
              height: 84,
              child: OpticalRunningBorder(
                running: true,
                focused: false,
                borderRadius: const BorderRadius.all(Radius.circular(12)),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 34));
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets(
    'smooth multi-zone pointer trajectory coalesces 1000Hz events, keeps dead-zone '
    'idle at 0 frames, and releases hover/boundaries/shadow textures on background & memory pressure',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final islandKey = GlobalKey();
      final btnKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OpticalSyncScope(
                  child: Row(
                    children: [
                      for (var i = 0; i < 4; i++)
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: OpticalHoverRim(
                            key: i == 0 ? btnKey : null,
                            scale: SpecularScale.compact,
                            syncWithScope: true,
                            showStaticRim: true,
                            borderRadius: BorderRadius.circular(8),
                            child: const SizedBox(width: 64, height: 28),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: OpticalHoverRim(
                    key: islandKey,
                    scale: SpecularScale.surface,
                    showStaticRim: true,
                    showTopHighlight: true,
                    outsetShadows: style.elev2Shadows,
                    backgroundGradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        style.bubbleSurfaceTop,
                        style.bubbleSurfaceBottom,
                      ],
                    ),
                    borderRadius: BorderRadius.circular(14),
                    child: const SizedBox(width: 640, height: 560),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final islandRect = tester.getRect(find.byKey(islandKey));
      final islandRo = tester.renderObject<RenderOpticalBox>(
        find.byKey(islandKey),
      );
      final btnRect = tester.getRect(find.byKey(btnKey));

      // Paint a pill button shadow (h4Slice) to populate transient _sizedCache.
      final rec = ui.PictureRecorder();
      paintOpticalOutsetShadows(
        Canvas(rec),
        const Size(44, 24),
        borderRadius: BorderRadius.circular(12),
        shadows: style.elev1Shadows,
        devicePixelRatio: 2.0,
      );
      rec.endRecording().dispose();
      expect(debugOpticalShadowCacheStats().sliceEntries, greaterThan(0));
      expect(debugOpticalShadowCacheStats().sizedEntries, greaterThan(0));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();

      // 1. Burst 8 sub-millisecond (1000Hz) hover events along the island edge
      //    within a single frame — coalesced cleanly with zero exceptions.
      for (var i = 0; i < 8; i++) {
        await mouse.moveTo(
          Offset(islandRect.left + 12 + i * 4.0, islandRect.top + 6),
        );
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(islandRo.isRepaintBoundary, isTrue);

      // 2. Glide smoothly across sync scope buttons and back into the island's
      //    dead-zone interior; once settled inside the dead zone, further
      //    interior motion must schedule 0 frames and keep boundary off.
      for (var step = 1; step <= 6; step++) {
        final t = step / 6.0;
        await mouse.moveTo(Offset.lerp(islandRect.topLeft, btnRect.center, t)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await mouse.moveTo(islandRect.center);
      await tester.pump(const Duration(milliseconds: 300));
      expect(islandRo.isRepaintBoundary, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      for (var i = 0; i < 10; i++) {
        await mouse.moveTo(
          islandRect.center + Offset((i - 5) * 3.0, (i % 3 - 1) * 4.0),
        );
      }
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(islandRo.isRepaintBoundary, isFalse);

      // 3. Re-hover island edge, then background window (inactive -> hidden):
      //    hover boundary releases and transient _sizedCache is trimmed.
      await mouse.moveTo(Offset(islandRect.left + 8, islandRect.top + 8));
      await tester.pump(const Duration(milliseconds: 16));
      expect(islandRo.isRepaintBoundary, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 220));
      expect(islandRo.isRepaintBoundary, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(debugOpticalShadowCacheStats().sizedEntries, 0);

      // 4. Memory pressure clears all cached shadow textures immediately.
      tester.binding.handleMemoryPressure();
      await tester.pump();
      final afterPressure = debugOpticalShadowCacheStats();
      expect(afterPressure.sliceEntries, 0);
      expect(afterPressure.sizedEntries, 0);
      expect(afterPressure.totalBytes, 0);

      // 5. Hot theme switch after hover leaves zero disposed-shader errors.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pump();
      await tester.runAsync(
        () =>
            themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'multi-session workload runs 4 parallel sessions with zero ShimmerText rebuilds, '
    'deduplicated ActivityRow glyph builds, and pure-GPU ThreadStatusMark halo',
    (tester) async {
      await _mountObsidianTheme(tester);

      var shimmerBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var s = 0; s < 4; s++)
                  Row(
                    children: [
                      const ThreadStatusMark(ThreadStatus.running),
                      const SizedBox(width: 6),
                      const ThreadStatusMark(ThreadStatus.needsInput),
                      const SizedBox(width: 6),
                      const ThreadStatusMark(ThreadStatus.unread),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OpticalRunningBorder(
                          running: true,
                          focused: s == 0,
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Row(
                              children: [
                                ActivityRow(
                                  label: 'Planning next move',
                                  random: math.Random(s + 1),
                                ),
                                const SizedBox(width: 8),
                                if (s == 0)
                                  Builder(
                                    builder: (_) {
                                      shimmerBuilds++;
                                      return const ShimmerText('Running');
                                    },
                                  )
                                else
                                  const ShimmerText('Running'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );

      await tester.pump();
      final buildsAfterMount = shimmerBuilds;
      // Pump 1.2s of 30Hz multi-session animation (36 frames).
      for (var i = 0; i < 36; i++) {
        await tester.pump(const Duration(milliseconds: 34));
      }
      // ShimmerText's OpticalShimmerMask updates only its ShaderMaskLayer at
      // paint time — zero widget rebuilds across 36 animated frames.
      expect(shimmerBuilds, buildsAfterMount);
      expect(find.byType(OpticalShimmerMask), findsNWidgets(8));
      expect(tester.takeException(), isNull);

      // Verify ThreadStatusMark.needsInput renders visible 2x GPU radial halo.
      final warnBoundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: Center(
              child: RepaintBoundary(
                key: warnBoundary,
                child: const Padding(
                  padding: EdgeInsets.all(10),
                  child: ThreadStatusMark(ThreadStatus.needsInput),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final rb =
          warnBoundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final img = await tester.runAsync(() => rb.toImage(pixelRatio: 2.0));
      final bd = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      img!.dispose();
      final px = bd!.buffer.asUint8List();
      var nonZeroAlpha = 0;
      for (var i = 3; i < px.length; i += 4) {
        if (px[i] > 0) nonZeroAlpha++;
      }
      // 7px core at 2x is ~154 px; radial halo expands visible lit pixels well
      // beyond the solid dot alone.
      expect(nonZeroAlpha, greaterThan(220));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpticalAmbientBackdrop and OpticalCardSurface bake compact low-res glow textures '
    'with sharp rounded corners and release all textures & ImageShaders on background/theme switch',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      final cardKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: OpticalAmbientBackdrop(
              child: Center(
                child: RepaintBoundary(
                  key: cardKey,
                  child: SizedBox(
                    width: 480,
                    height: 320,
                    child: OpticalCardSurface(
                      style: style,
                      frosted: true,
                      borderRadius: BorderRadius.circular(16),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final stats = debugOpticalGlowCacheStats();
      expect(stats.entries, 2);
      expect(stats.shaders, 1);
      // Both baked textures combined must stay well under 512 KB (vs ~46 MB
      // full-screen backing stores).
      expect(stats.totalBytes, greaterThan(0));
      expect(stats.totalBytes, lessThan(512 * 1024));

      // Verify corner outside the 16px rounded radius stays transparent while
      // interior top aura is visibly lit.
      final rb =
          cardKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await tester.runAsync(() => rb.toImage(pixelRatio: 1.0));
      final bd = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      img!.dispose();
      final px = bd!.buffer.asUint8List();
      final w = 480;
      // Top-left pixel (0,0) is outside r=16 corner -> alpha must be 0.
      expect(px[3], 0);
      // Top-center interior (240, 16) -> lit card surface + top indigo aura.
      final topOff = (16 * w + 240) * 4;
      expect(px[topOff + 3], greaterThan(180));
      // Bottom-center interior (240, 300) -> darker bottom gradient than top aura.
      final botOff = (300 * w + 240) * 4;
      expect(px[topOff + 2], greaterThanOrEqualTo(px[botOff + 2]));

      // Window hidden clears baked glow textures and ImageShaders immediately.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(debugOpticalGlowCacheStats().entries, 0);
      expect(debugOpticalGlowCacheStats().shaders, 0);
      expect(debugOpticalGlowCacheStats().totalBytes, 0);

      // Re-render and verify theme switch also flushes the glow cache cleanly.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 240,
              child: OpticalCardSurface(
                style: style,
                frosted: false,
                borderRadius: BorderRadius.circular(12),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(debugOpticalGlowCacheStats().entries, 1);

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pump();
      expect(debugOpticalGlowCacheStats().entries, 0);
      expect(debugOpticalGlowCacheStats().shaders, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Optical surface polish: collinear top highlight, menu row selection, '
    'flat switches/chips, ActivityStrip expand transition, IslandTabShape '
    'seam alignment, and compact flat IdeTabStrip',
    (tester) async {
      await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;

      // 1. Collinear y=0.5px inner top highlight stays on row y=0 (never draws
      //    a separate bright bar at y=1) and vanishes when alpha is 0.
      Future<Uint8List> captureRim(Color? hlColor) async {
        final key = GlobalKey();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: RepaintBoundary(
                key: key,
                child: ColoredBox(
                  color: const Color(0xFF0B0E17),
                  child: SizedBox(
                    width: 160,
                    height: 44,
                    child: OpticalHoverRim(
                      borderRadius: BorderRadius.circular(10),
                      enabled: false,
                      showStaticRim: true,
                      showInnerTopHighlight: true,
                      innerTopHighlightColor: hlColor,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final rb =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = (await tester.runAsync(() => rb.toImage(pixelRatio: 1.0)))!;
        final bd = (await tester.runAsync(
          () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        img.dispose();
        return bd.buffer.asUint8List();
      }

      final collinearPx = await captureRim(style.innerTopHighlightColor);
      final singleRimPx = await captureRim(Colors.transparent);
      // Center of top edge (x=80, y=0) is brighter with collinear highlight,
      // while row y=1 immediately below stays identical to single-rim baseline.
      final topCenterY0 = (0 * 160 + 80) * 4;
      final topCenterY1 = (1 * 160 + 80) * 4;
      expect(
        collinearPx[topCenterY0 + 2],
        greaterThan(singleRimPx[topCenterY0 + 2]),
      );
      expect(
        (collinearPx[topCenterY1 + 2] - singleRimPx[topCenterY1 + 2]).abs(),
        lessThanOrEqualTo(1),
      );

      // 2. OpticalControlSurface default specular gating & flat micro controls.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OpticalControlSurface(
                  key: const ValueKey('primary-compact'),
                  tier: OpticalControlTier.primary,
                  scale: SpecularScale.compact,
                  child: const Text('Run'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('primary-micro'),
                  tier: OpticalControlTier.primary,
                  scale: SpecularScale.micro,
                  child: const Text('Go'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('menu-selected-row'),
                  tier: OpticalControlTier.row,
                  selected: true,
                  showLeftSelectionArc: false,
                  child: const Text('Selected item'),
                ),
                IdeSwitch(
                  value: true,
                  semanticLabel: 'Toggle',
                  onChanged: (_) {},
                ),
                IdeTabStrip(
                  flat: true,
                  small: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IdeEditorTab(
                        icon: const Icon(Codicons.terminal, size: 13),
                        label: 'zsh',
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
      await tester.pump();

      OpticalHoverRim rimOf(Finder parent) => tester.widget<OpticalHoverRim>(
        find.descendant(of: parent, matching: find.byType(OpticalHoverRim)),
      );
      final compactPrimary = rimOf(
        find.byKey(const ValueKey('primary-compact')),
      );
      final microPrimary = rimOf(find.byKey(const ValueKey('primary-micro')));
      final menuSelected = rimOf(
        find.byKey(const ValueKey('menu-selected-row')),
      );
      final switchRim = rimOf(find.byType(IdeSwitch));
      final compactTabRim = rimOf(find.byType(IdeEditorTab));

      expect(compactPrimary.enabled, isTrue);
      expect(compactPrimary.outsetShadows, isNotNull);
      expect(microPrimary.enabled, isFalse);
      expect(microPrimary.outsetShadows, isNull);
      expect(menuSelected.enabled, isTrue);
      expect(menuSelected.showStaticRim, isTrue);
      expect(menuSelected.staticRimTopColor, style.menuSelectedRimTop);
      expect(menuSelected.staticRimBottomColor, style.menuSelectedRimBottom);
      expect(switchRim.enabled, isFalse);
      expect(switchRim.outsetShadows, isNull);
      expect(compactTabRim.enabled, isTrue);
      expect(compactTabRim.showStaticRim, isTrue);
      expect(compactTabRim.staticRimTopColor, style.tabActiveRimTop);
      expect(compactTabRim.staticRimBottomColor, style.tabActiveRimBottom);
      expect(compactTabRim.showInnerTopHighlight, isTrue);
      expect(compactTabRim.outsetShadows, isNull);
      expect(tester.getSize(find.byType(IdeTabStrip)).height, 32.0);

      // 3. ActivityStrip collapsed capsule enables restrained rim; expanding
      //    switches outer card & ChangeTree rows to rim-disabled mode.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 480,
              child: ActivityStrip(
                tasks: const [],
                changes: const [
                  FileChange(path: 'lib/a.dart', added: 4, removed: 1),
                  FileChange(path: 'lib/b.dart', added: 2, removed: 0),
                ],
                onKeep: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final collapsedRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(ActivityStrip),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(collapsedRim.enabled, isTrue);

      await tester.tap(find.byType(ActivityStrip));
      await tester.pumpAndSettle();
      final expandedRim = tester.widget<OpticalHoverRim>(
        find
            .descendant(
              of: find.byType(ActivityStrip),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(expandedRim.enabled, isFalse);
      final treeRows = tester
          .widgetList<IdeListRow>(find.byType(IdeListRow))
          .toList();
      expect(treeRows, isNotEmpty);
      expect(treeRows.every((r) => !r.enableHoverRim), isTrue);

      // 4. IslandTabShape flush-left optical seam protects the card's left 1px
      //    rim in onFootMeasured while painting cleanly without throwing.
      double? gapLeft, gapRight;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 140,
                height: 36,
                child: CustomPaint(
                  painter: IslandTabShape(
                    fill: style.cardFrostedColors.first,
                    line: style.tabActiveRimTop,
                    lineBottom: style.tabActiveRimBottom,
                    topAuraColor: style.cardTopAuraColor,
                    flareLeft: false,
                    resolveCard: () =>
                        (tabLeft: 0.0, cardTop: 36.0, cardWidth: 300.0),
                    onFootMeasured: (l, r) {
                      gapLeft = l;
                      gapRight = r;
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(gapLeft, isNotNull);
      expect(gapRight, isNotNull);
      expect(gapLeft!, greaterThanOrEqualTo(1.0));
      expect(gapRight!, greaterThan(gapLeft!));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Obsidian Indigo hairline rims, tightened button glow, and WindowBlur-linked popover blur',
    (tester) async {
      final prevBlur = WindowBlur.enabled.value;
      WindowBlur.enabled.value = false;
      addTearDown(() => WindowBlur.enabled.value = prevBlur);
      await _mountObsidianTheme(tester);

      final style = ThemeSurfaceStyle.current!;
      // 0.5px hairline rim on Retina (2x) and crisp 1px fallback on 1x displays.
      expect(style.rimStrokeWidth, 0.5);
      expect(style.rimStrokeWidthFor(2.0), 0.5);
      expect(style.rimStrokeWidthFor(1.0), 1.0);

      // Tightened primary button glow keeps shadows compact.
      expect(style.sendButtonShadows, hasLength(2));
      expect(style.sendButtonShadows.last.blurRadius, lessThanOrEqualTo(4.0));

      // Opaque popover surface when native window blur is off.
      expect(style.popoverSurfaceTop.a, 1.0);
      expect(style.popoverSurfaceBottom.a, 1.0);
      expect(style.popoverBlurredSurfaceTop.a, lessThan(0.9));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Column(
              children: [
                OpticalDialogSurface.wrap(
                  child: const SizedBox(width: 120, height: 60),
                ),
                OpticalDialogSurface.wrap(
                  allowBackdropBlur: false,
                  child: const SizedBox(width: 120, height: 60),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
      final offFrosted = tester
          .widgetList<OpticalFrostedSurface>(find.byType(OpticalFrostedSurface))
          .toList();
      expect(offFrosted, hasLength(2));
      expect(offFrosted[0].topColor, style.popoverSurfaceTop);
      expect(offFrosted[0].blurSigma, 0.0);

      // Enabling native window blur activates local BackdropFilter only on
      // transient popovers that allow backdrop blur.
      WindowBlur.enabled.value = true;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      final onFrosted = tester
          .widgetList<OpticalFrostedSurface>(find.byType(OpticalFrostedSurface))
          .toList();
      expect(onFrosted[0].topColor, style.popoverBlurredSurfaceTop);
      expect(onFrosted[0].blurSigma, style.popoverBlurSigma);
      expect(onFrosted[1].topColor, style.popoverSurfaceTop);
      expect(onFrosted[1].blurSigma, 0.0);
    },
  );

  testWidgets(
    'Unified light indigo hover rims, silver tab hover, and checked sidebar menu preservation',
    (tester) async {
      await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.current!;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OpticalControlSurface(
                  key: const ValueKey('row-hover'),
                  tier: OpticalControlTier.row,
                  hovered: true,
                  child: const Text('Hovered row'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('chip-hover'),
                  tier: OpticalControlTier.chip,
                  hovered: true,
                  child: const Text('Hovered chip'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('trigger-idle'),
                  tier: OpticalControlTier.menuTrigger,
                  child: const Text('Idle trigger'),
                ),
                OpticalControlSurface(
                  key: const ValueKey('trigger-hover'),
                  tier: OpticalControlTier.menuTrigger,
                  hovered: true,
                  child: const Text('Hovered trigger'),
                ),
                OpticalControlSurface.tab(
                  hovered: true,
                  child: const Text('Hovered tab'),
                ),
                IslandSegment(
                  selected: false,
                  onTap: () {},
                  child: const Text('Terminal'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      OpticalHoverRim rimOf(Finder parent) => tester.widget<OpticalHoverRim>(
        find.descendant(of: parent, matching: find.byType(OpticalHoverRim)),
      );

      final rowHover = rimOf(find.byKey(const ValueKey('row-hover')));
      expect(rowHover.enabled, isTrue);
      expect(rowHover.showStaticRim, isTrue);
      expect(rowHover.staticRimTopColor, style.hoverRimTop);
      expect(rowHover.staticRimBottomColor, style.hoverRimBottom);

      final chipHover = rimOf(find.byKey(const ValueKey('chip-hover')));
      expect(chipHover.enabled, isTrue);
      expect(chipHover.showStaticRim, isTrue);
      expect(chipHover.staticRimTopColor, style.hoverRimTop);
      expect(chipHover.staticRimBottomColor, style.hoverRimBottom);

      final triggerIdle = rimOf(find.byKey(const ValueKey('trigger-idle')));
      expect(triggerIdle.showStaticRim, isFalse);

      final triggerHover = rimOf(find.byKey(const ValueKey('trigger-hover')));
      expect(triggerHover.enabled, isTrue);
      expect(triggerHover.showStaticRim, isTrue);
      expect(triggerHover.staticRimTopColor, style.hoverRimTop);
      expect(triggerHover.staticRimBottomColor, style.hoverRimBottom);

      final tabHover = tester.widget<OpticalHoverRim>(
        find.ancestor(
          of: find.text('Hovered tab'),
          matching: find.byType(OpticalHoverRim),
        ),
      );
      expect(tabHover.enabled, isTrue);
      expect(tabHover.showStaticRim, isTrue);
      expect(tabHover.staticRimTopColor, style.tabHoverRimTop);
      expect(tabHover.staticRimBottomColor, style.tabHoverRimBottom);

      // Hovering an IslandSegment activates light silver hover rim + specular.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('Terminal')));
      await tester.pumpAndSettle();
      final segRim = rimOf(find.byType(IslandSegment));
      expect(segRim.enabled, isTrue);
      expect(segRim.showStaticRim, isTrue);
      expect(segRim.staticRimTopColor, style.tabHoverRimTop);
      expect(segRim.staticRimBottomColor, style.tabHoverRimBottom);
      await mouse.removePointer();

      // SidebarMenu keeps checked selection fill & static rim when hovered.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Center(
              child: SidebarMenu(
                items: () => [
                  SidebarMenuItem('Pinned', checked: true, onSelected: () {}),
                ],
                builder: (context, menu) => GestureDetector(
                  onTap: menu.open,
                  child: const Text('Open Sidebar Menu'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Sidebar Menu'));
      await tester.pumpAndSettle();
      final menuMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await menuMouse.addPointer(location: Offset.zero);
      await menuMouse.moveTo(tester.getCenter(find.text('Pinned')));
      await tester.pumpAndSettle();
      final pinnedRim = tester.widget<OpticalHoverRim>(
        find
            .ancestor(
              of: find.text('Pinned'),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(pinnedRim.enabled, isTrue);
      expect(pinnedRim.showStaticRim, isTrue);
      expect(pinnedRim.staticRimTopColor, style.menuSelectedRimTop);
      expect(pinnedRim.staticRimBottomColor, style.menuSelectedRimBottom);
      final bg = pinnedRim.backgroundGradient! as LinearGradient;
      expect(bg.colors, [
        style.menuSelectedFillStart,
        style.menuSelectedFillEnd,
      ]);
      await menuMouse.removePointer();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Refined 0.5px focus/subtle borders, slimmer 1.2px selection arc, '
    'soft compact pill hover, and segmented controls preserve layout and '
    'short-circuit cleanly on Bao Dark',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.current!;

      expect(SpecularScale.values, const [
        SpecularScale.micro,
        SpecularScale.compact,
        SpecularScale.surface,
      ]);
      expect(style.selectedArcStrokeWidth, 1.2);
      expect(style.listFocusOutlineColor, const Color(0x78A7B2FF));
      expect(style.subtleStrokeColor, const Color(0x1EFFFFFF));
      expect(style.hoverFillStart, const Color(0x16808FFF));
      expect(style.hoverFillEnd, const Color(0x09D8E0FF));
      expect(style.hoverRimTop, const Color(0x24A7B2FF));
      expect(style.hoverRimBottom, const Color(0x0F808FFF));
      expect(style.menuSelectedFillStart, const Color(0x1C808FFF));
      expect(style.menuSelectedFillEnd, const Color(0x07FFFFFF));
      expect(style.menuSelectedRimTop, const Color(0x2DA7B2FF));
      expect(style.menuSelectedRimBottom, const Color(0x12808FFF));

      Border? focusSelected;
      Border? focusUnselected;
      late Border subtleBorder;
      const fallbackColor = Color(0xFF123456);

      Widget buildSuite() => MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 2.0),
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                focusSelected = ThemeSurfaceStyle.focusOutlineBorder(
                  context,
                  fallback: fallbackColor,
                  selected: true,
                );
                focusUnselected = ThemeSurfaceStyle.focusOutlineBorder(
                  context,
                  fallback: fallbackColor,
                  selected: false,
                );
                subtleBorder = ThemeSurfaceStyle.subtleOutlineBorder(
                  context,
                  fallback: fallbackColor,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SettingsSegmented<String>(
                      value: 'memory',
                      options: const [
                        (value: 'memory', label: 'Memory'),
                        (value: 'rules', label: 'Rules'),
                      ],
                      onChanged: (_) {},
                    ),
                    const SizedBox(height: 8),
                    UsageSegmented<String>(
                      value: 'cost',
                      segments: const [
                        (value: 'cost', label: 'Cost'),
                        (value: 'tokens', label: 'Tokens'),
                      ],
                      onChanged: (_) {},
                    ),
                    const SizedBox(height: 8),
                    UsageFilterChip(
                      icon: Codicons.filter,
                      label: 'Models',
                      onTap: (_) {},
                    ),
                    const SizedBox(height: 8),
                    UsageTabs<String>(
                      value: 'all',
                      tabs: const [
                        (value: 'all', label: 'All', count: null, color: null),
                        (
                          value: 'agents',
                          label: 'Agents',
                          count: null,
                          color: null,
                        ),
                      ],
                      onChanged: (_) {},
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildSuite());
      await tester.pumpAndSettle();

      expect(focusSelected, isNull);
      expect(
        focusUnselected,
        Border.all(color: style.listFocusOutlineColor, width: 0.5),
      );
      expect(
        subtleBorder,
        Border.all(color: style.subtleStrokeColor, width: 0.5),
      );

      final obsidianSegSize = tester.getSize(
        find.byType(SettingsSegmented<String>),
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      // Hover inactive SettingsSegmented option: soft compact rim + specular.
      await mouse.moveTo(tester.getCenter(find.text('Rules')));
      await tester.pumpAndSettle();
      final rulesRim = tester.widget<OpticalHoverRim>(
        find
            .ancestor(
              of: find.text('Rules'),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(rulesRim.softPillSpecular, isTrue);
      expect(rulesRim.showStaticRim, isTrue);
      expect(rulesRim.staticRimTopColor, style.compactPillHoverRimTop);
      expect(rulesRim.staticRimBottomColor, style.compactPillHoverRimBottom);

      // Hover inactive UsageSegmented option.
      await mouse.moveTo(tester.getCenter(find.text('Tokens')));
      await tester.pumpAndSettle();
      final tokensRim = tester.widget<OpticalHoverRim>(
        find
            .ancestor(
              of: find.text('Tokens'),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(tokensRim.softPillSpecular, isTrue);
      expect(tokensRim.staticRimTopColor, style.compactPillHoverRimTop);
      expect(tokensRim.staticRimBottomColor, style.compactPillHoverRimBottom);

      // Hover inactive UsageFilterChip & UsageTabs chip: soft compact rim + specular.
      await mouse.moveTo(tester.getCenter(find.text('Models')));
      await tester.pumpAndSettle();
      final filterRim = tester.widget<OpticalHoverRim>(
        find
            .ancestor(
              of: find.text('Models'),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(filterRim.softPillSpecular, isTrue);
      expect(filterRim.staticRimTopColor, style.compactPillHoverRimTop);
      expect(filterRim.staticRimBottomColor, style.compactPillHoverRimBottom);

      await mouse.moveTo(tester.getCenter(find.text('Agents')));
      await tester.pumpAndSettle();
      final tabRim = tester.widget<OpticalHoverRim>(
        find
            .ancestor(
              of: find.text('Agents'),
              matching: find.byType(OpticalHoverRim),
            )
            .first,
      );
      expect(tabRim.softPillSpecular, isTrue);
      expect(tabRim.staticRimTopColor, style.compactPillHoverRimTop);
      expect(tabRim.staticRimBottomColor, style.compactPillHoverRimBottom);

      await mouse.removePointer();
      await tester.pumpAndSettle();

      // Switch to Bao Dark: zero OpticalHoverRim, exact fallback borders, and
      // identical SettingsSegmented layout geometry (zero 1px shift).
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildSuite());
      await tester.pumpAndSettle();
      expect(find.byType(OpticalHoverRim), findsNothing);
      expect(focusSelected, Border.all(color: fallbackColor));
      expect(focusUnselected, Border.all(color: fallbackColor));
      expect(subtleBorder, Border.all(color: fallbackColor));
      expect(
        tester.getSize(find.byType(SettingsSegmented<String>)),
        obsidianSegSize,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SettingsCard and PluginGridCard use frosted surface with top highlight '
    'and hover tint under Obsidian Indigo',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.current!;

      Widget buildCards() => MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsCard(
                  key: UniqueKey(),
                  children: const [SettingsRow(label: 'Appearance')],
                ),
                const SizedBox(height: 12),
                PluginGridCard(
                  title: 'baocode-usage',
                  description: 'Usage metrics',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildCards());
      await tester.pumpAndSettle();

      final settingsRim = tester.widget<OpticalHoverRim>(
        find.descendant(
          of: find.byType(SettingsCard),
          matching: find.byType(OpticalHoverRim),
        ),
      );
      expect(settingsRim.showInnerTopHighlight, isTrue);
      expect(settingsRim.enabled, isTrue);
      expect((settingsRim.backgroundGradient! as LinearGradient).colors, [
        style.frostedCardTop,
        style.frostedCardBody,
      ]);

      final pluginRimFinder = find.descendant(
        of: find.byType(PluginGridCard),
        matching: find.byType(OpticalHoverRim),
      );
      final pluginRimRest = tester.widget<OpticalHoverRim>(pluginRimFinder);
      expect(pluginRimRest.showInnerTopHighlight, isTrue);
      expect(pluginRimRest.enabled, isTrue);
      expect((pluginRimRest.backgroundGradient! as LinearGradient).colors, [
        style.frostedCardTop,
        style.frostedCardBody,
      ]);
      final pluginInner = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(PluginGridCard),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(pluginInner.decoration, isNull);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(PluginGridCard)));
      await tester.pumpAndSettle();
      final pluginRimHovered = tester.widget<OpticalHoverRim>(pluginRimFinder);
      expect((pluginRimHovered.backgroundGradient! as LinearGradient).colors, [
        Color.alphaBlend(style.rowHoverTop, style.frostedCardTop),
        Color.alphaBlend(style.rowHoverBottom, style.frostedCardBody),
      ]);
      await mouse.removePointer();
      await tester.pumpAndSettle();

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildCards());
      await tester.pumpAndSettle();
      expect(find.byType(OpticalHoverRim), findsNothing);
      final fallbackInner = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(PluginGridCard),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(
        (fallbackInner.decoration! as BoxDecoration).color,
        SettingsColors.card,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('Workbench.resolveBackdropArrangement maps all four layouts when shared '
      'side panel is visible and falls back cleanly otherwise', () {
    expect(
      Workbench.resolveBackdropArrangement(
        layout: ChatLayout.sidebarChatPanel,
        sharedSidePanelVisible: true,
      ),
      OpticalBackdropArrangement.sidebarChatPanel,
    );
    expect(
      Workbench.resolveBackdropArrangement(
        layout: ChatLayout.sidebarPanelChat,
        sharedSidePanelVisible: true,
      ),
      OpticalBackdropArrangement.sidebarPanelChat,
    );
    expect(
      Workbench.resolveBackdropArrangement(
        layout: ChatLayout.panelChatSidebar,
        sharedSidePanelVisible: true,
      ),
      OpticalBackdropArrangement.panelChatSidebar,
    );
    expect(
      Workbench.resolveBackdropArrangement(
        layout: ChatLayout.chatPanelSidebar,
        sharedSidePanelVisible: true,
      ),
      OpticalBackdropArrangement.chatPanelSidebar,
    );

    for (final layout in [
      ChatLayout.sidebarChatPanel,
      ChatLayout.sidebarPanelChat,
    ]) {
      expect(
        Workbench.resolveBackdropArrangement(
          layout: layout,
          sharedSidePanelVisible: false,
        ),
        OpticalBackdropArrangement.sidebarChatPanel,
      );
    }
    for (final layout in [
      ChatLayout.panelChatSidebar,
      ChatLayout.chatPanelSidebar,
    ]) {
      expect(
        Workbench.resolveBackdropArrangement(
          layout: layout,
          sharedSidePanelVisible: false,
        ),
        OpticalBackdropArrangement.panelChatSidebar,
      );
    }

    for (final layout in ChatLayout.values) {
      expect(
        Workbench.resolveBackdropArrangement(
          layout: layout,
          sharedSidePanelVisible: true,
          showsIde: true,
        ),
        OpticalBackdropArrangement.sidebarChatPanel,
      );
    }
  });

  testWidgets(
    'OpticalAmbientBackdrop follows all four arrangements with mirrored glow, '
    'per-arrangement atlas caching, and zero fallback overhead',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      const w = 800;
      const h = 600;
      final key = GlobalKey();

      Future<Uint8List> renderArrangement(
        OpticalBackdropArrangement arrangement,
      ) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: w.toDouble(),
                height: h.toDouble(),
                child: ColoredBox(
                  color: const Color(0xFF06070A),
                  child: OpticalAmbientBackdrop(
                    arrangement: arrangement,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final rb =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await tester.runAsync(() => rb.toImage(pixelRatio: 1.0));
        final bd = await tester.runAsync(
          () => img!.toByteData(format: ImageByteFormat.rawRgba),
        );
        img!.dispose();
        return bd!.buffer.asUint8List();
      }

      final captures = <OpticalBackdropArrangement, Uint8List>{};
      var expectedEntries = 0;
      for (final arrangement in OpticalBackdropArrangement.values) {
        captures[arrangement] = await renderArrangement(arrangement);
        expectedEntries++;
        expect(debugOpticalGlowCacheStats().entries, expectedEntries);
      }

      (int r, int g, int b) rgbAt(Uint8List px, int x, int y) {
        final i = (y * w + x) * 4;
        return (px[i], px[i + 1], px[i + 2]);
      }

      int lumaAt(Uint8List px, int x, int y) {
        final (r, g, b) = rgbAt(px, x, y);
        return r + g + b;
      }

      void expectMirrored(
        Uint8List leftPx,
        Uint8List rightPx,
        List<(int x, int y)> points,
      ) {
        for (final (x, y) in points) {
          final a = rgbAt(leftPx, x, y);
          final b = rgbAt(rightPx, w - 1 - x, y);
          expect((a.$1 - b.$1).abs(), lessThanOrEqualTo(2));
          expect((a.$2 - b.$2).abs(), lessThanOrEqualTo(2));
          expect((a.$3 - b.$3).abs(), lessThanOrEqualTo(2));
        }
      }

      final scp = captures[OpticalBackdropArrangement.sidebarChatPanel]!;
      final spc = captures[OpticalBackdropArrangement.sidebarPanelChat]!;
      final pcs = captures[OpticalBackdropArrangement.panelChatSidebar]!;
      final cps = captures[OpticalBackdropArrangement.chatPanelSidebar]!;

      expectMirrored(scp, pcs, const [(112, 80), (128, 120), (384, 560)]);
      expectMirrored(spc, cps, const [(112, 80), (336, 100), (608, 560)]);

      // Sidebar indigo-violet glow sits on the left in sidebarChatPanel and
      // moves to the right in chatPanelSidebar.
      final scpLeft = rgbAt(scp, 112, 90);
      final scpRight = rgbAt(scp, 687, 90);
      expect(scpLeft.$3 - scpLeft.$2, greaterThan(scpRight.$3 - scpRight.$2));

      final cpsLeft = rgbAt(cps, 112, 90);
      final cpsRight = rgbAt(cps, 687, 90);
      expect(cpsRight.$3 - cpsRight.$2, greaterThan(cpsLeft.$3 - cpsLeft.$2));

      // Conversation bottom violet glow tracks the conversation column side.
      expect(lumaAt(cps, 191, 560), greaterThan(lumaAt(cps, 608, 560)));
      expect(lumaAt(spc, 608, 560), greaterThan(lumaAt(spc, 191, 560)));

      // Non-optical theme remains zero-overhead even with a custom arrangement.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: OpticalAmbientBackdrop(
            arrangement: OpticalBackdropArrangement.chatPanelSidebar,
            child: SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(OpticalAmbientBackdrop),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ChatComposer balances bottom-right insets, action spacing, and circular companion actions in Obsidian Indigo',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      final session = ChatSession(
        historyCount: 0,
        usage: const ContextUsage(window: 200000, used: 32000),
      );
      addTearDown(session.dispose);

      Widget host({VoidCallback? onToggleContextPanel}) => MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 520,
              child: ChatComposer(
                session: session,
                draft: session.draft,
                onToggleContextPanel: onToggleContextPanel,
              ),
            ),
          ),
        ),
      );

      Finder boxFinder() => find
          .ancestor(
            of: find.byType(ComposerImages),
            matching: find.byType(AnimatedContainer),
          )
          .first;
      Finder polishFinder() => find
          .ancestor(
            of: find.byIcon(Codicons.sparkle),
            matching: find.byType(OpticalControlSurface),
          )
          .first;
      Finder sendFinder() => find
          .ancestor(
            of: find.byKey(const ValueKey('send')),
            matching: find.byType(AnimatedContainer),
          )
          .first;

      // Obsidian Indigo without context meter: 8px right/bottom insets, 6px
      // polish-to-send gap, and polish button matches the 24x24 circular send
      // button.
      await tester.pumpWidget(host());
      await tester.pump();
      final boxRect = tester.getRect(boxFinder());
      final polishRect = tester.getRect(polishFinder());
      final sendRect = tester.getRect(sendFinder());
      final polishSurface = tester.widget<OpticalControlSurface>(
        polishFinder(),
      );

      expect(boxRect.right - sendRect.right, closeTo(8.0, 0.01));
      expect(boxRect.bottom - sendRect.bottom, closeTo(8.0, 0.01));
      expect(sendRect.left - polishRect.right, closeTo(6.0, 0.01));
      expect(polishSurface.width, 24);
      expect(polishSurface.height, 24);
      expect(polishSurface.borderRadius, BorderRadius.circular(12));
      expect(polishRect.width, closeTo(24.0, 0.01));
      expect(polishRect.height, closeTo(24.0, 0.01));

      // With ContextMeter present: both trailing action gaps stay symmetric at
      // 6px and icon-only ContextMeter matches the same 24x24 circular shape.
      await tester.pumpWidget(host(onToggleContextPanel: () {}));
      await tester.pump();
      final polishWithMeterRect = tester.getRect(polishFinder());
      final meterSurfaceFinder = find.descendant(
        of: find.byType(ContextMeter),
        matching: find.byType(OpticalControlSurface),
      );
      final meterRect = tester.getRect(meterSurfaceFinder);
      final sendWithMeterRect = tester.getRect(sendFinder());
      final meterSurface = tester.widget<OpticalControlSurface>(
        meterSurfaceFinder,
      );

      expect(meterRect.left - polishWithMeterRect.right, closeTo(6.0, 0.01));
      expect(sendWithMeterRect.left - meterRect.right, closeTo(6.0, 0.01));
      expect(meterSurface.width, 24);
      expect(meterSurface.height, 24);
      expect(meterSurface.borderRadius, BorderRadius.circular(12));
      expect(meterRect.width, closeTo(24.0, 0.01));
      expect(meterRect.height, closeTo(24.0, 0.01));

      // Labeled ContextMeter (status-bar readout) keeps compact 22px r=5 shape.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: Center(
              child: ContextMeter(
                usage: const ContextUsage(window: 200000, used: 32000),
                active: false,
                labeled: true,
                tooltip: 'Context',
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final labeledSurface = tester.widget<OpticalControlSurface>(
        find.descendant(
          of: find.byType(ContextMeter),
          matching: find.byType(OpticalControlSurface),
        ),
      );
      expect(labeledSurface.width, isNull);
      expect(labeledSurface.height, 22);
      expect(labeledSurface.borderRadius, BorderRadius.circular(5));

      // Non-optical theme retains upstream 6px toolbar padding (+ 1px
      // ThicknessBorderDecoration inset = 7px from outer box), 4px/2px gaps,
      // and original 23x22 r=5 icon surfaces.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(host());
      await tester.pump();
      final darkBoxRect = tester.getRect(boxFinder());
      final darkPolishRect = tester.getRect(polishFinder());
      final darkSendRect = tester.getRect(sendFinder());
      final darkPolishSurface = tester.widget<OpticalControlSurface>(
        polishFinder(),
      );
      expect(darkBoxRect.right - darkSendRect.right, closeTo(7.0, 0.01));
      expect(darkBoxRect.bottom - darkSendRect.bottom, closeTo(7.0, 0.01));
      expect(darkSendRect.left - darkPolishRect.right, closeTo(4.0, 0.01));
      expect(darkPolishSurface.width, 23);
      expect(darkPolishSurface.height, 22);
      expect(darkPolishSurface.borderRadius, BorderRadius.circular(5));

      await tester.pumpWidget(host(onToggleContextPanel: () {}));
      await tester.pump();
      final darkPolishWithMeterRect = tester.getRect(polishFinder());
      final darkMeterSurfaceFinder = find.descendant(
        of: find.byType(ContextMeter),
        matching: find.byType(OpticalControlSurface),
      );
      final darkMeterRect = tester.getRect(darkMeterSurfaceFinder);
      final darkMeterSurface = tester.widget<OpticalControlSurface>(
        darkMeterSurfaceFinder,
      );
      final darkSendWithMeterRect = tester.getRect(sendFinder());
      expect(
        darkMeterRect.left - darkPolishWithMeterRect.right,
        closeTo(2.0, 0.01),
      );
      expect(
        darkSendWithMeterRect.left - darkMeterRect.right,
        closeTo(4.0, 0.01),
      );
      expect(darkMeterSurface.width, 23);
      expect(darkMeterSurface.height, 22);
      expect(darkMeterSurface.borderRadius, BorderRadius.circular(5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Optical lifecycle & boundary guards: shimmer detach clears ShaderMaskLayer, '
    'OpticalSyncScope preserves child across theme switch, and degenerate sizes stay safe',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);

      // 1. RenderOpticalShimmerMask clears ShaderMaskLayer on real detach
      //    (via GlobalKey reparenting) so re-attaching never composites a
      //    disposed ui.Shader.
      final shimmerKey = GlobalKey();
      final maskWidget = OpticalShimmerMask(
        key: shimmerKey,
        repaint: null,
        blendMode: BlendMode.srcIn,
        shaderBuilder: (bounds) =>
            const LinearGradient(colors: [Color(0xFFFFFFFF), Color(0xFF808FFF)])
                .createShader(bounds),
        child: const SizedBox(width: 80, height: 18, child: Text('Run')),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: maskWidget),
        ),
      );
      await tester.pump();
      final maskRo = tester.renderObject<RenderOpticalShimmerMask>(
        find.byKey(shimmerKey),
      );
      final layerBefore = maskRo.debugMaskLayer;
      expect(layerBefore, isA<ShaderMaskLayer>());
      // Reparent via GlobalKey triggers dropChild -> detach -> adoptChild -> attach.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(alignment: Alignment.topLeft, child: maskWidget),
        ),
      );
      await tester.pump();
      expect(maskRo.debugMaskLayer, isA<ShaderMaskLayer>());
      expect(identical(maskRo.debugMaskLayer, layerBefore), isFalse);
      expect(tester.takeException(), isNull);

      // 2. OpticalSyncScope keeps child State identity intact when toggling
      //    between Obsidian Indigo and Bao Dark while hovered.
      var childInits = 0, childDisposes = 0;
      Widget syncHost() => Directionality(
        textDirection: TextDirection.ltr,
        child: OpticalSyncScope(
          child: SizedBox(
            width: 240,
            height: 120,
            child: _LifecycleProbe(
              onInit: () => childInits++,
              onDispose: () => childDisposes++,
            ),
          ),
        ),
      );

      await tester.pumpWidget(syncHost());
      await tester.pump();
      expect(childInits, 1);
      expect(childDisposes, 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(40, 40));
      await tester.pump(const Duration(milliseconds: 30));

      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(syncHost());
      await tester.pump();
      expect(childInits, 1);
      expect(childDisposes, 0);

      await tester.runAsync(
        () =>
            themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      await tester.pumpWidget(syncHost());
      await tester.pump();
      expect(childInits, 1);
      expect(childDisposes, 0);

      // 3. Degenerate sub-stroke sizes paint cleanly for OpticalRunningBorder,
      //    OpticalHoverRim, OpticalRRectClip, and zero-size IslandTabShape.
      var measuredFoot = false;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 1.0,
                height: 20.0,
                child: OpticalRunningBorder(
                  running: true,
                  focused: true,
                  borderRadius: BorderRadius.circular(12),
                  child: const SizedBox.expand(),
                ),
              ),
              SizedBox(
                width: 0.5,
                height: 0.5,
                child: OpticalHoverRim(
                  borderRadius: BorderRadius.circular(8),
                  showStaticRim: true,
                  child: const SizedBox.expand(),
                ),
              ),
              SizedBox(
                width: 1.0,
                height: 1.0,
                child: OpticalRRectClip(
                  borderRadius: BorderRadius.circular(8),
                  inset: const EdgeInsets.all(2),
                  child: const ColoredBox(color: Color(0xFFFFFFFF)),
                ),
              ),
              SizedBox(
                width: 0.0,
                height: 28.0,
                child: CustomPaint(
                  painter: IslandTabShape(
                    fill: const Color(0xFF151822),
                    line: const Color(0x33FFFFFF),
                    topAuraColor: const Color(0x1E808FFF),
                    resolveCard: () =>
                        (tabLeft: 10.0, cardTop: 28.0, cardWidth: 300.0),
                    onFootMeasured: (_, _) => measuredFoot = true,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(measuredFoot, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'IslandTabStaticCache reuses recorded picture across cursor specular '
    'frames and OpticalControlSurface.tab caches static gradients per style',
    (tester) async {
      await _mountObsidianTheme(tester);

      // 1. IslandTabStaticCache records once for identical keys and re-records
      //    only when a visual parameter changes.
      final cache = IslandTabStaticCache();
      addTearDown(cache.dispose);
      var recordings = 0;
      void drawFrame(Object key) {
        final rec = ui.PictureRecorder();
        final c = Canvas(rec);
        cache.draw(c, key, (picCanvas) {
          recordings++;
          picCanvas.drawRect(
            const Rect.fromLTWH(0, 0, 120, 32),
            Paint()..color = const Color(0xFF151822),
          );
        });
        rec.endRecording().dispose();
      }

      drawFrame(('k', 1));
      drawFrame(('k', 1));
      drawFrame(('k', 1));
      expect(recordings, 1);
      drawFrame(('k', 2));
      expect(recordings, 2);

      // 2. OpticalControlSurface.tab reuses the same cached gradient instances
      //    across rebuilds on the same theme style.
      final a = OpticalControlSurface.tab(
        selected: true,
        child: const SizedBox(width: 40, height: 20),
      ) as OpticalHoverRim;
      final b = OpticalControlSurface.tab(
        selected: true,
        child: const SizedBox(width: 40, height: 20),
      ) as OpticalHoverRim;
      expect(identical(a.backgroundGradient, b.backgroundGradient), isTrue);

      // 3. Switching off Obsidian Indigo while pressed resets press scale
      //    immediately without scheduling idle animation frames.
      final pressKey = GlobalKey();
      Widget buildPressed(bool optical) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 80,
            height: 30,
            child: OpticalHoverRim(
              key: pressKey,
              pressed: true,
              supportsPressScale: true,
              backgroundGradient: optical
                  ? const LinearGradient(
                      colors: [Color(0xFF151822), Color(0xFF10131C)],
                    )
                  : const LinearGradient(
                      colors: [Color(0xFF1E1E1E), Color(0xFF1A1A1A)],
                    ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pumpWidget(buildPressed(true));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.runAsync(
        () => WorkbenchThemeService.instance.setColorTheme(
          ThemeSettingDefaults.colorThemeDark,
        ),
      );
      await tester.pumpWidget(buildPressed(false));
      expect(tester.binding.hasScheduledFrame, isFalse);
      final pressRo = pressKey.currentContext!.findRenderObject()!;
      expect(pressRo.paintBounds.isFinite, isTrue);
    },
  );

  testWidgets(
    'OpticalAmbientBackdrop and OpticalRunningBorder preserve child state '
    'across optical and non-optical theme switches',
    (tester) async {
      final themes = await _mountObsidianTheme(tester);
      var backdropInits = 0, backdropDisposes = 0;
      var runnerInits = 0, runnerDisposes = 0;

      Widget buildTree() => MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: OpticalAmbientBackdrop(
            child: Column(
              children: [
                _LifecycleProbe(
                  onInit: () => backdropInits++,
                  onDispose: () => backdropDisposes++,
                ),
                OpticalRunningBorder(
                  running: true,
                  focused: true,
                  borderRadius: BorderRadius.circular(12),
                  child: _LifecycleProbe(
                    onInit: () => runnerInits++,
                    onDispose: () => runnerDisposes++,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildTree());
      await tester.pump();
      expect(backdropInits, 1);
      expect(backdropDisposes, 0);
      expect(runnerInits, 1);
      expect(runnerDisposes, 0);

      // Switch to non-optical Dark theme: child subtrees stay mounted and
      // OpticalRunningBorder releases dynamic boundaries.
      await tester.runAsync(
        () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
      );
      await tester.pumpWidget(buildTree());
      await tester.pump();
      expect(ThemeSurfaceStyle.current, isNull);
      expect(backdropInits, 1);
      expect(backdropDisposes, 0);
      expect(runnerInits, 1);
      expect(runnerDisposes, 0);
      expect(
        _countActiveRepaintBoundaries(
          tester.renderObject(find.byType(OpticalRunningBorder)),
        ),
        0,
      );

      // Switch back to Obsidian Indigo: still zero unmount/remount.
      await tester.runAsync(
        () =>
            themes.setColorTheme(ThemeSettingDefaults.colorThemeObsidianIndigo),
      );
      await tester.pumpWidget(buildTree());
      await tester.pump();
      expect(ThemeSurfaceStyle.current, isNotNull);
      expect(backdropInits, 1);
      expect(backdropDisposes, 0);
      expect(runnerInits, 1);
      expect(runnerDisposes, 0);
    },
  );

  testWidgets(
    'Modals, usage stat tiles, dock cards enable hover rims while small '
    'popup menu surfaces keep hover rims off by default',
    (tester) async {
      await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.current!;
      final board = TodoBoard(const [
        (content: 'Check optical rims', status: 'in_progress'),
      ], TodoBoardPhase.working);
      const goal = KernelGoal('Keep tests green');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const IdeModalSurface(
                    child: SizedBox(width: 360, height: 60),
                  ),
                  const UsageStatTile(label: 'Tokens', value: '12.4k'),
                  TodoDock(board: board),
                  GoalPanel(
                    goal: goal,
                    activity: GoalActivity.working,
                    onDismiss: () {},
                  ),
                  OpticalDialogSurface(
                    key: const ValueKey('default-dialog-surface'),
                    style: style,
                    child: const SizedBox(width: 160, height: 48),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      bool firstRimEnabled(Finder container) => tester
          .widget<OpticalHoverRim>(
            find
                .descendant(
                  of: container,
                  matching: find.byType(OpticalHoverRim),
                )
                .first,
          )
          .enabled;

      expect(firstRimEnabled(find.byType(IdeModalSurface)), isTrue);
      expect(firstRimEnabled(find.byType(UsageStatTile)), isTrue);
      expect(firstRimEnabled(find.byType(TodoDock)), isTrue);
      expect(firstRimEnabled(find.byType(GoalPanel)), isTrue);
      expect(
        firstRimEnabled(find.byKey(const ValueKey('default-dialog-surface'))),
        isFalse,
      );
    },
  );

  testWidgets(
    'OpticalHoverRim.card and OpticalDialogSurface keep hover specular without '
    'allocating dynamic RepaintBoundary layers, and oversized surface rims '
    'skip offscreen boundaries',
    (tester) async {
      await _mountObsidianTheme(tester);
      final shotKey = GlobalKey();
      final cardKey = GlobalKey();
      final modalKey = GlobalKey();
      final tallKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            backgroundColor: const Color(0xFF07070B),
            body: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RepaintBoundary(
                    key: shotKey,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: SizedBox(
                        key: cardKey,
                        width: 360,
                        child: const SettingsCard(
                          children: [
                            SizedBox(height: 120),
                            SizedBox(height: 120),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    key: modalKey,
                    width: 360,
                    height: 140,
                    child: const IdeModalSurface(child: SizedBox.expand()),
                  ),
                  OpticalHoverRim(
                    key: tallKey,
                    scale: SpecularScale.surface,
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    showStaticRim: true,
                    width: 640,
                    height: 2600,
                    child: const SizedBox.expand(),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<int> topEdgeLuma() async {
        final ro =
            shotKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1.0));
        final bd = await tester.runAsync(
          () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        final w = img!.width;
        img.dispose();
        final px = bd!.buffer.asUint8List();
        var sum = 0;
        for (var x = 80; x < 140; x++) {
          for (var y = 7; y <= 10; y++) {
            final i = (y * w + x) * 4;
            sum += px[i] + px[i + 1] + px[i + 2];
          }
        }
        return sum;
      }

      final restLuma = await topEdgeLuma();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();

      // 1. Hovering SettingsCard edge illuminates specular with 0 boundaries.
      final cardRect = tester.getRect(find.byKey(cardKey));
      await mouse.moveTo(cardRect.topLeft + const Offset(102, 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final hoverLuma = await topEdgeLuma();
      expect(hoverLuma, greaterThan(restLuma));
      expect(
        _countActiveRepaintBoundaries(
          cardKey.currentContext!.findRenderObject()!,
        ),
        0,
      );

      // 2. Hovering IdeModalSurface edge uses 0 dynamic boundaries.
      final modalRect = tester.getRect(find.byKey(modalKey));
      await mouse.moveTo(modalRect.topLeft + const Offset(24, 6));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        _countActiveRepaintBoundaries(
          modalKey.currentContext!.findRenderObject()!,
        ),
        0,
      );

      // 3. Oversized scrollable surface rim stays below offscreen budget (0).
      final tallRect = tester.getRect(find.byKey(tallKey));
      await mouse.moveTo(tallRect.topLeft + const Offset(24, 6));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        _countActiveRepaintBoundaries(
          tallKey.currentContext!.findRenderObject()!,
        ),
        0,
      );
    },
  );

  testWidgets(
    'Frosted SettingsCards of different heights render identical body pixels '
    'below the fixed top transition band',
    (tester) async {
      await _mountObsidianTheme(tester);
      final shotKey = GlobalKey();
      final shortKey = GlobalKey();
      final tallKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            backgroundColor: const Color(0xFF07070B),
            body: SingleChildScrollView(
              child: RepaintBoundary(
                key: shotKey,
                child: ColoredBox(
                  color: const Color(0xFF07070B),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          key: shortKey,
                          height: 150,
                          child: const SettingsCard(
                            children: [SizedBox(height: 150)],
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          key: tallKey,
                          height: 760,
                          child: const SettingsCard(
                            children: [SizedBox(height: 760)],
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
      await tester.pumpAndSettle();

      final ro =
          shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1.0));
      final bd = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final w = img!.width;
      img.dispose();
      final px = bd!.buffer.asUint8List();

      final origin = tester.getTopLeft(find.byKey(shotKey));
      final shortRect = tester.getRect(find.byKey(shortKey)).shift(-origin);
      final tallRect = tester.getRect(find.byKey(tallKey)).shift(-origin);

      (int, int, int) rgbAt(int x, int y) {
        final i = (y * w + x) * 4;
        return (px[i], px[i + 1], px[i + 2]);
      }

      final x = (shortRect.left + shortRect.width * 0.5).round();
      final shortBody = rgbAt(x, (shortRect.top + 110).round());
      final tallBodyTop = rgbAt(x, (tallRect.top + 110).round());
      final tallBodyMid = rgbAt(x, (tallRect.top + 420).round());

      // Below the 72px top transition, short and tall cards must match closely.
      expect((shortBody.$1 - tallBodyTop.$1).abs(), lessThanOrEqualTo(1));
      expect((shortBody.$2 - tallBodyTop.$2).abs(), lessThanOrEqualTo(1));
      expect((shortBody.$3 - tallBodyTop.$3).abs(), lessThanOrEqualTo(1));
      expect((shortBody.$1 - tallBodyMid.$1).abs(), lessThanOrEqualTo(1));
      expect((shortBody.$2 - tallBodyMid.$2).abs(), lessThanOrEqualTo(1));
      expect((shortBody.$3 - tallBodyMid.$3).abs(), lessThanOrEqualTo(1));

      // Verify cached identity, smooth hover lerp, and empty/short rect safety.
      final style = ThemeSurfaceStyle.current!;
      final restG = style.frostedCardGradient();
      final hoverG = style.frostedCardGradient(hovered: true);
      expect(identical(restG, style.frostedCardGradient()), isTrue);
      expect(
        identical(hoverG, style.frostedCardGradient(hovered: true)),
        isTrue,
      );
      final midG = Gradient.lerp(restG, hoverG, 0.5);
      expect(midG, isA<LinearGradient>());
      final emptySh = restG.createShader(Rect.zero);
      final shortSh = restG.createShader(const Rect.fromLTWH(0, 0, 200, 32));
      emptySh.dispose();
      shortSh.dispose();
    },
  );

  testWidgets('ActivityStrip unmounting while hovering single-row pill disposes cleanly, '
      'RenderOpticalBox releases boundary when layout grows past budget, and '
      'OpticalSyncScope resets without notifying during build', (tester) async {
    final themes = await _mountObsidianTheme(tester);

    // 1. Unmount ActivityStrip while hovering single-row pill: zero errors.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 480,
            child: ActivityStrip(
              tasks: const [],
              changes: const [
                FileChange(path: 'lib/a.dart', added: 4, removed: 1),
              ],
              onKeep: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ActivityStrip)));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 2. RenderOpticalBox releases active boundary when layout grows > 2400px.
    final rimKey = GlobalKey();
    Widget buildResizable(double height) => MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: OpticalHoverRim(
            key: rimKey,
            scale: SpecularScale.surface,
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            showStaticRim: true,
            width: 320,
            height: height,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpWidget(buildResizable(320));
    await tester.pumpAndSettle();
    await mouse.moveTo(
      tester.getTopLeft(find.byKey(rimKey)) + const Offset(20, 4),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(
      _countActiveRepaintBoundaries(rimKey.currentContext!.findRenderObject()!),
      2,
    );
    await tester.pumpWidget(buildResizable(2600));
    await tester.pump();
    expect(
      _countActiveRepaintBoundaries(rimKey.currentContext!.findRenderObject()!),
      0,
    );

    // 3. OpticalSyncScope defers ValueNotifier reset off build() on theme switch.
    var listenerCallsDuringBuild = 0;
    var inBuild = false;
    OpticalSyncData? captured;
    void onSync() {
      if (inBuild) listenerCallsDuringBuild++;
    }

    Widget buildSyncHost() => MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: OpticalSyncScope(
          child: Builder(
            builder: (context) {
              inBuild = true;
              final data = OpticalSyncScope.maybeOf(context);
              if (data != null && captured == null) {
                captured = data;
                data.opacity.addListener(onSync);
                data.globalPointer.addListener(onSync);
              }
              inBuild = false;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    await tester.pumpWidget(buildSyncHost());
    await tester.pump();
    await mouse.moveTo(const Offset(100, 100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(captured!.opacity.value, greaterThan(0));

    await tester.runAsync(
      () => themes.setColorTheme(ThemeSettingDefaults.colorThemeDark),
    );
    await tester.pumpWidget(buildSyncHost());
    expect(listenerCallsDuringBuild, 0);
    await tester.pump();
    expect(captured!.opacity.value, 0.0);
    expect(captured!.globalPointer.value, isNull);
    captured!.opacity.removeListener(onSync);
    captured!.globalPointer.removeListener(onSync);
  });

  testWidgets(
    'Island hover allocates 0 dynamic RepaintBoundary layers, open-top rim gap '
    'renders cleanly for square topLeft tabs, and high-refresh MotionHub paces '
    '120Hz sweeps to ~60Hz with zero leaked timers',
    (tester) async {
      await _mountObsidianTheme(tester);

      // 1. Island keeps isolateRepaints=false so hovering/scrolling never
      //    allocates giant offscreen Metal textures.
      final islandKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 480,
                height: 360,
                child: Island(
                  key: islandKey,
                  color: const Color(0xFF101218),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(
        tester.getTopLeft(find.byKey(islandKey)) + const Offset(24, 6),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        _countActiveRepaintBoundaries(
          islandKey.currentContext!.findRenderObject()!,
        ),
        0,
      );

      // 2. Open-top rim path handles square topLeft (active first tab) without
      //    ClipOp.difference, keeping the tab foot gap clear and side/right rims lit.
      final gap = ValueNotifier<({double left, double right})?>((
        left: 1.0,
        right: 90.0,
      ));
      addTearDown(gap.dispose);
      final shotKey = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1.0),
            child: Center(
              child: RepaintBoundary(
                key: shotKey,
                child: ColoredBox(
                  color: const Color(0xFF000000),
                  child: OpticalHoverRim(
                    scale: SpecularScale.surface,
                    isolateRepaints: false,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.zero,
                      topRight: Radius.circular(14),
                      bottomLeft: Radius.circular(14),
                      bottomRight: Radius.circular(14),
                    ),
                    showStaticRim: true,
                    showTopHighlight: true,
                    staticRimTopColor: const Color(0xFFFFFFFF),
                    staticRimBottomColor: const Color(0xFFFFFFFF),
                    topBorderGap: gap,
                    child: const SizedBox(width: 240, height: 100),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final ro =
          shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1.0));
      final bd = await tester.runAsync(
        () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final w = img!.width;
      img.dispose();
      final px = bd!.buffer.asUint8List();
      int maxLumaTop(int x) {
        var best = 0;
        for (var y = 0; y <= 2; y++) {
          final i = (y * w + x) * 4;
          final luma = math.max(px[i], math.max(px[i + 1], px[i + 2]));
          if (luma > best) best = luma;
        }
        return best;
      }

      // Inside tab foot [1, 90]: top rim cleared; outside gap & left wall: lit.
      expect(maxLumaTop(45), 0);
      expect(maxLumaTop(160), greaterThan(100));
      final leftWall = (50 * w + 0) * 4;
      expect(px[leftWall], greaterThan(100));

      // 3. High-refresh (>75Hz) MotionHub paces 120Hz (8ms) hover sweeps to ~60Hz
      //    and cancels its timer cleanly on unmount.
      debugOpticalHighRefreshOverride = true;
      addTearDown(() => debugOpticalHighRefreshOverride = null);
      var syncNotifies = 0;
      OpticalSyncData? syncData;
      void onSync() => syncNotifies++;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: OpticalSyncScope(
              child: Builder(
                builder: (context) {
                  final d = OpticalSyncScope.maybeOf(context);
                  if (d != null && syncData == null) {
                    syncData = d;
                    d.globalPointer.addListener(onSync);
                  }
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await mouse.moveTo(const Offset(40, 40));
      await tester.pump(const Duration(milliseconds: 220));
      syncNotifies = 0;
      for (var i = 1; i <= 12; i++) {
        await mouse.moveTo(Offset(40.0 + i * 8.0, 40.0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      // 12 x 8ms = 96ms at 60Hz pacing => at most 7 updates (vs 12 at 120Hz).
      expect(syncNotifies, inInclusiveRange(4, 7));
      syncData!.globalPointer.removeListener(onSync);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpticalHoverRim uses quadratic-Bezier corner arcs for open-top gaps and '
    'non-uniform RRects so top-right corners stay continuous without seam drop',
    (tester) async {
      await _mountObsidianTheme(tester);
      final style = ThemeSurfaceStyle.obsidianIndigo;

      // 1. addOpticalQuarterArc matches a 90° quarter-circle within 0.01px
      //    radially, maintains C1 tangent collinearity across all 3 interior
      //    segment joins (22.5°, 45°, 67.5°) and exact start/end tangents, and
      //    handles degenerate 0-radius corners cleanly.
      //    Sample at 100x scale so SkPathMeasure's fixed 0.5-unit flattening
      //    error shrinks to <= 0.005px, exposing true Bézier curve accuracy.
      const scale = 100.0;
      const r = 16.0;
      final scaledArc = Path()..moveTo(0, -r * scale);
      addOpticalQuarterArc(
        scaledArc,
        0,
        0,
        r * scale,
        r * scale,
        -math.pi * 0.5,
        r * scale,
        0,
      );
      final metric = scaledArc.computeMetrics().single;
      final idealLen = math.pi * 0.5 * r * scale;
      expect((metric.length - idealLen).abs() / scale, lessThan(0.01));
      for (var i = 0; i <= 32; i++) {
        final pos = metric
            .getTangentForOffset(metric.length * (i / 32))!
            .position;
        expect(pos.distance / scale, closeTo(r, 0.01));
      }
      final startTan = metric.getTangentForOffset(0)!;
      final endTan = metric.getTangentForOffset(metric.length)!;
      expect(startTan.position.dx / scale, closeTo(0.0, 1e-4));
      expect(startTan.position.dy / scale, closeTo(-r, 1e-4));
      expect(startTan.vector.dx, closeTo(1.0, 0.01));
      expect(startTan.vector.dy, closeTo(0.0, 0.01));
      expect(endTan.position.dx / scale, closeTo(r, 1e-4));
      expect(endTan.position.dy / scale, closeTo(0.0, 1e-4));
      expect(endTan.vector.dx, closeTo(0.0, 0.01));
      expect(endTan.vector.dy, closeTo(1.0, 0.01));
      // C1 tangent collinearity at all three interior segment joins.
      for (final k in [1, 2, 3]) {
        final joinDist = metric.length * (k / 4.0);
        final before = metric.getTangentForOffset(joinDist - 1.0)!.vector;
        final after = metric.getTangentForOffset(joinDist + 1.0)!.vector;
        final dot = before.dx * after.dx + before.dy * after.dy;
        expect(dot, greaterThan(0.999));
        final theta = -math.pi * 0.5 + k * (math.pi / 8.0);
        final idealTx = -math.sin(theta);
        final idealTy = math.cos(theta);
        expect(before.dx * idealTx + before.dy * idealTy, greaterThan(0.999));
        expect(after.dx * idealTx + after.dy * idealTy, greaterThan(0.999));
      }
      final degPath = Path()..moveTo(0, 0);
      addOpticalQuarterArc(degPath, 0, 0, 0, 16, -math.pi * 0.5, 10, 16);
      expect(
        degPath.computeMetrics().single.length,
        closeTo(math.sqrt(10 * 10 + 16 * 16), 0.01),
      );

      // 1b. Single-axis-zero elliptical radii (e.g. Radius.elliptical(10, 0) /
      //     Radius.elliptical(0, 10)) degenerate cleanly to square corners
      //     matching Skia SkRRect semantics — no diagonal slash across the card.
      final singleZeroRr = RRect.fromLTRBAndCorners(
        0,
        0,
        100,
        60,
        topLeft: const Radius.circular(12),
        topRight: const Radius.elliptical(10, 0),
        bottomRight: const Radius.elliptical(0, 10),
        bottomLeft: const Radius.circular(12),
      );
      for (final (built, trOffset, brOffset) in [
        (debugBuildOpticalRRectPath(singleZeroRr), 88.0, 148.0),
        (
          debugBuildOpticalRRectPath(
            singleZeroRr,
            topGapLeft: 20,
            topGapRight: 50,
          ),
          50.0,
          110.0,
        ),
      ]) {
        final m = built.computeMetrics().single;
        final trPos = m.getTangentForOffset(trOffset)!.position;
        final brPos = m.getTangentForOffset(brOffset)!.position;
        expect((trPos - const Offset(100, 0)).distance, lessThan(1e-4));
        expect((brPos - const Offset(100, 60)).distance, lessThan(1e-4));
        for (var i = 0; i <= 200; i++) {
          final p = m.getTangentForOffset(m.length * (i / 200))!.position;
          // In the top-right / bottom-right 10x10 quadrants, every point must
          // lie strictly on the square boundary (no diagonal slash through
          // the interior).
          if (p.dx > 90 && p.dy < 10) {
            expect(math.min((100 - p.dx).abs(), p.dy.abs()), lessThan(0.05));
          }
          if (p.dx > 90 && p.dy > 50) {
            expect(
              math.min((100 - p.dx).abs(), (60 - p.dy).abs()),
              lessThan(0.05),
            );
          }
        }
      }

      // Pixel-level confirmation: OpticalHoverRim with Radius.elliptical(10, 0)
      // lights the exact square corner vertex with zero diagonal interior slash.
      {
        final shotKey = GlobalKey();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(devicePixelRatio: 1.0),
              child: Center(
                child: RepaintBoundary(
                  key: shotKey,
                  child: ColoredBox(
                    color: const Color(0xFF000000),
                    child: OpticalHoverRim(
                      scale: SpecularScale.surface,
                      isolateRepaints: false,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(14),
                        topRight: Radius.elliptical(10, 0),
                        bottomRight: Radius.elliptical(0, 10),
                        bottomLeft: Radius.circular(14),
                      ),
                      showStaticRim: true,
                      staticRimTopColor: const Color(0xFFFFFFFF),
                      staticRimBottomColor: const Color(0xFFFFFFFF),
                      child: const SizedBox(width: 120, height: 80),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final ro =
            shotKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final img = await tester.runAsync(() => ro.toImage(pixelRatio: 1.0));
        final bd = await tester.runAsync(
          () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        final iw = img!.width;
        img.dispose();
        final px = bd!.buffer.asUint8List();
        int luma(int x, int y) {
          final i = (y * iw + x) * 4;
          return math.max(px[i], math.max(px[i + 1], px[i + 2]));
        }

        // Exact square top-right (119, 0) and bottom-right (119, 79) vertices
        // are lit; interior diagonal midpoints (115, 4) and (115, 75) stay 0.
        expect(luma(119, 0), greaterThan(150));
        expect(luma(119, 79), greaterThan(150));
        expect(luma(115, 4), 0);
        expect(luma(115, 75), 0);
      }

      // 2. RenderOpticalBox path selection + pixel-level top-right corner
      //    continuity across gap/no-gap, uniform/asymmetric, hover/rest cards.
      Future<
        ({
          bool usedQuadArcPath,
          (int, int, int) topPre,
          (int, int, int) arc15,
          (int, int, int) arc45,
          (int, int, int) arc75,
          (int, int, int) rightPost,
          int gapMaxLuma,
        })
      >
      captureCard({
        required BorderRadius borderRadius,
        required ({double left, double right})? gapVal,
        required Offset? hoverAt,
      }) async {
        const dpr = 2.0;
        const pad = 10.0;
        const cardW = 360.0;
        const cardH = 140.0;
        final gap = gapVal == null
            ? null
            : ValueNotifier<({double left, double right})?>(gapVal);
        if (gap != null) addTearDown(gap.dispose);
        final shotKey = GlobalKey();
        final rimKey = GlobalKey();

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(
                size: Size(500, 300),
                devicePixelRatio: dpr,
              ),
              child: Center(
                child: RepaintBoundary(
                  key: shotKey,
                  child: ColoredBox(
                    color: const Color(0xFF0A0F17),
                    child: Padding(
                      padding: const EdgeInsets.all(pad),
                      child: OpticalHoverRim(
                        key: rimKey,
                        scale: SpecularScale.surface,
                        isolateRepaints: false,
                        borderRadius: borderRadius,
                        showStaticRim: true,
                        showTopHighlight: true,
                        topBorderGap: gap,
                        child: OpticalCardSurface(
                          style: style,
                          frosted: true,
                          borderRadius: borderRadius,
                          child: const SizedBox(width: cardW, height: cardH),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        TestGesture? mouse;
        if (hoverAt != null) {
          final rect = tester.getRect(find.byKey(rimKey));
          mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: rect.topLeft + hoverAt);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        final rimRo =
            rimKey.currentContext!.findRenderObject()! as RenderOpticalBox;
        expect(_countActiveRepaintBoundaries(rimRo), 0);

        final ro =
            shotKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final img = await tester.runAsync(() => ro.toImage(pixelRatio: dpr));
        final bd = await tester.runAsync(
          () => img!.toByteData(format: ui.ImageByteFormat.rawRgba),
        );
        final iw = img!.width;
        img.dispose();
        final px = bd!.buffer.asUint8List();

        if (mouse != null) {
          await mouse.removePointer();
          await tester.pumpAndSettle();
        }

        (int, int, int) at(int x, int y) {
          final i = (y * iw + x) * 4;
          return (px[i], px[i + 1], px[i + 2]);
        }

        final ox = (pad * dpr).round();
        final oy = (pad * dpr).round();
        final cw = (cardW * dpr).round();
        final rPx = (borderRadius.topRight.x * dpr).round();

        (int, int, int) sampleArc(double deg) {
          final a = -math.pi * 0.5 + deg * math.pi / 180.0;
          final cx = ox + cw - rPx;
          final cy = oy + rPx;
          final ax = (cx + (rPx - 0.5) * math.cos(a)).round();
          final ay = (cy + (rPx - 0.5) * math.sin(a)).round();
          var best = (0, 0, 0);
          for (var dy = -1; dy <= 1; dy++) {
            for (var dx = -1; dx <= 1; dx++) {
              final c = at(ax + dx, ay + dy);
              if (c.$1 + c.$2 + c.$3 > best.$1 + best.$2 + best.$3) best = c;
            }
          }
          return best;
        }

        final gapX = ox + (90 * dpr).round();
        final gapPx = at(gapX, oy);
        final gapMaxLuma = math.max(gapPx.$1, math.max(gapPx.$2, gapPx.$3));

        return (
          usedQuadArcPath: rimRo.debugLastUsedQuadArcRimPath,
          topPre: at(ox + cw - rPx - 6, oy),
          arc15: sampleArc(15),
          arc45: sampleArc(45),
          arc75: sampleArc(75),
          rightPost: at(ox + cw - 1, oy + rPx + 6),
          gapMaxLuma: gapMaxLuma,
        );
      }

      const uniformRadius = BorderRadius.all(Radius.circular(Islands.radius));
      const squareTopLeftRadius = BorderRadius.only(
        topLeft: Radius.zero,
        topRight: Radius.circular(Islands.radius),
        bottomLeft: Radius.circular(Islands.radius),
        bottomRight: Radius.circular(Islands.radius),
      );
      const midAnimRadius = BorderRadius.only(
        topLeft: Radius.circular(6),
        topRight: Radius.circular(Islands.radius),
        bottomLeft: Radius.circular(Islands.radius),
        bottomRight: Radius.circular(Islands.radius),
      );

      // Uniform closed card stays on analytic drawRRect (reference).
      final uniformNoGapHover = await captureCard(
        borderRadius: uniformRadius,
        gapVal: null,
        hoverAt: const Offset(310, 4),
      );
      expect(uniformNoGapHover.usedQuadArcPath, isFalse);

      // Open-top gap card (mid tab) uses quad-arc open rim path and matches
      // the analytic drawRRect top-right corner continuously.
      final openGapHover = await captureCard(
        borderRadius: uniformRadius,
        gapVal: (left: 48.0, right: 140.0),
        hoverAt: const Offset(310, 4),
      );
      expect(openGapHover.usedQuadArcPath, isTrue);
      expect(openGapHover.gapMaxLuma, lessThan(65));
      // Indigo specular wraps continuously into the top-right arc with no cliff.
      for (final sample in [
        openGapHover.topPre,
        openGapHover.arc15,
        openGapHover.arc45,
        openGapHover.arc75,
        openGapHover.rightPost,
      ]) {
        expect(sample.$3 - sample.$1, greaterThanOrEqualTo(24));
        expect(sample.$3, greaterThanOrEqualTo(100));
      }
      expect(
        (openGapHover.arc45.$3 - uniformNoGapHover.arc45.$3).abs(),
        lessThanOrEqualTo(6),
      );
      expect(
        (openGapHover.topPre.$3 - uniformNoGapHover.topPre.$3).abs(),
        lessThanOrEqualTo(4),
      );

      // Open-top gap card with square topLeft (first active tab) also stays
      // on the quad-arc path with continuous top-right corner brightness.
      final squareGapHover = await captureCard(
        borderRadius: squareTopLeftRadius,
        gapVal: (left: 1.0, right: 100.0),
        hoverAt: const Offset(310, 4),
      );
      expect(squareGapHover.usedQuadArcPath, isTrue);
      expect(
        (squareGapHover.arc45.$3 - uniformNoGapHover.arc45.$3).abs(),
        lessThanOrEqualTo(6),
      );

      // Non-uniform closed cards (square topLeft & mid-animation topLeft=6,
      // no topBorderGap) also route through the quad-arc closed path instead
      // of Skia's conic hairline fallback.
      final asymNoGapHover = await captureCard(
        borderRadius: squareTopLeftRadius,
        gapVal: null,
        hoverAt: const Offset(310, 4),
      );
      expect(asymNoGapHover.usedQuadArcPath, isTrue);
      expect(
        (asymNoGapHover.arc45.$3 - uniformNoGapHover.arc45.$3).abs(),
        lessThanOrEqualTo(6),
      );

      final midAnimNoGapHover = await captureCard(
        borderRadius: midAnimRadius,
        gapVal: null,
        hoverAt: const Offset(310, 4),
      );
      expect(midAnimNoGapHover.usedQuadArcPath, isTrue);
      expect(
        (midAnimNoGapHover.arc45.$3 - uniformNoGapHover.arc45.$3).abs(),
        lessThanOrEqualTo(6),
      );

      // At rest (no hover), gap card matches no-gap reference across top-right arc.
      final uniformNoGapRest = await captureCard(
        borderRadius: uniformRadius,
        gapVal: null,
        hoverAt: null,
      );
      final openGapRest = await captureCard(
        borderRadius: uniformRadius,
        gapVal: (left: 48.0, right: 140.0),
        hoverAt: null,
      );
      expect(openGapRest.usedQuadArcPath, isTrue);
      expect(
        (openGapRest.arc45.$3 - uniformNoGapRest.arc45.$3).abs(),
        lessThanOrEqualTo(4),
      );
      expect(
        (openGapRest.topPre.$3 - openGapRest.arc15.$3).abs(),
        lessThanOrEqualTo(12),
      );

      // 3. Full IslandTabbedCard integration with active mid-tab + synchronized
      //    hover over top-right corner stays continuous with 0 RepaintBoundaries.
      final tabbedShotKey = GlobalKey();
      final tabbedCardKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(500, 300),
              devicePixelRatio: 2.0,
            ),
            child: Center(
              child: RepaintBoundary(
                key: tabbedShotKey,
                child: ColoredBox(
                  color: const Color(0xFF0A0F17),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: SizedBox(
                      key: tabbedCardKey,
                      width: 360,
                      height: 180,
                      child: IslandTabbedCard(
                        tabsHeight: 34,
                        color: const Color(0xFF121622),
                        tabs: Row(
                          children: [
                            const SizedBox(width: 48),
                            IslandTab(
                              active: true,
                              color: const Color(0xFF121622),
                              onTap: () {},
                              builder: (_, fg) => const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 14),
                                child: Center(child: Text('Tab')),
                              ),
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
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final tabbedRect = tester.getRect(find.byKey(tabbedCardKey));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tabbedRect.topLeft + const Offset(310, 38),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final islandRimRo = tester.renderObject<RenderOpticalBox>(
        find.descendant(
          of: find.byKey(tabbedCardKey),
          matching: find.byType(OpticalHoverRim),
        ),
      );
      expect(islandRimRo.debugLastUsedQuadArcRimPath, isTrue);
      expect(
        _countActiveRepaintBoundaries(
          tabbedCardKey.currentContext!.findRenderObject()!,
        ),
        0,
      );

      final tabbedRo =
          tabbedShotKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final tabbedImg = await tester.runAsync(
        () => tabbedRo.toImage(pixelRatio: 2.0),
      );
      final tabbedBd = await tester.runAsync(
        () => tabbedImg!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final tw = tabbedImg!.width;
      tabbedImg.dispose();
      final tpx = tabbedBd!.buffer.asUint8List();
      (int, int, int) tat(int x, int y) {
        final i = (y * tw + x) * 4;
        return (tpx[i], tpx[i + 1], tpx[i + 2]);
      }

      const ox = 20;
      const oy = 20 + 68; // pad(10)*2 + tabsHeight(34)*2
      const cw = 720;
      const rPx = 32;
      final topPre = tat(ox + cw - rPx - 6, oy);
      final cx = ox + cw - rPx;
      final cy = oy + rPx;
      var arc45 = (0, 0, 0);
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final ax = (cx + (rPx - 0.5) * math.cos(-math.pi / 4)).round() + dx;
          final ay = (cy + (rPx - 0.5) * math.sin(-math.pi / 4)).round() + dy;
          final c = tat(ax, ay);
          if (c.$1 + c.$2 + c.$3 > arc45.$1 + arc45.$2 + arc45.$3) arc45 = c;
        }
      }
      final rightPost = tat(ox + cw - 1, oy + rPx + 6);
      expect(topPre.$3 - topPre.$1, greaterThanOrEqualTo(24));
      expect(arc45.$3 - arc45.$1, greaterThanOrEqualTo(24));
      expect(rightPost.$3 - rightPost.$1, greaterThanOrEqualTo(24));
      expect(arc45.$3, greaterThanOrEqualTo(100));

      await mouse.removePointer();
      await tester.pumpAndSettle();
    },
  );
}

Future<WorkbenchThemeService> _mountObsidianTheme(WidgetTester tester) async {
  final previous = WorkbenchThemeService.instance;
  final themes = WorkbenchThemeService()
    ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
  WorkbenchThemeService.instance = themes;
  addTearDown(() async {
    debugClearOpticalShadowCache(flush: true);
    debugClearOpticalGlowCache(flush: true);
    await tester.pumpWidget(const SizedBox.shrink());
    WorkbenchThemeService.instance = previous;
    themes.dispose();
  });
  await tester.runAsync(themes.initialize);
  debugClearOpticalShadowCache(flush: true);
  debugClearOpticalGlowCache(flush: true);
  return themes;
}

Future<Uint8List> _rasterizeRgba(
  WidgetTester tester, {
  required int wPx,
  required int hPx,
  required double dpr,
  required double pad,
  required void Function(Canvas c) draw,
}) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec)
    ..scale(dpr, dpr)
    ..translate(pad, pad);
  draw(c);
  final pic = rec.endRecording();
  final img = pic.toImageSync(wPx, hPx);
  pic.dispose();
  final bd = await tester.runAsync(
    () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  img.dispose();
  return bd!.buffer.asUint8List();
}

Future<int> _maxChannelDelta(
  WidgetTester tester, {
  required Size size,
  required double dpr,
  required double pad,
  required void Function(Canvas c) drawRef,
  required void Function(Canvas c) drawTest,
}) async {
  final wPx = ((size.width + pad * 2) * dpr).ceil();
  final hPx = ((size.height + pad * 2) * dpr).ceil();
  final a = await _rasterizeRgba(
    tester,
    wPx: wPx,
    hPx: hPx,
    dpr: dpr,
    pad: pad,
    draw: drawRef,
  );
  final b = await _rasterizeRgba(
    tester,
    wPx: wPx,
    hPx: hPx,
    dpr: dpr,
    pad: pad,
    draw: drawTest,
  );
  var maxD = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > maxD) maxD = d;
  }
  return maxD;
}

Future<int> _skiaShiftBaseline(
  WidgetTester tester,
  Size sz,
  BorderRadius br,
  BoxShape shape,
  List<BoxShadow> sw,
  double dpr,
) async {
  final padA = (60 * dpr).round();
  final padBX = (20 * dpr).round();
  final padBY = (16 * dpr).round();
  final wPx = (sz.width * dpr).ceil();
  final hPx = (sz.height * dpr).ceil();
  Future<Uint8List> bakeAt(int ox, int oy, int rw, int rh) async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)
      ..translate(ox.toDouble(), oy.toDouble())
      ..scale(dpr, dpr);
    _drawEvenOddRefRect(c, sz, br, shape, sw);
    final pic = rec.endRecording();
    final img = pic.toImageSync(rw, rh);
    pic.dispose();
    final bd = (await tester.runAsync(
      () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!.buffer.asUint8List();
    img.dispose();
    return bd;
  }

  final rwA = wPx + padA * 2, rhA = hPx + padA * 2;
  final rwB = wPx + padBX * 2, rhB = hPx + padBY + (24 * dpr).round();
  final a = await bakeAt(padA, padA, rwA, rhA);
  final b = await bakeAt(padBX, padBY, rwB, rhB);
  var maxD = 0;
  for (var y = 0; y < rhB; y++) {
    for (var x = 0; x < rwB; x++) {
      final ia = ((y + padA - padBY) * rwA + (x + padA - padBX)) * 4;
      final ib = (y * rwB + x) * 4;
      for (var k = 0; k < 4; k++) {
        final d = (a[ia + k] - b[ib + k]).abs();
        if (d > maxD) maxD = d;
      }
    }
  }
  return maxD;
}

void _drawEvenOddRefRect(
  Canvas c,
  Size sz,
  BorderRadius br,
  BoxShape sh,
  List<BoxShadow> sw,
) {
  final rect = Offset.zero & sz;
  RRect rr(Rect r) {
    if (sh != BoxShape.circle) return br.toRRect(r);
    final d = math.min(r.width, r.height);
    return RRect.fromRectAndRadius(
      Rect.fromCenter(center: r.center, width: d, height: d),
      Radius.circular(d * 0.5),
    );
  }

  final clip = Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(rect.inflate(96))
    ..addRRect(rr(rect));
  c
    ..save()
    ..clipPath(clip);
  for (final s in sw) {
    final r = rect.shift(s.offset).inflate(s.spreadRadius);
    if (r.width > 0 && r.height > 0) {
      c.drawRRect(rr(r), s.toPaint());
    }
  }
  c.restore();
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

class _ShadowOverflowPainter extends CustomPainter {
  const _ShadowOverflowPainter(this.shadows, {required this.onPainted});

  final List<BoxShadow> shadows;
  final VoidCallback onPainted;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 45; i++) {
      paintOpticalOutsetShadows(
        canvas,
        const Size(300, 200),
        borderRadius: BorderRadius.circular(2.0 + i * 0.5),
        shadows: shadows,
        devicePixelRatio: 2.0,
      );
    }
    for (var i = 0; i < 60; i++) {
      paintOpticalOutsetShadows(
        canvas,
        Size(24.0 + i, 24.0 + i),
        borderRadius: BorderRadius.zero,
        shape: BoxShape.circle,
        shadows: shadows,
        devicePixelRatio: 2.0,
      );
    }
    onPainted();
  }

  @override
  bool shouldRepaint(_ShadowOverflowPainter old) => false;
}
