// Offscreen real-font screenshots for plugin quota in the context usage panel
// and the dynamic PluginStatusPanel inside AgentPluginsPane.
// Written to $PLUGIN_QUOTA_SHOTS when set; skipped otherwise.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/panels/context_usage_panel.dart';
import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelCapability;
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/plugin_quota_windows.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

final _out = Platform.environment['PLUGIN_QUOTA_SHOTS'];

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    const monoPath = '/System/Library/Fonts/SFNSMono.ttf';
    const materialIconsPath =
        '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    for (final (family, path) in [
      ('Roboto', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      ('.SF UI Text', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      (Codicons.fontFamily, 'assets/codicons/codicon.ttf'),
      ('MaterialIcons', materialIconsPath),
      (AppFonts.mono, monoPath),
      ('Monaco', '/System/Library/Fonts/Monaco.ttf'),
    ]) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
    }
  });
}

PluginQuotaSnapshot _sampleQuota() {
  final now = DateTime.now();
  return PluginQuotaSnapshot(
    account: 'le***un@gmail.com',
    updatedAt: now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch,
    groups: [
      PluginQuotaGroup(
        name: const LocalizedText.plain('Gemini Models'),
        description: const LocalizedText.plain(
          'Models within this group: Gemini 4 Neon, Gemini 3.8 Flash',
        ),
        buckets: [
          PluginQuotaBucket(
            id: 'gemini-5h',
            window: '5h',
            name: const LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
            remainingFraction: 0.85,
            resetTime: now
                .add(const Duration(hours: 4, minutes: 55))
                .toUtc()
                .toIso8601String(),
          ),
          PluginQuotaBucket(
            id: 'gemini-weekly',
            window: 'weekly',
            name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
            remainingFraction: 0.64,
            resetTime: now
                .add(const Duration(days: 3, hours: 7))
                .toUtc()
                .toIso8601String(),
          ),
        ],
      ),
      PluginQuotaGroup(
        name: const LocalizedText.plain('Claude and GPT models'),
        buckets: [
          PluginQuotaBucket(
            id: '3p-5h',
            window: '5h',
            name: const LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
            remainingFraction: 0.99,
            resetTime: now
                .add(const Duration(hours: 4, minutes: 53))
                .toUtc()
                .toIso8601String(),
          ),
        ],
      ),
    ],
  );
}

class _ShotManager extends KernelPluginManager {
  _ShotManager(this._panel, this._quota, {this._accounts});

  final PluginStatusPanel _panel;
  final PluginQuotaSnapshot _quota;
  final PluginAccountsSnapshot? _accounts;
  final _quotaNotifier = ChangeNotifier();

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) => _panel;

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) => _quota;

  @override
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) => _accounts;

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async => _panel;

  @override
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) async => _accounts;

  @override
  List<InstalledPluginRecord> get installed => [
    InstalledPluginRecord(
      id: 'sample',
      name: '@baocode/kernel-sample',
      version: '1.0.0',
      source: 'bundled:sample',
      enabled: true,
      installedAt: DateTime(2026),
      manifest: KernelPluginManifest(
        id: 'sample',
        name: '@baocode/kernel-sample',
        version: '1.0.0',
        label: _accounts != null ? 'Antigravity' : 'Sample Agent',
        description: 'Official ACP coding agent',
        entry: 'src/index.ts',
        capabilities: {
          KernelCapability.statusPanel,
          KernelCapability.quota,
          if (_accounts != null) KernelCapability.accounts,
        },
        accounts: _accounts == null
            ? null
            : const PluginAccountsManifest(
                strategies: [
                  'manual',
                  'fill-first',
                  'round-robin',
                  'most-remaining',
                ],
                defaultStrategy: 'fill-first',
              ),
      ),
    ),
  ];

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => BunRuntime.instance;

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
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}

Future<void> _shootApp(
  WidgetTester tester,
  Widget child,
  String name,
  Size size,
) async {
  tester.view.physicalSize = Size(size.width * 2, size.height * 2);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);

  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: ColoredBox(
          color: themeColors['editor.background'],
          child: Material(color: Colors.transparent, child: child),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }

  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2.0));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image!.dispose();
  final dir = Directory(_out!)..createSync(recursive: true);
  File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  testWidgets('context usage panel with plugin quota', (tester) async {
    await _loadFonts(tester);
    final quota = _sampleQuota();
    const usage = ContextUsage(
      window: 1000000,
      used: 86100,
      segments: [
        ContextSegment('System prompt', 42200),
        ContextSegment('Messages', 39000),
      ],
    );
    await _shootApp(
      tester,
      Padding(
        padding: const EdgeInsets.all(20),
        child: Align(
          alignment: Alignment.topCenter,
          child: ContextUsagePanel(
            usage: usage,
            stats: UsageStats(limits: pluginQuotaToLimits(quota, locale: 'zh')),
            onRefreshUsage: () {},
            onClose: () {},
          ),
        ),
      ),
      'context_usage_panel_plugin',
      const Size(780, 290),
    );
  }, skip: _out == null);

  testWidgets('agent plugins pane dynamic status panel quota', (tester) async {
    await _loadFonts(tester);
    final quota = _sampleQuota();
    final panel = PluginStatusPanel(
      setupStage: PluginSetupStage.ready,
      account: quota.account,
      cards: [
        PluginStatusCard(
          id: 'quota',
          title: const LocalizedText({'en': 'Plan usage', 'zh': '套餐用量'}),
          badge: const PluginStatusBadge(
            label: LocalizedText({'en': 'Active', 'zh': '已启用'}),
            tone: PluginBadgeTone.success,
          ),
          quotaGroups: quota.groups,
          actions: const [
            PluginActionSpec(
              id: 'refreshQuota',
              label: LocalizedText({'en': 'Refresh quota', 'zh': '刷新用量'}),
              icon: 'refresh',
            ),
          ],
        ),
      ],
    );
    await _shootApp(
      tester,
      AgentPluginsPane(
        manager: _ShotManager(panel, quota),
        selectedPluginId: 'sample',
      ),
      'plugin_status_panel_quota',
      const Size(1040, 620),
    );
  }, skip: _out == null);

  testWidgets('agent plugins pane antigravity accounts compact quota', (
    tester,
  ) async {
    await _loadFonts(tester);
    final now = DateTime.now();
    final accounts = PluginAccountsSnapshot(
      activeAccountId: 'a1',
      balanceStrategy: 'fill-first',
      balanceOptions: const PluginAccountsManifest(
        strategies: ['manual', 'fill-first', 'round-robin', 'most-remaining'],
        defaultStrategy: 'fill-first',
      ).resolvedBalanceOptions,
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
                  id: 'g-weekly',
                  window: 'weekly',
                  name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
                  remainingFraction: 0.44,
                  resetTime: now
                      .add(const Duration(days: 2, hours: 1))
                      .toUtc()
                      .toIso8601String(),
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
                  id: 'c-weekly',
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
    const panel = PluginStatusPanel(
      setupStage: PluginSetupStage.ready,
      cards: [],
    );
    await _shootApp(
      tester,
      AgentPluginsPane(
        manager: _ShotManager(panel, _sampleQuota(), accounts: accounts),
        selectedPluginId: 'sample',
      ),
      'plugin_accounts_antigravity_compact',
      const Size(960, 560),
    );
  }, skip: _out == null);
}
