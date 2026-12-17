import 'package:bao_remote/client.dart' show SshCore, SshServer;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/icons/brand_logos.dart' show BrandLogo;
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Color, Icons;
import 'package:flutter_test/flutter_test.dart';

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager(this.installed, this._models);

  @override
  final List<InstalledPluginRecord> installed;
  final Map<String, List<KernelOption>> _models;

  @override
  List<CatalogEntry> get catalog => const [];
  @override
  Map<String, PluginCliProbe> get cliProbes => const {};
  @override
  bool get initialized => true;
  @override
  BunRuntime get bun => BunRuntime.instance;
  final List<({String pluginId, String? host})> modelLookups = [];

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) {
    modelLookups.add((pluginId: pluginId, host: host));
    return host == null ? (_models[pluginId] ?? const []) : const [];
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
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(status: KernelHealthStatus.ready);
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
  late ClaudeCore Function() previousCore;
  late SshHosts previousHosts;
  late KernelPluginManager? previousPlugins;

  final agyPluginModel = pluginModelRef('antigravity', 'gemini-3-pro');
  final agyGroup = pluginGroupId('antigravity');
  final localOnlyGroup = pluginGroupId('local-only');
  final antigravityRecord = InstalledPluginRecord(
    id: 'antigravity',
    name: '@baocode/kernel-antigravity',
    version: '0.1.0',
    source: 'bundled:antigravity',
    enabled: true,
    installedAt: DateTime.utc(2026),
    manifest: const KernelPluginManifest(
      id: 'antigravity',
      name: '@baocode/kernel-antigravity',
      version: '0.1.0',
      label: 'Antigravity',
      description: 'Antigravity plugin',
      entry: './src/index.ts',
      apiVersion: 2,
      protocolMode: KernelPluginManifest.claudeStreamProtocolMode,
      supportsRemote: true,
      legacyKernelIds: ['antigravity-acp'],
      capabilities: {
        KernelCapability.model,
        KernelCapability.mode,
        KernelCapability.effort,
        KernelCapability.remote,
        KernelCapability.claudeStream,
      },
      platforms: [],
      configSchema: [],
      hasRuntimeDependencies: false,
    ),
  );
  final localOnlyRecord = InstalledPluginRecord(
    id: 'local-only',
    name: '@baocode/kernel-local-only',
    version: '0.1.0',
    source: 'bundled:local-only',
    enabled: true,
    installedAt: DateTime.utc(2026),
    manifest: const KernelPluginManifest(
      id: 'local-only',
      name: '@baocode/kernel-local-only',
      version: '0.1.0',
      label: 'Local Only',
      description: 'Local only plugin',
      entry: './src/index.ts',
      supportsRemote: false,
      capabilities: {KernelCapability.model},
      platforms: [],
      configSchema: [],
      hasRuntimeDependencies: false,
    ),
  );
  final antigravityApiProvider = ModelProvider(
    id: 'ag-api',
    name: 'Antigravity API',
    protocol: ProviderProtocol.antigravity,
    models: const [ProviderModel(id: 'claude-sonnet', label: 'Claude Sonnet')],
  );
  final customApiProvider = ModelProvider(
    id: 'deepseek',
    name: 'DeepSeek',
    protocol: ProviderProtocol.anthropic,
    baseUrl: 'https://api.deepseek.com/anthropic',
    models: const [ProviderModel(id: 'deepseek-chat', label: 'DeepSeek Chat')],
  );

  setUp(() {
    previousCore = ClaudeCore.current;
    previousHosts = SshHosts.instance;
    previousPlugins = KernelPluginManager.current;
    KernelPluginManager.current = _FakePluginManager(
      [antigravityRecord, localOnlyRecord],
      const {
        'antigravity': [
          KernelOption('gemini-3-pro', 'Gemini 3 Pro', Icons.hub_outlined, ''),
        ],
      },
    );
    // Simulate a local computer without Claude CLI (local core is built-in).
    ClaudeCore.current = () => ClaudeCore.builtin;
    SshHosts.instance = SshHosts()
      ..savedServers = () => {
        'dev': const SshServer(hostName: '10.0.0.1', core: SshCore.auto),
        'cli-host': const SshServer(hostName: '10.0.0.2', core: SshCore.cli),
        'builtin-host': const SshServer(
          hostName: '10.0.0.3',
          core: SshCore.builtin,
        ),
      };
  });

  tearDown(() {
    ClaudeCore.current = previousCore;
    SshHosts.instance = previousHosts;
    KernelPluginManager.current = previousPlugins;
  });

  ClaudeCodeKernel makeKernel({
    required String cwd,
    required ModelProviders providers,
    Map<String, String> settings = const {},
  }) => ClaudeCodeKernel(
    MockKernels.claudeCode,
    KernelContext(cwd: cwd, settings: settings),
    start: (_) async => MockClaudeCodeTransport(),
    providers: providers,
  );

  test('SSH host on Automatic/CLI keeps Claude Code builtin models, Plan mode, '
      'and Approve for me while also offering Antigravity ACP', () {
    final providers = ModelProviders.memory(
      providers: [antigravityApiProvider],
    );
    final kernel = makeKernel(
      cwd: RemoteLocation.of('dev', '/home/me/app'),
      providers: providers,
    );
    addTearDown(kernel.dispose);

    // Claude Code's built-in option is offered and selected on SSH.
    expect(kernel.model.selected, 'default');
    expect(
      kernel.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    // All enabled local plugins (including supportsRemote == false) and API
    // upstreams are available on SSH, reading their models from the local host.
    expect(kernel.model.options.any((o) => o.group?.id == agyGroup), isTrue);
    // A plugin model without a logo of its own shows its maker's, by name.
    final gemini = kernel.model.options.firstWhere(
      (o) => o.id.endsWith('gemini-3-pro'),
    );
    expect(gemini.iconBuilder, isNotNull);
    final icon = gemini.iconBuilder!(14, const Color(0xFFFFFFFF));
    expect(icon, isA<BrandLogo>().having((l) => l.name, 'name', 'gemini'));
    expect(
      kernel.model.options.any((o) => o.group?.id == localOnlyGroup),
      isTrue,
    );
    final pluginManager = KernelPluginManager.current! as _FakePluginManager;
    expect(pluginManager.modelLookups, isNotEmpty);
    expect(pluginManager.modelLookups.every((c) => c.host == null), isTrue);
    expect(
      kernel.model.options.any((o) => o.group?.id == antigravityApiProvider.id),
      isTrue,
    );
    // Both Plan mode and Approve for me ("auto") stay available on Claude Code.
    expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    expect(kernel.permission.options.map((o) => o.id), contains('auto'));
  });

  test('SSH project preserves a remembered Antigravity plugin model and still '
      'offers remote Claude Code with Plan and auto mode', () {
    final providers = ModelProviders.memory();
    final kernel = makeKernel(
      cwd: RemoteLocation.of('cli-host', '/home/me/app'),
      providers: providers,
      settings: {KernelChoiceKind.model.name: agyPluginModel},
    );
    addTearDown(kernel.dispose);

    expect(kernel.model.selected, agyPluginModel);
    expect(
      kernel.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    expect(kernel.permission.options.map((o) => o.id), isNot(contains('auto')));

    kernel.model.select('default');
    expect(kernel.model.selected, 'default');
    expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    expect(kernel.permission.options.map((o) => o.id), contains('auto'));
  });

  test('SSH host forced to built-in core does not offer remote Claude Code '
      'and offers Antigravity plugin alongside custom API models', () {
    final providers = ModelProviders.memory(providers: [customApiProvider]);
    final kernel = makeKernel(
      cwd: RemoteLocation.of('builtin-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(kernel.dispose);

    expect(
      kernel.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(kernel.model.options.any((o) => o.group?.id == agyGroup), isTrue);
    expect(
      kernel.model.options.any((o) => o.group?.id == customApiProvider.id),
      isTrue,
    );
    expect(
      kernel.model.selected,
      modelRef(customApiProvider.id, 'deepseek-chat'),
    );
    expect(kernel.permission.options.map((o) => o.id), isNot(contains('auto')));
  });

  test('SSH host forced to built-in core with only Antigravity plugin selects '
      'Antigravity plugin', () {
    final providers = ModelProviders.memory();
    final kernel = makeKernel(
      cwd: RemoteLocation.of('builtin-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(kernel.dispose);

    expect(kernel.model.selected, agyPluginModel);
    expect(kernel.model.options, isNotEmpty);
  });

  test(
    'local project on built-in core still uses Antigravity plugin normally',
    () {
      final providers = ModelProviders.memory();
      final kernel = makeKernel(cwd: '/Users/me/app', providers: providers);
      addTearDown(kernel.dispose);

      expect(kernel.model.selected, agyPluginModel);
      expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    },
  );

  test('hiding local Claude Code hides it on local projects only, keeping SSH '
      'Claude Code offered and selected', () async {
    ClaudeCore.current = () => ClaudeCore.cli;
    final providers = ModelProviders.memory();
    await providers.setBuiltinHidden(true);

    final local = makeKernel(cwd: '/Users/me/app', providers: providers);
    addTearDown(local.dispose);
    expect(
      local.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(local.model.selected, agyPluginModel);

    final remote = makeKernel(
      cwd: RemoteLocation.of('dev', '/home/me/app'),
      providers: providers,
    );
    addTearDown(remote.dispose);
    expect(
      remote.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(remote.model.selected, 'default');
  });

  test(
    'Workspace keeps last picked model separate for local vs each SSH host',
    () async {
      ClaudeCore.current = () => ClaudeCore.cli;
      final previousProviders = ModelProviders.current;
      final providers = ModelProviders.memory(providers: [customApiProvider]);
      await providers.setBuiltinHidden(true);
      ModelProviders.current = providers;
      addTearDown(() => ModelProviders.current = previousProviders);

      final descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        description: '',
        icon: MockKernels.claudeCode.icon,
        create: (context) => ClaudeCodeKernel(
          MockKernels.claudeCode,
          context,
          start: (_) async => MockClaudeCodeTransport(),
          providers: providers,
        ),
      );
      final store = MemoryPreferenceStore();
      final localProject = const Project('local-app', '/Users/me/app');
      final remoteDev = Project(
        'remote-app',
        RemoteLocation.of('dev', '/home/me/app'),
      );
      final remoteCli = Project(
        'remote-cli',
        RemoteLocation.of('cli-host', '/home/me/app'),
      );

      final workspace = Workspace(
        projects: [localProject, remoteDev, remoteCli],
        kernels: [descriptor],
        preferences: store,
      );
      await workspace.load();
      addTearDown(workspace.dispose);

      // Local project starts on DeepSeek (custom API) and can switch to
      // Antigravity plugin so the change is recorded in local _settings.
      final localThread = workspace.startAgent(localProject);
      localThread.session.models!.onSelected(
        localThread.session.models!.options.firstWhere(
          (o) => o.id == modelRef(customApiProvider.id, 'deepseek-chat'),
        ),
      );
      expect(
        localThread.session.models?.selected.id,
        modelRef(customApiProvider.id, 'deepseek-chat'),
      );

      // Opening a new agent on an SSH host must NOT inherit the local pick: it
      // starts on remote Claude Code instead.
      final devThread = workspace.startAgent(remoteDev);
      expect(devThread.session.models?.selected.id, 'default');

      // Picking Antigravity plugin on `dev` remembers it for `dev` only,
      // without touching local or another SSH host (`cli-host`).
      devThread.session.models!.onSelected(
        devThread.session.models!.options.firstWhere(
          (o) => o.id == agyPluginModel,
        ),
      );
      await pumpEventQueue();

      final reloaded = Workspace(
        projects: [localProject, remoteDev, remoteCli],
        kernels: [descriptor],
        preferences: store,
      );
      await reloaded.load();
      addTearDown(reloaded.dispose);

      expect(
        reloaded.startAgent(localProject).session.models?.selected.id,
        modelRef(customApiProvider.id, 'deepseek-chat'),
      );
      expect(
        reloaded.startAgent(remoteDev).session.models?.selected.id,
        agyPluginModel,
      );
      expect(
        reloaded.startAgent(remoteCli).session.models?.selected.id,
        'default',
      );
    },
  );
}
