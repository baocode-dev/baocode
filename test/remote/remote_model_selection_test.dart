import 'package:bao_remote/client.dart' show SshCore, SshServer;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/remote/remote_location.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ClaudeCore Function() previousCore;
  late SshHosts previousHosts;

  final agyProvider = ModelProvider(
    id: 'agy',
    name: 'Antigravity',
    protocol: ProviderProtocol.agy,
    models: const [ProviderModel(id: 'gemini-3-pro', label: 'Gemini 3 Pro')],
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
      providers: [agyProvider, antigravityApiProvider],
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
    // Both Antigravity ACP and API upstreams are available on SSH.
    expect(
      kernel.model.options.any((o) => o.group?.id == agyProvider.id),
      isTrue,
    );
    expect(
      kernel.model.options.any((o) => o.group?.id == antigravityApiProvider.id),
      isTrue,
    );
    // Both Plan mode and Approve for me ("auto") stay available on Claude Code.
    expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    expect(kernel.permission.options.map((o) => o.id), contains('auto'));
  });

  test('SSH project preserves a remembered Antigravity ACP model and still '
      'offers remote Claude Code with Plan and auto mode', () {
    final providers = ModelProviders.memory(providers: [agyProvider]);
    final kernel = makeKernel(
      cwd: RemoteLocation.of('cli-host', '/home/me/app'),
      providers: providers,
      settings: {
        KernelChoiceKind.model.name: modelRef(agyProvider.id, 'gemini-3-pro'),
      },
    );
    addTearDown(kernel.dispose);

    expect(kernel.model.selected, modelRef(agyProvider.id, 'gemini-3-pro'));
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
      'and offers Antigravity ACP alongside custom API models', () {
    final providers = ModelProviders.memory(
      providers: [agyProvider, customApiProvider],
    );
    final kernel = makeKernel(
      cwd: RemoteLocation.of('builtin-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(kernel.dispose);

    expect(
      kernel.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(
      kernel.model.options.any((o) => o.group?.id == agyProvider.id),
      isTrue,
    );
    expect(
      kernel.model.options.any((o) => o.group?.id == customApiProvider.id),
      isTrue,
    );
    expect(kernel.model.selected, modelRef(agyProvider.id, 'gemini-3-pro'));
    expect(kernel.permission.options.map((o) => o.id), isNot(contains('auto')));
  });

  test('SSH host forced to built-in core with only Antigravity ACP selects '
      'Antigravity ACP', () {
    final providers = ModelProviders.memory(providers: [agyProvider]);
    final kernel = makeKernel(
      cwd: RemoteLocation.of('builtin-host', '/home/me/app'),
      providers: providers,
    );
    addTearDown(kernel.dispose);

    expect(kernel.model.selected, modelRef(agyProvider.id, 'gemini-3-pro'));
    expect(kernel.model.options, isNotEmpty);
  });

  test(
    'local project on built-in core still uses Antigravity ACP normally',
    () {
      final providers = ModelProviders.memory(providers: [agyProvider]);
      final kernel = makeKernel(cwd: '/Users/me/app', providers: providers);
      addTearDown(kernel.dispose);

      expect(kernel.model.selected, modelRef(agyProvider.id, 'gemini-3-pro'));
      expect(kernel.mode.options.map((o) => o.id), contains('plan'));
    },
  );

  test('hiding local Claude Code hides it on local projects only, keeping SSH '
      'Claude Code offered and selected', () async {
    ClaudeCore.current = () => ClaudeCore.cli;
    final providers = ModelProviders.memory(providers: [agyProvider]);
    await providers.setBuiltinHidden(true);

    final local = makeKernel(cwd: '/Users/me/app', providers: providers);
    addTearDown(local.dispose);
    expect(
      local.model.options.any((o) => o.group?.id == builtinProviderId),
      isFalse,
    );
    expect(local.model.selected, modelRef(agyProvider.id, 'gemini-3-pro'));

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
      final providers = ModelProviders.memory(
        providers: [agyProvider, customApiProvider],
      );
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

      // Local project selects Antigravity ACP (and switches to DeepSeek so the
      // change is recorded in local _settings).
      final localThread = workspace.startAgent(localProject);
      expect(
        localThread.session.models?.selected.id,
        modelRef(agyProvider.id, 'gemini-3-pro'),
      );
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

      // Picking Antigravity ACP on `dev` remembers it for `dev` only, without
      // touching local or another SSH host (`cli-host`).
      devThread.session.models!.onSelected(
        devThread.session.models!.options.firstWhere(
          (o) => o.id == modelRef(agyProvider.id, 'gemini-3-pro'),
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
        modelRef(agyProvider.id, 'gemini-3-pro'),
      );
      expect(
        reloaded.startAgent(remoteCli).session.models?.selected.id,
        'default',
      );
    },
  );
}
