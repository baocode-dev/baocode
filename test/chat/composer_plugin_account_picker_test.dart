import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/plugin_account_picker.dart';
import 'package:baocode/chat/composer/session_model_picker.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBun extends BunRuntime {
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

typedef _ActionCall = ({
  String pluginId,
  String action,
  String? accountId,
  String? strategy,
});

class _FakeComposerPluginManager extends KernelPluginManager {
  _FakeComposerPluginManager({
    required List<InstalledPluginRecord> installed,
    required Map<String, PluginAccountsSnapshot> accounts,
  }) : _installed = List.of(installed),
       _accounts = Map.of(accounts);

  final List<InstalledPluginRecord> _installed;
  final Map<String, PluginAccountsSnapshot> _accounts;
  final _quotaNotifier = ChangeNotifier();
  final List<_ActionCall> calls = [];
  int refreshCalls = 0;
  bool syncNotifyOnRefresh = false;

  @override
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) async {
    refreshCalls++;
    if (syncNotifyOnRefresh) {
      notifyListeners();
    }
    return _accounts[id];
  }

  @override
  Listenable get quotaChanges => _quotaNotifier;

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => _FakeBun();

  @override
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) =>
      _accounts[id];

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
    calls.add((
      pluginId: id,
      action: action,
      accountId: accountId,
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
        notifyListeners();
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        _quotaNotifier.notifyListeners();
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
        notifyListeners();
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        _quotaNotifier.notifyListeners();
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

class _ComposerKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel {
  _ComposerKernel(
    this.descriptor,
    List<KernelOption> options, {
    required String selected,
  }) {
    model = LocalChoice(
      options,
      selected: selected,
      onChanged: (_) => emitInfoChanged(),
    );
  }

  final List<KernelTurn> sentTurns = [];
  int _seq = 0;

  @override
  final KernelDescriptor descriptor;

  @override
  late final LocalChoice model;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'composer-integration-session';

  @override
  Future<void> get stopped => Future.value();

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    emit(TurnStarted(++_seq, turn.id));
    emit(ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)));
    emit(TurnEnded(++_seq, turn.id));
  }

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

InstalledPluginRecord _pluginRecord(String id, String label) =>
    InstalledPluginRecord(
      id: id,
      name: '@baocode/kernel-$id',
      version: '0.2.0',
      source: 'bundled:$id',
      enabled: true,
      installedAt: DateTime(2026),
      manifest: KernelPluginManifest(
        id: id,
        name: '@baocode/kernel-$id',
        version: '0.2.0',
        label: label,
        description: '$label CLI',
        entry: 'index.js',
        capabilities: const {KernelCapability.quota, KernelCapability.accounts},
        accounts: const PluginAccountsManifest(
          strategies: ['manual', 'fill-first', 'round-robin', 'most-remaining'],
        ),
      ),
    );

void main() {
  setUp(() => KernelPluginManager.current = null);
  tearDown(() => KernelPluginManager.current = null);

  testWidgets(
    'Real ChatComposer mounts PluginAccountPicker beside SessionModelPicker, '
    'switches accounts/strategies, tracks model changes, and hides on built-in models',
    (tester) async {
      tester.view
        ..physicalSize = const Size(1100, 760)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final agyManifest = const PluginAccountsManifest(
        strategies: ['manual', 'fill-first', 'round-robin', 'most-remaining'],
        customStrategies: [
          PluginAccountBalanceOption(
            id: 'workspace-first',
            label: LocalizedText({'en': 'Workspace first', 'zh': '工作号优先'}),
          ),
        ],
      );
      final codexManifest = const PluginAccountsManifest(
        strategies: ['manual', 'round-robin'],
      );

      final manager = _FakeComposerPluginManager(
        installed: [
          _pluginRecord('antigravity', 'Antigravity'),
          _pluginRecord('codex', 'Codex'),
        ],
        accounts: {
          'antigravity': PluginAccountsSnapshot(
            activeAccountId: 'a1',
            balanceStrategy: 'manual',
            balanceOptions: agyManifest.resolvedBalanceOptions,
            accounts: [
              PluginAccountInfo(
                id: 'a1',
                label: 'Antigravity大王',
                enabled: true,
                active: true,
                quotaGroups: [
                  PluginQuotaGroup(
                    name: const LocalizedText.plain('Gemini'),
                    buckets: const [
                      PluginQuotaBucket(
                        id: 'g5',
                        window: '5h',
                        name: LocalizedText.plain('5h'),
                        remainingFraction: 0.86,
                      ),
                    ],
                  ),
                ],
              ),
              PluginAccountInfo(
                id: 'a2',
                label: 'Antigravity小王',
                enabled: true,
                active: false,
                quotaGroups: [
                  PluginQuotaGroup(
                    name: const LocalizedText.plain('Gemini'),
                    buckets: const [
                      PluginQuotaBucket(
                        id: 'g5',
                        window: '5h',
                        name: LocalizedText.plain('5h'),
                        remainingFraction: 1.0,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          'codex': PluginAccountsSnapshot(
            activeAccountId: 'c1',
            balanceStrategy: 'round-robin',
            balanceOptions: codexManifest.resolvedBalanceOptions,
            accounts: const [
              PluginAccountInfo(
                id: 'c1',
                label: 'Codex主号',
                enabled: true,
                active: true,
              ),
              PluginAccountInfo(
                id: 'c2',
                label: 'Codex备号',
                enabled: true,
                active: false,
              ),
            ],
          ),
        },
      );
      KernelPluginManager.current = manager;

      final agyModel = KernelOption(
        pluginModelRef('antigravity', 'gemini-4-neon'),
        'Gemini 4 Neon',
        Icons.hub_outlined,
        '',
      );
      final codexModel = KernelOption(
        pluginModelRef('codex', 'gpt-5.4'),
        'GPT-5.4',
        Icons.hub_outlined,
        '',
      );
      final builtinModel = const KernelOption(
        'claude-sonnet-4-6',
        'Claude Sonnet 4.6',
        Icons.auto_awesome_rounded,
        '',
      );

      late _ComposerKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => kernel = _ComposerKernel(descriptor, [
          agyModel,
          codexModel,
          builtinModel,
        ], selected: agyModel.id),
      );

      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/tmp/composer-test'),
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
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: SizedBox(
                  width: 780,
                  child: ChatComposer(session: session, draft: session.draft),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Both PluginAccountPicker and SessionModelPicker are mounted in ChatComposer
      expect(find.byType(PluginAccountPicker), findsOneWidget);
      expect(find.byType(SessionModelPicker), findsOneWidget);
      expect(find.text('Antigravity大王'), findsOneWidget);

      // 2. Tap account pill inside real ChatComposer -> switch active account
      await tester.tap(find.text('Antigravity大王'));
      await tester.pumpAndSettle();
      expect(find.text('Antigravity小王'), findsOneWidget);
      expect(find.text('86%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.text('Antigravity小王'));
      await tester.pumpAndSettle();
      expect(
        manager.calls.any(
          (c) =>
              c.pluginId == 'antigravity' &&
              c.action == 'activate' &&
              c.accountId == 'a2',
        ),
        isTrue,
      );
      expect(find.text('Antigravity小王'), findsOneWidget);

      // 3. Re-open and pick custom balance strategy
      await tester.tap(find.text('Antigravity小王'));
      await tester.pumpAndSettle();
      expect(find.text('工作号优先'), findsOneWidget);
      await tester.tap(find.text('工作号优先'));
      await tester.pumpAndSettle();
      expect(
        manager.calls.any(
          (c) =>
              c.pluginId == 'antigravity' &&
              c.action == 'setBalance' &&
              c.strategy == 'workspace-first',
        ),
        isTrue,
      );

      // 4. Switch session model to Codex -> pill updates to Codex active account
      session.models!.onSelected(codexModel);
      await tester.pumpAndSettle();
      expect(find.text('Codex主号'), findsOneWidget);
      expect(find.text('Antigravity小王'), findsNothing);

      await tester.tap(find.text('Codex主号'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Codex备号'));
      await tester.pumpAndSettle();
      expect(
        manager.calls.any(
          (c) =>
              c.pluginId == 'codex' &&
              c.action == 'activate' &&
              c.accountId == 'c2',
        ),
        isTrue,
      );
      expect(find.text('Codex备号'), findsOneWidget);

      // 5. Switch session model to built-in Claude -> account pill disappears
      session.models!.onSelected(builtinModel);
      await tester.pumpAndSettle();
      expect(find.text('Codex备号'), findsNothing);
      expect(find.text('Antigravity小王'), findsNothing);

      // 6. Switch back to Antigravity and verify sending still works cleanly
      session.models!.onSelected(agyModel);
      await tester.pumpAndSettle();
      expect(find.text('Antigravity小王'), findsOneWidget);
      session.send(const ComposerMessage(text: 'hello multi-account'));
      await tester.pumpAndSettle();
      expect(kernel.sentTurns, hasLength(1));
      expect(kernel.sentTurns.single.text, 'hello multi-account');
    },
  );

  testWidgets(
    'PluginAccountPicker defers refreshPluginAccounts past build and guards disposed sessions',
    (tester) async {
      final agyModel = KernelOption(
        pluginModelRef('antigravity', 'gemini-4-neon'),
        'Gemini 4 Neon',
        Icons.auto_awesome,
        '',
      );
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) =>
            _ComposerKernel(descriptor, [agyModel], selected: agyModel.id),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/tmp/composer-test'),
        historyCount: 0,
      );
      addTearDown(() {
        if (!session.isDisposed) session.dispose();
      });

      final manager = _FakeComposerPluginManager(
        installed: [_pluginRecord('antigravity', 'Antigravity')],
        accounts: const {},
      )..syncNotifyOnRefresh = true;
      // Mirror ClaudeCodeKernel._pluginsChanged synchronously notifying
      // ChatSession when plugin manager notifies listeners.
      void forwardPluginChange() {
        if (!session.isDisposed) {
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          session.notifyListeners();
        }
      }

      manager.addListener(forwardPluginChange);
      addTearDown(() => manager.removeListener(forwardPluginChange));

      final prev = KernelPluginManager.current;
      KernelPluginManager.current = manager;
      addTearDown(() => KernelPluginManager.current = prev);

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prevOnError);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PluginAccountPicker(session: session)),
        ),
      );
      await tester.pump();

      expect(manager.refreshCalls, 1);
      expect(errors, isEmpty);

      // Disposing the session before unmount must not throw when rebuilt.
      session.dispose();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: PluginAccountPicker(session: session)),
        ),
      );
      expect(errors, isEmpty);
    },
  );
}
