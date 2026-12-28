import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_storage_io.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/remote/remote_plugin_host.dart' show RemotePluginSetups;
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel/fake_antigravity_plugin_manager.dart';
import '../kernel_test.dart' show FakeCli;

class _MemorySettingsNotifier extends ChangeNotifier {
  void bump() => notifyListeners();
}

class _FakeChannel implements PluginTransportChannel {
  _FakeChannel(this.onRequest);

  final Map<String, Object?> Function(
    String method,
    Map<String, Object?> params,
  )
  onRequest;
  final StreamController<String> _stdout = StreamController.broadcast();
  final StreamController<String> _stderr = StreamController.broadcast();
  final Completer<int> _exit = Completer<int>();
  bool closed = false;

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void writeLine(String line) {
    final msg = (jsonDecode(line) as Map).cast<String, Object?>();
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    if (method == 'initialize') {
      scheduleMicrotask(() {
        if (!_stdout.isClosed) {
          _stdout.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'protocolVersion': 2,
                'capabilities': const [
                  'model',
                  'swarm',
                  'subagents',
                  'auxiliary',
                  'remote',
                  'claudeStream',
                ],
              },
            }),
          );
        }
      });
      return;
    }
    if (method != null) {
      final result = onRequest(method, params);
      if (id != null) {
        scheduleMicrotask(() {
          if (!_stdout.isClosed) {
            _stdout.add(
              jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
            );
          }
        });
      }
    }
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    if (!_exit.isCompleted) _exit.complete(0);
    await _stdout.close();
    await _stderr.close();
  }
}

class _FakeRemoteBridge implements RemotePluginBridge {
  final List<(String host, String pluginId)> opened = [];
  final List<(String method, Map<String, Object?> params)> rpcCalls = [];

  @override
  Future<RemotePluginLaunch> openChannel(
    String host,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    opened.add((host, pluginId));
    final channel = _FakeChannel((method, params) {
      rpcCalls.add((method, params));
      return switch (method) {
        'plugin/restoreSwarm' => {
          'snapshot': {'swarmId': 'sw-remote', 'title': 'Remote'},
        },
        'plugin/readSwarmTranscript' => {
          'steps': [
            {'index': 1, 'kind': 'thought', 'summary': 'Remote step'},
          ],
        },
        'plugin/auxiliaryPrompt' => {'text': 'Remote answer'},
        'plugin/models' => {
          'models': [
            {'id': 'gemini-3-pro', 'label': 'Gemini 3 Pro'},
          ],
        },
        _ => const {},
      };
    });
    return RemotePluginLaunch(
      channel: channel,
      hostInfo: const PluginHostInfo(
        platform: 'linux',
        arch: 'x64',
        isRemote: true,
        hostName: 'dev',
      ),
      dataDir: '/remote/data',
      pluginDataDir: '/remote/data/kernels/data/$pluginId',
      pluginDir: '/remote/data/kernels/installed/$pluginId',
      entryPath: './src/index.ts',
    );
  }

  @override
  Future<PluginDownloadAssetResult> downloadAsset(
    String host,
    PluginDownloadAssetRequest request, {
    void Function(double? progress)? onProgress,
  }) => throw UnimplementedError();

  @override
  Future<PluginLoopbackForward> forwardLoopback(String host, int remotePort) =>
      throw UnimplementedError();

  @override
  Future<void> closeLoopback(String id) async {}

  @override
  Future<Map<String, String>> proxyEnvironment(String host) async => const {};

  @override
  Future<ClaudeCodeTransport?> startTransport(
    String host,
    String pluginId,
    ClaudeLaunch launch,
  ) async => null;

  @override
  Future<void> dispose([String? host]) async {}
}

class _NoopRuntimeAssets implements PluginRuntimeAssets {
  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

void main() {
  group('legacy Antigravity CLI provider migration', () {
    test('ModelProvider.fromJson ignores antigravity-cli and agy while keeping '
        'Cloud Code antigravity proxy', () {
      expect(
        ModelProvider.fromJson({
          'id': 'agy-cli',
          'protocol': 'antigravity-cli',
        }),
        isNull,
      );
      expect(
        ModelProvider.fromJson({'id': 'agy-short', 'protocol': 'agy'}),
        isNull,
      );
      final proxy = ModelProvider.fromJson({
        'id': 'ag-proxy',
        'name': 'Antigravity Proxy',
        'protocol': 'antigravity',
      });
      expect(proxy, isNotNull);
      expect(proxy!.protocol, ProviderProtocol.antigravity);
    });

    test('migrates legacy antigravity-cli and agy providers once, remaps model '
        'refs, preserves Cloud Code antigravity, and survives reload', () async {
      final raw = <String, Object?>{
        ModelProviders.providersKey: [
          {
            'id': 'agy-main',
            'name': 'Antigravity CLI',
            'protocol': 'antigravity-cli',
            'models': [
              {'id': 'gemini-3-pro'},
            ],
          },
          {
            'id': 'agy-old',
            'name': 'Legacy Agy',
            'protocol': 'agy',
            'models': [
              {'id': 'gemini-2.5-flash'},
            ],
          },
          {
            'id': 'ag-cloud',
            'name': 'Antigravity Cloud',
            'protocol': 'antigravity',
            'models': [
              {'id': 'claude-sonnet'},
            ],
          },
          {
            'id': 'openai',
            'name': 'OpenAI',
            'protocol': 'openai-responses',
            'baseUrl': 'https://api.openai.com/v1',
            'models': [
              {'id': 'gpt-5'},
            ],
          },
        ],
        ModelProviders.defaultKey: '@agy-main/gemini-3-pro',
        ModelProviders.auxiliaryKey: '@agy-old/gemini-2.5-flash',
        ModelProviders.actionsKey: '@agy-main/gemini-3-pro',
      };
      final notifier = _MemorySettingsNotifier();
      var writes = 0;
      final providers = ModelProviders(
        read: (key) => raw[key],
        write: (key, value) async {
          writes++;
          if (value == null) {
            raw.remove(key);
          } else {
            raw[key] = value;
          }
          notifier.bump();
        },
        changes: notifier,
      );
      addTearDown(() {
        providers.dispose();
        notifier.dispose();
      });

      // Synchronous read omits legacy entries immediately and keeps Cloud Code.
      expect(providers.providers.map((p) => p.id).toList(), [
        'ag-cloud',
        'openai',
      ]);
      expect(providers.hasLegacyAgyProvider, isTrue);
      expect(providers.migratedAgyProviderIds, {'agy-main', 'agy-old'});
      expect(providers.defaultModel, '@plugin:antigravity/gemini-3-pro');
      expect(providers.auxiliaryModel, '@plugin:antigravity/gemini-2.5-flash');
      expect(providers.actionsModel, '@plugin:antigravity/gemini-3-pro');
      expect(
        providers.remapLegacyModelRef('@agy-main/nested/model'),
        '@plugin:antigravity/nested/model',
      );
      expect(
        providers.remapLegacyModelRef('@ag-cloud/claude-sonnet'),
        '@ag-cloud/claude-sonnet',
      );

      await providers.migrateLegacyAgy();
      final persistedWrites = writes;
      expect(persistedWrites, greaterThan(0));
      final persistedList = (raw[ModelProviders.providersKey]! as List)
          .cast<Map>();
      expect(persistedList.map((e) => e['id']).toList(), [
        'ag-cloud',
        'openai',
      ]);
      expect(
        raw[ModelProviders.defaultKey],
        '@plugin:antigravity/gemini-3-pro',
      );
      expect(
        raw[ModelProviders.auxiliaryKey],
        '@plugin:antigravity/gemini-2.5-flash',
      );
      expect(
        raw[ModelProviders.actionsKey],
        '@plugin:antigravity/gemini-3-pro',
      );
      expect(raw[ModelProviders.legacyAgyProviderIdsKey], [
        'agy-main',
        'agy-old',
      ]);

      // Repeated reads/calls do not rewrite.
      expect(providers.providers, hasLength(2));
      await providers.migrateLegacyAgy();
      expect(writes, persistedWrites);

      // Fresh ModelProviders reloaded on the next launch still remaps old
      // session model refs without re-writing settings.
      var reloadWrites = 0;
      final reloaded = ModelProviders(
        read: (key) => raw[key],
        write: (key, value) async => reloadWrites++,
      );
      addTearDown(reloaded.dispose);
      expect(reloaded.providers.map((p) => p.id).toList(), [
        'ag-cloud',
        'openai',
      ]);
      expect(
        reloaded.remapLegacyModelRef('@agy-main/gemini-3-pro'),
        '@plugin:antigravity/gemini-3-pro',
      );
      await pumpEventQueue();
      expect(reloadWrites, 0);
    });

    test('does not write legacy migration keys when none exist', () async {
      final raw = <String, Object?>{
        ModelProviders.providersKey: [
          {
            'id': 'ag-cloud',
            'name': 'Antigravity Cloud',
            'protocol': 'antigravity',
          },
        ],
      };
      var writes = 0;
      final providers = ModelProviders(
        read: (key) => raw[key],
        write: (key, value) async {
          writes++;
          raw[key] = value;
        },
      );
      addTearDown(providers.dispose);

      expect(providers.hasLegacyAgyProvider, isFalse);
      expect(providers.migratedAgyProviderIds, isEmpty);
      await providers.migrateLegacyAgy();
      await pumpEventQueue();
      expect(writes, 0);
      expect(raw.containsKey(ModelProviders.legacyAgyProviderIdsKey), isFalse);
    });

    test('strips malformed legacy agy entries with missing, empty, or slash '
        'ids without recording invalid ids', () async {
      final raw = <String, Object?>{
        ModelProviders.providersKey: [
          {'name': 'No ID', 'protocol': 'antigravity-cli'},
          {'id': '', 'name': 'Empty ID', 'protocol': 'agy'},
          {'id': 'bad/id', 'name': 'Slash ID', 'protocol': 'antigravity-cli'},
          {
            'id': 'ag-cloud',
            'name': 'Antigravity Cloud',
            'protocol': 'antigravity',
          },
        ],
      };
      final writtenKeys = <String>[];
      final providers = ModelProviders(
        read: (key) => raw[key],
        write: (key, value) async {
          writtenKeys.add(key);
          raw[key] = value;
        },
      );
      addTearDown(providers.dispose);

      expect(providers.providers.map((p) => p.id).toList(), ['ag-cloud']);
      expect(providers.migratedAgyProviderIds, isEmpty);
      await providers.migrateLegacyAgy();
      await pumpEventQueue();
      expect(writtenKeys, [ModelProviders.providersKey]);
      expect(raw[ModelProviders.providersKey], hasLength(1));
      expect(raw.containsKey(ModelProviders.legacyAgyProviderIdsKey), isFalse);
    });
  });

  group('Antigravity plugin cutover integration', () {
    test(
      'ClaudeCodeKernel remaps legacy @agy/<model>, records AgyUsageMeter '
      'turns & subagent usage, and exposes local plugin quota on remote cwd',
      () async {
        final previousPlugins = KernelPluginManager.current;
        final previousLedger = UsageLedger.current;
        final recorded = <UsageCall>[];
        final tempUsage = Directory.systemTemp.createTempSync(
          'agy-usage-test-',
        );
        addTearDown(() => tempUsage.deleteSync(recursive: true));
        final ledger = _RecordingUsageLedger(recorded);
        UsageLedger.current = ledger;
        addTearDown(() => UsageLedger.current = previousLedger);

        final quotaRequests = <(String id, bool force, String? host)>[];
        final plugins = FakeAntigravityPluginManager(
          onRefreshQuota: (id, {required force, host}) async {
            quotaRequests.add((id, force, host));
            return PluginQuotaSnapshot(
              account: 'alice.smith@example.com',
              groups: [
                PluginQuotaGroup(
                  name: const LocalizedText.plain('Gemini Models'),
                  buckets: [
                    const PluginQuotaBucket(
                      id: 'g5h',
                      window: '5h',
                      name: LocalizedText.plain('5-hour'),
                      remainingFraction: 0.25,
                    ),
                  ],
                ),
              ],
            );
          },
        );
        KernelPluginManager.current = plugins;
        addTearDown(() {
          KernelPluginManager.current = previousPlugins;
          plugins.dispose();
        });

        final raw = <String, Object?>{
          ModelProviders.providersKey: [
            {'id': 'agy', 'name': 'Antigravity', 'protocol': 'antigravity-cli'},
          ],
        };
        final providers = ModelProviders(
          read: (k) => raw[k],
          write: (k, v) async => raw[k] = v,
        );
        addTearDown(providers.dispose);

        final launches = <ClaudeLaunch>[];
        final cli = FakeCli();
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          const KernelContext(
            cwd: 'ssh://dev/home/me/app',
            settings: {'model': '@agy/gemini-3-pro'},
          ),
          providers: providers,
          start: (launch) async {
            launches.add(launch);
            return cli;
          },
        );
        addTearDown(kernel.dispose);
        final transcript = Transcript();
        kernel.events.listen(transcript.apply);

        expect(kernel.model.selected, '@plugin:antigravity/gemini-3-pro');

        await kernel.refreshUsage(force: true);
        await pumpEventQueue();
        // Since plugins run locally over remote MCP, quota is shared (host: null).
        expect(quotaRequests, [('antigravity', true, null)]);
        expect(kernel.usageAccount, 'al***th@example.com');
        expect(kernel.accountLimits, hasLength(1));
        expect(kernel.accountLimits.single.utilization, closeTo(0.75, 0.001));

        // Sending a turn records subagent + turn usage via AgyUsageMeter.
        kernel.send(const KernelTurn(id: 'u1', text: 'hello'));
        await pumpEventQueue();
        expect(launches.single.pluginId, 'antigravity');
        cli.push({
          'type': 'system',
          'subtype': 'agy_subagent_usage',
          'conv_id': 'c1',
          'step_index': 1,
          'model': 'gemini-3-pro',
          'input_tokens': 100,
          'output_tokens': 25,
        });
        cli.push({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'usage': {'input_tokens': 500, 'output_tokens': 120},
        });
        await pumpEventQueue();

        expect(recorded.map((c) => c.protocol).toList(), ['agy', 'agy']);
        expect(recorded.first.requestClass, UsageClass.subagent);
        expect(recorded.first.input, 100);
        expect(recorded.last.provider, 'antigravity');
        expect(recorded.last.input, 500);
        expect(recorded.last.output, 120);
      },
    );

    test('remote plugin failures leave RemotePluginSetups idle because '
        'plugins run locally over remote MCP', () async {
      final previousPlugins = KernelPluginManager.current;
      KernelPluginManager.current = FakeAntigravityPluginManager();
      addTearDown(() => KernelPluginManager.current = previousPlugins);

      Future<PluginSetupStage> runCase(
        String host, {
        required Future<ClaudeCodeTransport> Function(ClaudeLaunch launch)
        start,
        Future<void> Function(ClaudeCodeKernel kernel)? afterSend,
      }) async {
        addTearDown(() => RemotePluginSetups.instance.disposeHost(host));
        final kernel = ClaudeCodeKernel(
          MockKernels.claudeCode,
          KernelContext(
            cwd: 'ssh://$host/home/me/app',
            settings: const {'model': '@plugin:antigravity/gemini-3-pro'},
          ),
          providers: ModelProviders.memory(),
          start: start,
        );
        addTearDown(kernel.dispose);
        kernel.send(const KernelTurn(id: 't1', text: 'hi'));
        await pumpEventQueue();
        if (afterSend != null) {
          await afterSend(kernel);
          await pumpEventQueue();
        }
        return RemotePluginSetups.instance.of(host, 'antigravity').stage;
      }

      // ControlError on initialize refusal (lazy claude-stream launch).
      expect(
        await runCase(
          'ctrl-missing',
          start: (_) async => _ErrorInitCli(
            'Antigravity is not installed. Install it in Plugins.',
          ),
        ),
        PluginSetupStage.idle,
      );
      expect(
        await runCase(
          'ctrl-auth',
          start: (_) async => _ErrorInitCli('Authentication required'),
        ),
        PluginSetupStage.idle,
      );

      // ClaudeUnavailable carrying "not installed" in detail.
      expect(
        await runCase(
          'unavail-detail',
          start: (_) => Future.error(
            const ClaudeUnavailable(
              'Antigravity did not start',
              detail: 'Binary is not installed on remote host',
            ),
          ),
        ),
        PluginSetupStage.idle,
      );

      // Error result during a turn.
      final resInstallCli = FakeCli();
      expect(
        await runCase(
          'res-missing',
          start: (_) async => resInstallCli,
          afterSend: (_) async => resInstallCli.push({
            'type': 'result',
            'subtype': 'error_during_execution',
            'is_error': true,
            'result': 'Antigravity is not installed.',
          }),
        ),
        PluginSetupStage.idle,
      );
      final resAuthCli = FakeCli();
      expect(
        await runCase(
          'res-auth',
          start: (_) async => resAuthCli,
          afterSend: (_) async => resAuthCli.push({
            'type': 'result',
            'subtype': 'error_during_execution',
            'is_error': true,
            'result': 'Please sign in to continue.',
          }),
        ),
        PluginSetupStage.idle,
      );

      // Unexpected process exit.
      final exitInstallCli = FakeCli();
      expect(
        await runCase(
          'exit-missing',
          start: (_) async => exitInstallCli,
          afterSend: (_) async => exitInstallCli.push({
            'type': ClaudeExit.type,
            'code': 1,
            'stderr': 'Antigravity is not installed',
          }),
        ),
        PluginSetupStage.idle,
      );
      final exitAuthCli = FakeCli();
      expect(
        await runCase(
          'exit-auth',
          start: (_) async => exitAuthCli,
          afterSend: (_) async => exitAuthCli.push({
            'type': ClaudeExit.type,
            'code': 1,
            'stderr': 'Error: not logged in',
          }),
        ),
        PluginSetupStage.idle,
      );
    });

    test('ClaudeStorage.delete calls forgetSession for antigravity-session and '
        'kernel-session markers only', () async {
      final previous = KernelPluginManager.current;
      final forgotten = <Map<String, Object?>>[];
      KernelPluginManager.current = FakeAntigravityPluginManager(
        onForgetSession:
            (id, {required sessionId, remoteSessionId, cwd}) async {
              forgotten.add({
                'id': id,
                'sessionId': sessionId,
                'remoteSessionId': remoteSessionId,
              });
            },
      );
      addTearDown(() => KernelPluginManager.current = previous);

      final dir = Directory.systemTemp.createTempSync('claude-storage-forget-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final proj = Directory(p.join(dir.path, 'projects', 'p1'))
        ..createSync(recursive: true);
      File(p.join(proj.path, 's-linked.jsonl')).writeAsStringSync(
        [
          jsonEncode({'type': 'antigravity-session', 'agySessionId': 'agy-1'}),
          jsonEncode({
            'type': 'kernel-session',
            'kernelId': 'codex',
            'remoteSessionId': 'cdx-2',
          }),
        ].join('\n'),
      );
      File(p.join(proj.path, 's-plain.jsonl')).writeAsStringSync(
        jsonEncode({
          'type': 'user',
          'message': {'content': 'hi'},
        }),
      );

      final storage = ClaudeStorage(
        configDir: dir.path,
        cacheFile: p.join(dir.path, 'cache.json'),
      );
      await storage.delete('s-plain');
      expect(forgotten, isEmpty);

      await storage.delete('s-linked');
      expect(forgotten, [
        {
          'id': 'antigravity',
          'sessionId': 's-linked',
          'remoteSessionId': 'agy-1',
        },
        {'id': 'codex', 'sessionId': 's-linked', 'remoteSessionId': 'cdx-2'},
      ]);
      expect(File(p.join(proj.path, 's-linked.jsonl')).existsSync(), isFalse);
    });

    test('IoKernelPluginManager does not route remote cwd RPCs through '
        'remoteBridge because plugins run locally', () async {
      final temp = Directory.systemTemp.createTempSync('kpm-remote-route-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final kernelsDir = p.join(temp.path, 'kernels');
      final pluginDir = Directory(
        p.join(kernelsDir, 'installed', 'antigravity'),
      )..createSync(recursive: true);
      File(p.join(pluginDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': '@baocode/kernel-antigravity',
          'version': '0.1.0',
          'main': './src/index.ts',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'antigravity',
            'label': 'Antigravity',
            'description': 'Antigravity',
            'entry': './src/index.ts',
            'protocolMode': 'claude-stream',
            'supportsRemote': true,
            'capabilities': [
              'model',
              'swarm',
              'subagents',
              'auxiliary',
              'remote',
              'claudeStream',
            ],
          },
        }),
      );
      File(p.join(kernelsDir, 'installed.json')).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'plugins': [
            FakeAntigravityPluginManager.defaultAntigravityRecord.toJson(),
          ],
        }),
      );

      final bridge = _FakeRemoteBridge();
      final localRpcCalls = <(String method, Map<String, Object?> params)>[];
      final manager = IoKernelPluginManager(
        secrets: MemorySecretStore(),
        kernelsDir: kernelsDir,
        logsDir: p.join(temp.path, 'logs'),
        dataDir: temp.path,
        runtimeAssets: _NoopRuntimeAssets(),
        environment: () async => const {},
        // Keep the test offline/hermetic on CI where Bun is not installed.
        channelFactoryFor: (_) =>
            (_) async => _FakeChannel((method, params) {
              localRpcCalls.add((method, params));
              return switch (method) {
                'plugin/restoreSwarm' => {
                  'snapshot': {'swarmId': 'sw-local', 'title': 'Local'},
                },
                'plugin/readSwarmTranscript' => {
                  'steps': [
                    {'index': 1, 'kind': 'thought', 'summary': 'Local step'},
                  ],
                },
                'plugin/auxiliaryPrompt' => {'text': 'Local answer'},
                'plugin/models' => {
                  'models': [
                    {'id': 'gemini-3-pro', 'label': 'Gemini 3 Pro'},
                  ],
                },
                _ => const {},
              };
            }),
      )..remoteBridge = bridge;
      addTearDown(() async {
        await manager.disposeAll();
        manager.dispose();
      });
      await manager.initialize();

      const remoteCwd = 'ssh://dev/home/me/app';
      final snap = await manager.restoreSwarm(
        'antigravity',
        sessionId: 's1',
        remoteSessionId: 'agy-1',
        cwd: remoteCwd,
      );
      expect(snap?['title'], 'Local');

      final steps = await manager.readSwarmTranscript(
        'antigravity',
        conversationId: 'c1',
        cwd: remoteCwd,
      );
      expect(steps, hasLength(1));

      await manager.forgetSession(
        'antigravity',
        sessionId: 's1',
        remoteSessionId: 'agy-1',
        cwd: remoteCwd,
      );

      final aux = await manager.auxiliaryPrompt(
        'antigravity',
        prompt: 'hi',
        cwd: remoteCwd,
      );
      expect(aux, 'Local answer');

      await manager.warmPlugin('antigravity', cwd: remoteCwd);
      await manager.refreshPluginModels('antigravity', cwd: remoteCwd);

      expect(bridge.opened, isEmpty);
      expect(bridge.rpcCalls, isEmpty);
      expect(localRpcCalls.map((c) => c.$1).toList(), [
        'plugin/restoreSwarm',
        'plugin/readSwarmTranscript',
        'plugin/forgetSession',
        'plugin/auxiliaryPrompt',
        'plugin/warm',
        'plugin/models',
      ]);
      for (final call in localRpcCalls.take(5)) {
        expect(call.$2['cwd'], isNull, reason: call.$1);
      }
      expect(manager.cachedModelsOf('antigravity').map((m) => m.id).toList(), [
        'gemini-3-pro',
      ]);
      expect(manager.cachedModelsOf('antigravity', host: 'dev'), isEmpty);
    });
  });
}

class _ErrorInitCli extends FakeCli {
  _ErrorInitCli(this.initializeError);

  final String initializeError;

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request' &&
        (message['request'] as Map)['subtype'] == 'initialize') {
      written.add(message);
      push({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': message['request_id'],
          'error': initializeError,
        },
      });
      return;
    }
    super.write(message);
  }
}

class _RecordingUsageLedger extends UsageLedger {
  _RecordingUsageLedger(this.calls) : super(MemoryUsageStorage());

  final List<UsageCall> calls;

  @override
  void record(UsageCall call, {Object? trace}) {
    calls.add(call);
  }
}
