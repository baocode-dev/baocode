import 'dart:async';
import 'dart:convert';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/agent_kernel.dart' show KernelChoiceKind;
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/link/link_quota.dart';
import 'package:baocode/models/antigravity/antigravity_api.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter_test/flutter_test.dart';

class _Session extends ChatSession {
  _Session(this.model) : super(historyCount: 0);

  final String model;

  @override
  String? selected(KernelChoiceKind kind) =>
      kind == KernelChoiceKind.model ? model : super.selected(kind);
}

/// Antigravity's accounts: out of quota on a model alone.
class _Accounts extends CodexService {
  final usages = <String, CodexUsage>{};
  final limitedOn = <String, DateTime>{};

  @override
  Future<void> refreshUsage(
    ModelProvider provider, {
    bool force = true,
  }) async {}

  @override
  ProviderAccount? accountFor(ModelProvider provider, {String? session}) =>
      provider.accounts.first;

  @override
  ProviderAccount? accountForModel(
    ModelProvider provider, {
    String? session,
    String? model,
  }) =>
      provider.accounts.firstWhere((a) => limitedOn['${a.id}/$model'] == null);

  @override
  DateTime? backAt(ModelProvider provider) => null;

  @override
  CodexUsage? usage(String providerId, String accountId) => usages[accountId];

  @override
  String? error(String providerId, String accountId) => null;

  @override
  DateTime? limitedUntil(String providerId, String accountId) => null;

  @override
  DateTime? limitedUntilFor(
    String providerId,
    String accountId, {
    String? model,
  }) => limitedOn['$accountId/$model'];

  @override
  bool signedOut(String providerId, String accountId) => false;

  @override
  Future<CodexLogin> login(String providerId) => throw UnimplementedError();

  @override
  Future<void> removeAccount(String providerId, String accountId) =>
      throw UnimplementedError();
}

void main() {
  test("Antigravity's, as the phone reads it: the model's pool", () {
    const a = ProviderAccount(id: 'a@x', email: 'a@x');
    const b = ProviderAccount(id: 'b@x', email: 'b@x');
    final providers = ModelProviders.memory(
      providers: [
        const ModelProvider(
          id: 'ag',
          name: 'Antigravity',
          protocol: ProviderProtocol.antigravity,
          accounts: [a, b],
        ),
      ],
    );
    final now = DateTime.now();
    final resets = DateTime.utc(2100, 1, 1);
    final models = parseAntigravityModels({
      'models': {
        'gemini-4-neon-high': {'displayName': 'Gemini 4 Neon (High)'},
        'claude-opus-5-5-high': {'displayName': 'Claude Opus 5.5 (High)'},
      },
    });
    CodexUsage usage(double gemini) => antigravityUsage(
      models: models,
      now: now,
      plan: 'Google AI Ultra',
      summary: {
        'groups': [
          {
            'displayName': 'Gemini Models',
            'buckets': [
              {
                'window': '5h',
                'remainingFraction': gemini,
                'resetTime': resets.toIso8601String(),
              },
              {
                'window': 'weekly',
                'remainingFraction': 0.5,
                'resetTime': resets.toIso8601String(),
              },
            ],
          },
          {
            'displayName': 'Claude and GPT models',
            'buckets': [
              {'window': '5h', 'remainingFraction': 1},
            ],
          },
        ],
      },
    );
    final until = DateTime.utc(2100, 1, 1);
    final accounts = _Accounts()
      ..usages['a@x'] = usage(0)
      ..usages['b@x'] = usage(0.75)
      ..limitedOn['a@x/gemini-4-neon'] = until;
    final quota = LinkQuota(providers: providers, codex: accounts);

    final gemini = quota.of(_Session(modelRef('ag', 'gemini-4-neon')))!;
    final ms = resets.millisecondsSinceEpoch;
    expect(gemini['provider'], 'Antigravity');
    expect(gemini['accounts'], [
      {
        'name': 'a@x',
        'plan': 'Google AI Ultra',
        'until': until.millisecondsSinceEpoch,
        'at': now.millisecondsSinceEpoch,
        'windows': [
          {'minutes': 300, 'name': 'Gemini', 'left': 0, 'resets': ms},
          {'minutes': 10080, 'name': 'Gemini', 'left': 50, 'resets': ms},
        ],
      },
      {
        'name': 'b@x',
        'plan': 'Google AI Ultra',
        'current': true,
        'at': now.millisecondsSinceEpoch,
        'windows': [
          {'minutes': 300, 'name': 'Gemini', 'left': 75, 'resets': ms},
          {'minutes': 10080, 'name': 'Gemini', 'left': 50, 'resets': ms},
        ],
      },
    ]);
    // It goes over the link as JSON.
    expect(jsonDecode(jsonEncode(gemini)), gemini);

    final claude = quota.of(_Session(modelRef('ag', 'claude-opus-5-5')))!;
    final first = (claude['accounts']! as List).first as Map;
    expect(first['current'], isTrue);
    expect(first.containsKey('until'), isFalse);
    expect(first['windows'], [
      {'minutes': 300, 'name': 'Claude & GPT', 'left': 100},
    ]);
  });

  test('Antigravity ACP: CLI quota pools, masked account, and refresh', () async {
    final fetchedAt = DateTime.utc(2026, 12, 8, 3, 12);
    final reset5h = DateTime.utc(2026, 12, 8, 4, 34, 18);
    final resetWeekly = DateTime.utc(2026, 12, 12, 22, 36, 33);
    final providers = ModelProviders.memory(
      providers: [
        const ModelProvider(
          id: 'agy',
          name: 'Antigravity',
          protocol: ProviderProtocol.agy,
          models: [
            ProviderModel(id: 'gemini-4-neon', label: 'Gemini 4 Neon'),
            ProviderModel(
              id: 'gemini-pro-orchestrator-neon',
              label: 'Orchestrator (Neon)',
            ),
            ProviderModel(id: 'claude-opus-5-5', label: 'Claude Opus 5.5'),
          ],
        ),
      ],
    );
    final updates = StreamController<AgyQuota?>.broadcast();
    addTearDown(updates.close);
    final runtime = _FakeAgyRuntime(
      account: 'alice.smith@gmail.com',
      nextQuota: AgyQuota(
        fetchedAt: fetchedAt,
        groups: [
          AgyQuotaGroup(
            name: 'Gemini Models',
            description:
                'Models within this group: Gemini 4 Neon, Orchestrator (Neon)',
            buckets: [
              AgyQuotaBucket(
                id: 'gemini-5h',
                window: '5h',
                name: 'Five Hour Limit Remaining',
                remainingFraction: 0.68,
                resetTime: reset5h,
              ),
              AgyQuotaBucket(
                id: 'gemini-weekly',
                window: 'weekly',
                name: 'Weekly Limit Remaining',
                remainingFraction: 0.65,
                resetTime: resetWeekly,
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
      updates: updates,
    );
    final quota = LinkQuota(
      providers: providers,
      codex: _Accounts(),
      agy: () => runtime,
      agyUpdates: updates.stream,
    );
    var notifications = 0;
    quota.changes.addListener(() => notifications++);

    final geminiSession = _Session(modelRef('agy', 'gemini-4-neon'));
    await quota.refresh(geminiSession);
    await pumpEventQueue();
    expect(runtime.quotaCalls, [true]);
    expect(notifications, greaterThanOrEqualTo(1));

    final gemini = quota.of(geminiSession)!;
    expect(gemini['provider'], 'Antigravity');
    expect(gemini['accounts'], [
      {
        'name': 'al***th@gmail.com',
        'at': fetchedAt.millisecondsSinceEpoch,
        'windows': [
          {
            'minutes': 300,
            'name': 'Gemini',
            'left': 68,
            'resets': reset5h.millisecondsSinceEpoch,
          },
          {
            'minutes': 10080,
            'name': 'Gemini',
            'left': 65,
            'resets': resetWeekly.millisecondsSinceEpoch,
          },
        ],
      },
    ]);
    expect(jsonDecode(jsonEncode(gemini)), gemini);

    // Orchestrator matches Gemini via group description.
    final orch = quota.of(
      _Session(modelRef('agy', 'gemini-pro-orchestrator-neon')),
    )!;
    expect(((orch['accounts']! as List).single as Map)['windows'], [
      {
        'minutes': 300,
        'name': 'Gemini',
        'left': 68,
        'resets': reset5h.millisecondsSinceEpoch,
      },
      {
        'minutes': 10080,
        'name': 'Gemini',
        'left': 65,
        'resets': resetWeekly.millisecondsSinceEpoch,
      },
    ]);

    // Claude & GPT model receives its own pool without epoch-0 resets.
    final claude = quota.of(_Session(modelRef('agy', 'claude-opus-5-5')))!;
    expect(((claude['accounts']! as List).single as Map)['windows'], [
      {'minutes': 300, 'name': 'Claude & GPT', 'left': 100},
    ]);

    final unknown = quota.of(_Session(modelRef('agy', 'unknown-model')))!;
    expect(unknown, isNot(contains('back')));
    expect(((unknown['accounts']! as List).single as Map)['windows'], isEmpty);
  });
}

class _FakeAgyRuntime implements AgyRuntime {
  _FakeAgyRuntime({
    required this.account,
    required this.nextQuota,
    required this.updates,
  });

  final String? account;
  final AgyQuota nextQuota;
  final StreamController<AgyQuota?> updates;
  final List<bool> quotaCalls = [];
  AgyQuota? _cached;

  @override
  String? get signedInAccount => account;

  @override
  AgyQuota? get cachedQuota => _cached;

  @override
  Future<AgyQuota> quota({bool refresh = false}) async {
    quotaCalls.add(refresh);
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
