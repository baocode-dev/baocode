import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/composer/session_model_picker.dart';
import 'package:baocode/chat/floating/floating_layer.dart';
import 'package:baocode/chat/floating/floating_registry.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/customize_opener.dart';
import 'package:baocode/icons/brand_logos.dart'
    show BaoCodeLogo, BrandLogo, ClaudeColorLogo;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/model_provider.dart' show builtinProviderId;
import 'package:baocode/settings/settings_dialog.dart'
    show SettingsOpener, SettingsSection;
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/theme_optical_widgets.dart'
    show OpticalControlSurface, OpticalDialogSurface;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _builtinGroup = KernelOptionGroup(builtinProviderId, 'Built-in Core');
const _codexGroup = KernelOptionGroup('plugin:codex', 'Codex');
const _ampGroup = KernelOptionGroup('plugin:amp', 'Amp');

KernelOption _builtin(String id, String label) => KernelOption(
  id,
  label,
  Icons.auto_awesome_rounded,
  '',
  group: _builtinGroup,
);

KernelOption _pluginOpt(
  String pluginId,
  String modelId,
  String label,
  KernelOptionGroup group,
) => KernelOption(
  pluginModelRef(pluginId, modelId),
  label,
  Icons.hub_outlined,
  '',
  group: group,
);

InstalledPluginRecord _pluginRecord(
  String id,
  String label, {
  bool enabled = true,
  bool supportsRemote = false,
  PluginIconSpec? icon,
  Map<String, String>? localizedLabel,
}) => InstalledPluginRecord(
  id: id,
  name: '@baocode/plugin-$id',
  version: '1.0.0',
  source: 'bundled:$id',
  enabled: enabled,
  installedAt: DateTime(2026),
  manifest: localizedLabel != null
      ? KernelPluginManifest.fromJson({
          'apiVersion': 2,
          'id': id,
          'name': '@baocode/plugin-$id',
          'version': '1.0.0',
          'label': localizedLabel,
          'description': '$label assistant',
          'entry': 'index.ts',
          'supportsRemote': supportsRemote,
          if (icon != null) 'icon': icon.toJson(),
        })
      : KernelPluginManifest(
          id: id,
          name: '@baocode/plugin-$id',
          version: '1.0.0',
          label: label,
          description: '$label assistant',
          entry: 'index.ts',
          supportsRemote: supportsRemote,
          icon: icon,
        ),
);

class _FakeModelSetting implements ModelSetting {
  _FakeModelSetting(this.optionsByModel, {this.selectedByModel = const {}});

  final Map<String, List<KernelOption>> optionsByModel;
  final Map<String, String> selectedByModel;

  @override
  List<KernelOption> optionsFor(String model) =>
      optionsByModel[model] ?? const [];

  @override
  String? get selected => null;

  @override
  String? selectedFor(String model) => selectedByModel[model];

  @override
  void select(String model, String id) {}

  @override
  bool get toggle => false;
}

class _FakeKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel, SelectsEffort {
  _FakeKernel(
    this.descriptor,
    List<KernelOption> options, {
    String? selected,
    Map<String, List<KernelOption>> effortOptions = const {},
    Map<String, String> selectedEffort = const {},
  }) : _effort = _FakeModelSetting(
         effortOptions,
         selectedByModel: selectedEffort,
       ) {
    model = LocalChoice(
      options,
      selected: selected,
      onChanged: (id) {
        selectedHistory.add(id);
        emitInfoChanged();
      },
    );
  }

  final List<String> selectedHistory = [];
  final _FakeModelSetting _effort;

  @override
  final KernelDescriptor descriptor;

  @override
  late final LocalChoice model;

  @override
  ModelSetting get effort => _effort;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => null;

  @override
  Future<void> get stopped => Future.value();

  void setOptions(List<KernelOption> next, {String? selected}) {
    model.options = next;
    if (selected != null) model.reported = selected;
    emitInfoChanged();
  }

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() => closeEvents();
}

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager(this._installed);

  List<InstalledPluginRecord> _installed;
  final Set<String> loading = {};
  final Set<String> loaded = {};
  final Map<String, String> errors = {};
  final List<({String pluginId, String? cwd})> refreshCalls = [];
  final List<String?> seenHosts = [];

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  void setInstalled(List<InstalledPluginRecord> next) {
    _installed = next;
    notifyListeners();
  }

  void notify() => notifyListeners();

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => BunRuntime.instance;

  @override
  bool isLoadingModels(String pluginId, {String? host}) {
    seenHosts.add(host);
    return loading.contains(pluginId);
  }

  @override
  String? modelLoadError(String pluginId, {String? host}) {
    seenHosts.add(host);
    return errors[pluginId];
  }

  @override
  bool hasLoadedModels(String pluginId, {String? host}) {
    seenHosts.add(host);
    return loaded.contains(pluginId);
  }

  @override
  Future<void> refreshPluginModels(String pluginId, {String? cwd}) async {
    refreshCalls.add((pluginId: pluginId, cwd: cwd));
  }

  @override
  String? installDirOf(String id) => null;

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
  Future<PluginHealthCheck> checkHealth(String id) =>
      throw UnimplementedError();

  @override
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => '';

  @override
  Future<void> disposeAll() async {}
}

class _Harness {
  _Harness({
    required this.kernel,
    required this.session,
    required this.openedCustomize,
    required this.openedSettings,
  });

  final _FakeKernel kernel;
  final ChatSession session;
  final List<({CustomizationKind kind, String? pluginId})> openedCustomize;
  final List<SettingsSection> openedSettings;
}

Future<_Harness> _pumpPicker(
  WidgetTester tester, {
  required List<KernelOption> options,
  String? selected,
  String? cwd = '/tmp/project',
  double pillLeft = 400,
  double pillBottom = 20,
  Size viewSize = const Size(1000, 700),
  Map<String, List<KernelOption>> effortOptions = const {},
  Map<String, String> selectedEffort = const {},
  Locale? locale,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = viewSize;
  addTearDown(tester.view.reset);

  late _FakeKernel kernel;
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => kernel = _FakeKernel(
      descriptor,
      options,
      selected: selected,
      effortOptions: effortOptions,
      selectedEffort: selectedEffort,
    ),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: KernelContext(cwd: cwd),
    historyCount: 0,
  );
  addTearDown(session.dispose);

  final focus = FocusNode();
  addTearDown(focus.dispose);
  final openedCustomize = <({CustomizationKind kind, String? pluginId})>[];
  final openedSettings = <SettingsSection>[];

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: SettingsOpener(
        open: openedSettings.add,
        child: CustomizeOpener(
          open: (kind, {pluginId}) =>
              openedCustomize.add((kind: kind, pluginId: pluginId)),
          child: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: pillLeft,
                  bottom: pillBottom,
                  child: Focus(
                    focusNode: focus,
                    onKeyEvent: (_, event) =>
                        FloatingRegistry.handleKey(event) ??
                        KeyEventResult.ignored,
                    child: ListenableBuilder(
                      listenable: session,
                      builder: (context, _) => SessionModelPicker(
                        session: session,
                        focusNode: focus,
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
  );
  await tester.pump();
  return _Harness(
    kernel: kernel,
    session: session,
    openedCustomize: openedCustomize,
    openedSettings: openedSettings,
  );
}

Rect _menuCardRect(WidgetTester tester) {
  final overlay = find.byType(TapRegion);
  final containers = tester
      .widgetList<Container>(
        find.descendant(of: overlay, matching: find.byType(Container)),
      )
      .where((c) {
        final dec = c.decoration;
        return dec is BoxDecoration &&
            dec.borderRadius == BorderRadius.circular(8) &&
            dec.border != null;
      })
      .toList();
  expect(containers, isNotEmpty);
  return tester.getRect(find.byWidget(containers.first));
}

List<String> _allRenderedTexts(WidgetTester tester) => [
  for (final widget in tester.widgetList<Text>(find.byType(Text)))
    if (widget.data case final data?)
      data
    else if (widget.textSpan case final span?)
      span.toPlainText(),
];

void main() {
  setUp(() {
    final previous = KernelPluginManager.current;
    KernelPluginManager.current = null;
    addTearDown(() => KernelPluginManager.current = previous);
  });

  testWidgets('zero enabled plugins renders single-pane unchanged', (
    tester,
  ) async {
    final harness = await _pumpPicker(
      tester,
      options: [_builtin('opus', 'Opus'), _builtin('sonnet', 'Sonnet')],
    );
    await tester.tap(find.byType(SessionModelPicker));
    await tester.pumpAndSettle();

    expect(find.text('Claude Code'), findsNothing);
    expect(find.text('Manage Plugins…'), findsNothing);
    expect(find.text('Manage Models…'), findsOneWidget);
    expect(_menuCardRect(tester).width, 340);
    expect(find.byType(OpticalDialogSurface), findsNothing);

    await tester.tap(find.text('Manage Models…'));
    await tester.pumpAndSettle();
    expect(harness.openedSettings, [SettingsSection.models]);

    // Disabled plugin still keeps single-pane menu.
    final manager = _FakePluginManager([
      _pluginRecord('codex', 'Codex', enabled: false),
    ]);
    KernelPluginManager.current = manager;
    await tester.tap(find.byType(SessionModelPicker));
    await tester.pumpAndSettle();
    expect(find.text('Claude Code'), findsNothing);
    expect(_menuCardRect(tester).width, 340);
  });

  testWidgets(
    'remote session with no plugin options stays single-pane without refreshing',
    (tester) async {
      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')]);
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        cwd: 'ssh://dev/repo',
        options: [_builtin('opus', 'Opus')],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      expect(find.text('Claude Code'), findsNothing);
      expect(find.text('Codex'), findsNothing);
      expect(manager.refreshCalls, isEmpty);
    },
  );

  testWidgets(
    'dual-pane aligns right pane with pill and clamps inside viewport bounds',
    (tester) async {
      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')]);
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        pillLeft: 400,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      final card = _menuCardRect(tester);
      expect(card.width, 180 + 1 + 340);
      expect(card.left, 400 - 181);
      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Manage Plugins…'), findsOneWidget);
      expect(
        tester.getCenter(find.text('Codex')).dx,
        lessThan(tester.getCenter(find.text('Opus').last).dx),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Pill near the left edge: card clamps to FloatingLayer.viewportPadding.
      await _pumpPicker(
        tester,
        pillLeft: 12,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      final clamped = _menuCardRect(tester);
      expect(clamped.left, greaterThanOrEqualTo(FloatingLayer.viewportPadding));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Very narrow & short viewport: no layout overflow.
      await _pumpPicker(
        tester,
        pillLeft: 8,
        viewSize: const Size(300, 320),
        options: [
          for (var i = 0; i < 12; i++) _builtin('m$i', 'Model $i'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      final narrow = _menuCardRect(tester);
      expect(narrow.left, greaterThanOrEqualTo(FloatingLayer.viewportPadding));
      expect(
        narrow.right,
        lessThanOrEqualTo(300 - FloatingLayer.viewportPadding),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'clicking rail switches immediately; hovering does not switch; no stray checkmark',
    (tester) async {
      final manager = _FakePluginManager([
        _pluginRecord('codex', 'Codex'),
        _pluginRecord('amp', 'Amp'),
      ]);
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
          _pluginOpt('amp', 'a1', 'Amp One', _ampGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      final railDot = find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
      );
      expect(railDot, findsNothing);

      // Hovering over a rail item (even well past 80ms) does not switch panes
      // or trigger a model refresh.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      final ampCenter = tester.getCenter(find.text('Amp'));
      await mouse.moveTo(ampCenter);
      await tester.pump(const Duration(milliseconds: 250));
      await mouse.moveTo(ampCenter + const Offset(2, 0));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Amp One'), findsNothing);
      expect(manager.refreshCalls, isEmpty);

      // Hovered rail row matches the right pane's hover fill instead of
      // overwriting AppColors.hover's alpha channel.
      BoxDecoration rowDecoration(String label) =>
          tester
                  .widget<OpticalControlSurface>(
                    find
                        .ancestor(
                          of: find.text(label).last,
                          matching: find.byType(OpticalControlSurface),
                        )
                        .first,
                  )
                  .fallbackDecoration!
              as BoxDecoration;
      expect(rowDecoration('Amp').color, AppColors.hover);
      expect(rowDecoration('Amp').color, rowDecoration('Opus').color);

      // Clicking Amp switches immediately and triggers refresh.
      await tester.tap(find.text('Amp'));
      await tester.pump();
      expect(find.text('Amp One'), findsOneWidget);
      // Selected model is built-in Opus, so no checkmark on Amp's right pane.
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(manager.refreshCalls, [(pluginId: 'amp', cwd: '/tmp/project')]);

      // Clicking Codex switches immediately without closing menu.
      await tester.tap(find.text('Codex'));
      await tester.pump();
      expect(find.text('Default'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(manager.refreshCalls.length, 2);

      // Reopening resets viewed rail back to the active Built-in rail.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(find.text('Manage Models…'), findsOneWidget);
      expect(find.text('Default'), findsNothing);
    },
  );

  testWidgets(
    'single /default relabels cleanly, closed pill formats plugin models and settings',
    (tester) async {
      const high = KernelOption('high', 'High', Icons.speed, '');
      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')])
        ..loaded.add('codex');
      KernelPluginManager.current = manager;
      final harness = await _pumpPicker(
        tester,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
        effortOptions: {
          pluginModelRef('codex'): const [high],
          pluginModelRef('codex', 'o3-pro'): const [high],
        },
        selectedEffort: {
          pluginModelRef('codex'): 'high',
          pluginModelRef('codex', 'o3-pro'): 'high',
        },
      );

      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Codex'));
      await tester.pump();
      expect(find.text('Default'), findsOneWidget);
      // Already marked loaded -> no redundant refresh call.
      expect(manager.refreshCalls, isEmpty);

      await tester.tap(find.text('Default'));
      await tester.pumpAndSettle();
      expect(harness.kernel.selectedHistory, [pluginModelRef('codex')]);
      // Closed pill shows plugin label + non-default effort setting.
      expect(find.text('Codex · High'), findsOneWidget);

      // Reopening selects Codex rail with checkmark on relabeled Default row.
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(find.text('Default'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Named model omits the plugin label prefix (the pill shows its icon).
      harness.kernel.setOptions([
        _builtin('opus', 'Opus'),
        _pluginOpt('codex', 'o3', 'o3', _codexGroup),
        _pluginOpt('codex', 'o3-pro', 'o3-pro', _codexGroup),
      ], selected: pluginModelRef('codex', 'o3'));
      await tester.pump();
      expect(find.text('o3'), findsOneWidget);
      expect(find.text('Codex · o3'), findsNothing);

      harness.kernel.setOptions([
        _builtin('opus', 'Opus'),
        _pluginOpt('codex', 'o3', 'o3', _codexGroup),
        _pluginOpt('codex', 'o3-pro', 'o3-pro', _codexGroup),
      ], selected: pluginModelRef('codex', 'o3-pro'));
      await tester.pump();
      expect(find.text('o3-pro · High'), findsOneWidget);
      expect(find.text('Codex · o3-pro · High'), findsNothing);
    },
  );

  testWidgets(
    'shows loading notice, error notice, and opens Customize actions',
    (tester) async {
      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')])
        ..loading.add('codex');
      KernelPluginManager.current = manager;
      final harness = await _pumpPicker(
        tester,
        selected: pluginModelRef('codex'),
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );

      await tester.tap(find.byType(SessionModelPicker));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Loading models…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // Notice sits below the option row and above the footer so toggling it
      // never shifts the options above it.
      final defaultTopLoading = tester.getTopLeft(find.text('Default')).dy;
      final loadingTop = tester.getTopLeft(find.text('Loading models…')).dy;
      final footerTop = tester.getTopLeft(find.text('Configure plugin…')).dy;
      expect(loadingTop, greaterThan(defaultTopLoading));
      expect(loadingTop, lessThan(footerTop));
      // Already loading -> no duplicate refresh triggered.
      expect(manager.refreshCalls, isEmpty);

      // Transition to error state: Default stays pinned at the exact same y.
      manager.loading.remove('codex');
      manager.errors['codex'] = 'Could not reach plugin';
      manager.notify();
      await tester.pumpAndSettle();
      expect(find.text('Loading models…'), findsNothing);
      expect(find.text('Could not reach plugin'), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(tester.getTopLeft(find.text('Default')).dy, defaultTopLoading);

      // Clear error: Default still does not jump.
      manager.errors.remove('codex');
      manager.notify();
      await tester.pumpAndSettle();
      expect(find.text('Could not reach plugin'), findsNothing);
      expect(tester.getTopLeft(find.text('Default')).dy, defaultTopLoading);

      // Configure plugin… passes pluginId and closes menu.
      await tester.tap(find.text('Configure plugin…'));
      await tester.pumpAndSettle();
      expect(harness.openedCustomize, [
        (kind: CustomizationKind.plugins, pluginId: 'codex'),
      ]);
      expect(find.text('Configure plugin…'), findsNothing);

      // Manage Plugins… opens Plugins without a pluginId.
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage Plugins…'));
      await tester.pumpAndSettle();
      expect(harness.openedCustomize.last, (
        kind: CustomizationKind.plugins,
        pluginId: null,
      ));
      expect(find.text('Manage Plugins…'), findsNothing);
    },
  );

  testWidgets(
    'switching from long rail with open settings submenu to 1-option rail does not throw',
    (tester) async {
      const high = KernelOption('high', 'High', Icons.speed, '');
      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')])
        ..loaded.add('codex');
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        options: [
          for (var i = 0; i < 6; i++) _builtin('m$i', 'Model $i'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
        effortOptions: {
          'm4': const [high],
        },
        selectedEffort: const {'m4': 'high'},
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Model 4')));
      await tester.pumpAndSettle();
      expect(find.text('High'), findsOneWidget);

      // Switch to Codex (only 1 option) while settings submenu is fading out.
      await tester.tap(find.text('Codex'));
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpAndSettle();
      expect(find.text('High'), findsNothing);
      expect(find.text('Default'), findsOneWidget);

      // ArrowRight on option with no settings & disabling viewed plugin stay safe.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      manager.setInstalled([_pluginRecord('codex', 'Codex', enabled: false)]);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty rail options handle keyboard events without throwing', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Focus(
              focusNode: focus,
              onKeyEvent: (_, event) =>
                  FloatingRegistry.handleKey(event) ?? KeyEventResult.ignored,
              child: ComposerPicker(
                options: const [],
                selected: _builtin('opus', 'Opus'),
                focusNode: focus,
                railItems: const [
                  ComposerPickerRailItem(id: 'a', label: 'A'),
                  ComposerPickerRailItem(id: 'b', label: 'B'),
                ],
                activeRailId: 'a',
                viewedRailId: 'b',
                headerNotice: const Text('Loading…'),
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Opus'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text('Loading…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reacts to KernelPluginManager.current replacement and contains zero Bun/kernel strings',
    (tester) async {
      await _pumpPicker(
        tester,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(find.text('Claude Code'), findsNothing);

      final manager = _FakePluginManager([_pluginRecord('codex', 'Codex')])
        ..loaded.add('codex');
      KernelPluginManager.current = manager;
      await tester.pumpAndSettle();
      expect(find.text('Claude Code'), findsOneWidget);

      await tester.tap(find.text('Codex'));
      await tester.pump();
      manager.loading.add('codex');
      manager.notify();
      await tester.pump();
      expect(find.text('Loading models…'), findsOneWidget);

      final texts = _allRenderedTexts(tester);
      for (final text in texts) {
        expect(text.toLowerCase(), isNot(contains('bun')));
        expect(text.toLowerCase(), isNot(contains('kernel')));
        expect(text, isNot(contains('内核')));
      }
    },
  );

  testWidgets(
    'remote session shows all enabled plugins and refreshes models against local host',
    (tester) async {
      final manager = _FakePluginManager([
        _pluginRecord('codex', 'Codex', supportsRemote: true),
        _pluginRecord('amp', 'Amp', supportsRemote: false),
      ]);
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        cwd: 'ssh://dev/repo',
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
          _pluginOpt('amp', 'a1', 'Amp One', _ampGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Amp'), findsOneWidget);

      await tester.tap(find.text('Codex'));
      await tester.pump();
      expect(manager.refreshCalls, [(pluginId: 'codex', cwd: null)]);
      expect(manager.seenHosts, isNotEmpty);
      expect(manager.seenHosts.every((h) => h == null), isTrue);
    },
  );

  testWidgets(
    'uses localized plugin label in left rail and closed pill without repeating a pane title',
    (tester) async {
      const acpGroup = KernelOptionGroup('plugin:acp-generic', 'Custom ACP');
      final manager = _FakePluginManager([
        _pluginRecord(
          'acp-generic',
          'Custom ACP',
          localizedLabel: const {'en': 'Custom ACP', 'zh': '自定义 ACP'},
        ),
      ])..loaded.add('acp-generic');
      KernelPluginManager.current = manager;
      await _pumpPicker(
        tester,
        locale: const Locale('zh'),
        selected: pluginModelRef('acp-generic', 'default'),
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('acp-generic', 'default', 'Custom ACP', acpGroup),
        ],
      );
      expect(find.text('自定义 ACP'), findsOneWidget);

      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      // Closed pill + left rail use the Chinese label; no duplicate pane title.
      expect(find.text('自定义 ACP'), findsNWidgets(2));
    },
  );

  testWidgets(
    'dual-pane keeps fixed height and rail row positions when switching rails',
    (tester) async {
      const agyGroup = KernelOptionGroup('plugin:antigravity', 'Antigravity');
      final manager =
          _FakePluginManager([
              _pluginRecord('antigravity', 'Antigravity'),
              _pluginRecord('codex', 'Codex'),
            ])
            ..loaded.add('antigravity')
            ..loading.add('codex');
      KernelPluginManager.current = manager;

      await _pumpPicker(
        tester,
        selected: pluginModelRef('antigravity', 'm1'),
        options: [
          for (var i = 0; i < 20; i++) _builtin('b$i', 'Builtin $i'),
          for (var i = 0; i < 10; i++)
            _pluginOpt('antigravity', 'm$i', 'Agy $i', agyGroup),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );

      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      final initialCard = _menuCardRect(tester);
      final builtinPos = tester.getCenter(find.text('Claude Code'));
      final agyPos = tester.getCenter(find.text('Antigravity').first);

      // Click Claude Code (much taller option list) -> switches without shifting
      // the card top edge or rail row positions.
      await tester.tap(find.text('Claude Code'));
      await tester.pump();
      expect(find.text('Manage Models…'), findsOneWidget);
      expect(_menuCardRect(tester).top, initialCard.top);
      expect(_menuCardRect(tester).height, initialCard.height);
      expect(tester.getCenter(find.text('Claude Code')), builtinPos);
      expect(tester.getCenter(find.text('Antigravity').first), agyPos);

      // Switch to Codex (single default option + loading notice) -> same rect.
      await tester.tap(find.text('Codex'));
      await tester.pump();
      expect(find.text('Default'), findsOneWidget);
      expect(_menuCardRect(tester).top, initialCard.top);
      expect(_menuCardRect(tester).height, initialCard.height);
      expect(tester.getCenter(find.text('Claude Code')), builtinPos);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'primary rail uses Claude Code mark; single plugin stays single-pane; two plugins omit empty primary rail',
    (tester) async {
      // Primary kernel + 1 plugin -> dual-pane labeled Claude Code with claude logo.
      final singleManager = _FakePluginManager([
        _pluginRecord('codex', 'Codex'),
      ]);
      KernelPluginManager.current = singleManager;
      await _pumpPicker(
        tester,
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Built-in'), findsNothing);
      expect(find.byType(BaoCodeLogo), findsNothing);
      // Claude Code's mark is the colored asset, not a tinted brand logo.
      expect(find.byType(ClaudeColorLogo), findsOneWidget);
      expect(
        tester.widgetList<BrandLogo>(find.byType(BrandLogo)).map((b) => b.name),
        isNot(contains('claude')),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // Only 1 plugin (no primary kernel models) -> single-pane models only.
      await _pumpPicker(
        tester,
        selected: pluginModelRef('codex', 'default'),
        options: [_pluginOpt('codex', 'default', 'Codex', _codexGroup)],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(_menuCardRect(tester).width, 340);
      expect(find.text('Claude Code'), findsNothing);
      expect(find.text('Manage Plugins…'), findsNothing);
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Configure plugin…'), findsOneWidget);
      expect(singleManager.refreshCalls, [
        (pluginId: 'codex', cwd: '/tmp/project'),
      ]);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // 2 plugins with no primary kernel models -> dual-pane without empty Claude Code rail.
      final twoManager = _FakePluginManager([
        _pluginRecord('codex', 'Codex'),
        _pluginRecord('amp', 'Amp'),
      ])..loaded.addAll(['codex', 'amp']);
      KernelPluginManager.current = twoManager;
      await _pumpPicker(
        tester,
        selected: pluginModelRef('amp', 'a1'),
        options: [
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
          _pluginOpt('amp', 'a1', 'Amp One', _ampGroup),
        ],
      );
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(_menuCardRect(tester).width, 180 + 1 + 340);
      expect(find.text('Claude Code'), findsNothing);
      expect(find.text('Codex'), findsOneWidget);
      // Closed pill and right-pane row both display "Amp One".
      expect(find.text('Amp One'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dual-pane pins full-width search across top, omits right-pane title, and searches all kernels',
    (tester) async {
      final manager = _FakePluginManager([
        _pluginRecord('codex', 'Codex'),
        _pluginRecord('amp', 'Amp'),
      ])..loaded.addAll(['codex', 'amp']);
      KernelPluginManager.current = manager;
      final harness = await _pumpPicker(
        tester,
        selected: pluginModelRef('amp', 'a1'),
        options: [
          _builtin('opus', 'Opus'),
          _pluginOpt('codex', 'default', 'Codex', _codexGroup),
          _pluginOpt('amp', 'a1', 'Amp One', _ampGroup),
        ],
      );

      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      // Search line is always present at the top spanning both panes.
      final card = _menuCardRect(tester);
      final searchRect = tester.getRect(find.byType(EditableText));
      final railTop = tester.getTopLeft(find.text('Claude Code')).dy;
      final optionTop = tester.getTopLeft(find.text('Amp One').last).dy;
      expect(searchRect.width, greaterThan(340));
      expect(searchRect.bottom, lessThan(railTop));
      expect(searchRect.bottom, lessThan(optionTop));
      expect(searchRect.top - card.top, lessThan(20));

      // No duplicate plugin title in the right pane (only the left rail row).
      expect(find.text('Amp'), findsOneWidget);

      // Typing while viewing Amp finds and selects a model from Claude Code.
      await tester.enterText(find.byType(EditableText), 'opus');
      await tester.pump();
      expect(find.text('Opus'), findsOneWidget);
      // Only the closed pill still shows "Amp One"; the menu row is filtered out.
      expect(find.text('Amp One'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Amp One')).dy,
        greaterThan(card.bottom),
      );

      // Clearing search returns to the viewed Amp rail (pill + menu row).
      await tester.enterText(find.byType(EditableText), '');
      await tester.pump();
      expect(find.text('Amp One'), findsNWidgets(2));
      expect(find.text('Opus'), findsNothing);

      // Submitting a cross-kernel match picks it and closes the menu.
      await tester.enterText(find.byType(EditableText), 'opus');
      await tester.pump();
      await tester.tap(find.text('Opus'));
      await tester.pumpAndSettle();
      expect(harness.kernel.selectedHistory, ['opus']);
    },
  );

  testWidgets(
    'dragging rail rows reorders them, persists order, and keeps clicks working',
    (tester) async {
      final stored = ValueNotifier<List<String>>(const [
        '_builtin',
        'hidden-plugin',
        'codex',
        'amp',
      ]);
      final prevCurrent = ModelPickerRailOrderSetting.current;
      final prevChanges = ModelPickerRailOrderSetting.changes;
      final prevWrite = ModelPickerRailOrderSetting.write;
      ModelPickerRailOrderSetting.current = () => stored.value;
      ModelPickerRailOrderSetting.changes = stored;
      ModelPickerRailOrderSetting.write = (order) => stored.value = order;
      addTearDown(() {
        ModelPickerRailOrderSetting.current = prevCurrent;
        ModelPickerRailOrderSetting.changes = prevChanges;
        ModelPickerRailOrderSetting.write = prevWrite;
        stored.dispose();
      });

      final manager = _FakePluginManager([
        _pluginRecord('codex', 'Codex'),
        _pluginRecord('amp', 'Amp'),
      ])..loaded.addAll(['codex', 'amp']);
      KernelPluginManager.current = manager;
      final options = [
        _builtin('opus', 'Opus'),
        _pluginOpt('codex', 'default', 'Codex', _codexGroup),
        _pluginOpt('amp', 'a1', 'Amp One', _ampGroup),
      ];
      await _pumpPicker(tester, options: options);
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();

      List<String> railOrder() {
        final labels = ['Claude Code', 'Codex', 'Amp'];
        labels.sort(
          (a, b) => tester
              .getTopLeft(find.text(a))
              .dy
              .compareTo(tester.getTopLeft(find.text(b)).dy),
        );
        return labels;
      }

      expect(railOrder(), ['Claude Code', 'Codex', 'Amp']);

      // A tiny 2px trackpad wobble during a mouse click still switches rails.
      final mouse = await tester.startGesture(
        tester.getCenter(find.text('Codex')),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(1, 2));
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('Default'), findsOneWidget);
      expect(railOrder(), ['Claude Code', 'Codex', 'Amp']);

      // Dragging Amp above Claude Code moves it to the top, leaves the menu
      // open on the currently viewed rail, and preserves hidden-plugin's slot.
      final ampStart = tester.getCenter(find.text('Amp'));
      final codexCenter = tester.getCenter(find.text('Codex'));
      final topTarget = tester.getTopLeft(find.text('Claude Code'));
      final drag = await tester.startGesture(
        ampStart,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset(ampStart.dx, ampStart.dy - 10));
      await tester.pump();
      await drag.moveTo(Offset(ampStart.dx, codexCenter.dy));
      await tester.pump(const Duration(milliseconds: 250));
      await drag.moveTo(Offset(ampStart.dx, topTarget.dy - 10));
      await tester.pump(const Duration(milliseconds: 250));
      await drag.up();
      await tester.pumpAndSettle();

      expect(railOrder(), ['Amp', 'Claude Code', 'Codex']);
      expect(stored.value, ['amp', 'hidden-plugin', '_builtin', 'codex']);
      expect(find.text('Default'), findsOneWidget);

      // Dragging Claude Code downward in a single jump past Codex (and into
      // the empty rail space below) still moves it cleanly to the end.
      final claudeStart = tester.getCenter(find.text('Claude Code'));
      final dragDown = await tester.startGesture(
        claudeStart,
        kind: PointerDeviceKind.mouse,
      );
      await dragDown.moveTo(Offset(claudeStart.dx, claudeStart.dy + 10));
      await tester.pump();
      await dragDown.moveTo(
        Offset(claudeStart.dx, _menuCardRect(tester).bottom - 20),
      );
      await tester.pump();
      await dragDown.up();
      await tester.pumpAndSettle();

      expect(railOrder(), ['Amp', 'Codex', 'Claude Code']);
      expect(stored.value, ['amp', 'hidden-plugin', 'codex', '_builtin']);

      // Reopening reflects the persisted order, and cross-rail search follows it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SessionModelPicker));
      await tester.pumpAndSettle();
      expect(railOrder(), ['Amp', 'Codex', 'Claude Code']);

      await tester.enterText(find.byType(EditableText), 'o');
      await tester.pump();
      expect(
        tester.getTopLeft(find.text('Amp One').last).dy,
        lessThan(tester.getTopLeft(find.text('Opus').last).dy),
      );
      expect(
        tester.getTopLeft(find.text('Opus').last).dy,
        lessThan(_menuCardRect(tester).bottom),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  test('ModelPickerRailOrderSetting.parse and merge handle duplicates', () {
    expect(
      ModelPickerRailOrderSetting.parse(['amp', '', 42, '_builtin', 'amp']),
      ['amp', '_builtin'],
    );
    expect(
      ModelPickerRailOrderSetting.merge(
        ['_builtin', '_builtin', 'hidden', 'codex'],
        ['codex', 'new-one', '_builtin'],
      ),
      ['codex', 'hidden', 'new-one', '_builtin'],
    );
  });

  testWidgets('switching session closes open SessionModelPicker menu (#1652)', (
    tester,
  ) async {
    ChatSession makeSession(List<KernelOption> options) {
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => _FakeKernel(descriptor, options),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/tmp/project'),
        historyCount: 0,
      );
      addTearDown(session.dispose);
      return session;
    }

    final sessionA = makeSession([
      _builtin('default', 'Alpha Model'),
      _builtin('opus', 'Alpha Opus'),
    ]);
    final sessionB = makeSession([
      _builtin('default', 'Beta Model'),
      _builtin('sonnet', 'Beta Sonnet'),
    ]);
    final pickerKey = GlobalKey<ComposerPickerState>();
    final focus = FocusNode();
    addTearDown(focus.dispose);

    Future<void> pumpSession(ChatSession session) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: SessionModelPicker(
              session: session,
              pickerKey: pickerKey,
              focusNode: focus,
            ),
          ),
        ),
      ),
    );

    await pumpSession(sessionA);
    await tester.tap(find.byType(SessionModelPicker));
    await tester.pumpAndSettle();
    expect(find.text('Alpha Opus'), findsOneWidget);
    expect(FloatingRegistry.isPopoverOpen, isTrue);

    await pumpSession(sessionB);
    await tester.pump();
    expect(find.text('Alpha Opus'), findsNothing);
    expect(find.text('Beta Sonnet'), findsNothing);
    expect(FloatingRegistry.isPopoverOpen, isFalse);
  });

  testWidgets('plugin rail enables alwaysShowGroups when a plugin reports '
      'an upstream sub-group and keeps plain plugin groups unchanged', (
    tester,
  ) async {
    final previous = KernelPluginManager.current;
    final manager = _FakePluginManager([_pluginRecord('demo', 'Demo')]);
    KernelPluginManager.current = manager;
    addTearDown(() {
      KernelPluginManager.current = previous;
      manager.dispose();
    });

    // Single upstream sub-group -> alwaysShowGroups is true & label shows.
    await _pumpPicker(
      tester,
      options: [
        _builtin('default', 'Default'),
        _pluginOpt(
          'demo',
          'm1',
          'Model One',
          KernelOptionGroup(
            pluginGroupId('demo', 'upstream-a'),
            'Upstream A',
            warning: 'Key expiring',
          ),
        ),
      ],
    );
    await tester.tap(find.byType(SessionModelPicker));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Demo'));
    await tester.pumpAndSettle();
    expect(find.text('Upstream A'), findsOneWidget);
    expect(find.text('Model One'), findsOneWidget);
    expect(
      tester
          .widget<ComposerPicker>(find.byType(ComposerPicker))
          .alwaysShowGroups,
      isTrue,
    );

    // Plain plugin group without sub-group -> alwaysShowGroups stays false.
    await _pumpPicker(
      tester,
      options: [
        _builtin('default', 'Default'),
        _pluginOpt(
          'demo',
          'm1',
          'Model One',
          KernelOptionGroup(pluginGroupId('demo'), 'Demo'),
        ),
      ],
    );
    await tester.tap(find.byType(SessionModelPicker));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Demo'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ComposerPicker>(find.byType(ComposerPicker))
          .alwaysShowGroups,
      isFalse,
    );
  });
}
