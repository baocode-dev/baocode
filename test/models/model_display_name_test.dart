import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/models/auxiliary_model_menu.dart';
import 'package:baocode/models/model_display_name.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli;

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
  group('formatModelDisplayName', () {
    test('shortens Claude family labels and slugs consistently', () {
      expect(formatModelDisplayName('Claude Opus 5.5'), 'Opus 5.5');
      expect(formatModelDisplayName('Claude Sonnet 4.6'), 'Sonnet 4.6');
      expect(formatModelDisplayName('Claude Haiku 4.5'), 'Haiku 4.5');
      expect(formatModelDisplayName('Claude 3.7 Sonnet'), 'Sonnet 3.7');
      expect(
        formatModelDisplayName('Claude 3.7 Sonnet (thinking)'),
        'Sonnet 3.7 (thinking)',
      );
      expect(
        formatModelDisplayName('Anthropic: Claude Opus 4.6 (1M context)'),
        'Opus 4.6 (1M context)',
      );
      expect(
        formatModelDisplayName('anthropic/claude-sonnet-4-5-20250929'),
        'Sonnet 4.5',
      );
      expect(
        formatModelDisplayName('us.anthropic.claude-3-5-sonnet-20241022-v1:0'),
        'Sonnet 3.5',
      );
      expect(formatModelDisplayName('Opus (1M context)'), 'Opus (1M context)');
      expect(formatModelDisplayName('Default (recommended)'), 'Default');
    });

    test('strips known vendor prefixes and snapshot dates while preserving '
        'billing, capability, quantization, and routing markers', () {
      expect(
        formatModelDisplayName('google/gemini-2.5-pro-preview-05-06'),
        'Gemini 2.5 Pro',
      );
      expect(
        formatModelDisplayName('Google: Gemini 2.5 Flash Preview (04-17)'),
        'Gemini 2.5 Flash',
      );
      expect(
        formatModelDisplayName('OpenAI: GPT-5.4 Codex (preview)'),
        'GPT-5.4 Codex',
      );
      expect(formatModelDisplayName('openai/gpt-5.4-codex'), 'GPT-5.4 Codex');
      expect(formatModelDisplayName('gpt-4o-mini-2024-07-18'), 'GPT-4o mini');
      expect(
        formatModelDisplayName('deepseek-ai/DeepSeek-R1-0528'),
        'DeepSeek R1',
      );
      expect(
        formatModelDisplayName('Pro/deepseek-ai/DeepSeek-V3.2:free'),
        'Pro/deepseek-ai/DeepSeek-V3.2:free',
      );
      expect(formatModelDisplayName('openai/gpt-5:online'), 'GPT-5:online');
      expect(
        formatModelDisplayName('anthropic/claude-opus-4-6:beta'),
        'Opus 4.6:beta',
      );
      expect(
        formatModelDisplayName('Qwen/Qwen3-Coder-480B-A35B-Instruct-FP8'),
        'Qwen3 Coder 480B A35B Instruct FP8',
      );
      expect(
        formatModelDisplayName('deepseek-ai/DeepSeek-R1-Distill-Qwen-32B-BF16'),
        'DeepSeek R1 Distill Qwen 32B BF16',
      );
      expect(
        formatModelDisplayName('congee/gpt-6.1-terra'),
        'congee/gpt-6.1-terra',
      );
      expect(
        formatModelDisplayName('github-copilot/gpt-6.1-terra'),
        'github-copilot/gpt-6.1-terra',
      );
      expect(
        formatModelDisplayName('openrouter/openai/gpt-4o'),
        'openrouter/openai/gpt-4o',
      );
      expect(
        formatModelDisplayName('azure/gpt-5.4-codex'),
        'azure/gpt-5.4-codex',
      );
      expect(
        formatModelDisplayName('anthropic/claude-sonnet-4-5@20250929'),
        'Sonnet 4.5',
      );
      expect(formatModelDisplayName('moonshotai/kimi-k2-0711'), 'Kimi K2');
      expect(formatModelDisplayName('zai/glm-4.6'), 'GLM 4.6');
      expect(formatModelDisplayName('minimax/minimax-m2'), 'MiniMax M2');
    });

    test('preserves already compact labels and meaningful disambiguators', () {
      expect(formatModelDisplayName('Default'), 'Default');
      expect(formatModelDisplayName('Opus'), 'Opus');
      expect(formatModelDisplayName('o3'), 'o3');
      expect(formatModelDisplayName('o3-pro'), 'o3-pro');
      expect(formatModelDisplayName('GPT-5'), 'GPT-5');
      expect(formatModelDisplayName('GPT-5.5 Codex'), 'GPT-5.5 Codex');
      expect(formatModelDisplayName('GPT-5.5 mini'), 'GPT-5.5 mini');
      expect(formatModelDisplayName('Gemini Neon'), 'Neon');
      expect(formatModelDisplayName('Gemini Carbon'), 'Carbon');
      expect(formatModelDisplayName('Gemini Helium'), 'Helium');
      expect(formatModelDisplayName('Gemini Hydrogen'), 'Hydrogen');
      expect(formatModelDisplayName('gemini-4-neon'), 'Neon');
      expect(formatModelDisplayName('gemini-helium'), 'Helium');
      expect(
        formatModelDisplayName('Gemini 4 Hydrogen (1M)'),
        'Gemini 4 Hydrogen (1M)',
      );
      expect(
        formatModelDisplayName('Orchestrator (Neon)'),
        'Orchestrator (Neon)',
      );
      expect(
        formatModelDisplayName('GPT-6.1 Terra (congee)'),
        'GPT-6.1 Terra (congee)',
      );
      expect(formatModelDisplayName('Model X (free)'), 'Model X (free)');
    });
  });

  group('resolveProviderModelLabels & disambiguation', () {
    test('disambiguates colliding routes after auto-shortening', () {
      const provider = ModelProvider(
        id: 'magpie',
        name: 'Magpie',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: 'https://x.example',
        models: [
          ProviderModel(id: 'congee/gpt-6.1-terra', label: 'GPT-6.1 Terra'),
          ProviderModel(
            id: 'github-copilot/gpt-6.1-terra',
            label: 'GPT-6.1 Terra',
          ),
          ProviderModel(
            id: 'anthropic/claude-opus-4-6',
            label: 'Anthropic: Claude Opus 4.6 (1M context)',
          ),
          ProviderModel(
            id: 'bedrock/claude-opus-4-6',
            label: 'Claude Opus 4.6 (1M context)',
          ),
        ],
      );

      final labels = resolveProviderModelLabels(provider, overrides: const {});
      expect(labels['@magpie/congee/gpt-6.1-terra'], 'GPT-6.1 Terra (congee)');
      expect(
        labels['@magpie/github-copilot/gpt-6.1-terra'],
        'GPT-6.1 Terra (github-copilot)',
      );
      expect(
        labels['@magpie/anthropic/claude-opus-4-6'],
        'Opus 4.6 (1M context) (anthropic)',
      );
      expect(
        labels['@magpie/bedrock/claude-opus-4-6'],
        'Opus 4.6 (1M context) (bedrock)',
      );
    });

    test('auto-shortens upstream ProviderModel.label and preserves '
        'models.displayNames override across upstream sync', () {
      const beforeSync = ModelProvider(
        id: 'or',
        name: 'OpenRouter',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: 'https://openrouter.ai/api/v1',
        models: [
          ProviderModel(
            id: 'anthropic/claude-opus-4-6',
            label: 'Anthropic: Claude Opus 4.6 (1M context)',
          ),
          ProviderModel(
            id: 'google/gemini-2.5-pro-preview-05-06',
            label: 'Google: Gemini 2.5 Pro Preview (05-06)',
          ),
        ],
      );
      const afterSync = ModelProvider(
        id: 'or',
        name: 'OpenRouter',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: 'https://openrouter.ai/api/v1',
        models: [
          ProviderModel(
            id: 'anthropic/claude-opus-4-6',
            label: 'Claude Opus 4.6 — Upstream Changed',
          ),
          ProviderModel(
            id: 'google/gemini-2.5-pro-preview-05-06',
            label: 'Google: Gemini 2.5 Pro Preview (05-06)',
          ),
        ],
      );
      const overrides = {'@or/anthropic/claude-opus-4-6': 'My Opus'};

      expect(resolveProviderModelLabels(beforeSync, overrides: overrides), {
        '@or/anthropic/claude-opus-4-6': 'My Opus',
        '@or/google/gemini-2.5-pro-preview-05-06': 'Gemini 2.5 Pro',
      });
      // Upstream sync overwrote ProviderModel.label, but user alias persists.
      expect(resolveProviderModelLabels(afterSync, overrides: overrides), {
        '@or/anthropic/claude-opus-4-6': 'My Opus',
        '@or/google/gemini-2.5-pro-preview-05-06': 'Gemini 2.5 Pro',
      });
    });
  });

  group('resolveModelDisplayName & ModelDisplayNamesSetting', () {
    test('parses settings map and resolves overrides with precedence', () {
      expect(
        ModelDisplayNamesSetting.parse({
          ' gemini-4-neon ': ' Neon ',
          'empty': '   ',
          '': 'ignored',
          'num': 42,
        }),
        {'gemini-4-neon': 'Neon'},
      );

      const overrides = {
        'gemini-4-neon': 'Generic Neon',
        '@plugin:antigravity/gemini-4-neon': 'Agy Neon',
        'claude-opus-5-5': 'O5.5',
        'Orchestrator (Neon)': 'Orch-N',
      };

      expect(
        resolveModelDisplayName(
          '@plugin:antigravity/gemini-4-neon',
          'Gemini Neon',
          overrides: overrides,
        ),
        'Agy Neon',
      );
      expect(
        resolveModelDisplayName(
          '@plugin:antigravity/claude-opus-5-5',
          'Claude Opus 5.5',
          overrides: overrides,
        ),
        'O5.5',
      );
      expect(
        resolveModelDisplayName(
          '@plugin:antigravity/gemini-pro-orchestrator-neon',
          'Orchestrator (Neon)',
          overrides: overrides,
        ),
        'Orch-N',
      );
      expect(
        resolveModelDisplayName(
          '@plugin:antigravity/claude-sonnet-5-5',
          'Claude Sonnet 5.5',
          overrides: overrides,
        ),
        'Sonnet 5.5',
      );
    });

    test(
      'watch notifies only when parsed displayNames map changes by value',
      () {
        final savedCurrent = ModelDisplayNamesSetting.current;
        final savedChanges = ModelDisplayNamesSetting.changes;
        addTearDown(() {
          ModelDisplayNamesSetting.stopWatching();
          ModelDisplayNamesSetting.current = savedCurrent;
          ModelDisplayNamesSetting.changes = savedChanges;
        });

        final source = ValueNotifier<Map<String, Object?>>({
          'theme': 'dark',
          ModelDisplayNamesSetting.settingKey: {'gemini-4-neon': 'Neon'},
        });
        addTearDown(source.dispose);

        ModelDisplayNamesSetting.watch(
          source,
          () => source.value[ModelDisplayNamesSetting.settingKey],
        );
        var hits = 0;
        ModelDisplayNamesSetting.changes!.addListener(() => hits++);

        // Unrelated settings change with identical displayNames value.
        source.value = {
          'theme': 'light',
          ModelDisplayNamesSetting.settingKey: {'gemini-4-neon': 'Neon'},
        };
        expect(hits, 0);

        // Whitespace-only difference parses to the same map.
        source.value = {
          'theme': 'light',
          ModelDisplayNamesSetting.settingKey: {' gemini-4-neon ': ' Neon '},
        };
        expect(hits, 0);

        // Real value change notifies once.
        source.value = {
          'theme': 'light',
          ModelDisplayNamesSetting.settingKey: {'gemini-4-neon': 'N4'},
        };
        expect(hits, 1);
        expect(ModelDisplayNamesSetting.current(), {'gemini-4-neon': 'N4'});
      },
    );

    test('ClaudeCodeKernel and auxiliary menu share displayNames and ignore '
        'unrelated settings edits', () async {
      final savedCurrent = ModelDisplayNamesSetting.current;
      final savedChanges = ModelDisplayNamesSetting.changes;
      final settings = ValueNotifier<Map<String, Object?>>({
        'theme': 'dark',
        ModelDisplayNamesSetting.settingKey: const <String, String>{},
      });
      ModelDisplayNamesSetting.watch(
        settings,
        () => settings.value[ModelDisplayNamesSetting.settingKey],
      );
      addTearDown(() {
        ModelDisplayNamesSetting.stopWatching();
        ModelDisplayNamesSetting.current = savedCurrent;
        ModelDisplayNamesSetting.changes = savedChanges;
        settings.dispose();
      });

      final providers = ModelProviders.memory();
      await providers.save(
        ModelProvider(
          id: 'or',
          name: 'OpenRouter',
          protocol: ProviderProtocol.openaiChat,
          baseUrl: 'https://openrouter.ai/api/v1',
          models: const [
            // Upstream display_name still auto-shortens instead of blocking.
            ProviderModel(
              id: 'anthropic/claude-opus-4-6',
              label: 'Anthropic: Claude Opus 4.6 (1M context)',
            ),
            ProviderModel(id: 'google/gemini-2.5-pro-preview-05-06'),
          ],
        ),
      );
      await providers.setActionsModel('@or/anthropic/claude-opus-4-6');
      addTearDown(providers.dispose);

      final plugins = _StubPluginManager(
        [_plugin('antigravity', 'Antigravity')],
        {
          'antigravity': const [
            KernelOption(
              'claude-opus-5-5',
              'Claude Opus 5.5',
              Icons.hub_outlined,
              '',
            ),
            KernelOption(
              'gemini-4-neon',
              'Gemini Neon',
              Icons.hub_outlined,
              '',
            ),
          ],
        },
      );
      KernelPluginManager.current = plugins;
      addTearDown(() => KernelPluginManager.current = null);

      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => throw UnimplementedError(),
      );
      final kernel = ClaudeCodeKernel(
        descriptor,
        const KernelContext(cwd: '/p'),
        start: (_) async => FakeCli(),
        providers: providers,
        providerEnvironment: (provider, model) async => const {},
      );
      addTearDown(kernel.dispose);

      var infoEvents = 0;
      final sub = kernel.events.listen((event) {
        if (event is KernelInfoChanged) infoEvents++;
      });
      addTearDown(sub.cancel);

      Map<String, String> labelsById() => {
        for (final o in kernel.model.options) o.id: o.label,
      };

      expect(
        labelsById()['@or/anthropic/claude-opus-4-6'],
        'Opus 4.6 (1M context)',
      );
      expect(
        labelsById()['@or/google/gemini-2.5-pro-preview-05-06'],
        'Gemini 2.5 Pro',
      );
      expect(
        labelsById()[pluginModelRef('antigravity', 'claude-opus-5-5')],
        'Opus 5.5',
      );
      expect(
        labelsById()[pluginModelRef('antigravity', 'gemini-4-neon')],
        'Neon',
      );
      expect(
        actionsModelName(AppLocalizationsEn(), providers),
        'OpenRouter · Opus 4.6 (1M context)',
      );

      // Unrelated settings change must not invalidate kernel caches.
      settings.value = {
        'theme': 'light',
        ModelDisplayNamesSetting.settingKey: const <String, String>{},
      };
      await pumpEventQueue();
      expect(infoEvents, 0);

      // Updating models.displayNames notifies and updates both kernel and
      // auxiliary model menu live.
      settings.value = {
        'theme': 'light',
        ModelDisplayNamesSetting.settingKey: {
          'gemini-4-neon': 'N4',
          '@or/anthropic/claude-opus-4-6': 'My Opus',
        },
      };
      await pumpEventQueue();
      expect(infoEvents, 1);
      expect(
        labelsById()[pluginModelRef('antigravity', 'gemini-4-neon')],
        'N4',
      );
      expect(labelsById()['@or/anthropic/claude-opus-4-6'], 'My Opus');
      expect(
        actionsModelName(AppLocalizationsEn(), providers),
        'OpenRouter · My Opus',
      );
    });
  });
}
