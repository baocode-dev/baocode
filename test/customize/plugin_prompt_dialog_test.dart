import 'package:baocode/customize/plugin_prompt_dialog.dart';
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_input.dart';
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
          cancelLabel: LocalizedText.plain('Skip'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Skip'), findsOneWidget);
      await tester.tap(find.widgetWithText(IdeButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(await confirmed, 'kept-value');
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('showPluginPromptFormDialog', () {
    testWidgets(
      'submits strongly typed values for all 4 field types and supports secret toggle',
      (tester) async {
        tester.view.physicalSize = const Size(960, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final context = await _pumpHost(tester, locale: const Locale('zh'));
        final future = showPluginPromptFormDialog(
          context,
          const PluginPromptFormRequest(
            title: LocalizedText({'en': 'Add Custom Model', 'zh': '添加自定义模型'}),
            message: LocalizedText({
              'en': 'Fill model settings.',
              'zh': '配置模型接入参数。',
            }),
            confirmLabel: LocalizedText({'en': 'Save', 'zh': '保存模型'}),
            cancelLabel: LocalizedText({'en': 'Close', 'zh': '放弃'}),
            fields: [
              PluginPromptFormField(
                key: 'modelId',
                type: PluginPromptFormFieldType.string,
                label: LocalizedText({'en': 'Model ID', 'zh': '模型 ID'}),
                placeholder: LocalizedText.plain('gpt-4o, deepseek-chat'),
                defaultValue: 'deepseek-chat',
                required: true,
              ),
              PluginPromptFormField(
                key: 'apiKey',
                type: PluginPromptFormFieldType.string,
                label: LocalizedText({'en': 'API Key', 'zh': 'API 密钥'}),
                defaultValue: 'sk-initial',
                secret: true,
              ),
              PluginPromptFormField(
                key: 'notes',
                type: PluginPromptFormFieldType.string,
                label: LocalizedText({'en': 'Notes', 'zh': '备注'}),
                multiline: true,
                defaultValue: 'line 1',
              ),
              PluginPromptFormField(
                key: 'maxTokens',
                type: PluginPromptFormFieldType.number,
                label: LocalizedText({'en': 'Max Tokens', 'zh': '最大输出 Token'}),
                defaultValue: 8192,
                min: 1,
                max: 200000,
                integer: true,
                required: true,
              ),
              PluginPromptFormField(
                key: 'temperature',
                type: PluginPromptFormFieldType.number,
                label: LocalizedText({'en': 'Temperature', 'zh': '采样温度'}),
                defaultValue: 0.7,
                min: 0,
                max: 2,
              ),
              PluginPromptFormField(
                key: 'protocol',
                type: PluginPromptFormFieldType.enumeration,
                label: LocalizedText({'en': 'Protocol', 'zh': '接口协议'}),
                defaultValue: 'openai-chat',
                required: true,
                options: [
                  PluginPromptFormOption(
                    value: 'openai-chat',
                    label: LocalizedText.plain('OpenAI Chat'),
                  ),
                  PluginPromptFormOption(
                    value: 'anthropic',
                    label: LocalizedText.plain('Anthropic Messages'),
                  ),
                ],
              ),
              PluginPromptFormField(
                key: 'toolCall',
                type: PluginPromptFormFieldType.boolean,
                label: LocalizedText({'en': 'Tool Call', 'zh': '工具调用'}),
                defaultValue: true,
              ),
              PluginPromptFormField(
                key: 'reasoning',
                type: PluginPromptFormFieldType.boolean,
                label: LocalizedText({'en': 'Reasoning', 'zh': '深度推理'}),
                defaultValue: false,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('添加自定义模型'), findsOneWidget);
        expect(find.text('配置模型接入参数。'), findsOneWidget);
        expect(find.text('保存模型'), findsOneWidget);
        expect(find.text('放弃'), findsOneWidget);

        // Secret field starts masked and toggles on eye tap.
        final secretBoxFinder = find.byWidgetPredicate(
          (w) => w is IdeInputBox && w.semanticsLabel == 'API 密钥',
        );
        expect(tester.widget<IdeInputBox>(secretBoxFinder).obscureText, isTrue);
        await tester.tap(find.byIcon(Codicons.eye));
        await tester.pump();
        expect(
          tester.widget<IdeInputBox>(secretBoxFinder).obscureText,
          isFalse,
        );

        // Switch enum option via SettingsDropdown.
        await tester.tap(find.text('OpenAI Chat'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Anthropic Messages'));
        await tester.pumpAndSettle();

        // Toggle reasoning boolean on.
        await tester.tap(find.text('深度推理'));
        await tester.pump();

        // Update modelId and submit.
        final modelEditable = find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is IdeInputBox && w.semanticsLabel == '模型 ID',
          ),
          matching: find.byType(EditableText),
        );
        await tester.enterText(modelEditable, 'claude-sonnet-4');

        await tester.tap(find.widgetWithText(IdeButton, '保存模型'));
        await tester.pumpAndSettle();

        final result = await future;
        expect(result, {
          'modelId': 'claude-sonnet-4',
          'apiKey': 'sk-initial',
          'notes': 'line 1',
          'maxTokens': 8192,
          'temperature': 0.7,
          'protocol': 'anthropic',
          'toolCall': true,
          'reasoning': true,
        });
        expect(result!['maxTokens'], isA<int>());
        expect(result['temperature'], isA<double>());
        expect(result['toolCall'], isA<bool>());
      },
    );

    testWidgets(
      'validates required fields and numeric bounds inline before submitting',
      (tester) async {
        tester.view.physicalSize = const Size(900, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final context = await _pumpHost(tester);
        final future = showPluginPromptFormDialog(
          context,
          const PluginPromptFormRequest(
            title: LocalizedText.plain('Custom Model'),
            fields: [
              PluginPromptFormField(
                key: 'modelId',
                type: PluginPromptFormFieldType.string,
                label: LocalizedText.plain('Model ID'),
                required: true,
              ),
              PluginPromptFormField(
                key: 'maxTokens',
                type: PluginPromptFormFieldType.number,
                label: LocalizedText.plain('Max Tokens'),
                min: 1,
                max: 1000,
                integer: true,
                required: true,
              ),
              PluginPromptFormField(
                key: 'optionalLimit',
                type: PluginPromptFormFieldType.number,
                label: LocalizedText.plain('Optional Limit'),
              ),
              PluginPromptFormField(
                key: 'protocol',
                type: PluginPromptFormFieldType.enumeration,
                label: LocalizedText.plain('Protocol'),
                required: true,
                options: [
                  PluginPromptFormOption(
                    value: 'openai',
                    label: LocalizedText.plain('OpenAI Compatible'),
                  ),
                ],
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Typing a non-numeric value validates immediately inline.
        final tokensEditable = find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is IdeInputBox && w.semanticsLabel == 'Max Tokens',
          ),
          matching: find.byType(EditableText),
        );
        await tester.enterText(tokensEditable, 'abc');
        await tester.pump();
        expect(find.text('Max Tokens must be a valid number.'), findsOneWidget);

        // Non-integer triggers integer validation immediately.
        await tester.enterText(tokensEditable, '12.5');
        await tester.pump();
        expect(find.text('Max Tokens must be a whole number.'), findsOneWidget);

        // Out of range triggers range validation immediately.
        await tester.enterText(tokensEditable, '5000');
        await tester.pump();
        expect(
          find.text('Max Tokens must be between 1 and 1000.'),
          findsOneWidget,
        );

        // Clicking Confirm while invalid blocks submission and flags required fields.
        await tester.tap(find.widgetWithText(IdeButton, 'Confirm'));
        await tester.pump();
        expect(find.text('Model ID is required.'), findsOneWidget);
        expect(find.text('Protocol is required.'), findsOneWidget);

        // Fix all fields and submit; optional blank number is omitted.
        final idEditable = find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is IdeInputBox && w.semanticsLabel == 'Model ID',
          ),
          matching: find.byType(EditableText),
        );
        await tester.enterText(idEditable, 'my-model');
        await tester.enterText(tokensEditable, '512');
        await tester.tap(find.text('Select…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OpenAI Compatible'));
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(IdeButton, 'Confirm'));
        await tester.pumpAndSettle();

        expect(await future, {
          'modelId': 'my-model',
          'maxTokens': 512,
          'protocol': 'openai',
        });
      },
    );

    testWidgets(
      'returns null on Cancel / Escape and handles narrow viewport without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final context = await _pumpHost(tester);
        final request = PluginPromptFormRequest(
          title: const LocalizedText.plain('Long Form'),
          fields: [
            for (var i = 0; i < 8; i++)
              PluginPromptFormField(
                key: 'f$i',
                type: i % 2 == 0
                    ? PluginPromptFormFieldType.string
                    : PluginPromptFormFieldType.boolean,
                label: LocalizedText.plain('Field $i'),
              ),
          ],
        );

        final viaEsc = showPluginPromptFormDialog(context, request);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(await viaEsc, isNull);

        final viaCancel = showPluginPromptFormDialog(context, request);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(IdeButton, 'Cancel'));
        await tester.pumpAndSettle();
        expect(await viaCancel, isNull);
        expect(tester.takeException(), isNull);
      },
    );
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
