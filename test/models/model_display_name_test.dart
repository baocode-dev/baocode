import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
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
        'Opus 4.6',
      );
      expect(
        formatModelDisplayName('anthropic/claude-sonnet-4-5-20250929'),
        'Sonnet 4.5',
      );
      expect(
        formatModelDisplayName('us.anthropic.claude-3-5-sonnet-20241022-v1:0'),
        'Sonnet 3.5',
      );
      expect(formatModelDisplayName('Opus (1M context)'), 'Opus');
      expect(formatModelDisplayName('Default (recommended)'), 'Default');
    });

    test('strips vendor prefixes, snapshot dates, and noisy qualifiers', () {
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
        'DeepSeek V3.2',
      );
      expect(
        formatModelDisplayName('Qwen/Qwen3-Coder-480B-A35B-Instruct-FP8'),
        'Qwen3 Coder 480B A35B',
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
      'ClaudeCodeKernel unifies provider labels, plugin auto-shortening, and live displayNames updates',
      () async {
        final savedCurrent = ModelDisplayNamesSetting.current;
        final savedChanges = ModelDisplayNamesSetting.changes;
        final overrides = ValueNotifier<Map<String, String>>(const {});
        ModelDisplayNamesSetting.current = () => overrides.value;
        ModelDisplayNamesSetting.changes = overrides;
        addTearDown(() {
          ModelDisplayNamesSetting.current = savedCurrent;
          ModelDisplayNamesSetting.changes = savedChanges;
          overrides.dispose();
        });

        final providers = ModelProviders.memory();
        await providers.save(
          ModelProvider(
            id: 'or',
            name: 'OpenRouter',
            protocol: ProviderProtocol.openaiChat,
            baseUrl: 'https://openrouter.ai/api/v1',
            models: const [
              // User-set ProviderModel.label is kept verbatim.
              ProviderModel(
                id: 'anthropic/claude-opus-4-6',
                label: 'My Custom Claude',
              ),
              // Unlabeled model auto-shortens from its raw id.
              ProviderModel(id: 'google/gemini-2.5-pro-preview-05-06'),
            ],
          ),
        );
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

        Map<String, String> labelsById() => {
          for (final o in kernel.model.options) o.id: o.label,
        };

        expect(labelsById()['@or/anthropic/claude-opus-4-6'], 'My Custom Claude');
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

        // Updating models.displayNames notifies and updates plugin model labels live.
        overrides.value = {'gemini-4-neon': 'N4'};
        expect(
          labelsById()[pluginModelRef('antigravity', 'gemini-4-neon')],
          'N4',
        );
      },
    );
  });
}
