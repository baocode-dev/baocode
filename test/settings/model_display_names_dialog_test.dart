import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/settings/pages/model_display_names_dialog.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubPluginManager extends KernelPluginManager {
  _StubPluginManager(this._installed, this._models);

  final List<InstalledPluginRecord> _installed;
  final Map<String, List<KernelOption>> _models;

  @override
  List<InstalledPluginRecord> get installed => _installed;

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      _models[pluginId] ?? const [];

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => BunRuntime.instance;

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

InstalledPluginRecord _plugin(String id, String label) => InstalledPluginRecord(
  id: id,
  name: '@baocode/kernel-$id',
  version: '0.1.0',
  source: 'bundled:$id',
  enabled: true,
  installedAt: DateTime(2026),
  manifest: KernelPluginManifest(
    id: id,
    name: '@baocode/kernel-$id',
    version: '0.1.0',
    label: label,
    description: '$label plugin',
    entry: 'index.ts',
  ),
);

void main() {
  testWidgets(
    'stores all manual display names in models.displayNames without mutating '
    'ProviderModel.label',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);

      final providers = ModelProviders.memory();
      await providers.save(
        ModelProvider(
          id: 'or',
          name: 'OpenRouter',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'https://openrouter.ai/api/v1',
          models: const [
            ProviderModel(
              id: 'google/gemini-2.5-pro-preview-05-06',
              label: 'Google: Gemini 2.5 Pro Preview (05-06)',
            ),
            ProviderModel(id: 'anthropic/claude-sonnet-4-5-20250929'),
          ],
        ),
      );
      addTearDown(providers.dispose);

      final plugins = _StubPluginManager(
        [_plugin('antigravity', 'Antigravity')],
        {
          'antigravity': const [
            KernelOption(
              'gemini-4-neon',
              'Gemini Neon',
              Icons.hub_outlined,
              '',
            ),
            KernelOption(
              'claude-opus-5-5',
              'Claude Opus 5.5',
              Icons.hub_outlined,
              '',
            ),
          ],
        },
      );

      Map<String, String>? savedDisplayNames;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  final result = await showModelDisplayNamesDialog(
                    context,
                    providers: providers,
                    plugins: plugins,
                    initialDisplayNames: const {
                      '@or/google/gemini-2.5-pro-preview-05-06': 'Gem Pro',
                      'gemini-4-neon': 'Neon',
                      'custom-id': 'Custom',
                    },
                  );
                  if (result != null) {
                    savedDisplayNames = result;
                  }
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      Finder inputFor(String semanticsLabel) => find.byWidgetPredicate(
        (w) => w is IdeInputBox && w.semanticsLabel == semanticsLabel,
      );

      // Provider model with displayNames override pre-fills from displayNames,
      // while placeholder shows the auto-shortened upstream label.
      final providerGemBox = tester.widget<IdeInputBox>(
        inputFor('google/gemini-2.5-pro-preview-05-06'),
      );
      expect(providerGemBox.controller.text, 'Gem Pro');
      expect(providerGemBox.placeholder, 'Gemini 2.5 Pro');

      // Provider model without displayNames override stays blank even if it has
      // an upstream ProviderModel.label, and shows auto-shortened placeholder.
      final providerSonnetBox = tester.widget<IdeInputBox>(
        inputFor('anthropic/claude-sonnet-4-5-20250929'),
      );
      expect(providerSonnetBox.controller.text, isEmpty);
      expect(providerSonnetBox.placeholder, 'Sonnet 4.5');

      // Plugin model without override shows auto-shortened placeholder.
      final opusBox = tester.widget<IdeInputBox>(inputFor('claude-opus-5-5'));
      expect(opusBox.placeholder, 'Opus 5.5');

      // Clear first provider override, rename second provider model, and rename
      // plugin model.
      await tester.enterText(
        find.descendant(
          of: inputFor('google/gemini-2.5-pro-preview-05-06'),
          matching: find.byType(EditableText),
        ),
        '',
      );
      await tester.pump();
      await tester.enterText(
        find.descendant(
          of: inputFor('anthropic/claude-sonnet-4-5-20250929'),
          matching: find.byType(EditableText),
        ),
        'S4.5',
      );
      await tester.pump();
      await tester.enterText(
        find.descendant(
          of: inputFor('claude-opus-5-5'),
          matching: find.byType(EditableText),
        ),
        'O5.5',
      );
      await tester.pump();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // ProviderModel.label is untouched (upstream metadata stays clean).
      final updatedOr = providers.provider('or')!;
      expect(
        updatedOr.model('google/gemini-2.5-pro-preview-05-06')!.label,
        'Google: Gemini 2.5 Pro Preview (05-06)',
      );
      expect(
        updatedOr.model('anthropic/claude-sonnet-4-5-20250929')!.label,
        isNull,
      );

      // All manual overrides live in models.displayNames under canonical refs.
      expect(savedDisplayNames, {
        '@or/anthropic/claude-sonnet-4-5-20250929': 'S4.5',
        'gemini-4-neon': 'Neon',
        pluginModelRef('antigravity', 'claude-opus-5-5'): 'O5.5',
        'custom-id': 'Custom',
      });
    },
  );
}
