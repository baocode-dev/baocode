import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/agent_kernel.dart'
    show KernelCapability, KernelChoiceKind, KernelContext;
import 'package:baocode/kernel/kernel_types.dart' show KernelOption;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/antigravity/antigravity_api.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart' show themeColors;
import 'package:baocode/workspace/chat_quota_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Session extends ChatSession {
  _Session(this.model, {String? cwd})
    : super(kernelContext: KernelContext(cwd: cwd), historyCount: 0);

  String? model;

  @override
  String? selected(KernelChoiceKind kind) =>
      kind == KernelChoiceKind.model ? model : super.selected(kind);

  void select(String? value) {
    model = value;
    notifyListeners();
  }
}

class _Codex extends CodexService {
  final usages = <String, CodexUsage>{};
  final errors = <String, String>{};
  final limited = <String, DateTime>{};
  final refreshed = <bool>[];
  ProviderAccount? current;
  DateTime? back;
  Completer<void>? pendingRefresh;

  void changed() => notifyListeners();

  @override
  Future<void> refreshUsage(ModelProvider provider, {bool force = true}) async {
    refreshed.add(force);
    if (force && pendingRefresh != null) {
      await pendingRefresh!.future;
    }
  }

  @override
  ProviderAccount? accountFor(ModelProvider provider, {String? session}) =>
      current;

  @override
  DateTime? backAt(ModelProvider provider) => back;

  @override
  CodexUsage? usage(String providerId, String accountId) => usages[accountId];

  @override
  String? error(String providerId, String accountId) => errors[accountId];

  @override
  DateTime? limitedUntil(String providerId, String accountId) =>
      limited[accountId];

  /// Out of quota on a model alone, as Antigravity's accounts are.
  final limitedOn = <String, DateTime>{};

  @override
  DateTime? limitedUntilFor(
    String providerId,
    String accountId, {
    String? model,
  }) => limitedOn['$accountId/$model'] ?? limited[accountId];

  @override
  bool signedOut(String providerId, String accountId) => false;

  @override
  Future<CodexLogin> login(String providerId) => throw UnimplementedError();

  @override
  Future<void> removeAccount(String providerId, String accountId) =>
      throw UnimplementedError();
}

const _alice = ProviderAccount(
  id: 'a',
  email: 'alice@example.com',
  plan: 'team',
);
const _bob = ProviderAccount(id: 'b', email: 'bob@example.com');
const _provider = ModelProvider(
  id: 'codex',
  name: 'ChatGPT',
  protocol: ProviderProtocol.codex,
  accounts: [_alice, _bob],
);
const _gateway = ModelProvider(
  id: 'gw',
  name: 'Gateway',
  protocol: ProviderProtocol.openaiChat,
  baseUrl: 'https://gw.example.com/v1',
);

CodexUsage _usage(double short, double long, {DateTime? resets}) => CodexUsage(
  at: DateTime.now(),
  primary: CodexWindow(
    usedPercent: short,
    minutes: 300,
    resetsAt: resets ?? DateTime.now().add(const Duration(hours: 3)),
  ),
  secondary: CodexWindow(usedPercent: long, minutes: 10080),
);

Future<void> _pump(
  WidgetTester tester, {
  required _Session session,
  required ModelProviders providers,
  required _Codex codex,
  KernelPluginManager? plugins,
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomLeft,
          child: SizedBox(
            width: 720,
            child: ChatQuotaBar(
              session: session,
              providers: providers,
              codex: codex,
              plugins: plugins,
              branch: const Text('main'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Its timers stopped with it.
Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox());

void main() {
  late _Session session;
  late ModelProviders providers;
  late _Codex codex;

  setUp(() {
    session = _Session(modelRef('codex', 'gpt'));
    providers = ModelProviders.memory(providers: [_provider, _gateway]);
    codex = _Codex()
      ..current = _bob
      ..usages['a'] = _usage(10, 20)
      ..usages['b'] = _usage(20, 40);
  });

  testWidgets('one pill: the conversation\'s account, and how many can go', (
    tester,
  ) async {
    await _pump(tester, session: session, providers: providers, codex: codex);
    expect(find.text('main'), findsOneWidget);
    expect(
      find.text('bob · 5h 80% left · Weekly 60% left · 2/2 available'),
      findsOneWidget,
    );
    // The others only once opened.
    expect(find.textContaining('alice'), findsNothing);

    codex
      ..limited['a'] = DateTime.now().add(const Duration(hours: 1))
      ..changed();
    await tester.pump();
    expect(find.textContaining('1/2 available'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('nothing beside the branch on another provider\'s model', (
    tester,
  ) async {
    await _pump(tester, session: session, providers: providers, codex: codex);
    expect(find.byIcon(Codicons.dashboard), findsOneWidget);
    session.select(modelRef('gw', 'gpt'));
    await tester.pump();
    expect(find.byIcon(Codicons.dashboard), findsNothing);
    expect(find.text('main'), findsOneWidget);
    session.select('default');
    await tester.pump();
    expect(find.byIcon(Codicons.dashboard), findsNothing);
    await _unmount(tester);
  });

  testWidgets('every account out: when the first is back', (tester) async {
    final back = DateTime.now().add(const Duration(hours: 1));
    codex
      ..current = null
      ..back = back;
    await _pump(tester, session: session, providers: providers, codex: codex);
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = '${two(back.hour)}:${two(back.minute)}';
    expect(
      find.textContaining('All accounts out of quota · back '),
      findsOneWidget,
    );
    expect(find.textContaining(clock), findsOneWidget);
    expect(find.byIcon(Codicons.warning), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a click lists every account, the conversation\'s marked', (
    tester,
  ) async {
    await providers.save(
      _provider.copyWith(accounts: [_alice, _bob.copyWith(enabled: false)]),
    );
    codex
      ..current = _alice
      ..errors['a'] = 'upstream unavailable'
      ..limited['b'] = DateTime.now().add(const Duration(hours: 1));
    await _pump(tester, session: session, providers: providers, codex: codex);
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();
    expect(find.text('alice@example.com'), findsOneWidget);
    expect(find.text('bob@example.com'), findsOneWidget);
    expect(find.text('This chat'), findsOneWidget);
    expect(find.text('team'), findsOneWidget);
    // In the pill: remaining; in the popover bar: used (matching Plugins/Models).
    expect(find.textContaining('90% left'), findsOneWidget);
    expect(find.textContaining('10% used'), findsOneWidget);
    expect(find.textContaining('Disabled · Out of quota'), findsOneWidget);
    expect(find.text('upstream unavailable'), findsOneWidget);

    // As the quota comes, while open.
    codex
      ..usages['a'] = _usage(50, 20)
      ..changed();
    await tester.pump();
    expect(find.textContaining('50% left'), findsOneWidget);
    expect(find.textContaining('50% used'), findsOneWidget);

    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
    expect(find.text('bob@example.com'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('kept fresh: on showing, each five minutes, and as a window '
      'starts over', (tester) async {
    codex.usages['b'] = _usage(
      100,
      40,
      resets: DateTime.now().add(const Duration(minutes: 1)),
    );
    await _pump(tester, session: session, providers: providers, codex: codex);
    expect(codex.refreshed, [false]);
    // A streamed word asks for nothing.
    session.notifyListeners();
    await tester.pump();
    expect(codex.refreshed, [false]);

    const reset = Duration(minutes: 1, seconds: 3);
    await tester.pump(reset);
    expect(codex.refreshed, [false, false]);
    // Its answer: started over, the next reset hours on.
    codex
      ..usages['b'] = _usage(0, 40)
      ..changed();
    await tester.pump();
    expect(codex.refreshed, [false, false]);
    await tester.pump(CodexService.usageMaxAge - reset);
    expect(codex.refreshed, [false, false, false]);

    // Hidden, not asked; back, asked again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(CodexService.usageMaxAge * 2);
    expect(codex.refreshed, hasLength(3));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(codex.refreshed, hasLength(4));

    // The panel's refresh asks for all, forced.
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Codicons.refresh));
    await tester.pump();
    expect(codex.refreshed.last, isTrue);
    await _unmount(tester);
  });

  testWidgets("Antigravity's: the windows of the model's pool, named", (
    tester,
  ) async {
    const ag = ModelProvider(
      id: 'ag',
      name: 'Antigravity',
      protocol: ProviderProtocol.antigravity,
      accounts: [_alice, _bob],
    );
    await providers.save(ag);
    final models = parseAntigravityModels({
      'models': {
        'gemini-4-neon-high': {'displayName': 'Gemini 4 Neon (High)'},
        'claude-opus-5-5-high': {'displayName': 'Claude Opus 5.5 (High)'},
      },
    });
    // As Antigravity answered, its pools' windows.
    CodexUsage usage(double gemini) => antigravityUsage(
      models: models,
      now: DateTime.now(),
      plan: 'Google AI Ultra',
      summary: {
        'groups': [
          {
            'displayName': 'Gemini Models',
            'buckets': [
              {'window': '5h', 'remainingFraction': gemini},
              {'window': 'weekly', 'remainingFraction': 0.5},
            ],
          },
          {
            'displayName': 'Claude and GPT models',
            'buckets': [
              {'window': '5h', 'remainingFraction': 1},
              {'window': 'weekly', 'remainingFraction': 0.9},
            ],
          },
        ],
      },
    );
    session.select(modelRef('ag', 'gemini-4-neon'));
    codex
      ..current = _bob
      ..usages['a'] = usage(0)
      ..usages['b'] = usage(0.75)
      ..limitedOn['a/gemini-4-neon'] = DateTime.now().add(
        const Duration(hours: 1),
      );
    await _pump(tester, session: session, providers: providers, codex: codex);
    // Gemini's pool alone; Alice is out of it.
    expect(
      find.text(
        'bob · 5h Gemini 75% left · Weekly Gemini 50% left · 1/2 available',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();
    expect(find.text('Google AI Ultra'), findsNWidgets(2));
    expect(find.text('5h Gemini'), findsNWidgets(2));
    expect(find.text('Weekly Claude & GPT'), findsNWidgets(2));
    expect(find.textContaining('Out of quota'), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    // On Claude, Alice's account goes.
    session.select(modelRef('ag', 'claude-opus-5-5'));
    await tester.pump();
    expect(
      find.text(
        'bob · 5h Claude & GPT 100% left · Weekly Claude & GPT 90% left · '
        '2/2 available',
      ),
      findsOneWidget,
    );
    await _unmount(tester);

    // In Chinese, the pool's name a space apart.
    await _pump(
      tester,
      session: session,
      providers: providers,
      codex: codex,
      locale: const Locale('zh'),
    );
    expect(
      find.text(
        'bob · 5 小时 Claude & GPT 剩 100% · 每周 Claude & GPT 剩 90% · 2/2 可用',
      ),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('in Chinese', (tester) async {
    await _pump(
      tester,
      session: session,
      providers: providers,
      codex: codex,
      locale: const Locale('zh'),
    );
    expect(find.text('bob · 5 小时剩 80% · 每周剩 60% · 2/2 可用'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets(
    'plugin model with quota: pill shows model pool, panel lists all pools',
    (tester) async {
      final snapshot = PluginQuotaSnapshot(
        account: 'alice.smith@gmail.com',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        groups: [
          PluginQuotaGroup(
            name: const LocalizedText.plain('Gemini Models'),
            description: const LocalizedText.plain(
              'Models within this group: Gemini 4 Neon',
            ),
            buckets: [
              PluginQuotaBucket(
                id: 'gemini-5h',
                window: '5h',
                name: const LocalizedText.plain('Five Hour Limit Remaining'),
                remainingFraction: 0.68,
                resetTime: DateTime.now()
                    .add(const Duration(hours: 2))
                    .toUtc()
                    .toIso8601String(),
              ),
              PluginQuotaBucket(
                id: 'gemini-weekly',
                window: 'weekly',
                name: const LocalizedText.plain('Weekly Limit Remaining'),
                remainingFraction: 0.65,
                resetTime: DateTime.now()
                    .add(const Duration(days: 4))
                    .toUtc()
                    .toIso8601String(),
              ),
            ],
          ),
          const PluginQuotaGroup(
            name: LocalizedText.plain('Claude and GPT models'),
            description: LocalizedText.plain(
              'Models within this group: Claude Opus 5.5',
            ),
            buckets: [
              PluginQuotaBucket(
                id: '3p-5h',
                window: '5h',
                name: LocalizedText.plain('Five Hour Limit Remaining'),
                remainingFraction: 1.0,
              ),
            ],
          ),
        ],
      );
      final plugins = _FakePluginBarManager(
        records: [_quotaPluginRecord('antigravity', 'Antigravity')],
        cachedModels: {
          'antigravity': const [
            KernelOption('gemini-4-neon', 'Gemini 4 Neon', Icons.hub, ''),
            KernelOption('claude-opus-5-5', 'Claude Opus 5.5', Icons.hub, ''),
          ],
        },
        nextQuota: snapshot,
      );
      final remoteSession = _Session(
        pluginModelRef('antigravity', 'gemini-4-neon'),
        cwd: 'ssh://dev/repo',
      );
      await _pump(
        tester,
        session: remoteSession,
        providers: providers,
        codex: codex,
        plugins: plugins,
        locale: const Locale('zh'),
      );
      await tester.pump();
      expect(plugins.refreshCalls, [
        (id: 'antigravity', force: false, host: null),
      ]);
      expect(find.text('5 小时 Gemini 剩 68% · 每周 Gemini 剩 65%'), findsOneWidget);

      await tester.tap(find.byIcon(Codicons.dashboard));
      await tester.pumpAndSettle();
      expect(find.text('Antigravity'), findsOneWidget);
      expect(find.text('al***th@gmail.com'), findsOneWidget);
      expect(find.text('5 小时 Gemini'), findsOneWidget);
      expect(find.text('每周 Gemini'), findsOneWidget);
      expect(find.text('5 小时 Claude & GPT'), findsOneWidget);

      await tester.tap(find.byIcon(Codicons.refresh));
      await tester.pump();
      expect(plugins.refreshCalls, [
        (id: 'antigravity', force: false, host: null),
        (id: 'antigravity', force: true, host: null),
      ]);

      // Plugin without quota capability renders only the branch.
      remoteSession.select(pluginModelRef('plain-acp', 'default'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Codicons.dashboard), findsNothing);
      await _unmount(tester);
    },
  );

  testWidgets('panel widens for named pools and separates label from bar', (
    tester,
  ) async {
    await _pump(
      tester,
      session: session,
      providers: providers,
      codex: codex,
      locale: const Locale('zh'),
    );
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();
    final unnamedLabel = tester.getRect(find.text('5 小时').first);
    final unnamedBar = tester.getRect(find.byType(FractionallySizedBox).first);
    final unnamedDetail = tester.getRect(find.textContaining('已用 10%').first);
    expect(unnamedLabel.width, 56);
    expect(unnamedBar.left - unnamedLabel.right, 8);
    expect(unnamedDetail.left - unnamedBar.left, greaterThanOrEqualTo(72));
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    const ag = ModelProvider(
      id: 'ag',
      name: 'Antigravity',
      protocol: ProviderProtocol.antigravity,
      accounts: [_alice],
    );
    await providers.save(ag);
    final models = parseAntigravityModels({
      'models': {
        'claude-opus-5-5-high': {'displayName': 'Claude Opus 5.5 (High)'},
      },
    });
    codex
      ..current = _alice
      ..usages['a'] = antigravityUsage(
        models: models,
        now: DateTime.now(),
        summary: {
          'groups': [
            {
              'displayName': 'Claude and GPT models',
              'buckets': [
                {
                  'window': 'weekly',
                  'remainingFraction': 0.83,
                  'resetTime': DateTime.now()
                      .add(const Duration(days: 6))
                      .toUtc()
                      .toIso8601String(),
                },
              ],
            },
          ],
        },
      );
    session.select(modelRef('ag', 'claude-opus-5-5'));
    await tester.pump();
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();

    final namedLabel = tester.getRect(find.text('每周 Claude & GPT'));
    final namedBar = tester.getRect(find.byType(FractionallySizedBox));
    final namedScroll = tester.getRect(find.byType(SingleChildScrollView));
    expect(namedScroll.width, closeTo(422, 2));
    expect(namedLabel.width, 128);
    expect(namedBar.left - namedLabel.right, 8);
    await _unmount(tester);
  });

  testWidgets('popover refresh button spins until quota refresh finishes', (
    tester,
  ) async {
    await _pump(tester, session: session, providers: providers, codex: codex);
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();

    final pending = Completer<void>();
    codex.pendingRefresh = pending;
    final refreshFinder = find.ancestor(
      of: find.byIcon(Codicons.refresh),
      matching: find.byType(IdeActionButton),
    );
    RotationTransition spinner() => tester.widget<RotationTransition>(
      find.descendant(
        of: refreshFinder,
        matching: find.byType(RotationTransition),
      ),
    );

    expect(tester.widget<IdeActionButton>(refreshFinder).spinning, isFalse);
    await tester.tap(find.byIcon(Codicons.refresh));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.widget<IdeActionButton>(refreshFinder).spinning, isTrue);
    expect(spinner().turns.value, greaterThan(0));

    pending.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<IdeActionButton>(refreshFinder).spinning, isFalse);
    expect(spinner().turns.value, 0);
    await _unmount(tester);
  });

  testWidgets('popover window bar uses used-percent width, label, and color '
      'thresholds matching plugins and models pages', (tester) async {
    const ag = ModelProvider(
      id: 'ag',
      name: 'Antigravity',
      protocol: ProviderProtocol.antigravity,
      accounts: [_alice],
    );
    await providers.save(ag);
    final models = parseAntigravityModels({
      'models': {
        'gemini-4-neon-high': {'displayName': 'Gemini 4 Neon (High)'},
      },
    });
    CodexUsage agUsage(double remaining) => antigravityUsage(
      models: models,
      now: DateTime.now(),
      summary: {
        'groups': [
          {
            'displayName': 'Gemini Models',
            'buckets': [
              {'window': '5h', 'remainingFraction': remaining},
            ],
          },
        ],
      },
    );
    Color? barColor() {
      final box = tester.widget<FractionallySizedBox>(
        find.byType(FractionallySizedBox),
      );
      final container = box.child! as Container;
      return (container.decoration! as BoxDecoration).color;
    }

    session.select(modelRef('ag', 'gemini-4-neon'));
    codex
      ..current = _alice
      ..usages['a'] = agUsage(0.82);
    await _pump(tester, session: session, providers: providers, codex: codex);
    await tester.tap(find.byIcon(Codicons.dashboard));
    await tester.pumpAndSettle();

    final bar = tester.widget<FractionallySizedBox>(
      find.byType(FractionallySizedBox),
    );
    expect(bar.widthFactor, closeTo(0.18, 1e-9));
    expect(find.textContaining('18% used'), findsOneWidget);
    expect(barColor(), AppColors.added);

    codex
      ..usages['a'] = agUsage(0.30)
      ..changed();
    await tester.pump();
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .widthFactor,
      closeTo(0.70, 1e-9),
    );
    expect(find.textContaining('70% used'), findsOneWidget);
    expect(barColor(), AppColors.caution);

    codex
      ..usages['a'] = agUsage(0.10)
      ..changed();
    await tester.pump();
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .widthFactor,
      closeTo(0.90, 1e-9),
    );
    expect(find.textContaining('90% used'), findsOneWidget);
    expect(barColor(), themeColors['errorForeground']);

    await _unmount(tester);
  });
}

InstalledPluginRecord _quotaPluginRecord(String id, String label) =>
    InstalledPluginRecord(
      id: id,
      name: '@baocode/kernel-$id',
      version: '1.0.0',
      source: 'bundled:$id',
      enabled: true,
      installedAt: DateTime(2026),
      manifest: KernelPluginManifest(
        id: id,
        name: '@baocode/kernel-$id',
        version: '1.0.0',
        label: label,
        description: '$label plugin',
        entry: 'src/index.ts',
        capabilities: const {KernelCapability.quota},
      ),
    );

class _FakePluginBarManager extends KernelPluginManager {
  _FakePluginBarManager({
    required this.records,
    this.cachedModels = const {},
    this.nextQuota,
  });

  final List<InstalledPluginRecord> records;
  final Map<String, List<KernelOption>> cachedModels;
  final PluginQuotaSnapshot? nextQuota;
  final Map<String, PluginQuotaSnapshot?> _quotas = {};
  final _quotaNotifier = ChangeNotifier();
  final List<({String id, bool force, String? host})> refreshCalls = [];

  String _key(String id, String? host) => '$id\u0000${host ?? ''}';

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) =>
      _quotas[_key(id, host)];

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      cachedModels[pluginId] ?? const [];

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async {
    refreshCalls.add((id: id, force: force, host: host));
    _quotas[_key(id, host)] = nextQuota;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    _quotaNotifier.notifyListeners();
    return nextQuota;
  }

  @override
  List<InstalledPluginRecord> get installed => records;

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
  Future<PluginHealthCheck> checkHealth(String id) =>
      throw UnimplementedError();

  @override
  Future<void> probeClis() async {}

  @override
  Future<String> readLogs(String id) async => '';

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> disposeAll() async {}
}
