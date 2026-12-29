import 'dart:io';

import 'package:bao_remote/client.dart' show RemoteProcess, SshCore, SshServer;
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/icons/brand_logos.dart' show BrandLogo;
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/remote/remote_claude.dart'
    show remoteCoreOf, startRemoteCore;
import 'package:baocode/remote/remote_host_settings.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Color, Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

class _FakeRemoteProcess implements RemoteProcess {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
  late RemoteHostSettings previousHostSettings;
  late KernelPluginManager? previousPlugins;
  late Directory hostSettingsDir;
  late RemoteHostSettings hostSettings;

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
    previousHostSettings = RemoteHostSettings.instance;
    previousPlugins = KernelPluginManager.current;
    hostSettingsDir = Directory.systemTemp.createTempSync(
      'baocode-remote-models-',
    );
    hostSettings = RemoteHostSettings.instance = RemoteHostSettings(
      file: p.join(hostSettingsDir.path, 'remote-hosts.json'),
    );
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
    RemoteHostSettings.instance = previousHostSettings;
    KernelPluginManager.current = previousPlugins;
    if (hostSettingsDir.existsSync()) {
      hostSettingsDir.deleteSync(recursive: true);
    }
  });

  ClaudeCodeKernel makeKernel({
    required String cwd,
    required ModelProviders providers,
    RemoteHostSettings? remoteHostSettings,
    Map<String, String> settings = const {},
  }) => ClaudeCodeKernel(
    MockKernels.claudeCode,
    KernelContext(cwd: cwd, settings: settings),
    start: (_) async => MockClaudeCodeTransport(),
    providers: providers,
    remoteHostSettings: remoteHostSettings,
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

  test('hiding remote Claude Code on one SSH host leaves other SSH hosts and '
      'local Claude Code unaffected', () async {
    ClaudeCore.current = () => ClaudeCore.cli;
    final providers = ModelProviders.memory(providers: [customApiProvider]);
    expect(hostSettings.showClaudeModels('dev'), isTrue);
    expect(hostSettings.showClaudeModels('cli-host'), isTrue);

    hostSettings.setShowClaudeModels('dev', false);
    expect(hostSettings.showClaudeModels('dev'), isFalse);
    expect(hostSettings.showClaudeModels('cli-host'), isTrue);
    expect(providers.builtinHidden, isFalse);

    // Local project stays offered and selected on Claude Code.
    final local = makeKernel(cwd: '/Users/me/app', providers: providers);
    addTearDown(local.dispose);
    expect(
      local.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(local.model.selected, 'default');

    // Host A (`dev`) hides remote Claude Code models and falls back to upstream.
    final dev = makeKernel(
      cwd: RemoteLocation.of('dev', '/home/me/app'),
      providers: providers,
    );
    addTearDown(dev.dispose);
    expect(
      dev.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(
      dev.model.options.any((o) => o.group?.id == customApiProvider.id),
      isTrue,
    );
    expect(dev.model.options.any((o) => o.group?.id == agyGroup), isTrue);
    expect(dev.model.selected, modelRef(customApiProvider.id, 'deepseek-chat'));
    expect(dev.permission.options.map((o) => o.id), isNot(contains('auto')));

    // Host B (`cli-host`) keeps remote Claude Code models offered and selected.
    final cliHost = makeKernel(
      cwd: RemoteLocation.of('cli-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(cliHost.dispose);
    expect(
      cliHost.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(cliHost.model.selected, 'default');
    expect(cliHost.permission.options.map((o) => o.id), contains('auto'));

    // Flipping local builtinHidden hides local alone without affecting either
    // SSH host's per-host choice.
    await providers.setBuiltinHidden(true);
    expect(
      local.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(
      dev.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(
      cliHost.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(cliHost.model.selected, 'default');

    // Re-enabling `dev` and hiding `cli-host` swaps which host offers builtin.
    hostSettings.setShowClaudeModels('dev', true);
    hostSettings.setShowClaudeModels('cli-host', false);
    expect(
      dev.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(dev.model.selected, 'default');
    expect(
      cliHost.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(
      cliHost.model.selected,
      modelRef(customApiProvider.id, 'deepseek-chat'),
    );
  });

  test('hiding a host\'s remote Claude Code falls back to plugin model when no '
      'API upstream is configured, while another host stays on builtin', () {
    final providers = ModelProviders.memory();
    hostSettings.setShowClaudeModels('dev', false);

    final dev = makeKernel(
      cwd: RemoteLocation.of('dev', '/home/me/app'),
      providers: providers,
    );
    addTearDown(dev.dispose);
    expect(
      dev.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(dev.model.selected, agyPluginModel);
    expect(dev.model.options, isNotEmpty);

    final cliHost = makeKernel(
      cwd: RemoteLocation.of('cli-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(cliHost.dispose);
    expect(
      cliHost.model.options.any((o) => o.group?.id == builtinProviderId),
      isTrue,
    );
    expect(cliHost.model.selected, 'default');
  });

  test('hiding a host\'s remote Claude Code with no upstreams or plugins '
      'matches local builtinHidden behavior safely', () async {
    ClaudeCore.current = () => ClaudeCore.cli;
    KernelPluginManager.current = null;
    final localProviders = ModelProviders.memory();
    await localProviders.setBuiltinHidden(true);
    final remoteProviders = ModelProviders.memory();
    hostSettings.setShowClaudeModels('dev', false);

    final localKernel = makeKernel(
      cwd: '/Users/me/app',
      providers: localProviders,
    );
    final localSession = ChatSession(
      kernel: KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        description: '',
        icon: MockKernels.claudeCode.icon,
        create: (_) => localKernel,
      ),
      kernelContext: const KernelContext(cwd: '/Users/me/app'),
    );
    addTearDown(localSession.dispose);

    final devCwd = RemoteLocation.of('dev', '/home/me/app');
    final devKernel = makeKernel(cwd: devCwd, providers: remoteProviders);
    final devSession = ChatSession(
      kernel: KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        description: '',
        icon: MockKernels.claudeCode.icon,
        create: (_) => devKernel,
      ),
      kernelContext: KernelContext(cwd: devCwd),
    );
    addTearDown(devSession.dispose);

    expect(devKernel.model.options, isEmpty);
    expect(localKernel.model.options, isEmpty);
    expect(devKernel.model.selected, localKernel.model.selected);
    expect(devSession.models, isNull);
    expect(localSession.models, isNull);

    // Meanwhile cli-host still offers its remote Claude Code models.
    final cliKernel = makeKernel(
      cwd: RemoteLocation.of('cli-host', '/home/me/app'),
      providers: remoteProviders,
    );
    addTearDown(cliKernel.dispose);
    expect(cliKernel.model.options, isNotEmpty);
    expect(cliKernel.model.selected, 'default');
  });

  test(
    'toggling a single host\'s showClaudeModels dynamically refreshes only '
    'that host\'s open SSH session, releases its idle builtin process, '
    'spares active turns, and leaves other hosts and local untouched',
    () async {
      ClaudeCore.current = () => ClaudeCore.cli;
      final customSettings = RemoteHostSettings(
        file: p.join(hostSettingsDir.path, 'injected-hosts.json'),
      );
      final providers = ModelProviders.memory(providers: [customApiProvider]);
      final devLaunches = <ClaudeLaunch>[];
      final devClis = <FakeCli>[];
      final otherLaunches = <ClaudeLaunch>[];
      final otherClis = <FakeCli>[];

      final devKernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: RemoteLocation.of('dev', '/home/me/app')),
        start: (launch) async {
          devLaunches.add(launch);
          final cli = FakeCli();
          devClis.add(cli);
          return cli;
        },
        providers: providers,
        remoteHostSettings: customSettings,
        providerEnvironment: (provider, model) async => {
          'ANTHROPIC_BASE_URL': 'http://127.0.0.1:12345/p/${provider.id}',
          'ANTHROPIC_MODEL': model,
        },
      );
      addTearDown(devKernel.dispose);

      final otherKernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: RemoteLocation.of('cli-host', '/home/me/app')),
        start: (launch) async {
          otherLaunches.add(launch);
          final cli = FakeCli();
          otherClis.add(cli);
          return cli;
        },
        providers: providers,
        remoteHostSettings: customSettings,
        providerEnvironment: (provider, model) async => {
          'ANTHROPIC_BASE_URL': 'http://127.0.0.1:12345/p/${provider.id}',
          'ANTHROPIC_MODEL': model,
        },
      );
      addTearDown(otherKernel.dispose);

      final localKernel = makeKernel(
        cwd: '/Users/me/app',
        providers: providers,
        remoteHostSettings: customSettings,
      );
      addTearDown(localKernel.dispose);

      var devInfoChanges = 0;
      var otherInfoChanges = 0;
      var localInfoChanges = 0;
      final devSub = devKernel.events.listen((event) {
        if (event is KernelInfoChanged) devInfoChanges++;
      });
      final otherSub = otherKernel.events.listen((event) {
        if (event is KernelInfoChanged) otherInfoChanges++;
      });
      final localSub = localKernel.events.listen((event) {
        if (event is KernelInfoChanged) localInfoChanges++;
      });
      addTearDown(devSub.cancel);
      addTearDown(otherSub.cancel);
      addTearDown(localSub.cancel);

      expect(
        devKernel.model.options.any((o) => o.group?.id == builtinProviderId),
        isTrue,
      );
      expect(devKernel.model.selected, 'default');
      expect(otherKernel.model.selected, 'default');
      expect(localKernel.model.selected, 'default');

      // Start idle remote processes on both hosts' built-in Claude Code.
      devKernel.prepare();
      otherKernel.prepare();
      await pumpEventQueue();
      expect(devLaunches, hasLength(1));
      expect(devLaunches.single.env, isNull);
      expect(devClis.single.closed, isFalse);
      expect(otherLaunches, hasLength(1));
      expect(otherClis.single.closed, isFalse);

      // Hide built-in models on `dev` only: `dev` updates and releases its idle
      // built-in process; `cli-host` and local receive no spurious refresh and
      // keep their processes open.
      devInfoChanges = 0;
      otherInfoChanges = 0;
      localInfoChanges = 0;
      customSettings.setShowClaudeModels('dev', false);
      await pumpEventQueue();
      expect(devInfoChanges, greaterThan(0));
      expect(otherInfoChanges, 0);
      expect(localInfoChanges, 0);
      expect(
        devKernel.model.options.any((o) => o.group?.id == builtinProviderId),
        isFalse,
      );
      expect(
        devKernel.model.selected,
        modelRef(customApiProvider.id, 'deepseek-chat'),
      );
      expect(devClis.single.closed, isTrue);
      expect(
        otherKernel.model.options.any((o) => o.group?.id == builtinProviderId),
        isTrue,
      );
      expect(otherKernel.model.selected, 'default');
      expect(otherClis.single.closed, isFalse);
      expect(localKernel.model.selected, 'default');

      // Re-enable built-in models on `dev`: picker immediately restores it.
      devInfoChanges = 0;
      customSettings.setShowClaudeModels('dev', true);
      await pumpEventQueue();
      expect(devInfoChanges, greaterThan(0));
      expect(otherInfoChanges, 0);
      expect(
        devKernel.model.options.any((o) => o.group?.id == builtinProviderId),
        isTrue,
      );
      expect(devKernel.model.selected, 'default');

      // Start an active turn on `dev`'s built-in model, then hide it mid-turn:
      // the active turn must NOT be interrupted.
      devKernel.send(const KernelTurn(id: 'u1', text: 'hello'));
      await pumpEventQueue();
      expect(devLaunches, hasLength(2));
      expect(devLaunches.last.env, isNull);
      final activeCli = devClis.last;
      activeCli.push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 'remote-s1',
      });
      await pumpEventQueue();

      customSettings.setShowClaudeModels('dev', false);
      await pumpEventQueue();
      expect(
        devKernel.model.options.any((o) => o.group?.id == builtinProviderId),
        isFalse,
      );
      expect(
        devKernel.model.selected,
        modelRef(customApiProvider.id, 'deepseek-chat'),
      );
      expect(activeCli.closed, isFalse);

      // Once the turn finishes and the CLI reports idle, it is released and the
      // next message resumes on the fallback upstream over the remote CLI core.
      activeCli
        ..push({'type': 'result', 'subtype': 'success', 'is_error': false})
        ..push({
          'type': 'system',
          'subtype': 'session_state_changed',
          'state': 'idle',
        });
      await pumpEventQueue();
      expect(activeCli.closed, isTrue);

      devKernel.send(const KernelTurn(id: 'u2', text: 'follow up'));
      await pumpEventQueue();
      expect(devLaunches, hasLength(3));
      expect(devLaunches.last.resume, 'remote-s1');
      expect(devLaunches.last.env, isNotNull);
      expect(devLaunches.last.builtinCore, isFalse);
      expect(devLaunches.last.pluginId, isNull);
      expect(devLaunches.last.model, 'deepseek-chat');
    },
  );

  test(
    'SSH Automatic and CLI hosts with showClaudeModels turned off still '
    'launch on remote Claude Code CLI core instead of built-in core',
    () async {
      final providers = ModelProviders.memory(providers: [customApiProvider]);

      for (final (host, expectedCore) in const [
        ('dev', SshCore.auto),
        ('cli-host', SshCore.cli),
      ]) {
        hostSettings.setShowClaudeModels(host, false);
        expect(remoteCoreOf(host), expectedCore);
        final launches = <ClaudeLaunch>[];
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          KernelContext(cwd: RemoteLocation.of(host, '/home/me/app')),
          start: (launch) async {
            launches.add(launch);
            return FakeCli();
          },
          providers: providers,
          providerEnvironment: (provider, model) async => {
            'ANTHROPIC_BASE_URL': 'http://127.0.0.1:12345/p/${provider.id}',
            'ANTHROPIC_MODEL': model,
          },
        );
        addTearDown(kernel.dispose);

        kernel.prepare();
        await pumpEventQueue();
        expect(launches, hasLength(1));
        final launch = launches.single;
        expect(launch.builtinCore, isFalse);
        expect(launch.pluginId, isNull);
        expect(launch.env, isNotNull);
        expect(launch.model, 'deepseek-chat');

        final triedCores = <String?>[];
        await startRemoteCore(
          SshHosts.instance[host],
          model: launch.env != null,
          builtin: launch.builtinCore,
          install: false,
          start: (core) async {
            triedCores.add(core);
            return _FakeRemoteProcess();
          },
        );
        // `null` requests the server's Claude Code CLI rather than `'builtin'`.
        expect(triedCores, [null]);
      }
    },
  );
}
