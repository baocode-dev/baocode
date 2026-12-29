import 'dart:async' show Completer;

import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart' show IdeActionButton, IdeHover;
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelCapability;
import 'package:baocode/kernel/kernel_types.dart' show KernelHealthStatus;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/settings/pages/model_dialogs.dart' show ModelCheckbox;
import 'package:baocode/settings/pages/settings_widgets.dart'
    show SettingsSegmented, SettingsTextField;
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';

class _FakeBunRuntime extends BunRuntime {
  @override
  BunInstall? get current => null;

  @override
  bool get downloading => false;

  @override
  double get progress => 0;

  @override
  String? get error => null;

  @override
  String? get configuredPath => null;

  @override
  set configuredPath(String? path) {}

  @override
  Future<BunInstall?> detect() async => null;

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) => Future.error(StateError('not expected in UI test'));

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      Future.error(StateError('not expected in UI test'));
}

class _FakeKernelPluginManager extends KernelPluginManager {
  _FakeKernelPluginManager({
    List<InstalledPluginRecord> installed = const [],
    List<CatalogEntry> catalog = const [],
    Map<String, PluginCliProbe> cliProbes = const {},
    Map<String, Map<String, Object?>> configs = const {},
    Map<String, Map<String, String>> secrets = const {},
    this.initialized = true,
    this.onInstall,
  }) : _installed = List.of(installed),
       _catalog = List.of(catalog),
       cliProbes = Map.of(cliProbes),
       _configs = {
         for (final entry in configs.entries) entry.key: Map.of(entry.value),
       },
       _secrets = {
         for (final entry in secrets.entries) entry.key: Map.of(entry.value),
       };

  @override
  final BunRuntime bun = _FakeBunRuntime();

  final List<InstalledPluginRecord> _installed;
  List<CatalogEntry> _catalog;
  Future<void> Function(
    PluginSource source,
    void Function(String stage, double? progress)? onProgress,
  )?
  onInstall;
  Future<void> Function(
    String id,
    void Function(String stage, double? progress)? onProgress,
  )?
  onUpdate;
  Future<PluginHealthCheck> Function(String id)? onCheckHealth;
  Future<PluginStatusPanel?> Function(String id, bool refresh)? onRefreshStatus;
  Future<PluginQuotaSnapshot?> Function(String id, bool force)? onRefreshQuota;
  Future<PluginActionResult> Function(
    String id,
    String actionId,
    Future<void>? cancel,
  )?
  onRunAction;
  String logsText = 'line 1\nline 2';

  final Map<String, PluginStatusPanel?> statuses = {};
  final Set<String> loadingStatuses = {};
  final Map<String, String> statusErrors = {};
  final Map<String, PluginQuotaSnapshot?> quotas = {};
  final Map<String, PluginActionProgress?> actionProgress = {};
  final _quotaNotifier = ChangeNotifier();
  final List<(String id, bool refresh)> refreshStatusCalls = [];
  final List<(String id, bool force)> refreshQuotaCalls = [];
  final List<(String id, String actionId)> runActionCalls = [];

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  @override
  List<CatalogEntry> get catalog => List.unmodifiable(_catalog);

  @override
  final Map<String, PluginCliProbe> cliProbes;

  @override
  bool initialized;

  void finishInitialize({
    List<InstalledPluginRecord>? installed,
    List<CatalogEntry>? catalog,
  }) {
    if (installed != null) {
      _installed
        ..clear()
        ..addAll(installed);
    }
    if (catalog != null) _catalog = List.of(catalog);
    initialized = true;
    notifyListeners();
  }

  final Map<String, Map<String, Object?>> _configs;
  final Map<String, Map<String, String>> _secrets;

  final List<PluginSource> installCalls = [];
  final List<(String id, bool enabled)> toggleCalls = [];
  final List<(String id, Map<String, Object?> values)> updateConfigCalls = [];
  final List<(String id, bool deleteData)> uninstallCalls = [];
  final List<String> reloadCalls = [];
  final List<String> updateCalls = [];
  final List<String> healthCalls = [];
  int probeCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    installCalls.add(source);
    if (onInstall case final custom?) {
      await custom(source, onProgress);
    }
    final id = switch (source) {
      BundledPluginSource(:final id) => id,
      GitHubPluginSource(:final repo) => repo.toLowerCase(),
      NpmPluginSource(:final spec) => spec.replaceAll(
        RegExp(r'[^a-z0-9-]'),
        '-',
      ),
      LocalPluginSource() => 'local-plugin',
    };
    final record = _record(id: id, label: id, source: source.canonical);
    _installed.removeWhere((item) => item.id == id);
    _installed.add(record);
    notifyListeners();
    return record;
  }

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    updateCalls.add(id);
    if (onUpdate case final custom?) {
      await custom(id, onProgress);
    }
    return _installed.firstWhere((item) => item.id == id);
  }

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {
    uninstallCalls.add((id, deleteData));
    _installed.removeWhere((item) => item.id == id);
    notifyListeners();
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    toggleCalls.add((id, enabled));
    final index = _installed.indexWhere((item) => item.id == id);
    if (index >= 0) {
      _installed[index] = _installed[index].copyWith(enabled: enabled);
      notifyListeners();
    }
  }

  @override
  Future<void> reload(String id) async {
    reloadCalls.add(id);
  }

  @override
  Map<String, Object?> configOf(String id) =>
      Map<String, Object?>.of(_configs[id] ?? const {});

  @override
  Future<Map<String, String>> secretsOf(String id) async =>
      Map<String, String>.of(_secrets[id] ?? const {});

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {
    updateConfigCalls.add((id, Map<String, Object?>.of(values)));
    final target = _configs.putIfAbsent(id, () => {});
    target.addAll(values);
    notifyListeners();
  }

  @override
  Future<PluginHealthCheck> checkHealth(String id) async {
    healthCalls.add(id);
    if (onCheckHealth case final custom?) return custom(id);
    return const PluginHealthCheck(
      status: KernelHealthStatus.ready,
      message: 'All good',
      version: 'codex-cli 0.145.0',
    );
  }

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) => statuses[id];

  @override
  bool isLoadingStatus(String id, {String? host}) =>
      loadingStatuses.contains(id);

  @override
  String? statusError(String id, {String? host}) => statusErrors[id];

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) => quotas[id];

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginActionProgress? actionProgressOf(
    String id,
    String actionId, {
    String? host,
  }) => actionProgress['$id:$actionId'];

  void emitActionProgress(
    String id,
    String actionId,
    PluginActionProgress? progress,
  ) {
    actionProgress['$id:$actionId'] = progress;
    notifyListeners();
  }

  void setStatus(String id, PluginStatusPanel? panel) {
    statuses[id] = panel;
    notifyListeners();
  }

  void notifyQuota() {
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    _quotaNotifier.notifyListeners();
  }

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    refreshStatusCalls.add((id, refresh));
    if (onRefreshStatus case final custom?) return custom(id, refresh);
    return statuses[id];
  }

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async {
    refreshQuotaCalls.add((id, force));
    if (onRefreshQuota case final custom?) return custom(id, force);
    return quotas[id];
  }

  @override
  Future<PluginActionResult> runPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    runActionCalls.add((id, actionId));
    if (onRunAction case final custom?) return custom(id, actionId, cancel);
    return const PluginActionResult(ok: true);
  }

  @override
  Future<void> probeClis() async {
    probeCalls++;
  }

  @override
  Future<String> readLogs(String id) async => logsText;

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}

InstalledPluginRecord _record({
  String id = 'codex',
  String label = 'Codex',
  String version = '0.1.0',
  String source = 'bundled:codex',
  bool enabled = true,
  String? linkedPath,
  PluginCliSpec? cli,
  List<PluginConfigField> configSchema = const [],
  Set<KernelCapability> capabilities = const {},
}) => InstalledPluginRecord(
  id: id,
  name: '@baocode/kernel-$id',
  version: version,
  source: source,
  enabled: enabled,
  linkedPath: linkedPath,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    id: id,
    name: '@baocode/kernel-$id',
    version: version,
    label: label,
    description: '$label coding agent',
    entry: 'src/index.ts',
    cli: cli,
    configSchema: configSchema,
    capabilities: capabilities,
  ),
);

IdeButton _buttonByLabel(WidgetTester tester, String label) => tester.widget(
  find.byWidgetPredicate((w) => w is IdeButton && w.label == label),
);

Finder _switchByLabel(String label) =>
    find.byWidgetPredicate((w) => w is IdeSwitch && w.semanticLabel == label);

void _expectNoForbiddenTerms(WidgetTester tester) {
  final forbidden = RegExp(r'bun|内核|--ignore-scripts', caseSensitive: false);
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
        reason: 'Forbidden user-facing text in ${widget.runtimeType}: "$text"',
      );
    }
  }
}

void main() {
  setUp(() {
    KernelPluginManager.current = null;
  });

  tearDown(() {
    KernelPluginManager.current = null;
  });

  Future<void> pumpPane(
    WidgetTester tester, {
    KernelPluginManager? manager,
    String query = '',
    List<Customization> extensions = const [],
    String? selectedPluginId,
    int selectionToken = 0,
    PluginFilterTab filter = PluginFilterTab.all,
    VoidCallback? onCreateWithChat,
    Future<String?> Function()? pickDirectory,
    Future<String?> Function()? pickFile,
    Future<void> Function(String url)? openUrl,
    Size size = const Size(1200, 900),
    Locale? locale,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AgentPluginsPane(
            manager: manager,
            query: query,
            filter: filter,
            extensions: extensions,
            selectedPluginId: selectedPluginId,
            selectionToken: selectionToken,
            onCreateWithChat: onCreateWithChat,
            pickDirectory: pickDirectory,
            pickFile: pickFile,
            openUrl: openUrl,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('renders desktop-only fallback when manager is null', (
    tester,
  ) async {
    await pumpPane(tester);
    expect(
      find.text('Plugins are only available on the desktop app.'),
      findsWidgets,
    );
    expect(find.text('Install plugin'), findsNothing);
    expect(find.text('Available'), findsNothing);
    _expectNoForbiddenTerms(tester);
  });

  testWidgets(
    'shows installed, Claude Code extensions, and available sections with search filtering',
    (tester) async {
      final manager = _FakeKernelPluginManager(
        installed: [_record(id: 'codex', label: 'Codex', version: '0.2.0')],
        catalog: const [
          CatalogEntry(
            id: 'codex',
            name: '@baocode/kernel-codex',
            label: 'Codex',
            description: 'Already installed',
            source: 'bundled:codex',
            bundled: true,
          ),
          CatalogEntry(
            id: 'gemini',
            name: '@baocode/kernel-gemini',
            label: 'Gemini CLI',
            description: 'Google Gemini agent',
            source: 'bundled:gemini',
            bundled: true,
            protocol: 'acp',
            cli: PluginCliSpec(
              binary: 'gemini',
              installCommand: 'npm install -g @google/gemini-cli',
              loginHint: 'Run gemini to sign in.',
              homepage: 'https://github.com/google-gemini/gemini-cli',
            ),
            capabilities: {KernelCapability.model, KernelCapability.images},
          ),
          CatalogEntry(
            id: 'pi',
            name: '@baocode/kernel-pi',
            label: 'Pi',
            description: 'Pi RPC coding agent',
            source: 'bundled:pi',
            bundled: true,
            protocol: 'pi-rpc',
          ),
        ],
        cliProbes: const {
          'gemini': PluginCliProbe(
            binary: 'gemini',
            available: true,
            executable: '/usr/local/bin/gemini',
          ),
        },
      );
      const extension = Customization(
        kind: CustomizationKind.plugins,
        scope: CustomizationScope.plugin,
        name: 'context7',
        description: 'Docs lookup extension',
        path: '/c/plugins/context7',
        editable: false,
        enabled: true,
        detail: '{"name":"context7"}',
      );
      final openedUrls = <String>[];

      await pumpPane(
        tester,
        manager: manager,
        extensions: const [extension],
        openUrl: (url) async => openedUrls.add(url),
      );

      // Starts on the borderless browse grid (no auto-selected detail, no
      // stray version/status/protocol badges); already-installed catalog
      // entries are omitted from Available.
      expect(find.byType(SliverGrid), findsNWidgets(3));
      expect(find.text('Enabled'), findsOneWidget);
      expect(find.text('Claude Code Extensions'), findsOneWidget);
      expect(find.text('Available'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('context7'), findsOneWidget);
      expect(find.text('Gemini CLI'), findsOneWidget);
      expect(find.text('Pi'), findsOneWidget);
      expect(find.text('v0.2.0'), findsNothing);
      expect(find.text('Official'), findsNothing);
      expect(find.text('Ready'), findsNothing);
      expect(find.text('ACP'), findsNothing);
      _expectNoForbiddenTerms(tester);

      // Clicking a catalog entry opens its detail view with ready CLI folded
      // setup guide and folded More info (homepage + capabilities).
      await tester.tap(find.text('Gemini CLI'));
      await tester.pumpAndSettle();
      expect(find.text('Ready'), findsOneWidget);
      expect(find.text('/usr/local/bin/gemini'), findsOneWidget);
      await tester.tap(find.text('Install & sign-in guide'));
      await tester.pumpAndSettle();
      expect(find.text('npm install -g @google/gemini-cli'), findsOneWidget);
      expect(find.text('Run gemini to sign in.'), findsOneWidget);
      await tester.tap(find.text('More info'));
      await tester.pumpAndSettle();
      expect(find.text('Models · Images'), findsOneWidget);
      await tester.tap(find.text('github.com/google-gemini/gemini-cli'));
      await tester.pump();
      expect(openedUrls, ['https://github.com/google-gemini/gemini-cli']);
      _expectNoForbiddenTerms(tester);

      // Back returns to the browse grid; clicking a Claude Code extension opens
      // its detail view.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('context7'));
      await tester.pumpAndSettle();
      expect(find.text('{"name":"context7"}'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();

      // Filter by protocol on the browse grid.
      await pumpPane(
        tester,
        manager: manager,
        extensions: const [extension],
        query: 'pi-rpc',
      );
      expect(find.text('Pi'), findsOneWidget);
      expect(find.text('Gemini CLI'), findsNothing);
      expect(find.text('Codex'), findsNothing);
      expect(find.text('context7'), findsNothing);

      // Unmatched query shows empty state.
      await pumpPane(
        tester,
        manager: manager,
        extensions: const [extension],
        query: 'nonexistent-xyz',
      );
      expect(find.text('No plugins match your search.'), findsOneWidget);
    },
  );

  testWidgets(
    'toggles enabled, saves config (secret keep/clear, NaN, pickFile, pickDirectory), checks status, reloads, logs, and uninstalls',
    (tester) async {
      final record = _record(
        id: 'codex',
        label: 'Codex',
        version: '0.2.0',
        source: 'bundled:codex',
        enabled: true,
        cli: const PluginCliSpec(
          binary: 'codex',
          installCommand: 'npm install -g @openai/codex',
          loginHint: 'Run codex login first.',
          homepage: 'https://github.com/openai/codex',
        ),
        configSchema: const [
          PluginConfigField(
            key: 'binaryPath',
            type: PluginConfigFieldType.string,
            title: 'CLI path',
            pathKind: 'file',
          ),
          PluginConfigField(
            key: 'workspaceDir',
            type: PluginConfigFieldType.string,
            title: 'Data folder',
            pathKind: 'directory',
          ),
          PluginConfigField(
            key: 'apiKey',
            type: PluginConfigFieldType.string,
            title: 'API key',
            secret: true,
          ),
          PluginConfigField(
            key: 'mode',
            type: PluginConfigFieldType.enumeration,
            title: 'Mode',
            enumValues: ['auto', 'manual'],
            defaultValue: 'auto',
          ),
          PluginConfigField(
            key: 'verbose',
            type: PluginConfigFieldType.boolean,
            title: 'Verbose logging',
            defaultValue: false,
          ),
          PluginConfigField(
            key: 'timeoutSec',
            type: PluginConfigFieldType.number,
            title: 'Timeout',
          ),
        ],
      );
      final manager = _FakeKernelPluginManager(
        installed: [record],
        cliProbes: const {
          'codex': PluginCliProbe(binary: 'codex', available: false),
        },
        configs: const {
          'codex': {'binaryPath': '/old/codex'},
        },
        secrets: const {
          'codex': {'apiKey': 'sk-existing'},
        },
      );

      await pumpPane(
        tester,
        manager: manager,
        pickFile: () async => '/picked/bin/codex',
        pickDirectory: () async => '/picked/data',
      );
      expect(manager.probeCalls, 1);
      // Grid card stays minimal: no version, source, or CLI status badge.
      expect(find.text('Enabled'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('v0.2.0'), findsNothing);
      expect(find.text('Official'), findsNothing);
      expect(find.text('CLI not found'), findsNothing);

      // Toggle off from grid card.
      await tester.tap(find.bySemanticsLabel('Enable Codex').first);
      await tester.pump();
      expect(manager.toggleCalls, [('codex', false)]);

      // Toggling back on while CLI is missing shows an actionable toast.
      await tester.tap(find.bySemanticsLabel('Enable Codex').first);
      await tester.pump();
      expect(manager.toggleCalls, [('codex', false), ('codex', true)]);
      expect(find.text('Enabled Codex, codex not found'), findsOneWidget);

      // Tap card to open detail view with prerequisites & SettingsWidgets form.
      await tester.tap(find.text('Configure'));
      await tester.pumpAndSettle();
      expect(find.text('Prerequisites'), findsOneWidget);
      expect(find.text('codex not found'), findsOneWidget);
      expect(find.text('npm install -g @openai/codex'), findsOneWidget);
      expect(find.text('Run codex login first.'), findsOneWidget);
      expect(find.text('Configuration'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      _expectNoForbiddenTerms(tester);

      // Browse file button fills pathKind == 'file' and auto-saves.
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IdeActionButton && w.tooltip == 'Choose file…',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SettingsTextField && w.value == '/picked/bin/codex',
        ),
        findsOneWidget,
      );
      expect(
        manager.updateConfigCalls.last.$2['binaryPath'],
        '/picked/bin/codex',
      );

      // Browse folder button fills pathKind == 'directory' and auto-saves.
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IdeActionButton && w.tooltip == 'Choose folder…',
        ),
      );
      await tester.pumpAndSettle();
      expect(manager.updateConfigCalls.last.$2['workspaceDir'], '/picked/data');

      // Concise 2-option enum renders as SettingsSegmented.
      expect(find.byType(SettingsSegmented<String>), findsOneWidget);

      // Toggle boolean auto-saves and preserves stored secret.
      final cliField = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is SettingsTextField && w.semanticLabel == 'CLI path',
        ),
        matching: find.byType(TextField),
      );
      await tester.enterText(cliField, '/opt/bin/codex');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      await tester.tap(_switchByLabel('Verbose logging'));
      await tester.pumpAndSettle();

      final (savedId, savedValues) = manager.updateConfigCalls.last;
      expect(savedId, 'codex');
      expect(savedValues['binaryPath'], '/opt/bin/codex');
      expect(savedValues['workspaceDir'], '/picked/data');
      expect(savedValues['verbose'], isTrue);
      expect(savedValues['mode'], 'auto');
      expect(savedValues.containsKey('apiKey'), isFalse);
      await tester.pump(const Duration(seconds: 3));

      // Clear stored secret auto-saves explicit null.
      final beforeClear = manager.updateConfigCalls.length;
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(manager.updateConfigCalls, hasLength(beforeClear + 1));
      expect(manager.updateConfigCalls.last.$2.containsKey('apiKey'), isTrue);
      expect(manager.updateConfigCalls.last.$2['apiKey'], isNull);
      await tester.pump(const Duration(seconds: 3));

      // Reject NaN before saving.
      final beforeNan = manager.updateConfigCalls.length;
      final timeoutField = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is SettingsTextField && w.semanticLabel == 'Timeout',
        ),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(timeoutField);
      await tester.enterText(timeoutField, 'NaN');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Timeout must be a valid number.'), findsOneWidget);
      expect(manager.updateConfigCalls, hasLength(beforeNan));

      // Scroll back to hero and open overflow '⋯' menu for maintenance actions.
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pumpAndSettle();
      Future<void> pickMore(String label) async {
        await tester.tap(find.byIcon(Codicons.ellipsis));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pump();
      }

      // Check status: tool-prefixed version is not prefixed with extra 'v'.
      await pickMore('Check status');
      await tester.pump();
      expect(manager.healthCalls, ['codex']);
      expect(find.text('Healthy'), findsOneWidget);
      expect(find.textContaining('codex-cli 0.145.0'), findsWidgets);
      expect(find.textContaining('vcodex-cli'), findsNothing);

      // Reload invokes manager.reload; Update localizes stage progress.
      await pickMore('Reload');
      await tester.pump();
      expect(manager.reloadCalls, ['codex']);

      final updateGate = Completer<void>();
      manager.onUpdate = (_, onProgress) async {
        onProgress?.call('fetching', 0.5);
        await updateGate.future;
      };
      await pickMore('Update');
      await tester.pump();
      expect(manager.updateCalls, ['codex']);
      expect(find.text('Downloading plugin…'), findsOneWidget);
      updateGate.complete();
      await tester.pumpAndSettle();

      // Digit-prefixed health version gets 'v' prefix; runtime errors are
      // sanitized out of the primary banner.
      manager.onCheckHealth = (_) async => const PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: 'Bun process exited unexpectedly',
        version: '1.2.3',
      );
      await pickMore('Check status');
      await tester.pump();
      expect(find.text('Error'), findsOneWidget);
      expect(find.textContaining('v1.2.3'), findsWidgets);
      expect(
        find.textContaining('Plugin runtime could not be prepared.'),
        findsOneWidget,
      );
      _expectNoForbiddenTerms(tester);

      // Logs modal loads, refreshes, and closes.
      await pickMore('Logs');
      await tester.pumpAndSettle();
      expect(find.text('Codex Logs'), findsOneWidget);
      expect(find.textContaining('line 1'), findsOneWidget);
      manager.logsText = 'refreshed line';
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(find.textContaining('refreshed line'), findsOneWidget);
      _expectNoForbiddenTerms(tester);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Uninstall confirmation modal supports deleting plugin data.
      await pickMore('Uninstall');
      await tester.pumpAndSettle();
      expect(find.text('Uninstall Codex?'), findsOneWidget);
      await tester.tap(find.byType(ModelCheckbox));
      await tester.pump();
      await tester.tap(find.text('Uninstall').last);
      await tester.pumpAndSettle();
      expect(manager.uninstallCalls, [('codex', true)]);
      _expectNoForbiddenTerms(tester);
    },
  );

  testWidgets('probes CLIs once when manager finishes initializing', (
    tester,
  ) async {
    final manager = _FakeKernelPluginManager(initialized: false);
    await pumpPane(tester, manager: manager);
    expect(manager.probeCalls, 0);
    expect(find.text('Loading available plugins…'), findsOneWidget);

    manager.finishInitialize();
    await tester.pump();
    expect(manager.probeCalls, 1);

    manager.finishInitialize();
    await tester.pump();
    expect(manager.probeCalls, 1);
  });

  testWidgets(
    'catalog install displays localized stage strings without Bun and sanitizes runtime errors',
    (tester) async {
      final gate = Completer<void>();
      void Function(String stage, double? progress)? emit;
      final manager = _FakeKernelPluginManager(
        catalog: const [
          CatalogEntry(
            id: 'pi',
            name: '@baocode/kernel-pi',
            label: 'Pi',
            description: 'Pi coding agent',
            source: 'bundled:pi',
            bundled: true,
          ),
        ],
        onInstall: (source, onProgress) async {
          emit = onProgress;
          await gate.future;
        },
      );

      await pumpPane(tester, manager: manager, selectedPluginId: 'pi');
      await tester.tap(find.text('Install'));
      await tester.pump();
      expect(manager.installCalls, [const BundledPluginSource('pi')]);
      expect(find.text('Installing…'), findsWidgets);

      final stages = {
        'runtime': 'Preparing runtime…',
        'fetching': 'Downloading plugin…',
        'extracting': 'Extracting files…',
        'dependencies': 'Installing dependencies…',
        'installing': 'Finalizing installation…',
        'done': 'Done',
      };
      for (final MapEntry(key: token, value: label) in stages.entries) {
        emit!(token, 0.4);
        await tester.pump();
        expect(find.text(label), findsOneWidget);
        _expectNoForbiddenTerms(tester);
      }

      gate.complete();
      await tester.pumpAndSettle();
      expect(manager.installed.map((r) => r.id), ['pi']);
      await tester.pump(const Duration(seconds: 3));

      // Failure mentioning the underlying runtime is sanitized in the banner.
      final failing = _FakeKernelPluginManager(
        catalog: const [
          CatalogEntry(
            id: 'goose',
            name: '@baocode/kernel-goose',
            label: 'Goose',
            description: 'Goose agent',
            source: 'bundled:goose',
            bundled: true,
          ),
        ],
        onInstall: (_, _) async => throw Exception('Bun failed to download'),
      );
      await pumpPane(tester, manager: failing, selectedPluginId: 'goose');
      await tester.tap(find.text('Install'));
      await tester.pump();
      expect(
        find.text('Plugin runtime could not be prepared.'),
        findsOneWidget,
      );
      _expectNoForbiddenTerms(tester);
    },
  );

  testWidgets(
    'install modal validates input, enforces trust gate with reset-on-change, toggles local link, and ignores late folder picker',
    (tester) async {
      final pickerGate = Completer<String?>();
      final installGate = Completer<void>();
      final manager = _FakeKernelPluginManager();

      await pumpPane(
        tester,
        manager: manager,
        pickDirectory: () => pickerGate.future,
      );

      await tester.tap(find.text('Install plugin').first);
      await tester.pumpAndSettle();
      expect(find.text('Install Plugin'), findsOneWidget);
      expect(_buttonByLabel(tester, 'Install').onPressed, isNull);
      _expectNoForbiddenTerms(tester);

      final sourceField = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is IdeInputBox && w.semanticsLabel == 'Plugin source',
        ),
        matching: find.byType(TextField),
      );

      // Invalid input shows validation error and keeps Install disabled.
      await tester.enterText(sourceField, 'not a valid source!!!');
      await tester.pump();
      expect(find.textContaining('Unsupported plugin source'), findsOneWidget);
      expect(_buttonByLabel(tester, 'Install').onPressed, isNull);

      // Official GitHub source skips trust warning.
      await tester.enterText(
        sourceField,
        'github:baocode-dev/baocode/kernels/plugins/codex',
      );
      await tester.pump();
      expect(find.text('I trust this source'), findsNothing);
      expect(_buttonByLabel(tester, 'Install').onPressed, isNotNull);

      // Non-official GitHub source requires explicit trust confirmation.
      await tester.enterText(sourceField, 'github:alice/custom-plugin');
      await tester.pump();
      expect(
        find.textContaining('Automatic install scripts are disabled.'),
        findsOneWidget,
      );
      expect(_buttonByLabel(tester, 'Trust & Install').onPressed, isNull);
      _expectNoForbiddenTerms(tester);

      // Submitting via Enter while untrusted does not start install.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(manager.installCalls, isEmpty);

      // Checking trust enables button; changing source resets trust.
      await tester.tap(find.byType(ModelCheckbox));
      await tester.pump();
      expect(_buttonByLabel(tester, 'Trust & Install').onPressed, isNotNull);

      await tester.enterText(sourceField, 'github:bob/other-plugin');
      await tester.pump();
      expect(_buttonByLabel(tester, 'Trust & Install').onPressed, isNull);

      // Local source shows link toggle (default true) and respects toggling off.
      await tester.enterText(sourceField, '/tmp/my-plugin');
      await tester.pump();
      expect(find.text('Link local folder (for development)'), findsOneWidget);
      await tester.tap(_switchByLabel('Link local folder (for development)'));
      await tester.pump();
      await tester.tap(find.byType(ModelCheckbox));
      await tester.pump();

      // Open pending folder picker, then start install.
      manager.onInstall = (_, _) => installGate.future;
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IdeActionButton && w.tooltip == 'Choose folder…',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Trust & Install'));
      await tester.pump();

      // Late picker result must not overwrite the source while installing.
      pickerGate.complete('/tmp/late-override');
      await tester.pump();
      expect(
        tester.widget<TextField>(sourceField).controller?.text,
        '/tmp/my-plugin',
      );
      expect(_buttonByLabel(tester, 'Cancel').onPressed, isNull);

      installGate.complete();
      await tester.pumpAndSettle();

      expect(manager.installCalls, [
        const LocalPluginSource('/tmp/my-plugin', link: false),
      ]);
      expect(find.text('Install Plugin'), findsNothing);
      _expectNoForbiddenTerms(tester);
    },
  );

  testWidgets('deep-links selectedPluginId on wide, narrow, and delayed init', (
    tester,
  ) async {
    final manager = _FakeKernelPluginManager(
      installed: [
        _record(id: 'codex', label: 'Codex'),
        _record(id: 'gemini', label: 'Gemini'),
      ],
    );

    // Explicit selectedPluginId overrides auto-selecting the first installed
    // plugin on wide viewports.
    await pumpPane(tester, manager: manager, selectedPluginId: 'gemini');
    expect(
      find.byKey(const ValueKey('installed-detail:gemini')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('installed-detail:codex')), findsNothing);
    _expectNoForbiddenTerms(tester);

    // Narrow width jumps straight into the detail pane with a Back button,
    // and tapping Back returns to the browse grid.
    await pumpPane(
      tester,
      manager: manager,
      selectedPluginId: 'codex',
      size: const Size(600, 800),
    );
    expect(
      find.byKey(const ValueKey('installed-detail:codex')),
      findsOneWidget,
    );
    expect(find.text('Enabled'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Enabled'), findsOneWidget);

    // Delayed init resolves pending deep-linked plugin id.
    final pending = _FakeKernelPluginManager(initialized: false);
    await pumpPane(tester, manager: pending, selectedPluginId: 'codex');
    expect(find.byKey(const ValueKey('installed-detail:codex')), findsNothing);
    pending.finishInitialize(
      installed: [_record(id: 'codex', label: 'Codex')],
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('installed-detail:codex')),
      findsOneWidget,
    );
    _expectNoForbiddenTerms(tester);
  });

  testWidgets(
    'shows welcoming empty detail pane when nothing is installed and invokes Build with Chat',
    (tester) async {
      var createTapped = 0;
      final manager = _FakeKernelPluginManager();
      await pumpPane(
        tester,
        manager: manager,
        onCreateWithChat: () => createTapped++,
      );
      expect(find.text('Extend BaoCode with plugins'), findsOneWidget);
      expect(find.text('Build with Chat'), findsOneWidget);
      await tester.tap(find.text('Build with Chat'));
      await tester.pump();
      expect(createTapped, 1);
      _expectNoForbiddenTerms(tester);
    },
  );

  testWidgets(
    'ignores empty-host HTTP homepage URLs while showing valid links',
    (tester) async {
      final manager = _FakeKernelPluginManager(
        catalog: const [
          CatalogEntry(
            id: 'empty-https',
            name: '@baocode/kernel-empty-https',
            label: 'Empty HTTPS',
            description: 'Missing host',
            source: 'bundled:empty-https',
            bundled: true,
            cli: PluginCliSpec(binary: 'x', homepage: 'https://'),
          ),
          CatalogEntry(
            id: 'empty-http',
            name: '@baocode/kernel-empty-http',
            label: 'Empty HTTP',
            description: 'Missing host',
            source: 'bundled:empty-http',
            bundled: true,
            cli: PluginCliSpec(binary: 'y', homepage: 'http://'),
          ),
          CatalogEntry(
            id: 'valid-url',
            name: '@baocode/kernel-valid-url',
            label: 'Valid URL',
            description: 'Has host',
            source: 'bundled:valid-url',
            bundled: true,
            cli: PluginCliSpec(binary: 'z', homepage: 'https://example.com'),
          ),
        ],
      );
      await pumpPane(tester, manager: manager);

      await tester.tap(find.text('Empty HTTPS'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More info'));
      await tester.pumpAndSettle();
      expect(find.text('Homepage'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Empty HTTP'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More info'));
      await tester.pumpAndSettle();
      expect(find.text('Homepage'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Valid URL'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More info'));
      await tester.pumpAndSettle();
      expect(find.text('example.com'), findsOneWidget);
    },
  );

  testWidgets('guards against double-clicking install on the same plugin', (
    tester,
  ) async {
    final gate = Completer<void>();
    final manager = _FakeKernelPluginManager(
      catalog: const [
        CatalogEntry(
          id: 'pi',
          name: '@baocode/kernel-pi',
          label: 'Pi',
          description: 'Pi coding agent',
          source: 'bundled:pi',
          bundled: true,
        ),
        CatalogEntry(
          id: 'community',
          name: 'community-plugin',
          label: 'Community',
          description: 'Third-party plugin',
          source: 'github:alice/community-plugin',
        ),
      ],
      onInstall: (_, _) => gate.future,
    );

    await pumpPane(tester, manager: manager);
    final piInstall = find.bySemanticsLabel('Install Pi');
    await tester.tap(piInstall);
    await tester.tap(piInstall, warnIfMissed: false);
    await tester.pump();
    expect(manager.installCalls, [const BundledPluginSource('pi')]);
    gate.complete();
    await tester.pumpAndSettle();

    // Non-official catalog entry opens a single install modal on rapid taps.
    final communityInstall = find.bySemanticsLabel('Install Community');
    await tester.tap(communityInstall);
    await tester.tap(communityInstall, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Install Plugin'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('renders cleanly without overflow at 1200x800 and 640x700', (
    tester,
  ) async {
    final gate = Completer<void>();
    final manager = _FakeKernelPluginManager(
      installed: [
        _record(
          id: 'codex',
          label: 'Codex Very Long Plugin Display Name',
          version: '1.23.4',
          cli: const PluginCliSpec(
            binary: 'codex',
            installCommand: 'npm install -g @openai/codex',
          ),
        ),
      ],
      catalog: const [
        CatalogEntry(
          id: 'gemini',
          name: '@baocode/kernel-gemini',
          label: 'Gemini Command Line Assistant',
          description:
              'Google Gemini coding agent with a very long description',
          source: 'bundled:gemini',
          bundled: true,
          protocol: 'acp',
        ),
      ],
      onInstall: (_, onProgress) async {
        onProgress?.call('dependencies', 0.5);
        await gate.future;
      },
    );

    await pumpPane(tester, manager: manager, size: const Size(1200, 800));
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.bySemanticsLabel('Install Gemini Command Line Assistant'),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    _expectNoForbiddenTerms(tester);

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await pumpPane(tester, manager: manager, size: const Size(640, 700));
    expect(tester.takeException(), isNull);
    _expectNoForbiddenTerms(tester);
  });

  testWidgets(
    'resolves localized labels/enums/groups, keeps single group flat, and localizes v2 capabilities',
    (tester) async {
      final groupedManifest = KernelPluginManifest.fromJson(const {
        'apiVersion': 2,
        'id': 'acp-generic',
        'name': '@baocode/kernel-acp-generic',
        'version': '2.0.0',
        'label': {'en': 'Custom ACP', 'zh': '自定义 ACP'},
        'description': {'en': 'Connect any ACP agent', 'zh': '连接任意 ACP 智能体'},
        'entry': 'src/index.ts',
        'capabilities': [
          'model',
          'mode',
          'permission',
          'effort',
          'commands',
          'context',
          'usage',
          'backgroundTasks',
          'queue',
          'watchEdits',
          'images',
          'mcp',
          'startPlans',
          'swarm',
          'quota',
          'statusPanel',
          'skills',
          'remote',
        ],
        'cli': {
          'binary': 'acp-cli',
          'loginHint': {'en': 'Run acp login', 'zh': '运行 acp login 登录'},
        },
        'skillsDir': 'skills',
        'mcpServers': {'docs': {}},
        'configSchema': {
          'mode': {
            'type': 'enum',
            'title': {'en': 'Mode', 'zh': '模式'},
            'description': {'en': 'Execution mode', 'zh': '执行模式'},
            'group': {'en': 'Connection', 'zh': '连接'},
            'enum': ['', 'strict'],
            'enumLabels': {
              '': {'en': 'Default', 'zh': '默认'},
              'strict': {'en': 'Strict', 'zh': '严格'},
            },
            'default': '',
          },
          'endpoint': {
            'type': 'string',
            'title': {'en': 'Endpoint', 'zh': '端点地址'},
            'placeholder': {'en': 'https://...', 'zh': '请输入端点'},
            'group': {'en': 'Advanced', 'zh': '高级'},
          },
          'verbose': {
            'type': 'boolean',
            'title': {'en': 'Verbose', 'zh': '详细日志'},
          },
        },
      });
      final flatManifest = KernelPluginManifest.fromJson(const {
        'apiVersion': 2,
        'id': 'flat',
        'name': '@baocode/kernel-flat',
        'version': '1.0.0',
        'label': 'Flat',
        'description': 'Single group',
        'entry': 'src/index.ts',
        'configSchema': {
          'a': {'type': 'string', 'title': 'A', 'group': 'OnlyGroup'},
          'b': {'type': 'string', 'title': 'B', 'group': 'OnlyGroup'},
        },
      });
      final catalogEntry = CatalogEntry.fromJson(const {
        'id': 'cat-acp',
        'label': {'en': 'Catalog ACP', 'zh': '目录 ACP'},
        'description': {'en': 'Catalog desc', 'zh': '目录描述'},
        'source': 'bundled:cat-acp',
        'bundled': true,
      });
      final manager = _FakeKernelPluginManager(
        installed: [
          InstalledPluginRecord(
            id: 'acp-generic',
            name: groupedManifest.name,
            version: groupedManifest.version,
            source: 'bundled:acp-generic',
            enabled: true,
            installedAt: DateTime(2026),
            manifest: groupedManifest,
          ),
          InstalledPluginRecord(
            id: 'flat',
            name: flatManifest.name,
            version: flatManifest.version,
            source: 'bundled:flat',
            enabled: true,
            installedAt: DateTime(2026),
            manifest: flatManifest,
          ),
        ],
        catalog: [catalogEntry],
      );

      await pumpPane(
        tester,
        manager: manager,
        locale: const Locale('zh'),
        selectedPluginId: 'acp-generic',
      );
      expect(find.text('自定义 ACP'), findsWidgets);
      expect(find.text('连接任意 ACP 智能体'), findsOneWidget);
      expect(find.text('运行 acp login 登录'), findsOneWidget);
      // Multiple groups rendered with headings + General fallback for ungrouped.
      expect(find.text('连接'), findsOneWidget);
      expect(find.text('高级'), findsOneWidget);
      expect(find.text('常规'), findsOneWidget);
      expect(find.text('默认'), findsOneWidget);
      // Expand folded More info to inspect bundled resources & capabilities.
      await tester.ensureVisible(find.text('更多信息'));
      await tester.tap(find.text('更多信息'));
      await tester.pumpAndSettle();
      expect(find.text('内置资源'), findsOneWidget);
      expect(find.text('技能 · 1 个 MCP 服务器'), findsOneWidget);
      // Localized v1 & v2 capabilities (zero untranslated English in zh).
      for (final zhCap in const [
        '模型',
        '推理强度',
        '斜杠命令',
        '上下文用量',
        '后台任务',
        '消息队列',
        '文件编辑',
        '图片',
        'MCP 服务器',
        '计划模式',
        '多 Agent 协作',
        '配额',
        '状态面板',
        '内置技能',
        '远程主机',
      ]) {
        expect(find.textContaining(zhCap), findsWidgets);
      }
      for (final enCap in const [
        'Models',
        'Modes',
        'Permissions',
        'Reasoning effort',
        'Slash commands',
        'Context usage',
        'Background tasks',
        'Message queue',
        'File edits',
        'Images',
        'MCP servers',
        'Plan mode',
      ]) {
        expect(find.textContaining(enCap), findsNothing);
      }
      _expectNoForbiddenTerms(tester);

      // Return to browse grid and search by localized catalog label.
      await tester.tap(find.bySemanticsLabel('返回'));
      await tester.pumpAndSettle();
      await pumpPane(
        tester,
        manager: manager,
        locale: const Locale('zh'),
        query: '目录 ACP',
      );
      expect(find.text('目录 ACP'), findsOneWidget);
      expect(find.text('目录描述'), findsOneWidget);
      expect(find.byKey(const ValueKey('installed-row:flat')), findsNothing);

      // Single-group config renders flat (no group heading).
      await pumpPane(
        tester,
        manager: manager,
        locale: const Locale('en'),
        selectedPluginId: 'flat',
      );
      expect(find.text('OnlyGroup'), findsNothing);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
    },
  );

  testWidgets(
    'renders PluginStatusPanel cards, copy row, quota, confirm/progress/cancel actions, and sanitizes results',
    (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final reset = DateTime.now().add(const Duration(hours: 2));
      final actionGate = Completer<PluginActionResult>();
      var cancelled = false;
      final panel = PluginStatusPanel(
        setupStage: PluginSetupStage.ready,
        cards: [
          PluginStatusCard(
            id: 'account',
            title: const LocalizedText.plain('Account'),
            subtitle: const LocalizedText.plain('Shared with terminal'),
            badge: const PluginStatusBadge(
              label: LocalizedText.plain('Connected'),
              tone: PluginBadgeTone.success,
            ),
            banner: const PluginStatusBanner(
              tone: PluginBannerTone.warning,
              title: LocalizedText.plain('Notice'),
              message: LocalizedText.plain('Check workspace permissions'),
            ),
            rows: const [
              PluginStatusRow(
                label: LocalizedText.plain('Token path'),
                value: LocalizedText.plain('/home/u/.cfg/token'),
                monospace: true,
                copyValue: '/home/u/.cfg/token',
              ),
            ],
            quotaGroups: [
              PluginQuotaGroup(
                name: const LocalizedText.plain('Gemini Models'),
                buckets: [
                  PluginQuotaBucket(
                    id: '5h',
                    window: '5h',
                    name: const LocalizedText.plain('5 hours'),
                    remainingFraction: 0.25,
                    resetTime: reset.toUtc().toIso8601String(),
                  ),
                ],
              ),
            ],
            progress: const PluginStatusProgress(
              value: 0.4,
              label: LocalizedText.plain('Syncing metadata'),
            ),
            actions: const [
              PluginActionSpec(
                id: 'sync',
                label: LocalizedText.plain('Sync Now'),
                icon: 'sync',
                style: PluginActionStyle.primary,
              ),
              PluginActionSpec(
                id: 'signOut',
                label: LocalizedText.plain('Sign Out'),
                icon: 'sign-out',
                style: PluginActionStyle.danger,
                confirm: LocalizedText.plain('Really sign out?'),
              ),
            ],
          ),
        ],
      );
      final manager = _FakeKernelPluginManager(
        installed: [
          InstalledPluginRecord(
            id: 'ag',
            name: '@baocode/kernel-ag',
            version: '1.0.0',
            source: 'bundled:ag',
            enabled: true,
            installedAt: DateTime(2026),
            manifest: const KernelPluginManifest(
              id: 'ag',
              name: '@baocode/kernel-ag',
              version: '1.0.0',
              label: 'AG',
              description: 'AG agent',
              entry: 'src/index.ts',
              capabilities: {
                KernelCapability.statusPanel,
                KernelCapability.quota,
                KernelCapability.actions,
              },
              actions: [
                // Duplicate of card action -> deduplicated.
                PluginActionSpec(
                  id: 'sync',
                  label: LocalizedText.plain('Sync Now'),
                ),
                // Extra static manifest action -> rendered.
                PluginActionSpec(
                  id: 'diag',
                  label: LocalizedText.plain('Diagnose'),
                ),
              ],
            ),
          ),
        ],
      );
      manager.statuses['ag'] = panel;
      manager.onRunAction = (id, actionId, cancel) async {
        cancel?.then((_) {
          cancelled = true;
          if (!actionGate.isCompleted) {
            actionGate.complete(
              const PluginActionResult(
                ok: false,
                message: LocalizedText.plain('Cancelled.'),
              ),
            );
          }
        });
        if (actionId == 'sync') return actionGate.future;
        if (actionId == 'diag') {
          return const PluginActionResult(
            ok: false,
            message: LocalizedText.plain('bun crashed with --ignore-scripts'),
          );
        }
        return const PluginActionResult(
          ok: true,
          message: LocalizedText.plain('Signed out cleanly'),
        );
      };

      await pumpPane(tester, manager: manager, selectedPluginId: 'ag');
      expect(manager.refreshStatusCalls, [('ag', false)]);
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Notice'), findsOneWidget);
      expect(find.text('Check workspace permissions'), findsOneWidget);
      expect(find.text('/home/u/.cfg/token'), findsOneWidget);
      expect(find.text('Gemini Models'), findsOneWidget);
      expect(find.textContaining('75%'), findsOneWidget);
      expect(find.text('Syncing metadata'), findsOneWidget);
      // Deduplicated 'Sync Now', extra 'Diagnose' present.
      expect(find.text('Sync Now'), findsOneWidget);
      expect(find.text('Diagnose'), findsOneWidget);
      _expectNoForbiddenTerms(tester);

      // Copy button copies row.copyValue.
      await tester.tap(find.byIcon(Codicons.copy));
      await tester.pump();
      expect(copiedText, '/home/u/.cfg/token');

      // Danger action opens confirmation modal; cancel aborts.
      await tester.ensureVisible(find.text('Sign Out'));
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();
      expect(find.text('Really sign out?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(manager.runActionCalls, isEmpty);

      // Confirming runs the action and shows success banner.
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Sign Out'));
      await tester.pumpAndSettle();
      expect(manager.runActionCalls, [('ag', 'signOut')]);
      expect(find.text('Signed out cleanly'), findsOneWidget);

      // Running action shows live progress, disables actions, and Cancel fires token.
      await tester.ensureVisible(find.text('Sync Now'));
      await tester.tap(find.text('Sync Now'));
      await tester.pump();
      manager.emitActionProgress(
        'ag',
        'sync',
        const PluginActionProgress(
          actionId: 'sync',
          progress: 0.6,
          message: LocalizedText.plain('Uploading bundle'),
        ),
      );
      await tester.pump();
      expect(find.text('Uploading bundle'), findsOneWidget);
      expect(_buttonByLabel(tester, 'Diagnose').onPressed, isNull);
      await tester.tap(find.widgetWithText(IdeButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(cancelled, isTrue);
      expect(find.text('Action cancelled.'), findsOneWidget);

      // Forbidden brand token in action result message is sanitized.
      await tester.ensureVisible(find.text('Diagnose'));
      await tester.tap(find.text('Diagnose'));
      await tester.pumpAndSettle();
      expect(
        find.text('Plugin runtime could not be prepared.'),
        findsOneWidget,
      );
      _expectNoForbiddenTerms(tester);

      // Light theme and narrow width render without overflow.
      await pumpPane(
        tester,
        manager: manager,
        selectedPluginId: 'ag',
        size: const Size(380, 720),
        theme: ThemeData.light(),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets(
    'preserves running plugin CLI update action, progress, and outcome when leaving detail or unmounting pane',
    (tester) async {
      final updateGate = Completer<PluginActionResult>();
      var cancelled = false;
      final panel = const PluginStatusPanel(
        setupStage: PluginSetupStage.ready,
        cards: [
          PluginStatusCard(
            id: 'cli',
            title: LocalizedText.plain('Antigravity CLI'),
            rows: [
              PluginStatusRow(
                label: LocalizedText.plain('Version'),
                value: LocalizedText.plain('1.6.3'),
                monospace: true,
              ),
            ],
            actions: [
              PluginActionSpec(
                id: 'update',
                label: LocalizedText.plain('Update'),
                busyLabel: LocalizedText.plain('Updating…'),
                icon: 'cloud-download',
                style: PluginActionStyle.primary,
              ),
            ],
          ),
        ],
      );
      final manager = _FakeKernelPluginManager(
        installed: [
          _record(
            id: 'antigravity',
            label: 'Antigravity',
            capabilities: const {
              KernelCapability.statusPanel,
              KernelCapability.actions,
            },
          ),
          _record(id: 'codex', label: 'Codex'),
        ],
      );
      manager.statuses['antigravity'] = panel;
      manager.onRunAction = (id, actionId, cancel) async {
        cancel?.then((_) => cancelled = true);
        return updateGate.future;
      };

      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      await tester.tap(find.widgetWithText(IdeButton, 'Update'));
      await tester.pump();
      manager.emitActionProgress(
        'antigravity',
        'update',
        const PluginActionProgress(
          actionId: 'update',
          progress: 0.45,
          message: LocalizedText.plain('Downloading… 45%'),
        ),
      );
      await tester.pump();
      expect(find.text('Downloading… 45%'), findsOneWidget);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsOneWidget);

      // Navigate back to browse grid: must NOT cancel the running update.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pump();
      expect(cancelled, isFalse);

      // Completely unmount AgentPluginsPane (user switched to chat).
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();
      expect(cancelled, isFalse);

      // Update progresses while user is away.
      manager.emitActionProgress(
        'antigravity',
        'update',
        const PluginActionProgress(
          actionId: 'update',
          progress: 0.72,
          message: LocalizedText.plain('Downloading… 72%'),
        ),
      );

      // Return to Antigravity detail: live progress and Cancel button are intact.
      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      expect(find.text('Downloading… 72%'), findsOneWidget);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsOneWidget);
      expect(_buttonByLabel(tester, 'Updating…').onPressed, isNull);
      expect(manager.runActionCalls, [('antigravity', 'update')]);

      // Leave again and let the update finish while away.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();
      updateGate.complete(
        const PluginActionResult(
          ok: true,
          message: LocalizedText.plain('Updated Antigravity to 1.6.4.'),
          refreshStatus: true,
        ),
      );
      await tester.pump();

      // Return after completion: result banner persists and can be dismissed.
      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      expect(find.text('Updated Antigravity to 1.6.4.'), findsOneWidget);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsNothing);
    },
  );

  testWidgets(
    'preserves plugin package update and catalog install progress across pane unmount and remount',
    (tester) async {
      final updateGate = Completer<void>();
      final installGate = Completer<void>();
      final manager = _FakeKernelPluginManager(
        installed: [_record(id: 'antigravity', label: 'Antigravity')],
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
        onInstall: (_, onProgress) async {
          onProgress?.call('dependencies', 0.5);
          await installGate.future;
        },
      );
      manager.onUpdate = (_, onProgress) async {
        onProgress?.call('fetching', 0.35);
        await updateGate.future;
      };

      // Start catalog install from browse grid.
      await pumpPane(tester, manager: manager);
      await tester.tap(find.bySemanticsLabel('Install Pi'));
      await tester.pump();
      expect(manager.catalogInstallOf('pi')?.stage, 'dependencies');

      // Open Antigravity detail and start package update via overflow menu.
      await tester.tap(find.text('Antigravity'));
      await tester.pump();
      await tester.tap(find.byIcon(Codicons.ellipsis));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update'));
      await tester.pump();
      expect(find.text('Downloading plugin…'), findsOneWidget);

      // Unmount the whole pane (user leaves PluginsView).
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();

      // Remount into Antigravity detail: package update progress is preserved.
      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      expect(find.text('Downloading plugin…'), findsOneWidget);
      expect(manager.updateCalls, ['antigravity']);

      // Remount into Pi catalog detail: install progress is preserved and
      // Install button stays disabled.
      await pumpPane(tester, manager: manager, selectedPluginId: 'pi');
      expect(find.text('Installing dependencies…'), findsOneWidget);
      expect(manager.installCalls, [const BundledPluginSource('pi')]);

      updateGate.complete();
      installGate.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'shows a single progress bar with Cancel when install action runs and cli card has progress',
    (tester) async {
      final installGate = Completer<PluginActionResult>();
      final manager = _FakeKernelPluginManager(
        installed: [
          _record(
            id: 'antigravity',
            label: 'Antigravity',
            capabilities: const {
              KernelCapability.statusPanel,
              KernelCapability.actions,
            },
          ),
        ],
      );
      manager.statuses['antigravity'] = const PluginStatusPanel(
        setupStage: PluginSetupStage.ready,
        cards: [
          PluginStatusCard(
            id: 'cli',
            title: LocalizedText.plain('Antigravity CLI'),
            progress: PluginStatusProgress(
              value: 0.4,
              label: LocalizedText.plain('Card installing…'),
            ),
            actions: [
              PluginActionSpec(
                id: 'install',
                label: LocalizedText.plain('Install CLI'),
                style: PluginActionStyle.primary,
              ),
            ],
          ),
        ],
      );
      manager.onRunAction = (id, actionId, cancel) => installGate.future;

      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      await tester.tap(find.widgetWithText(IdeButton, 'Install CLI'));
      await tester.pump();
      manager.emitActionProgress(
        'antigravity',
        'install',
        const PluginActionProgress(
          actionId: 'install',
          progress: 0.65,
          message: LocalizedText.plain('Downloading… 65%'),
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Downloading… 65%'), findsOneWidget);
      expect(find.text('Card installing…'), findsNothing);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsOneWidget);

      installGate.complete(
        const PluginActionResult(
          ok: true,
          message: LocalizedText.plain('Done'),
        ),
      );
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'renders card progress bar when no action is running (background auto-install)',
    (tester) async {
      final manager = _FakeKernelPluginManager(
        installed: [
          _record(
            id: 'antigravity',
            label: 'Antigravity',
            capabilities: const {
              KernelCapability.statusPanel,
              KernelCapability.actions,
            },
          ),
        ],
      );
      manager.statuses['antigravity'] = const PluginStatusPanel(
        setupStage: PluginSetupStage.installing,
        cards: [
          PluginStatusCard(
            id: 'cli',
            title: LocalizedText.plain('Antigravity CLI'),
            progress: PluginStatusProgress(
              value: 0.35,
              label: LocalizedText.plain('Auto-installing…'),
            ),
          ),
        ],
      );

      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Auto-installing…'), findsOneWidget);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsNothing);
    },
  );

  testWidgets(
    'shows a single progress bar with Cancel when signIn action runs and account card has progress',
    (tester) async {
      final signInGate = Completer<PluginActionResult>();
      final manager = _FakeKernelPluginManager(
        installed: [
          _record(
            id: 'antigravity',
            label: 'Antigravity',
            capabilities: const {
              KernelCapability.statusPanel,
              KernelCapability.actions,
            },
          ),
        ],
      );
      manager.statuses['antigravity'] = const PluginStatusPanel(
        setupStage: PluginSetupStage.ready,
        cards: [
          PluginStatusCard(
            id: 'account',
            title: LocalizedText.plain('Google Account'),
            progress: PluginStatusProgress(
              value: null,
              label: LocalizedText.plain('Waiting for the browser…'),
            ),
            actions: [
              PluginActionSpec(
                id: 'signIn',
                label: LocalizedText.plain('Sign In'),
                style: PluginActionStyle.primary,
              ),
            ],
          ),
        ],
      );
      manager.onRunAction = (id, actionId, cancel) => signInGate.future;

      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      await tester.tap(find.widgetWithText(IdeButton, 'Sign In'));
      await tester.pump();
      manager.emitActionProgress(
        'antigravity',
        'signIn',
        const PluginActionProgress(
          actionId: 'signIn',
          message: LocalizedText.plain('Opening browser…'),
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Opening browser…'), findsOneWidget);
      expect(find.text('Waiting for the browser…'), findsNothing);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsOneWidget);

      signInGate.complete(
        const PluginActionResult(ok: true, message: LocalizedText.plain('OK')),
      );
      await tester.pump();
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsNothing);
    },
  );

  testWidgets(
    'hides progress only on the card owning the running action when another card has background progress',
    (tester) async {
      final actionGate = Completer<PluginActionResult>();
      final manager = _FakeKernelPluginManager(
        installed: [
          _record(
            id: 'antigravity',
            label: 'Antigravity',
            capabilities: const {
              KernelCapability.statusPanel,
              KernelCapability.actions,
            },
          ),
        ],
      );
      manager.statuses['antigravity'] = const PluginStatusPanel(
        setupStage: PluginSetupStage.ready,
        cards: [
          PluginStatusCard(
            id: 'cli',
            title: LocalizedText.plain('Antigravity CLI'),
            progress: PluginStatusProgress(
              value: 0.4,
              label: LocalizedText.plain('Card A installing…'),
            ),
            actions: [
              PluginActionSpec(
                id: 'install',
                label: LocalizedText.plain('Install CLI'),
                style: PluginActionStyle.primary,
              ),
            ],
          ),
          PluginStatusCard(
            id: 'other',
            title: LocalizedText.plain('Other Card'),
            progress: PluginStatusProgress(
              value: 0.25,
              label: LocalizedText.plain('Card B background…'),
            ),
          ),
        ],
      );
      manager.onRunAction = (id, actionId, cancel) => actionGate.future;

      await pumpPane(tester, manager: manager, selectedPluginId: 'antigravity');
      await tester.tap(find.widgetWithText(IdeButton, 'Install CLI'));
      await tester.pump();
      manager.emitActionProgress(
        'antigravity',
        'install',
        const PluginActionProgress(
          actionId: 'install',
          progress: 0.6,
          message: LocalizedText.plain('Downloading A…'),
        ),
      );
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
      expect(find.text('Downloading A…'), findsOneWidget);
      expect(find.text('Card A installing…'), findsNothing);
      expect(find.text('Card B background…'), findsOneWidget);
      expect(find.widgetWithText(IdeButton, 'Cancel'), findsOneWidget);

      actionGate.complete(
        const PluginActionResult(
          ok: true,
          message: LocalizedText.plain('Done'),
        ),
      );
      await tester.pumpAndSettle();
    },
  );
}
