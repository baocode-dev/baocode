import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelChoiceKind;
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/antigravity/antigravity_api.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/workspace/chat_quota_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Session extends ChatSession {
  _Session(this.model) : super(historyCount: 0);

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

  void changed() => notifyListeners();

  @override
  Future<void> refreshUsage(ModelProvider provider, {bool force = true}) async {
    refreshed.add(force);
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
  AgyRuntime? agy,
  Stream<AgyQuota?>? agyUpdates,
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
              agy: agy,
              agyUpdates: agyUpdates,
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
    // In the pill too: Alice's is the conversation's.
    expect(find.textContaining('90% left'), findsNWidgets(2));
    expect(find.textContaining('Disabled · Out of quota'), findsOneWidget);
    expect(find.text('upstream unavailable'), findsOneWidget);

    // As the quota comes, while open.
    codex
      ..usages['a'] = _usage(50, 20)
      ..changed();
    await tester.pump();
    expect(find.textContaining('50% left'), findsWidgets);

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

  testWidgets('Antigravity ACP: pill shows model pool, panel lists all pools', (
    tester,
  ) async {
    const agyProvider = ModelProvider(
      id: 'agy',
      name: 'Antigravity',
      protocol: ProviderProtocol.agy,
      models: [
        ProviderModel(id: 'gemini-4-neon', label: 'Gemini 4 Neon'),
        ProviderModel(id: 'claude-opus-5-5', label: 'Claude Opus 5.5'),
      ],
    );
    await providers.save(agyProvider);
    final updates = StreamController<AgyQuota?>.broadcast();
    addTearDown(updates.close);
    final runtime = _FakeAgyBarRuntime(
      account: 'alice.smith@gmail.com',
      updates: updates,
      nextQuota: AgyQuota(
        fetchedAt: DateTime.now(),
        groups: [
          AgyQuotaGroup(
            name: 'Gemini Models',
            description: 'Models within this group: Gemini 4 Neon',
            buckets: [
              AgyQuotaBucket(
                id: 'gemini-5h',
                window: '5h',
                name: 'Five Hour Limit Remaining',
                remainingFraction: 0.68,
                resetTime: DateTime.now().add(const Duration(hours: 2)),
              ),
              AgyQuotaBucket(
                id: 'gemini-weekly',
                window: 'weekly',
                name: 'Weekly Limit Remaining',
                remainingFraction: 0.65,
                resetTime: DateTime.now().add(const Duration(days: 4)),
              ),
            ],
          ),
          const AgyQuotaGroup(
            name: 'Claude and GPT models',
            description: 'Models within this group: Claude Opus 5.5',
            buckets: [
              AgyQuotaBucket(
                id: '3p-5h',
                window: '5h',
                name: 'Five Hour Limit Remaining',
                remainingFraction: 1.0,
              ),
            ],
          ),
        ],
      ),
    );
    session.select(modelRef('agy', 'gemini-4-neon'));
    await _pump(
      tester,
      session: session,
      providers: providers,
      codex: codex,
      agy: runtime,
      agyUpdates: updates.stream,
      locale: const Locale('zh'),
    );
    await tester.pump();
    expect(runtime.calls, [false]);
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
    expect(runtime.calls, [false, true]);
    await _unmount(tester);
  });
}

class _FakeAgyBarRuntime implements AgyRuntime {
  _FakeAgyBarRuntime({
    required this.account,
    required this.nextQuota,
    required this.updates,
  });

  final String? account;
  final AgyQuota nextQuota;
  final StreamController<AgyQuota?> updates;
  final List<bool> calls = [];
  AgyQuota? _cached;

  @override
  String? get signedInAccount => account;

  @override
  AgyQuota? get cachedQuota => _cached;

  @override
  Future<AgyQuota> quota({bool refresh = false}) async {
    calls.add(refresh);
    _cached = nextQuota;
    updates.add(nextQuota);
    return nextQuota;
  }

  @override
  Future<String?> version() async => '1.5.23';

  @override
  Future<String> latestVersion() async => '1.5.23';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<AcpTransport> start(String cwd) => throw UnimplementedError();

  @override
  void warm() {}

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async => const [];

  @override
  List<AgyModel>? get cachedModels => null;

  @override
  Future<void> signIn({Future<void>? cancel}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  Future<void> stopAll() async {}
}
