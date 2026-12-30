import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/plugin_account_picker.dart';
import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart' show IdeActionButton;
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/settings/pages/settings_dropdown.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/usage/ui/usage_plugin_accounts_section.dart';
import 'package:flutter/material.dart';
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
  }) => Future.error(StateError('unused'));
  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      Future.error(StateError('unused'));
}

typedef _AccountActionCall = ({
  String pluginId,
  String action,
  String? accountId,
  bool? enabled,
  String? label,
  List<String>? order,
  String? strategy,
});

class _FakeMultiAccountPluginManager extends KernelPluginManager {
  _FakeMultiAccountPluginManager({
    required List<InstalledPluginRecord> installed,
    Map<String, PluginAccountsSnapshot> accounts = const {},
    Map<String, PluginStatusPanel> statuses = const {},
  }) : _installed = List.of(installed),
       _accounts = Map.of(accounts),
       _statuses = Map.of(statuses);

  @override
  final BunRuntime bun = _FakeBunRuntime();

  final List<InstalledPluginRecord> _installed;
  final Map<String, PluginAccountsSnapshot> _accounts;
  final Map<String, PluginStatusPanel> _statuses;
  final _quotaNotifier = ChangeNotifier();

  final List<_AccountActionCall> accountActionCalls = [];
  final List<String> refreshAccountsCalls = [];

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);
  @override
  List<CatalogEntry> get catalog => const [];
  @override
  Map<String, PluginCliProbe> get cliProbes => const {};
  @override
  bool get initialized => true;
  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) => _statuses[id];

  @override
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) =>
      _accounts[id];

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async => _statuses[id];

  @override
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    refreshAccountsCalls.add(id);
    return _accounts[id];
  }

  void _emitChanges() {
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    _quotaNotifier.notifyListeners();
    notifyListeners();
  }

  @override
  Future<PluginAccountActionResult> runPluginAccountAction(
    String id, {
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    accountActionCalls.add((
      pluginId: id,
      action: action,
      accountId: accountId,
      enabled: enabled,
      label: label,
      order: order,
      strategy: strategy,
    ));

    final cur = _accounts[id];
    if (cur != null) {
      if (action == 'activate' && accountId != null) {
        _accounts[id] = PluginAccountsSnapshot(
          accounts: [
            for (final a in cur.accounts)
              PluginAccountInfo(
                id: a.id,
                label: a.label,
                email: a.email,
                plan: a.plan,
                enabled: a.enabled,
                active: a.id == accountId,
                quotaGroups: a.quotaGroups,
                quotaUpdatedAt: a.quotaUpdatedAt,
                limitedUntil: a.limitedUntil,
                error: a.error,
                status: a.status,
              ),
          ],
          activeAccountId: accountId,
          balanceStrategy: cur.balanceStrategy,
          balanceOptions: cur.balanceOptions,
          canToggle: cur.canToggle,
          canActivate: cur.canActivate,
          canRename: cur.canRename,
          canReorder: cur.canReorder,
        );
        _emitChanges();
      } else if (action == 'setEnabled' &&
          accountId != null &&
          enabled != null) {
        _accounts[id] = PluginAccountsSnapshot(
          accounts: [
            for (final a in cur.accounts)
              PluginAccountInfo(
                id: a.id,
                label: a.label,
                email: a.email,
                plan: a.plan,
                enabled: a.id == accountId ? enabled : a.enabled,
                active: a.active,
                quotaGroups: a.quotaGroups,
                quotaUpdatedAt: a.quotaUpdatedAt,
                limitedUntil: a.limitedUntil,
                error: a.error,
                status: a.status,
              ),
          ],
          activeAccountId: cur.activeAccountId,
          balanceStrategy: cur.balanceStrategy,
          balanceOptions: cur.balanceOptions,
          canToggle: cur.canToggle,
          canActivate: cur.canActivate,
          canRename: cur.canRename,
          canReorder: cur.canReorder,
        );
        _emitChanges();
      } else if (action == 'setBalance' && strategy != null) {
        _accounts[id] = PluginAccountsSnapshot(
          accounts: cur.accounts,
          activeAccountId: cur.activeAccountId,
          balanceStrategy: strategy,
          balanceOptions: cur.balanceOptions,
          canToggle: cur.canToggle,
          canActivate: cur.canActivate,
          canRename: cur.canRename,
          canReorder: cur.canReorder,
        );
        _emitChanges();
      } else if (action == 'rename' && accountId != null && label != null) {
        _accounts[id] = PluginAccountsSnapshot(
          accounts: [
            for (final a in cur.accounts)
              PluginAccountInfo(
                id: a.id,
                label: a.id == accountId ? label : a.label,
                email: a.email,
                plan: a.plan,
                enabled: a.enabled,
                active: a.active,
                quotaGroups: a.quotaGroups,
                quotaUpdatedAt: a.quotaUpdatedAt,
                limitedUntil: a.limitedUntil,
                error: a.error,
                status: a.status,
              ),
          ],
          activeAccountId: cur.activeAccountId,
          balanceStrategy: cur.balanceStrategy,
          balanceOptions: cur.balanceOptions,
          canToggle: cur.canToggle,
          canActivate: cur.canActivate,
          canRename: cur.canRename,
          canReorder: cur.canReorder,
        );
        _emitChanges();
      } else if (action == 'remove' && accountId != null) {
        final remaining = [
          for (final a in cur.accounts)
            if (a.id != accountId) a,
        ];
        _accounts[id] = PluginAccountsSnapshot(
          accounts: remaining,
          activeAccountId: remaining.firstOrNull?.id,
          balanceStrategy: cur.balanceStrategy,
          balanceOptions: cur.balanceOptions,
          canToggle: cur.canToggle,
          canActivate: cur.canActivate,
          canRename: cur.canRename,
          canReorder: cur.canReorder,
        );
        _emitChanges();
      }
    }
    return PluginAccountActionResult(ok: true, accounts: _accounts[id]);
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => Future.error(UnimplementedError());
  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => Future.error(UnimplementedError());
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
  Future<void> probeClis() async {}
  @override
  Future<String> readLogs(String id) async => '';
  @override
  String? installDirOf(String id) => null;
  @override
  Future<void> disposeAll() async {}
}

class _FakeModelKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel {
  _FakeModelKernel(
    this.descriptor,
    List<KernelOption> options,
    String selected,
  ) {
    model = LocalChoice(options, selected: selected);
  }

  @override
  final KernelDescriptor descriptor;
  @override
  late final LocalChoice model;
  @override
  KernelHealth get health => KernelHealth.ready;
  @override
  String? get sessionId => null;
  @override
  Future<void> get stopped => Future.value();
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

InstalledPluginRecord _multiRecord(
  String id,
  String label, {
  List<PluginAccountBalanceOption> customStrategies = const [],
}) => InstalledPluginRecord(
  id: id,
  name: '@baocode/kernel-$id',
  version: '0.2.0',
  source: 'bundled:$id',
  enabled: true,
  installedAt: DateTime.utc(2026, 1, 1),
  manifest: KernelPluginManifest(
    apiVersion: 2,
    id: id,
    name: '@baocode/kernel-$id',
    version: '0.2.0',
    label: label,
    description: '$label agent',
    entry: 'src/index.ts',
    capabilities: const {
      KernelCapability.model,
      KernelCapability.quota,
      KernelCapability.accounts,
      KernelCapability.statusPanel,
    },
    accounts: PluginAccountsManifest(
      strategies: const [
        'manual',
        'fill-first',
        'round-robin',
        'most-remaining',
      ],
      customStrategies: customStrategies,
      defaultStrategy: 'manual',
      canToggle: true,
      canActivate: true,
      canRename: true,
      canReorder: true,
    ),
  ),
);

PluginAccountsSnapshot _antigravitySnapshot({
  DateTime? resetAt,
  List<PluginAccountBalanceOption> customStrategies = const [],
}) {
  final resetIso =
      (resetAt ?? DateTime.now().toUtc().add(const Duration(hours: 2)))
          .toIso8601String();
  final manifest = PluginAccountsManifest(
    strategies: const ['manual', 'fill-first', 'round-robin', 'most-remaining'],
    customStrategies: customStrategies,
  );
  return PluginAccountsSnapshot(
    activeAccountId: 'a1',
    balanceStrategy: 'manual',
    balanceOptions: manifest.resolvedBalanceOptions,
    canToggle: true,
    canActivate: true,
    canRename: true,
    canReorder: true,
    accounts: [
      PluginAccountInfo(
        id: 'a1',
        label: 'Antigravity大王',
        email: 'ki***ng@gmail.com',
        plan: 'Ultra',
        enabled: true,
        active: true,
        quotaGroups: [
          PluginQuotaGroup(
            name: const LocalizedText.plain('Gemini'),
            buckets: [
              PluginQuotaBucket(
                id: 'g5',
                window: '5h',
                name: const LocalizedText.plain('5h'),
                remainingFraction: 0.86,
                resetTime: resetIso,
              ),
            ],
          ),
        ],
      ),
      PluginAccountInfo(
        id: 'a2',
        label: 'Antigravity小王',
        email: 'mi***or@gmail.com',
        plan: 'Pro',
        enabled: true,
        active: false,
        quotaGroups: [
          PluginQuotaGroup(
            name: const LocalizedText.plain('Gemini'),
            buckets: [
              PluginQuotaBucket(
                id: 'g5',
                window: '5h',
                name: const LocalizedText.plain('5h'),
                remainingFraction: 1.0,
                resetTime: null,
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

void main() {
  setUp(() => KernelPluginManager.current = null);
  tearDown(() => KernelPluginManager.current = null);

  testWidgets(
    'Plugin detail multi-account UI renders accounts, hides duplicate cards, supports activate/toggle/custom balance/rename/delete',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const customOpt = PluginAccountBalanceOption(
        id: 'workspace-first',
        label: LocalizedText({'en': 'Workspace first', 'zh': '工作号优先'}),
        description: LocalizedText({
          'en': 'Prefer managed workspace accounts.',
          'zh': '优先使用团队 Workspace 账号。',
        }),
        custom: true,
      );
      final record = _multiRecord(
        'antigravity',
        'Antigravity',
        customStrategies: const [customOpt],
      );
      final manager = _FakeMultiAccountPluginManager(
        installed: [record],
        accounts: {
          'antigravity': _antigravitySnapshot(
            customStrategies: const [customOpt],
          ),
        },
        statuses: {
          'antigravity': const PluginStatusPanel(
            setupStage: PluginSetupStage.ready,
            cards: [
              PluginStatusCard(
                id: 'cli',
                title: LocalizedText.plain('Antigravity CLI'),
              ),
              // Must be hidden when multi-account section is active
              PluginStatusCard(
                id: 'account',
                title: LocalizedText.plain('DUPLICATE_ACCOUNT_CARD'),
              ),
              PluginStatusCard(
                id: 'quota',
                title: LocalizedText.plain('DUPLICATE_QUOTA_CARD'),
              ),
            ],
          ),
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AgentPluginsPane(
              manager: manager,
              selectedPluginId: 'antigravity',
              selectionToken: 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shows CLI card + multi-account rows, hides duplicate account/quota cards
      expect(find.text('Antigravity CLI'), findsOneWidget);
      expect(find.text('DUPLICATE_ACCOUNT_CARD'), findsNothing);
      expect(find.text('DUPLICATE_QUOTA_CARD'), findsNothing);
      expect(find.text('Antigravity大王'), findsOneWidget);
      expect(find.text('Antigravity小王'), findsOneWidget);

      // Click "使用" on inactive account a2 -> dispatches activate
      await tester.tap(
        find.byWidgetPredicate((w) => w is IdeButton && w.label == '使用'),
      );
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) => c.action == 'activate' && c.accountId == 'a2',
        ),
        isTrue,
      );

      // Toggle switch on first account -> dispatches setEnabled
      final accountSwitch = find.byWidgetPredicate(
        (w) => w is IdeSwitch && w.semanticLabel.contains('Antigravity大王'),
      );
      await tester.tap(accountSwitch);
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.action == 'setEnabled' &&
              c.accountId == 'a1' &&
              c.enabled == false,
        ),
        isTrue,
      );

      // Open balance strategy dropdown -> shows declarative + custom strategy
      await tester.tap(find.byType(SettingsDropdown));
      await tester.pumpAndSettle();
      expect(find.text('工作号优先'), findsOneWidget);
      await tester.tap(find.text('工作号优先'));
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) => c.action == 'setBalance' && c.strategy == 'workspace-first',
        ),
        isTrue,
      );

      // Click Add account button -> dispatches add
      await tester.tap(
        find.byWidgetPredicate((w) => w is IdeButton && w.label == '添加账号'),
      );
      await tester.pumpAndSettle();
      expect(manager.accountActionCalls.any((c) => c.action == 'add'), isTrue);

      // Rename via overflow menu on first account row
      final firstRow = find.byKey(
        const ValueKey('plugin-account:antigravity:a1'),
      );
      await tester.tap(
        find.descendant(
          of: firstRow,
          matching: find.byWidgetPredicate(
            (w) => w is IdeActionButton && w.icon == Codicons.ellipsis,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      final input = tester.widget<IdeInputBox>(find.byType(IdeInputBox));
      input.controller.text = '旗舰大王';
      await tester.tap(
        find.byWidgetPredicate((w) => w is IdeButton && w.label == '保存'),
      );
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.action == 'rename' && c.accountId == 'a1' && c.label == '旗舰大王',
        ),
        isTrue,
      );
      expect(find.text('旗舰大王'), findsOneWidget);

      // Delete second account via overflow menu + confirmation modal -> dispatches remove
      final secondRow = find.byKey(
        const ValueKey('plugin-account:antigravity:a2'),
      );
      await tester.tap(
        find.descendant(
          of: secondRow,
          matching: find.byWidgetPredicate(
            (w) => w is IdeActionButton && w.icon == Codicons.ellipsis,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate((w) => w is IdeButton && w.label == '删除'),
      );
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) => c.action == 'remove' && c.accountId == 'a2',
        ),
        isTrue,
      );
      expect(find.text('Antigravity小王'), findsNothing);
    },
  );

  testWidgets(
    'Chat bottom bar PluginAccountPicker switches active account and balance strategy',
    (tester) async {
      final agyRecord = _multiRecord('antigravity', 'Antigravity');
      final manager = _FakeMultiAccountPluginManager(
        installed: [agyRecord],
        accounts: {
          'antigravity': _antigravitySnapshot(
            customStrategies: const [
              PluginAccountBalanceOption(
                id: 'workspace-first',
                label: LocalizedText({'en': 'Workspace first', 'zh': '工作号优先'}),
              ),
            ],
          ),
        },
      );
      KernelPluginManager.current = manager;

      final modelOpt = KernelOption(
        pluginModelRef('antigravity', 'gemini-4-neon'),
        'Gemini 4 Neon',
        Icons.hub_outlined,
        '',
      );
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'antigravity',
        label: 'Antigravity',
        icon: Icons.hub_outlined,
        description: '',
        create: (_) => _FakeModelKernel(descriptor, [modelOpt], modelOpt.id),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/tmp/test'),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: PluginAccountPicker(session: session),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shows active account label on closed pill
      expect(find.text('Antigravity大王'), findsOneWidget);

      // Open picker -> shows both accounts with remaining % + balance options
      await tester.tap(find.text('Antigravity大王'));
      await tester.pumpAndSettle();
      expect(find.text('Antigravity小王'), findsOneWidget);
      expect(find.text('86%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      // Select 小王 -> activates a2
      await tester.tap(find.text('Antigravity小王'));
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.pluginId == 'antigravity' &&
              c.action == 'activate' &&
              c.accountId == 'a2',
        ),
        isTrue,
      );
      expect(find.text('Antigravity小王'), findsOneWidget);

      // Re-open picker and switch to custom balance strategy
      await tester.tap(find.text('Antigravity小王'));
      await tester.pumpAndSettle();
      expect(find.text('工作号优先'), findsOneWidget);
      await tester.tap(find.text('工作号优先'));
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.pluginId == 'antigravity' &&
              c.action == 'setBalance' &&
              c.strategy == 'workspace-first',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'UsagePluginAccountsSection aggregates pooled quotas across Antigravity and Codex accounts',
    (tester) async {
      final now = DateTime.now().toUtc();
      final agySnap = _antigravitySnapshot(
        resetAt: now.add(const Duration(hours: 2, minutes: 7)),
      );
      final pools = aggregatePluginQuotaPools(agySnap, locale: 'zh', now: now);
      expect(pools.length, equals(1));
      // (86% + 100%) / 2 = 93%
      expect(pools.first.remainingPercent, equals(93));
      expect(pools.first.slices.length, equals(2));

      final codexSnap = PluginAccountsSnapshot(
        activeAccountId: 'c1',
        balanceStrategy: 'round-robin',
        accounts: [
          PluginAccountInfo(
            id: 'c1',
            label: 'Codex主号',
            enabled: true,
            active: true,
            quotaGroups: [
              PluginQuotaGroup(
                name: const LocalizedText.plain('Codex'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c5',
                    window: '5h',
                    name: const LocalizedText.plain('5h'),
                    remainingFraction: 0.8,
                  ),
                ],
              ),
            ],
          ),
          PluginAccountInfo(
            id: 'c2',
            label: 'Codex备号',
            enabled: true,
            active: false,
            quotaGroups: [
              PluginQuotaGroup(
                name: const LocalizedText.plain('Codex'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c5',
                    window: '5h',
                    name: const LocalizedText.plain('5h'),
                    remainingFraction: 0.4,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

      final manager = _FakeMultiAccountPluginManager(
        installed: [
          _multiRecord('antigravity', 'Antigravity'),
          _multiRecord('codex', 'Codex'),
        ],
        accounts: {'antigravity': agySnap, 'codex': codexSnap},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UsagePluginAccountsSection(manager: manager),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Antigravity'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('93%'), findsOneWidget);
      expect(find.text('60%'), findsOneWidget);
      expect(find.text('Antigravity大王'), findsOneWidget);
      expect(find.text('Antigravity小王'), findsOneWidget);
      expect(find.text('Codex主号'), findsOneWidget);
      expect(find.text('Codex备号'), findsOneWidget);

      // Tapping inactive account row activates it
      await tester.tap(find.text('Codex备号'));
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.pluginId == 'codex' &&
              c.action == 'activate' &&
              c.accountId == 'c2',
        ),
        isTrue,
      );

      // Tapping Refresh refreshes quotas across both plugins
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is IdeActionButton && w.icon == Codicons.refresh,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls
            .where((c) => c.action == 'refreshQuota')
            .map((c) => c.pluginId),
        containsAll(['antigravity', 'codex']),
      );
    },
  );

  testWidgets(
    'UsagePluginAccountsSection renders single-account quotas as compact inline rows without duplicate chrome',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final resetIso = DateTime.now()
          .toUtc()
          .add(const Duration(days: 2, hours: 1))
          .toIso8601String();
      final record = _multiRecord('antigravity', 'Antigravity');
      final snapshot = PluginAccountsSnapshot(
        activeAccountId: 'a1',
        balanceStrategy: 'fill-first',
        balanceOptions: record.manifest.accounts!.resolvedBalanceOptions,
        accounts: [
          PluginAccountInfo(
            id: 'a1',
            label: 'ui***np@gmail.com',
            email: 'ui***np@gmail.com',
            enabled: true,
            active: true,
            quotaGroups: [
              PluginQuotaGroup(
                name: const LocalizedText.plain('Gemini Models'),
                buckets: [
                  const PluginQuotaBucket(
                    id: 'g-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                  PluginQuotaBucket(
                    id: 'g-week',
                    window: 'weekly',
                    name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 0.95,
                    resetTime: resetIso,
                  ),
                ],
              ),
              const PluginQuotaGroup(
                name: LocalizedText.plain('Claude and GPT models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                  PluginQuotaBucket(
                    id: 'c-week',
                    window: 'weekly',
                    name: LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 1.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final manager = _FakeMultiAccountPluginManager(
        installed: [record],
        accounts: {'antigravity': snapshot},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UsagePluginAccountsSection(manager: manager),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Account identity appears once in the header rather than repeated per bucket.
      expect(find.text('ui***np@gmail.com'), findsOneWidget);
      // Single-account mode omits redundant load-balance & count chrome.
      expect(find.text('1 个账号'), findsNothing);
      expect(find.text('优先用完第一个'), findsNothing);
      // Remaining percent and reset time are not duplicated.
      expect(find.text('95%'), findsOneWidget);
      expect(find.text('100%'), findsNWidgets(3));
      expect(find.textContaining('重置'), findsOneWidget);

      // Each quota group renders its windows inline on a single compact row.
      final geminiRect = tester.getRect(find.text('Gemini Models'));
      final claudeRect = tester.getRect(find.text('Claude and GPT models'));
      final weeklyPctRect = tester.getRect(find.text('95%'));
      expect(
        (geminiRect.center.dy - weeklyPctRect.center.dy).abs(),
        lessThan(4.0),
      );
      expect(claudeRect.top, greaterThan(geminiRect.bottom));

      // Ultra-compact overall card height matching UsageRankList rows.
      final cardRect = tester.getRect(find.byType(UsagePluginAccountsSection));
      expect(cardRect.height, lessThan(125.0));
    },
  );

  testWidgets(
    'UsagePluginAccountsSection shows each account once across multiple quota pools',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final record = _multiRecord('antigravity', 'Antigravity');
      final snapshot = PluginAccountsSnapshot(
        activeAccountId: 'a1',
        balanceStrategy: 'fill-first',
        balanceOptions: record.manifest.accounts!.resolvedBalanceOptions,
        accounts: [
          PluginAccountInfo(
            id: 'a1',
            label: 'acct-one@example.com',
            enabled: true,
            active: true,
            quotaGroups: [
              const PluginQuotaGroup(
                name: LocalizedText.plain('Gemini Models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'g-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 0.8,
                  ),
                  PluginQuotaBucket(
                    id: 'g-week',
                    window: 'weekly',
                    name: LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 0.9,
                  ),
                ],
              ),
              const PluginQuotaGroup(
                name: LocalizedText.plain('Claude and GPT models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                ],
              ),
            ],
          ),
          PluginAccountInfo(
            id: 'a2',
            label: 'acct-two@example.com',
            enabled: true,
            active: false,
            quotaGroups: [
              const PluginQuotaGroup(
                name: LocalizedText.plain('Gemini Models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'g-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                  PluginQuotaBucket(
                    id: 'g-week',
                    window: 'weekly',
                    name: LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 0.5,
                  ),
                ],
              ),
              const PluginQuotaGroup(
                name: LocalizedText.plain('Claude and GPT models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 0.6,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final manager = _FakeMultiAccountPluginManager(
        installed: [record],
        accounts: {'antigravity': snapshot},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: UsagePluginAccountsSection(manager: manager),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 个账号'), findsOneWidget);
      expect(find.text('acct-one@example.com'), findsOneWidget);
      expect(find.text('acct-two@example.com'), findsOneWidget);
      expect(find.text('90%'), findsOneWidget);
      expect(find.text('70%'), findsOneWidget);
      expect(find.text('80%'), findsOneWidget);

      // Account count aligns to the right side of the header (beside refresh), not centered.
      final cardRect = tester.getRect(find.byType(UsagePluginAccountsSection));
      final countRect = tester.getRect(find.text('2 个账号'));
      expect(cardRect.right - countRect.right, lessThan(64.0));

      await tester.tap(find.text('acct-two@example.com'));
      await tester.pumpAndSettle();
      expect(
        manager.accountActionCalls.any(
          (c) =>
              c.pluginId == 'antigravity' &&
              c.action == 'activate' &&
              c.accountId == 'a2',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Antigravity account row aligns full-width quota grid with header and footer in compact 2 columns',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final resetIso = DateTime.now()
          .toUtc()
          .add(const Duration(days: 2, hours: 1))
          .toIso8601String();
      final record = _multiRecord('antigravity', 'Antigravity');
      final snapshot = PluginAccountsSnapshot(
        activeAccountId: 'a1',
        balanceStrategy: 'fill-first',
        balanceOptions: record.manifest.accounts!.resolvedBalanceOptions,
        canToggle: true,
        canActivate: true,
        canRename: true,
        canReorder: true,
        accounts: [
          PluginAccountInfo(
            id: 'a1',
            label: 'ui***np@gmail.com',
            email: 'ui***np@gmail.com',
            enabled: true,
            active: true,
            quotaGroups: [
              PluginQuotaGroup(
                name: const LocalizedText.plain('Gemini Models'),
                buckets: [
                  const PluginQuotaBucket(
                    id: 'g-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                  PluginQuotaBucket(
                    id: 'g-week',
                    window: 'weekly',
                    name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 0.44,
                    resetTime: resetIso,
                  ),
                ],
              ),
              const PluginQuotaGroup(
                name: LocalizedText.plain('Claude and GPT models'),
                buckets: [
                  PluginQuotaBucket(
                    id: 'c-5h',
                    window: '5h',
                    name: LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
                    remainingFraction: 1.0,
                  ),
                  PluginQuotaBucket(
                    id: 'c-week',
                    window: 'weekly',
                    name: LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                    remainingFraction: 1.0,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final manager = _FakeMultiAccountPluginManager(
        installed: [record],
        accounts: {'antigravity': snapshot},
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AgentPluginsPane(
              manager: manager,
              selectedPluginId: 'antigravity',
              selectionToken: 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final accountRowFinder = find.byKey(
        const ValueKey('plugin-account:antigravity:a1'),
      );
      final accountRowRect = tester.getRect(accountRowFinder);
      final labelRect = tester.getRect(find.text('ui***np@gmail.com'));
      final geminiRect = tester.getRect(find.text('Gemini Models'));
      final claudeRect = tester.getRect(find.text('Claude and GPT models'));
      final addButtonRect = tester.getRect(
        find.byWidgetPredicate((w) => w is IdeButton && w.label == '添加账号'),
      );
      final moreButtonRect = tester.getRect(
        find.descendant(
          of: accountRowFinder,
          matching: find.byWidgetPredicate(
            (w) => w is IdeActionButton && w.icon == Codicons.ellipsis,
          ),
        ),
      );

      // Two quota groups render side-by-side on the same top baseline.
      expect(
        (geminiRect.top - claudeRect.top).abs(),
        lessThan(1.0),
        reason: 'Two quota groups should sit side-by-side on desktop width',
      );
      expect(claudeRect.left, greaterThan(geminiRect.right));

      // Left edge aligns with the account label.
      expect((geminiRect.left - labelRect.left).abs(), lessThan(1.0));

      // Rightmost quota text aligns with the card's right content edge
      // (matching the overflow button and the Add Account button below),
      // rather than stopping short beside the header action buttons.
      final quotaDetailRects = tester
          .widgetList<Text>(
            find.descendant(
              of: accountRowFinder,
              matching: find.textContaining('已用'),
            ),
          )
          .length;
      expect(quotaDetailRects, equals(4));
      final maxQuotaRight = find
          .descendant(of: accountRowFinder, matching: find.textContaining('已用'))
          .evaluate()
          .map((e) => tester.getRect(find.byElementPredicate((el) => el == e)))
          .map((r) => r.right)
          .reduce((a, b) => a > b ? a : b);
      expect((maxQuotaRight - addButtonRect.right).abs(), lessThan(1.0));
      expect((maxQuotaRight - moreButtonRect.right).abs(), lessThan(1.0));

      // Compact height: 4 quota buckets + header fits well under 140px.
      expect(accountRowRect.height, lessThan(140.0));
    },
  );

  testWidgets(
    'UsagePluginAccountsSection preserves refresh spinning state across unmount and remount',
    (tester) async {
      final gate = Completer<PluginAccountActionResult>();
      final manager = _BlockingRefreshAccountsManager(
        installed: [_multiRecord('antigravity', 'Antigravity')],
        accounts: {'antigravity': _antigravitySnapshot()},
        onRefreshQuota: () => gate.future,
      );

      Widget buildUsage() => MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: UsagePluginAccountsSection(manager: manager)),
      );

      await tester.pumpWidget(buildUsage());
      await tester.pump();

      final refreshFinder = find.byWidgetPredicate(
        (w) => w is IdeActionButton && w.icon == Codicons.refresh,
      );
      await tester.tap(refreshFinder);
      await tester.pump();
      expect(tester.widget<IdeActionButton>(refreshFinder).spinning, isTrue);

      // Unmount and remount Settings → Usage while refresh is still running.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();
      await tester.pumpWidget(buildUsage());
      await tester.pump();

      final remountedBtn = tester.widget<IdeActionButton>(refreshFinder);
      expect(remountedBtn.spinning, isTrue);
      expect(remountedBtn.onPressed, isNull);

      gate.complete(const PluginAccountActionResult(ok: true));
      await tester.pumpAndSettle();
      expect(tester.widget<IdeActionButton>(refreshFinder).spinning, isFalse);
    },
  );
}

class _BlockingRefreshAccountsManager extends _FakeMultiAccountPluginManager {
  _BlockingRefreshAccountsManager({
    required super.installed,
    super.accounts,
    required this.onRefreshQuota,
  });

  final Future<PluginAccountActionResult> Function() onRefreshQuota;

  @override
  Future<PluginAccountActionResult> runPluginAccountAction(
    String id, {
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) {
    if (action == 'refreshQuota') return onRefreshQuota();
    return super.runPluginAccountAction(
      id,
      action: action,
      accountId: accountId,
      enabled: enabled,
      label: label,
      order: order,
      strategy: strategy,
      params: params,
      host: host,
      cancel: cancel,
    );
  }
}
