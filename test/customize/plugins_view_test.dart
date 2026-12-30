import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/chat_width.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/customize_opener.dart';
import 'package:baocode/customize/customize_view.dart';
import 'package:baocode/customize/plugins_view.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart' show IdeHover;
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/kernel_types.dart' show KernelHealthStatus;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/keybindings/keybinding_service.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/main.dart';
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager({
    List<InstalledPluginRecord> installed = const [],
    List<CatalogEntry> catalog = const [],
  }) : _installed = List.of(installed),
       _catalog = List.of(catalog);

  final List<InstalledPluginRecord> _installed;
  final List<CatalogEntry> _catalog;
  int probeCalls = 0;

  @override
  BunRuntime get bun => BunRuntime.instance;

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  @override
  List<CatalogEntry> get catalog => List.unmodifiable(_catalog);

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  Future<void> initialize() async {}

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}

  @override
  Future<void> setEnabled(String id, bool enabled) async {}

  @override
  Future<void> reload(String id) async {}

  @override
  Map<String, Object?> configOf(String id) => const {};

  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}

  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(status: KernelHealthStatus.ready);

  @override
  Future<void> probeClis() async {
    probeCalls++;
  }

  @override
  Future<String> readLogs(String id) async => '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}

class _FakeStore implements CustomizationStore {
  _FakeStore({
    this.isLocal = true,
    List<Customization> plugins = const [],
    List<Customization> skills = const [],
  }) : plugins = List.of(plugins),
       skills = List.of(skills);

  List<Customization> plugins;
  List<Customization> skills;
  int listCalls = 0;

  @override
  final bool isLocal;

  @override
  bool get supported => true;

  @override
  String? get configDir => '/c';

  @override
  String? get homeDir => '/h';

  @override
  p.Context get paths => p.context;

  @override
  Future<String> config() async => '/c';

  @override
  Future<String?> home() async => '/h';

  @override
  Future<List<Customization>> list(
    CustomizationKind kind, {
    String? project,
  }) async {
    listCalls++;
    return switch (kind) {
      CustomizationKind.plugins => List.of(plugins),
      CustomizationKind.skills => List.of(skills),
      _ => const [],
    };
  }

  @override
  Future<String> read(String path) async => '{"path":"$path"}';

  @override
  Future<bool> exists(String path) async => true;

  @override
  Future<String?> configFile(
    CustomizationKind kind,
    CustomizationScope scope, {
    String? project,
  }) async => null;

  @override
  Future<String?> commandFile(String name, {String? project}) async => null;

  @override
  Future<void> write(String path, String text) async {}

  @override
  Future<String> create(
    CustomizationKind kind,
    CustomizationScope scope,
    String name, {
    String? project,
  }) async => '/c/$name';

  @override
  Future<void> delete(Customization item) async {}
}

InstalledPluginRecord _record(String id, String label) => InstalledPluginRecord(
  id: id,
  name: '@baocode/kernel-$id',
  version: '0.1.0',
  source: 'bundled:$id',
  enabled: true,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    id: id,
    name: '@baocode/kernel-$id',
    version: '0.1.0',
    label: label,
    description: '$label coding agent',
    entry: 'src/index.ts',
  ),
);

Customization _extension(
  String name, {
  String description = 'Claude extension',
  bool? enabled = true,
  String? detail,
}) => Customization(
  kind: CustomizationKind.plugins,
  scope: CustomizationScope.plugin,
  name: name,
  description: description,
  path: '/c/plugins/$name/plugin.json',
  editable: false,
  enabled: enabled,
  detail: detail ?? '{"name":"$name","enabled":$enabled}',
);

void _expectNoForbiddenTerms(WidgetTester tester) {
  final forbidden = RegExp(
    r'\bbun\b|内核|\bkernel\b|--ignore-scripts',
    caseSensitive: false,
  );
  for (final widget in tester.allWidgets) {
    final texts = <String?>[];
    if (widget is Text) {
      texts.add(widget.data);
      texts.add(widget.textSpan?.toPlainText());
    } else if (widget is SelectableText) {
      texts.add(widget.data);
      texts.add(widget.textSpan?.toPlainText());
    } else if (widget is RichText) {
      texts.add(widget.text.toPlainText());
    } else if (widget is IdeHover) {
      texts.add(widget.message);
    } else if (widget is IdeInputBox) {
      texts.add(widget.placeholder);
      texts.add(widget.semanticsLabel);
      texts.add(widget.validation?.message);
    } else if (widget is IdeButton) {
      texts.add(widget.label);
    } else if (widget is IdeSwitch) {
      texts.add(widget.semanticLabel);
    }
    for (final text in texts) {
      if (text == null) continue;
      expect(
        forbidden.hasMatch(text),
        isFalse,
        reason: 'Forbidden text in ${widget.runtimeType}: "$text"',
      );
    }
  }
}

void main() {
  setUp(() {
    final previous = KernelPluginManager.current;
    KernelPluginManager.current = null;
    addTearDown(() => KernelPluginManager.current = previous);
  });

  testWidgets(
    'local PluginsView switches All / Enabled / Available filter tabs in a SliverGrid',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prevWidth = ChatWidth.current.value;
      ChatWidth.current.value = ChatWidth.fallback;
      addTearDown(() => ChatWidth.current.value = prevWidth);

      final manager = _FakePluginManager(
        installed: [_record('codex', 'Codex'), _record('gemini', 'Gemini CLI')],
        catalog: const [
          CatalogEntry(
            id: 'pi',
            name: '@baocode/kernel-pi',
            label: 'Pi',
            description: 'Pi agent',
            source: 'bundled:pi',
            bundled: true,
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              store: _FakeStore(plugins: [_extension('context7')]),
              manager: manager,
              showTitleBar: false,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SliverGrid), findsWidgets);
      expect(
        tester.getRect(find.byType(PluginGridCard).first).left,
        (1280 - ChatWidth.fallback) / 2,
      );
      ChatWidth.current.value = double.infinity;
      await tester.pump();
      expect(tester.getRect(find.byType(PluginGridCard).first).left, 24);
      ChatWidth.current.value = ChatWidth.fallback;
      await tester.pump();
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Pi'), findsOneWidget);

      await tester.tap(find.text('Available').first);
      await tester.pumpAndSettle();
      expect(find.text('Pi'), findsOneWidget);
      expect(find.text('Codex'), findsNothing);

      await tester.tap(find.text('Enabled').first);
      await tester.pumpAndSettle();
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Pi'), findsNothing);

      await tester.tap(find.text('All').first);
      await tester.pumpAndSettle();
      expect(find.text('Codex'), findsOneWidget);
    },
  );

  testWidgets(
    'local PluginsView renders header actions, searches with debounce & clear, opens install modal, and invokes Build with Chat',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prevWidth = ChatWidth.current.value;
      ChatWidth.current.value = ChatWidth.fallback;
      addTearDown(() => ChatWidth.current.value = prevWidth);

      var createCalls = 0;
      final manager = _FakePluginManager(
        installed: [_record('codex', 'Codex')],
        catalog: const [
          CatalogEntry(
            id: 'gemini',
            name: '@baocode/kernel-gemini',
            label: 'Gemini CLI',
            description: 'Google Gemini agent',
            source: 'bundled:gemini',
            bundled: true,
          ),
        ],
      );
      final store = _FakeStore(plugins: [_extension('context7')]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              store: store,
              manager: manager,
              showTitleBar: false,
              onClose: () {},
              onCreateWithChat: () => createCalls++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AgentPluginsPane), findsOneWidget);
      expect(find.text('Plugins'), findsOneWidget);
      expect(find.byType(SliverGrid), findsWidgets);
      expect(find.text('Build with Chat'), findsOneWidget);
      expect(find.text('Install plugin'), findsOneWidget);
      expect(find.text('context7'), findsOneWidget);
      _expectNoForbiddenTerms(tester);

      // Build with Chat invokes callback.
      await tester.tap(find.text('Build with Chat'));
      await tester.pump();
      expect(createCalls, 1);

      // Search filters after debounce and clear button restores immediately.
      Finder inGrid(String text) => find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text(text),
      );
      await tester.enterText(find.byType(TextField), 'gemini');
      await tester.pump();
      expect(inGrid('Codex'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 220));
      expect(inGrid('Codex'), findsNothing);
      expect(inGrid('Gemini CLI'), findsOneWidget);

      await tester.tap(find.byIcon(Codicons.close));
      await tester.pump();
      expect(inGrid('Codex'), findsOneWidget);

      // Install plugin chip opens AgentPluginsPane's install modal.
      await tester.tap(find.text('Install plugin'));
      await tester.pumpAndSettle();
      expect(find.text('Install Plugin'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PluginsViewState.selectPlugin deep-links and refresh reloads extensions',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prevWidth = ChatWidth.current.value;
      ChatWidth.current.value = ChatWidth.fallback;
      addTearDown(() => ChatWidth.current.value = prevWidth);

      final key = GlobalKey<PluginsViewState>();
      final manager = _FakePluginManager(
        installed: [_record('codex', 'Codex'), _record('gemini', 'Gemini')],
      );
      final store = _FakeStore();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              key: key,
              store: store,
              manager: manager,
              showTitleBar: false,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Starts on the browse grid when no pluginId is requested.
      expect(
        find.byKey(const ValueKey('installed-detail:codex')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('installed-row:codex')), findsOneWidget);

      key.currentState!.selectPlugin('gemini');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('installed-detail:gemini')),
        findsOneWidget,
      );

      store.plugins = [_extension('fresh-ext')];
      await key.currentState!.refresh();
      await tester.pumpAndSettle();
      expect(manager.probeCalls, greaterThanOrEqualTo(2));

      // Returning to the browse grid shows the refreshed extension.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(find.text('fresh-ext'), findsOneWidget);
    },
  );

  testWidgets(
    'PluginsView displays Claude Code extension detail and invokes onToggleExtension',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prevWidth = ChatWidth.current.value;
      ChatWidth.current.value = ChatWidth.fallback;
      addTearDown(() => ChatWidth.current.value = prevWidth);

      final toggled = <(String, bool)>[];
      final store = _FakeStore(
        plugins: [_extension('context7', enabled: true)],
      );
      final manager = _FakePluginManager();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              store: store,
              manager: manager,
              showTitleBar: false,
              onClose: () {},
              onToggleExtension: (item, enabled) async {
                toggled.add((item.name, enabled));
                store.plugins = [_extension(item.name, enabled: enabled)];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('context7'));
      await tester.pumpAndSettle();
      expect(find.text('{"name":"context7","enabled":true}'), findsOneWidget);

      final toggle = find.byWidgetPredicate(
        (w) => w is IdeSwitch && w.semanticLabel == 'Enable context7',
      );
      await tester.tap(toggle.first);
      await tester.pumpAndSettle();
      expect(toggled, [('context7', false)]);
      expect(find.text('{"name":"context7","enabled":false}'), findsOneWidget);
    },
  );

  testWidgets(
    'remote host PluginsView hides local actions and lists remote Claude Code extensions without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final manager = _FakePluginManager(
        installed: [_record('codex', 'Codex')],
      );
      final store = _FakeStore(
        isLocal: false,
        plugins: [_extension('remote-ext', description: 'On SSH box')],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              store: store,
              manager: manager,
              host: 'prod-ssh',
              showTitleBar: false,
              onClose: () {},
              onCreateWithChat: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AgentPluginsPane), findsNothing);
      expect(find.text('prod-ssh'), findsOneWidget);
      expect(find.text('Install plugin'), findsNothing);
      expect(find.text('Build with Chat'), findsNothing);
      expect(find.text('Codex'), findsNothing);
      expect(
        find.textContaining('Agent plugins are managed on this computer.'),
        findsOneWidget,
      );
      expect(find.text('remote-ext'), findsOneWidget);
      expect(find.byType(SliverGrid), findsOneWidget);
      expect(tester.takeException(), isNull);
      _expectNoForbiddenTerms(tester);

      // Opening the extension shows its detail; Back returns to the grid.
      await tester.tap(find.text('remote-ext'));
      await tester.pumpAndSettle();
      expect(find.textContaining('"name":"remote-ext"'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(SliverGrid), findsOneWidget);

      // Narrow remote layout renders without overflow.
      tester.view.physicalSize = const Size(640, 700);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CustomizeView excludes Plugins chip and defaults CustomizationKind.plugins to skills',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final key = GlobalKey<CustomizeViewState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomizeView(
              key: key,
              store: _FakeStore(),
              projects: const [],
              kind: CustomizationKind.plugins,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(key.currentState!.kind, CustomizationKind.skills);
      expect(find.byType(AgentPluginsPane), findsNothing);
      expect(find.text('Plugins'), findsNothing);
      for (final label in [
        'MCPs',
        'Skills',
        'Subagents',
        'Rules',
        'Memory',
        'Commands',
        'Hooks',
      ]) {
        expect(find.text(label), findsAtLeastNWidgets(1));
      }

      key.currentState!.show(CustomizationKind.mcps);
      await tester.pumpAndSettle();
      expect(key.currentState!.kind, CustomizationKind.mcps);

      key.currentState!.show(CustomizationKind.plugins, pluginId: 'codex');
      await tester.pumpAndSettle();
      expect(key.currentState!.kind, CustomizationKind.skills);
      expect(find.byType(AgentPluginsPane), findsNothing);
    },
  );

  testWidgets(
    'Sidebar places Plugins first among nav rows above Search, Skills, and Stash',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var tapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Sidebar(
              workspace: Workspace.mock(),
              onCollapse: () {},
              onPlugins: () => tapped++,
              pluginsOpen: true,
              onSearch: () {},
              onCustomize: () {},
              onStash: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pluginsY = tester.getTopLeft(find.text('Plugins')).dy;
      final searchY = tester.getTopLeft(find.text('Search')).dy;
      final skillsY = tester.getTopLeft(find.text('Skills')).dy;
      final stashY = tester.getTopLeft(find.text('Stash')).dy;
      expect(pluginsY, lessThan(searchY));
      expect(searchY, lessThan(skillsY));
      expect(skillsY, lessThan(stashY));
      expect(find.byIcon(Codicons.extensions), findsOneWidget);

      await tester.tap(find.text('Plugins'));
      await tester.pump();
      expect(tapped, 1);
    },
  );

  testWidgets(
    'Workbench opens PluginsView from sidebar and CustomizeOpener, switches symmetrically, and pre-fills chat draft on Build with Chat',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      KeybindingService.instance = KeybindingService();
      addTearDown(() => KeybindingService.instance = KeybindingService());

      final manager = _FakePluginManager(
        installed: [_record('codex', 'Codex'), _record('gemini', 'Gemini')],
      );
      KernelPluginManager.current = manager;
      final workspace = Workspace.mock();
      await tester.pumpWidget(
        BaoCodeApp(workspace: workspace, customizations: _FakeStore()),
      );
      await tester.pumpAndSettle();

      Finder inSidebar(Finder f) =>
          find.descendant(of: find.byType(Sidebar), matching: f);
      // Plugins row is above Skills in the sidebar.
      expect(
        tester.getTopLeft(inSidebar(find.text('Plugins'))).dy,
        lessThan(tester.getTopLeft(inSidebar(find.text('Skills'))).dy),
      );

      // Opening Plugins replaces ChatScreen.
      await tester.tap(inSidebar(find.text('Plugins')));
      await tester.pumpAndSettle();
      expect(find.byType(PluginsView), findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);
      expect(find.byType(CustomizeView), findsNothing);

      // Switching to Skills closes PluginsView.
      await tester.tap(inSidebar(find.text('Skills')));
      await tester.pumpAndSettle();
      expect(find.byType(CustomizeView), findsOneWidget);
      expect(find.byType(PluginsView), findsNothing);

      // CustomizeOpener routes CustomizationKind.plugins to PluginsView with
      // the requested pluginId.
      final opener = CustomizeOpener.maybeOf(
        tester.element(find.byType(CustomizeView)),
      );
      expect(opener, isNotNull);
      opener!(CustomizationKind.plugins, pluginId: 'gemini');
      await tester.pumpAndSettle();
      expect(find.byType(PluginsView), findsOneWidget);
      expect(find.byType(CustomizeView), findsNothing);
      expect(
        find.byKey(const ValueKey('installed-detail:gemini')),
        findsOneWidget,
      );

      // Return to browse grid, then Build with Chat closes PluginsView and
      // pre-fills the composer draft.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Build with Chat'));
      await tester.pumpAndSettle();
      expect(find.byType(PluginsView), findsNothing);
      expect(find.byType(ChatScreen), findsOneWidget);
      final en = AppLocalizationsEn();
      final placeholder = en.pluginsCreatePromptPlaceholder;
      final expectedPrompt = en.pluginsCreatePrompt(placeholder);
      expect(
        find.textContaining(placeholder, findRichText: true),
        findsOneWidget,
      );
      final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
      final controller = editor.controller as ComposerController;
      expect(controller.text, expectedPrompt);
      final start = expectedPrompt.indexOf(placeholder);
      expect(
        controller.selection,
        TextSelection(
          baseOffset: start,
          extentOffset: start + placeholder.length,
        ),
      );
    },
  );

  testWidgets(
    'CustomizeView shows read-only plugin-scoped skills without re-adding Plugins chip',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = _FakeStore(
        skills: const [
          Customization(
            kind: CustomizationKind.skills,
            scope: CustomizationScope.user,
            name: 'my-user-skill',
            description: 'User skill',
            path: '/c/skills/my-user-skill/SKILL.md',
            detail: '# User skill',
          ),
          Customization(
            kind: CustomizationKind.skills,
            scope: CustomizationScope.plugin,
            name: 'plugin-skill',
            description: 'From plugin',
            path: '/k/installed/demo/skills/plugin-skill/SKILL.md',
            editable: false,
            detail: '# Plugin skill',
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomizeView(
              store: store,
              projects: const [],
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('my-user-skill'), findsWidgets);
      expect(find.text('plugin-skill'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
      expect(find.text('Plugins'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CompactSearchField keeps fixed geometry across focus and typing in dark and optical themes',
    (tester) async {
      final themes = WorkbenchThemeService.instance;
      final prevTheme = themes.colorTheme.settingsId;
      addTearDown(() => tester.runAsync(() => themes.setColorTheme(prevTheme)));

      for (final themeId in [
        ThemeSettingDefaults.colorThemeDark,
        ThemeSettingDefaults.colorThemeObsidianIndigo,
      ]) {
        await tester.runAsync(() => themes.setColorTheme(themeId));
        for (final expand in [false, true]) {
          final controller = TextEditingController();
          final focusNode = FocusNode();
          addTearDown(controller.dispose);
          addTearDown(focusNode.dispose);

          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: expand ? 400 : null,
                    child: CompactSearchField(
                      controller: controller,
                      focusNode: focusNode,
                      placeholder: 'Search',
                      expand: expand,
                      onSubmit: () {},
                      onClear: controller.clear,
                    ),
                  ),
                ),
              ),
            ),
          );

          final fieldFinder = find.byType(CompactSearchField);
          final editableFinder = find.byType(EditableText);
          final iconFinder = find.byIcon(Codicons.search);

          final idleRect = tester.getRect(fieldFinder);
          final idleEditable = tester.getRect(editableFinder);
          final idleIcon = tester.getRect(iconFinder);
          expect(idleRect.size, Size(expand ? 400 : 228, 32));

          await tester.tap(fieldFinder);
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          expect(tester.getRect(fieldFinder), idleRect);
          expect(tester.getRect(iconFinder), idleIcon);
          expect(tester.getRect(editableFinder).top, idleEditable.top);
          expect(tester.getRect(editableFinder).height, idleEditable.height);
          expect(tester.getRect(editableFinder).left, idleEditable.left);

          await tester.enterText(find.byType(TextField), 'codex');
          await tester.pump();
          expect(tester.getRect(fieldFinder), idleRect);
          expect(tester.getRect(iconFinder), idleIcon);
          expect(tester.getRect(editableFinder).top, idleEditable.top);

          focusNode.unfocus();
          await tester.pump();
          controller.clear();
          await tester.pump();
          expect(tester.getRect(fieldFinder), idleRect);
          expect(tester.getRect(iconFinder), idleIcon);
          expect(tester.getRect(editableFinder).top, idleEditable.top);
        }
      }
    },
  );

  testWidgets(
    'PluginsView browse header and PluginDetailFrame draw no bottom border when scrolled',
    (tester) async {
      tester.view.physicalSize = const Size(960, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      bool hasHeaderBottomBorder(Finder headerContent) {
        final boxes = tester.widgetList<DecoratedBox>(
          find.ancestor(of: headerContent, matching: find.byType(DecoratedBox)),
        );
        for (final box in boxes) {
          final dec = box.decoration;
          if (dec is BoxDecoration && dec.border is Border) {
            final bottom = (dec.border! as Border).bottom;
            if (bottom != BorderSide.none) return true;
          }
        }
        return false;
      }

      final manager = _FakePluginManager(
        installed: [
          for (var i = 0; i < 16; i++) _record('plug-$i', 'Plugin $i'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginsView(
              store: _FakeStore(),
              manager: manager,
              projects: const [],
              showTitleBar: false,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll the browse grid past the old divider threshold (> 8px).
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(hasHeaderBottomBorder(find.text('Plugins')), isFalse);

      // Verify PluginDetailFrame scrolled past mini-title threshold (> 76px):
      // mini title still appears, and sticky back bar draws no bottom border.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginDetailFrame(
              title: 'Antigravity',
              onBack: () {},
              children: [
                const PluginDetailHero(title: 'Antigravity'),
                for (var i = 0; i < 20; i++)
                  SizedBox(height: 44, child: Text('Detail row $i')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ScrollEdgeFade), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-mini-title')), findsOneWidget);
      expect(hasHeaderBottomBorder(find.bySemanticsLabel('Back')), isFalse);
    },
  );
}
