import 'dart:convert';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart'
    show KernelCapability, KernelChoiceKind, KernelContext;
import 'package:baocode/kernel/kernel_types.dart' show KernelOption;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/link/link_quota.dart';
import 'package:baocode/models/antigravity/antigravity_api.dart';
import 'package:baocode/models/codex/codex_service.dart';
import 'package:baocode/models/codex/codex_usage.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter/material.dart' show ChangeNotifier, Icons, Listenable;
import 'package:flutter_test/flutter_test.dart';

class _Session extends ChatSession {
  _Session(this.model, {String? cwd})
    : super(kernelContext: KernelContext(cwd: cwd), historyCount: 0);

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

  test(
    'plugin model: quota pools, masked account, remote host scope, and refresh',
    () async {
      final fetchedAt = DateTime.utc(2026, 12, 8, 3, 12);
      final reset5h = DateTime.utc(2026, 12, 8, 4, 34, 18);
      final resetWeekly = DateTime.utc(2026, 12, 12, 22, 36, 33);
      final providers = ModelProviders.memory();
      final plugins = _FakePluginLinkManager(
        records: [
          InstalledPluginRecord(
            id: 'antigravity',
            name: '@baocode/kernel-antigravity',
            version: '1.0.0',
            source: 'bundled:antigravity',
            enabled: true,
            installedAt: DateTime.utc(2026),
            manifest: const KernelPluginManifest(
              id: 'antigravity',
              name: '@baocode/kernel-antigravity',
              version: '1.0.0',
              label: 'Antigravity',
              description: 'Antigravity plugin',
              entry: 'src/index.ts',
              capabilities: {KernelCapability.quota},
            ),
          ),
        ],
        cachedModels: const {
          'antigravity': [
            KernelOption('gemini-4-neon', 'Gemini 4 Neon', Icons.hub, ''),
            KernelOption(
              'gemini-pro-orchestrator-neon',
              'Orchestrator (Neon)',
              Icons.hub,
              '',
            ),
            KernelOption('claude-opus-5-5', 'Claude Opus 5.5', Icons.hub, ''),
          ],
        },
        nextQuota: PluginQuotaSnapshot(
          account: 'alice.smith@gmail.com',
          updatedAt: fetchedAt.millisecondsSinceEpoch,
          groups: [
            PluginQuotaGroup(
              name: const LocalizedText.plain('Gemini Models'),
              description: const LocalizedText.plain(
                'Models within this group: Gemini 4 Neon, Orchestrator (Neon)',
              ),
              buckets: [
                PluginQuotaBucket(
                  id: 'gemini-5h',
                  window: '5h',
                  name: const LocalizedText.plain('Five Hour Limit Remaining'),
                  remainingFraction: 0.68,
                  resetTime: reset5h.toIso8601String(),
                ),
                PluginQuotaBucket(
                  id: 'gemini-weekly',
                  window: 'weekly',
                  name: const LocalizedText.plain('Weekly Limit Remaining'),
                  remainingFraction: 0.65,
                  resetTime: resetWeekly.toIso8601String(),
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
        ),
      );
      final quota = LinkQuota(
        providers: providers,
        codex: _Accounts(),
        plugins: () => plugins,
      );
      var notifications = 0;
      quota.changes.addListener(() => notifications++);

      final geminiSession = _Session(
        pluginModelRef('antigravity', 'gemini-4-neon'),
        cwd: 'ssh://dev/repo',
      );
      await quota.refresh(geminiSession);
      await pumpEventQueue();
      expect(plugins.quotaCalls, [
        (id: 'antigravity', force: true, host: null),
      ]);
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
        _Session(
          pluginModelRef('antigravity', 'gemini-pro-orchestrator-neon'),
          cwd: 'ssh://dev/repo',
        ),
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
      final claude = quota.of(
        _Session(
          pluginModelRef('antigravity', 'claude-opus-5-5'),
          cwd: 'ssh://dev/repo',
        ),
      )!;
      expect(((claude['accounts']! as List).single as Map)['windows'], [
        {'minutes': 300, 'name': 'Claude & GPT', 'left': 100},
      ]);

      final unknown = quota.of(
        _Session(
          pluginModelRef('antigravity', 'unknown-model'),
          cwd: 'ssh://dev/repo',
        ),
      )!;
      expect(unknown, isNot(contains('back')));
      expect(
        ((unknown['accounts']! as List).single as Map)['windows'],
        isEmpty,
      );

      // Local host shares the same cached local plugin quota snapshot.
      final local = quota.of(
        _Session(pluginModelRef('antigravity', 'gemini-4-neon')),
      )!;
      expect(((local['accounts']! as List).single as Map)['windows'], [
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

      // Non-quota plugin returns null.
      expect(quota.of(_Session(pluginModelRef('codex', 'o3'))), isNull);
    },
  );

  test(
    'Multi-account plugin exports all accounts to phone and refreshes accounts',
    () async {
      final now = DateTime.now();
      final reset5h = now.add(const Duration(hours: 2));
      final manager = _FakePluginLinkManager(
        records: [
          InstalledPluginRecord(
            id: 'antigravity',
            name: '@baocode/kernel-antigravity',
            version: '0.2.0',
            source: 'bundled:antigravity',
            enabled: true,
            installedAt: now,
            manifest: const KernelPluginManifest(
              id: 'antigravity',
              name: '@baocode/kernel-antigravity',
              version: '0.2.0',
              label: 'Antigravity',
              description: 'Antigravity CLI',
              entry: 'index.js',
              capabilities: {KernelCapability.accounts},
              accounts: PluginAccountsManifest(
                strategies: ['manual', 'fill-first', 'round-robin'],
                defaultStrategy: 'fill-first',
              ),
            ),
          ),
        ],
        nextQuota: const PluginQuotaSnapshot(),
        nextAccounts: PluginAccountsSnapshot(
          activeAccountId: 'a1',
          balanceStrategy: 'round-robin',
          accounts: [
            PluginAccountInfo(
              id: 'a1',
              label: 'Antigravity大王',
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
                      resetTime: reset5h.toUtc().toIso8601String(),
                    ),
                  ],
                ),
              ],
            ),
            PluginAccountInfo(
              id: 'a2',
              label: 'Antigravity小王',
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
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final quota = LinkQuota(
        providers: ModelProviders.memory(providers: const []),
        codex: _Accounts(),
        plugins: () => manager,
      );
      final session = _Session(pluginModelRef('antigravity', 'gemini-4-neon'));

      await quota.refresh(session, force: true);
      expect(manager.accountRefreshCalls, [
        (id: 'antigravity', refresh: true, host: null),
      ]);
      expect(manager.quotaCalls, isEmpty);

      final payload = quota.of(session)!;
      expect(payload['provider'], 'Antigravity');
      expect(payload['canActivate'], isTrue);
      expect(payload['balance'], 'round-robin');
      expect(
        [
          for (final opt in payload['balanceOptions']! as List)
            (opt as Map)['id'],
        ],
        ['manual', 'fill-first', 'round-robin'],
      );
      final accounts = payload['accounts']! as List;
      expect(accounts, hasLength(2));
      expect((accounts[0] as Map)['id'], 'a1');
      expect((accounts[0] as Map)['name'], 'Antigravity大王');
      expect((accounts[0] as Map)['current'], isTrue);
      expect((accounts[1] as Map)['id'], 'a2');
      expect((accounts[1] as Map)['name'], 'Antigravity小王');
      expect(jsonDecode(jsonEncode(payload)), payload);

      // Switching active account and balance strategy updates snapshot and notifies.
      var notifications = 0;
      quota.changes.addListener(() => notifications++);
      final switched = await quota.activateAccount(session, 'a2');
      expect(switched?.ok, isTrue);
      expect(manager.accountActions, [
        (
          id: 'antigravity',
          action: 'activate',
          accountId: 'a2',
          strategy: null,
        ),
      ]);
      final updated = quota.of(session)!;
      final updatedAccounts = updated['accounts']! as List;
      expect((updatedAccounts[0] as Map).containsKey('current'), isFalse);
      expect((updatedAccounts[1] as Map)['current'], isTrue);

      final rebalanced = await quota.setBalance(session, 'fill-first');
      expect(rebalanced?.ok, isTrue);
      expect(quota.of(session)!['balance'], 'fill-first');
      expect(notifications, greaterThanOrEqualTo(2));

      // Non-account model rejects activation.
      expect(
        await quota.activateAccount(
          _Session(pluginModelRef('other', 'm')),
          'a2',
        ),
        isNull,
      );
    },
  );

  test(
    'built-in multi-account provider supports setBalance from phone',
    () async {
      const a = ProviderAccount(id: 'a@x', email: 'a@x');
      const b = ProviderAccount(id: 'b@x', email: 'b@x');
      final providers = ModelProviders.memory(
        providers: [
          const ModelProvider(
            id: 'ag',
            name: 'Antigravity',
            protocol: ProviderProtocol.antigravity,
            balance: AccountBalance.roundRobin,
            accounts: [a, b],
          ),
        ],
      );
      final quota = LinkQuota(providers: providers, codex: _Accounts());
      final session = _Session(modelRef('ag', 'gemini-4-neon'));

      expect(quota.of(session)!['balance'], 'round-robin');
      expect(quota.of(session)!['canActivate'], isNull);
      expect(await quota.activateAccount(session, 'b@x'), isNull);

      final res = await quota.setBalance(session, 'fill-first');
      expect(res?.ok, isTrue);
      expect(providers.provider('ag')!.balance, AccountBalance.fillFirst);
      expect(quota.of(session)!['balance'], 'fill-first');
    },
  );
}

class _FakePluginLinkManager extends KernelPluginManager {
  _FakePluginLinkManager({
    required this.records,
    required this.nextQuota,
    this.nextAccounts,
    this.cachedModels = const {},
  });

  final List<InstalledPluginRecord> records;
  final Map<String, List<KernelOption>> cachedModels;
  final PluginQuotaSnapshot nextQuota;
  final PluginAccountsSnapshot? nextAccounts;
  final Map<String, PluginQuotaSnapshot> _quotas = {};
  final Map<String, PluginAccountsSnapshot> _accounts = {};
  final _quotaNotifier = ChangeNotifier();
  final List<({String id, bool force, String? host})> quotaCalls = [];
  final List<({String id, bool refresh, String? host})> accountRefreshCalls =
      [];
  final List<({String id, String action, String? accountId, String? strategy})>
  accountActions = [];

  String _key(String id, String? host) => '$id\u0000${host ?? ''}';

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) =>
      _quotas[_key(id, host)];

  @override
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) =>
      _accounts[_key(id, host)];

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      cachedModels[pluginId] ?? const [];

  @override
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    accountRefreshCalls.add((id: id, refresh: refresh, host: host));
    if (nextAccounts != null) {
      _accounts[_key(id, host)] = nextAccounts!;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      _quotaNotifier.notifyListeners();
    }
    return nextAccounts;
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
    accountActions.add((
      id: id,
      action: action,
      accountId: accountId,
      strategy: strategy,
    ));
    final key = _key(id, host);
    final current = _accounts[key];
    if (current != null) {
      if (action == 'activate' && accountId != null) {
        _accounts[key] = PluginAccountsSnapshot(
          activeAccountId: accountId,
          balanceStrategy: current.balanceStrategy,
          balanceOptions: current.balanceOptions,
          canActivate: current.canActivate,
          accounts: [
            for (final acct in current.accounts)
              PluginAccountInfo(
                id: acct.id,
                label: acct.label,
                email: acct.email,
                plan: acct.plan,
                enabled: acct.enabled,
                active: acct.id == accountId,
                quotaGroups: acct.quotaGroups,
                quotaUpdatedAt: acct.quotaUpdatedAt,
                limitedUntil: acct.limitedUntil,
                error: acct.error,
                status: acct.status,
              ),
          ],
        );
      } else if (action == 'setBalance' && strategy != null) {
        _accounts[key] = PluginAccountsSnapshot(
          activeAccountId: current.activeAccountId,
          balanceStrategy: strategy,
          balanceOptions: current.balanceOptions,
          canActivate: current.canActivate,
          accounts: current.accounts,
        );
      }
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      _quotaNotifier.notifyListeners();
    }
    return PluginAccountActionResult(ok: true, accounts: _accounts[key]);
  }

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async {
    quotaCalls.add((id: id, force: force, host: host));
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
