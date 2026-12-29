import 'package:baocode/customize/plugin_prompt_dialog.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/kernel_types.dart'
    show KernelHealth, KernelHealthStatus, KernelOption;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/plugin_quota_windows.dart';
import 'package:baocode/remote/remote_plugin_host.dart';
import 'package:baocode/remote/remote_plugin_setup_card.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BuildContext> _pumpHost(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Widget? child,
}) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            captured = context;
            return child ?? const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  await tester.pump();
  return captured;
}

class _FakeSetupManager extends KernelPluginManager {
  final Map<String, PluginStatusPanel?> _statuses = {};
  final _quota = ChangeNotifier();

  void setStatus(String id, String? host, PluginStatusPanel panel) {
    _statuses['$id\u0000${host ?? ''}'] = panel;
    notifyListeners();
  }

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) =>
      _statuses['$id\u0000${host ?? ''}'];

  @override
  Listenable get quotaChanges => _quota;

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async => _statuses['$id\u0000${host ?? ''}'];

  @override
  List<InstalledPluginRecord> get installed => [
    InstalledPluginRecord(
      id: 'antigravity',
      name: '@baocode/kernel-antigravity',
      version: '1.0.0',
      source: 'bundled:antigravity',
      enabled: true,
      installedAt: DateTime(2026),
      manifest: const KernelPluginManifest(
        id: 'antigravity',
        name: '@baocode/kernel-antigravity',
        version: '1.0.0',
        label: 'Antigravity',
        description: 'Antigravity plugin',
        entry: 'src/index.ts',
        supportsRemote: true,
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

void main() {
  group('showPluginPromptDialog', () {
    testWidgets('resolves localized copy, defaultValue, and submits on Enter', (
      tester,
    ) async {
      final context = await _pumpHost(tester, locale: const Locale('zh'));
      final future = showPluginPromptDialog(
        context,
        const PluginPromptRequest(
          title: LocalizedText({'en': 'Auth Code', 'zh': '输入授权码'}),
          message: LocalizedText({'en': 'Paste code', 'zh': '请粘贴下方授权码'}),
          placeholder: LocalizedText({'en': 'Code...', 'zh': '粘贴授权码'}),
          defaultValue: 'init-code',
          confirmLabel: LocalizedText({'en': 'Finish', 'zh': '完成登录'}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('输入授权码'), findsOneWidget);
      expect(find.text('请粘贴下方授权码'), findsOneWidget);
      expect(find.text('完成登录'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);

      final input = tester.widget<IdeInputBox>(find.byType(IdeInputBox));
      expect(input.obscureText, isFalse);
      expect(input.controller.text, 'init-code');

      await tester.enterText(find.byType(EditableText), 'new-code-42');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(await future, 'new-code-42');
    });

    testWidgets('supports secret obscure toggle and returns null on cancel', (
      tester,
    ) async {
      final context = await _pumpHost(tester);
      final future = showPluginPromptDialog(
        context,
        const PluginPromptRequest(
          title: LocalizedText.plain('API Token'),
          secret: true,
        ),
      );
      await tester.pumpAndSettle();

      // Default English fallback button labels.
      expect(find.text('Confirm'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      expect(
        tester.widget<IdeInputBox>(find.byType(IdeInputBox)).obscureText,
        isTrue,
      );
      await tester.tap(find.byIcon(Codicons.eye));
      await tester.pump();
      expect(
        tester.widget<IdeInputBox>(find.byType(IdeInputBox)).obscureText,
        isFalse,
      );

      await tester.tap(find.byIcon(Codicons.eyeClosed));
      await tester.pump();
      expect(
        tester.widget<IdeInputBox>(find.byType(IdeInputBox)).obscureText,
        isTrue,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await future, isNull);
    });

    testWidgets('returns null on Escape key and submits via Confirm button', (
      tester,
    ) async {
      final context = await _pumpHost(tester);
      final dismissed = showPluginPromptDialog(
        context,
        const PluginPromptRequest(title: LocalizedText.plain('Step 1')),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await dismissed, isNull);

      final confirmed = showPluginPromptDialog(
        context,
        const PluginPromptRequest(
          title: LocalizedText.plain('Step 2'),
          defaultValue: 'kept-value',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(await confirmed, 'kept-value');
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('showPluginPromptFormDialog', () {
    testWidgets(
      'renders all field types, toggles secret, validates required/number, and submits typed map',
      (tester) async {
        final context = await _pumpHost(tester, locale: const Locale('zh'));
        final future = showPluginPromptFormDialog(
          context,
          PluginPromptFormRequest.fromJson({
            'title': {'en': 'Server', 'zh': '服务器配置'},
            'message': {'en': 'Fill details', 'zh': '请填写连接信息'},
            'confirmLabel': {'en': 'Save', 'zh': '保存'},
            'cancelLabel': {'en': 'Back', 'zh': '返回'},
            'fields': [
              {
                'key': 'host',
                'type': 'string',
                'label': {'en': 'Host', 'zh': '主机'},
                'required': true,
              },
              {
                'key': 'token',
                'type': 'string',
                'label': 'Token',
                'defaultValue': 'sec-1',
                'secret': true,
              },
              {
                'key': 'notes',
                'type': 'string',
                'label': 'Notes',
                'multiline': true,
                'defaultValue': 'line1',
              },
              {
                'key': 'port',
                'type': 'number',
                'label': {'en': 'Port', 'zh': '端口'},
                'required': true,
              },
              {
                'key': 'ratio',
                'type': 'number',
                'label': 'Ratio',
                'defaultValue': 1.5,
              },
              {
                'key': 'tls',
                'type': 'boolean',
                'label': 'TLS',
                'defaultValue': false,
              },
              {
                'key': 'mode',
                'type': 'enum',
                'label': 'Mode',
                'options': [
                  {'value': 'fast', 'label': 'Fast'},
                  {'value': 'safe', 'label': 'Safe'},
                ],
                'defaultValue': 'fast',
              },
            ],
          }),
        );
        await tester.pumpAndSettle();

        expect(find.text('服务器配置'), findsOneWidget);
        expect(find.text('请填写连接信息'), findsOneWidget);
        expect(find.text('保存'), findsOneWidget);
        expect(find.text('返回'), findsOneWidget);
        expect(find.text('主机 *'), findsOneWidget);
        expect(find.text('端口 *'), findsOneWidget);

        // Secret field starts obscured and toggles visibility.
        final inputs = find.byType(IdeInputBox);
        expect(tester.widget<IdeInputBox>(inputs.at(1)).obscureText, isTrue);
        await tester.tap(find.byIcon(Codicons.eye));
        await tester.pump();
        expect(tester.widget<IdeInputBox>(inputs.at(1)).obscureText, isFalse);

        // Multiline field configures multi-line bounds.
        expect(tester.widget<IdeInputBox>(inputs.at(2)).maxLines, 5);

        // Submitting with empty required fields blocks close with inline errors.
        await tester.tap(find.widgetWithText(IdeButton, '保存'));
        await tester.pump();
        expect(find.text('主机 为必填项。'), findsOneWidget);
        expect(find.text('端口 为必填项。'), findsOneWidget);

        // Invalid number blocks submission; editing clears error.
        await tester.enterText(find.byType(EditableText).at(0), 'example.com');
        await tester.enterText(find.byType(EditableText).at(3), 'abc');
        await tester.tap(find.widgetWithText(IdeButton, '保存'));
        await tester.pump();
        expect(find.text('主机 为必填项。'), findsNothing);
        expect(find.text('端口 必须是有效的数字。'), findsOneWidget);

        await tester.enterText(find.byType(EditableText).at(3), '8443');
        await tester.pump();
        expect(find.text('端口 必须是有效的数字。'), findsNothing);

        // Toggle boolean switch and change enum dropdown.
        await tester.ensureVisible(find.byType(IdeSwitch));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(IdeSwitch));
        await tester.pump();
        await tester.ensureVisible(find.text('Fast'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fast'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Safe'));
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(IdeButton, '保存'));
        await tester.pumpAndSettle();
        expect(await future, {
          'host': 'example.com',
          'token': 'sec-1',
          'notes': 'line1',
          'port': 8443,
          'ratio': 1.5,
          'tls': true,
          'mode': 'safe',
        });
      },
    );

    testWidgets('returns null on Cancel and Escape', (tester) async {
      final context = await _pumpHost(tester);
      final req = PluginPromptFormRequest.fromJson({
        'title': 'Form',
        'fields': [
          {'key': 'a', 'type': 'string', 'label': 'A'},
        ],
      });
      final cancelled = showPluginPromptFormDialog(context, req);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(IdeButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(await cancelled, isNull);

      final escaped = showPluginPromptFormDialog(context, req);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await escaped, isNull);
    });
  });

  group('RemotePluginSetupCard Sign in localization', () {
    for (final (locale, expected) in const [
      (Locale('en'), 'Sign in'),
      (Locale('zh'), '登录'),
      (Locale('vi'), 'Đăng nhập'),
    ]) {
      testWidgets('renders "$expected" in ${locale.languageCode}', (
        tester,
      ) async {
        final manager = _FakeSetupManager();
        const panel = PluginStatusPanel(
          setupStage: PluginSetupStage.needsSignIn,
        );
        manager.setStatus('antigravity', 'dev', panel);
        final hosts = SshHosts();
        final controller = RemotePluginSetupController(
          hosts['dev'],
          'antigravity',
          manager: () => manager,
        )..applyStatus(panel);
        addTearDown(controller.dispose);

        await _pumpHost(
          tester,
          locale: locale,
          child: RemotePluginSetupCard(
            location: 'ssh://dev/repo',
            model: pluginModelRef('antigravity', 'default'),
            controller: controller,
            manager: manager,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.widgetWithText(IdeButton, expected), findsOneWidget);
        expect(find.text('登录提示'), findsNothing);
        expect(find.byType(Tooltip), findsNothing);
      });
    }

    test('isSetupHealth inspects message and detail with sign-in patterns', () {
      final manager = _FakeSetupManager();
      final hosts = SshHosts();
      final controller = RemotePluginSetupController(
        hosts['dev'],
        'antigravity',
        manager: () => manager,
      );
      addTearDown(controller.dispose);

      const installDetail = KernelHealth(
        KernelHealthStatus.failed,
        message: 'Antigravity did not start',
        detail: 'Antigravity is not installed. Install it in Plugins.',
      );
      expect(RemotePluginSetupCard.isSetupHealth(installDetail), isTrue);
      controller.applyStatus(
        const PluginStatusPanel(setupStage: PluginSetupStage.needsInstall),
      );
      expect(
        RemotePluginSetupCard.suppressesHealthBanner(installDetail, controller),
        isTrue,
      );

      for (final phrase in const [
        'auth required',
        'Authentication required',
        'login required',
        'User is not authenticated',
        'You are not logged in',
        'not signed in yet',
        'Please log in to continue',
        'Please sign in',
        'Sign in to Antigravity on dev',
        'Session logged out',
      ]) {
        final health = KernelHealth(
          KernelHealthStatus.failed,
          message: 'Antigravity stopped',
          detail: phrase,
        );
        expect(
          RemotePluginSetupCard.isSetupHealth(health),
          isTrue,
          reason: 'Expected setup health for detail: "$phrase"',
        );
        controller.applyStatus(
          const PluginStatusPanel(setupStage: PluginSetupStage.needsSignIn),
        );
        expect(
          RemotePluginSetupCard.suppressesHealthBanner(health, controller),
          isTrue,
        );
      }

      const unrelated = KernelHealth(
        KernelHealthStatus.failed,
        message: 'Antigravity did not start',
        detail: 'TCP connection refused on port 443',
      );
      expect(RemotePluginSetupCard.isSetupHealth(unrelated), isFalse);
      expect(
        RemotePluginSetupCard.suppressesHealthBanner(unrelated, controller),
        isFalse,
      );
    });
  });

  group('plugin_quota_windows', () {
    test('matches @plugin refs, default model, effort suffixes, and pools', () {
      final reset = DateTime.utc(2099, 1, 1);
      final snapshot = PluginQuotaSnapshot(
        account: 'alice.smith@gmail.com',
        updatedAt: DateTime.utc(2026, 12, 16).millisecondsSinceEpoch,
        groups: [
          PluginQuotaGroup(
            name: const LocalizedText.plain('Gemini Models'),
            description: const LocalizedText.plain(
              'Models: Gemini 4 Neon, Orchestrator (Neon)',
            ),
            buckets: [
              PluginQuotaBucket(
                id: 'g5',
                window: '5h',
                name: const LocalizedText.plain('5 hours'),
                remainingFraction: 0.0,
                resetTime: reset.toIso8601String(),
              ),
            ],
          ),
          const PluginQuotaGroup(
            name: LocalizedText.plain('Claude and GPT models'),
            buckets: [
              PluginQuotaBucket(
                id: 'c7',
                window: 'weekly',
                name: LocalizedText.plain('Weekly'),
                remainingFraction: 0.75,
              ),
            ],
          ),
        ],
      );
      const options = [
        KernelOption(
          '@plugin:antigravity/gemini-4-neon',
          'Gemini 4 Neon',
          Icons.hub,
          '',
        ),
        KernelOption(
          '@plugin:antigravity/gemini-pro-orchestrator-neon',
          'Orchestrator (Neon)',
          Icons.hub,
          '',
        ),
      ];

      expect(isPluginQuotaEmpty(null), isTrue);
      expect(isPluginQuotaEmpty(const PluginQuotaSnapshot()), isTrue);
      expect(isPluginQuotaEmpty(snapshot), isFalse);

      expect(maskPluginAccount('alice.smith@gmail.com'), 'al***th@gmail.com');
      expect(maskPluginAccount('al***th@gmail.com'), 'al***th@gmail.com');
      expect(maskPluginAccount('local-user'), 'local-user');

      // null and placeholder default return all windows.
      expect(pluginQuotaWindowsFor(snapshot, null), hasLength(2));
      expect(
        pluginQuotaWindowsFor(snapshot, '@plugin:antigravity/default'),
        hasLength(2),
      );

      // @plugin ref with effort suffix matches Gemini pool.
      final gemini = pluginQuotaWindowsFor(
        snapshot,
        '@plugin:antigravity/gemini-4-neon-high',
        options: options,
      );
      expect(gemini, hasLength(1));
      expect(gemini.single.name, 'Gemini');
      expect(gemini.single.minutes, 300);
      expect(gemini.single.usedPercent, 100);
      expect(pluginQuotaLimitedUntil(gemini, DateTime.utc(2026)), reset);
      expect(pluginQuotaLimitedUntil(gemini, DateTime.utc(2100)), isNull);

      // Vendor match for Claude.
      final claude = pluginQuotaWindowsFor(
        snapshot,
        '@plugin:antigravity/claude-opus-5-5',
        options: options,
      );
      expect(claude, hasLength(1));
      expect(claude.single.name, 'Claude & GPT');
      expect(claude.single.minutes, 10080);
      expect(claude.single.leftPercent, 75);

      // Unmatched specific model yields empty list.
      expect(
        pluginQuotaWindowsFor(snapshot, '@plugin:antigravity/unknown-model'),
        isEmpty,
      );

      final limits = pluginQuotaToLimits(snapshot);
      expect(limits.map((l) => l.label).toList(), [
        'Gemini · 5-hour',
        'Claude & GPT · Weekly',
      ]);
    });
  });
}
