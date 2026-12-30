import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;
import 'package:bao_remote/protocol.dart' show RpcCancelled, RpcError;
import 'package:baocode/customize/customization_disk.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_kernel.dart';
import 'package:baocode/kernel/plugins/plugin_process.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/kernel/plugins/plugin_tools.dart';
import 'package:baocode/kernel/plugins/plugin_transport_factory.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/platform/child_process_registry.dart';
import 'package:flutter/material.dart' show Icons, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// In-memory [PluginTransportChannel] with a tiny JSON-RPC responder helper.
class _MockChannel implements PluginTransportChannel {
  _MockChannel({this.onFrame});

  final FutureOr<void> Function(_MockChannel channel, Map<String, Object?> msg)?
  onFrame;

  final StreamController<String> _stdout = StreamController<String>();
  final StreamController<String> _stderr = StreamController<String>();
  final Completer<int> _exit = Completer<int>();
  final List<Map<String, Object?>> received = [];
  final Map<Object, Completer<Map<String, Object?>>> _hostPending = {};
  int _nextHostId = 1000;
  bool closed = false;

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  void sendFrame(Map<String, Object?> frame) {
    if (!_stdout.isClosed) _stdout.add(jsonEncode(frame));
  }

  void sendResult(Object id, Object? result) =>
      sendFrame({'jsonrpc': '2.0', 'id': id, 'result': result});

  void sendError(Object id, int code, String message) => sendFrame({
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  });

  void sendNotification(String method, Object? params) =>
      sendFrame({'jsonrpc': '2.0', 'method': method, 'params': params});

  Future<Map<String, Object?>> callHost(String method, Object? params) {
    final id = ++_nextHostId;
    final completer = Completer<Map<String, Object?>>();
    _hostPending[id] = completer;
    sendFrame({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return completer.future;
  }

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line) as Map<String, Object?>;
    received.add(decoded);
    if (!decoded.containsKey('method') && decoded['id'] != null) {
      final completer = _hostPending.remove(decoded['id']);
      if (completer != null && !completer.isCompleted) {
        completer.complete(decoded);
      }
      return;
    }
    onFrame?.call(this, decoded);
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

class _FakeRuntimeAssets implements PluginRuntimeAssets {
  _FakeRuntimeAssets({
    this.catalogEntries = const [],
    this.bundledSources = const {},
  });

  final List<CatalogEntry> catalogEntries;
  final Map<String, String> bundledSources;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => catalogEntries;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {
    final src = bundledSources[id];
    if (src == null) throw StateError('Missing bundled plugin $id');
    final dest = Directory(destDir)..createSync(recursive: true);
    for (final entity in Directory(src).listSync(recursive: true)) {
      final rel = p.relative(entity.path, from: src);
      final target = p.join(dest.path, rel);
      if (entity is Directory) {
        Directory(target).createSync(recursive: true);
      } else if (entity is File) {
        File(target)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(entity.readAsBytesSync());
      }
    }
  }
}

class _FakeRemoteBridge implements RemotePluginBridge {
  _FakeRemoteBridge({
    required this.channelBuilder,
    this.customTransport,
    this.proxyEnvBuilder,
  });

  final _MockChannel Function(String host, String pluginId) channelBuilder;
  final ClaudeCodeTransport? Function(
    String host,
    String pluginId,
    ClaudeLaunch launch,
  )?
  customTransport;
  final Future<Map<String, String>> Function(String host)? proxyEnvBuilder;

  final List<(String host, String pluginId)> opened = [];
  final List<(String host, PluginDownloadAssetRequest req)> downloads = [];
  final List<(String host, int port)> forwards = [];
  final List<String> closedForwards = [];
  final List<String?> disposedHosts = [];

  @override
  Future<RemotePluginLaunch> openChannel(
    String host,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    opened.add((host, pluginId));
    return RemotePluginLaunch(
      channel: channelBuilder(host, pluginId),
      hostInfo: PluginHostInfo(
        isRemote: true,
        hostName: host,
        platform: 'linux',
        arch: 'x64',
      ),
      dataDir: '/remote/data',
      pluginDataDir: '/remote/data/kernels/data/$pluginId',
      pluginDir: '/remote/data/kernels/installed/$pluginId',
      entryPath: 'src/index.ts',
    );
  }

  @override
  Future<PluginDownloadAssetResult> downloadAsset(
    String host,
    PluginDownloadAssetRequest request, {
    void Function(double? progress)? onProgress,
  }) async {
    downloads.add((host, request));
    return (path: request.destPath, size: 1234);
  }

  @override
  Future<PluginLoopbackForward> forwardLoopback(
    String host,
    int remotePort,
  ) async {
    forwards.add((host, remotePort));
    return (localPort: 45000 + forwards.length, id: 'fwd-${forwards.length}');
  }

  @override
  Future<void> closeLoopback(String id) async {
    closedForwards.add(id);
  }

  @override
  Future<Map<String, String>> proxyEnvironment(String host) async =>
      await proxyEnvBuilder?.call(host) ?? const {};

  @override
  Future<ClaudeCodeTransport?> startTransport(
    String host,
    String pluginId,
    ClaudeLaunch launch,
  ) async => customTransport?.call(host, pluginId, launch);

  @override
  Future<void> dispose([String? host]) async {
    disposedHosts.add(host);
  }
}

class _FakeRemoteDisk implements CustomizationDisk {
  _FakeRemoteDisk(this.root);

  final String root;

  @override
  bool get isLocal => false;

  @override
  p.Context get paths => p.context;

  @override
  Future<String> configDir() async => root;

  @override
  Future<String?> homeDir() async => p.dirname(root);

  @override
  Future<String?> read(String path) async =>
      File(path).existsSync() ? File(path).readAsStringSync() : null;

  @override
  Future<List<({String path, bool directory})>> children(String dir) async =>
      Directory(dir).existsSync()
      ? [
          for (final e in Directory(dir).listSync())
            (path: e.path, directory: e is Directory),
        ]
      : const [];

  @override
  Future<bool?> isDirectory(String path) async => Directory(path).existsSync()
      ? true
      : (File(path).existsSync() ? false : null);

  @override
  Future<void> write(String path, String text) async {}

  @override
  Future<void> delete(String path) async {}
}

class _FailingBunRuntime extends BunRuntime {
  _FailingBunRuntime(this.errorMessage, {this.errorDetail});

  final String errorMessage;
  final String? errorDetail;

  @override
  BunInstall? get current => null;

  @override
  bool get downloading => false;

  @override
  double get progress => 0;

  @override
  String? get error => null;

  @override
  String? configuredPath;

  @override
  Future<BunInstall?> detect() async => null;

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) => Future.error(PluginInstallException(errorMessage, detail: errorDetail));

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      ensureInstalled(onProgress: onProgress);
}

class _RealHttpOverrides extends HttpOverrides {}

class _StubTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _out.done;

  @override
  void write(Map<String, Object?> message) {}

  @override
  void close() {
    if (!_out.isClosed) _out.close();
  }
}

String? _locateBun() {
  for (final candidate in [
    ?Platform.environment['BUN'],
    '/Users/leokun/.bun/bin/bun',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

Directory _writePkg(
  Directory parent,
  String name,
  Map<String, Object?> pkg, {
  Map<String, String> files = const {},
}) {
  final dir = Directory(p.join(parent.path, name))..createSync(recursive: true);
  File(p.join(dir.path, 'package.json')).writeAsStringSync(jsonEncode(pkg));
  for (final MapEntry(:key, :value) in files.entries) {
    final file = File(p.join(dir.path, key));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(value);
  }
  return dir;
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plugin_proto_v2_');
  });

  tearDown(() async {
    KernelPluginManager.current = null;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('LocalizedText & v2 manifest', () {
    test('resolves exact tag, prefix, en fallback, first entry, and %key%', () {
      final map = LocalizedText.parse({
        'en': 'Hello',
        'zh': '你好',
        'zh_Hans': '简体你好',
        'vi': 'Xin chào',
      });
      expect(map.resolve('zh-Hans'), '简体你好');
      expect(map.resolve('zh_hans'), '简体你好');
      expect(map.resolve('zh-Hans-CN'), '简体你好');
      expect(map.resolve('zh-TW'), '你好');
      expect(map.resolve('vi-VN'), 'Xin chào');
      expect(map.resolve('fr-FR'), 'Hello');
      expect(map.fallback, 'Hello');
      expect(map.toJson(), isA<Map<String, String>>());

      final plain = LocalizedText.parse('Plain');
      expect(plain.resolve('zh'), 'Plain');
      expect(plain.toJson(), 'Plain');
      expect(plain.isNotEmpty, isTrue);
      expect(plain, const LocalizedText({'en': 'Plain'}));
      expect(plain.hashCode, const LocalizedText({'en': 'Plain'}).hashCode);

      final noEn = LocalizedText.parse({'fr': 'Bonjour', 'de': 'Hallo'});
      expect(noEn.resolve('es'), 'Bonjour');

      expect(LocalizedText.parse('   ').isEmpty, isTrue);
      expect(LocalizedText.empty.toJson(), '');

      final fromKey = LocalizedText.parse(
        '%greeting%',
        locales: {
          'en': {'greeting': 'Hi'},
          'zh_CN': {'greeting': '嗨'},
        },
      );
      expect(fromKey.resolve('zh-cn'), '嗨');
      expect(fromKey.resolve('en'), 'Hi');

      final unresolved = LocalizedText.parse(
        '%missing%',
        locales: {
          'en': {'greeting': 'Hi'},
        },
      );
      expect(unresolved.fallback, '%missing%');
    });

    test('loads locales/*.json skipping symlinks, >256KB, and bad names', () {
      final pkgDir = _writePkg(
        temp,
        'loc-plugin',
        {
          'name': 'loc-plugin',
          'version': '1.0.0',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'loc-plugin',
            'label': '%title%',
            'description': {'en': 'English', 'zh': '中文'},
            'entry': './src/index.ts',
            'protocolMode': 'claude-stream',
            'supportsRemote': true,
            'legacyKernelIds': ['loc-legacy', 'claude-code'],
            'skillsDir': './skills',
            'mcpServers': {
              'docs': {'command': 'docs-mcp'},
            },
            'actions': [
              {
                'id': 'signIn',
                'label': '%signIn%',
                'style': 'primary',
                'confirm': {'en': 'Sure?', 'vi': 'Chắc không?'},
              },
            ],
            'cli': {'binary': 'loc', 'loginHint': '%login%'},
            'configSchema': {
              'mode': {
                'type': 'enum',
                'title': '%modeTitle%',
                'group': {'en': 'General', 'zh': '通用'},
                'enum': ['', 'fast'],
                'enumLabels': {
                  '': {'en': 'Default', 'zh': '默认'},
                  'fast': '%fast%',
                },
              },
            },
          },
        },
        files: {
          'src/index.ts': 'export default {};',
          'locales/en.json': jsonEncode({
            'title': 'Localized',
            'signIn': 'Sign in',
            'login': 'Run loc login',
            'modeTitle': 'Mode',
            'fast': 'Fast',
          }),
          'locales/zh.json': jsonEncode({
            'title': '本地化插件',
            'signIn': '登录',
            'login': '运行 loc login',
            'modeTitle': '模式',
            'fast': '快速',
          }),
          'locales/bad.name.json': jsonEncode({'title': 'IGNORED'}),
          'locales/big.json': '{"title":"${'x' * (260 * 1024)}"}',
        },
      );
      final outside = File(p.join(temp.path, 'outside.json'))
        ..writeAsStringSync(jsonEncode({'title': 'SYMLINK'}));
      Link(p.join(pkgDir.path, 'locales', 'fr.json')).createSync(outside.path);

      final pkg = jsonDecode(
        File(p.join(pkgDir.path, 'package.json')).readAsStringSync(),
      ) as Map<String, Object?>;
      final manifest = KernelPluginManifest.parse(pkg, packageDir: pkgDir.path);
      expect(manifest.apiVersion, 2);
      expect(manifest.label, 'Localized');
      expect(manifest.labelFor('zh'), '本地化插件');
      expect(manifest.labelFor('fr'), 'Localized'); // symlink skipped
      expect(manifest.labelFor('big'), 'Localized'); // >256 KB skipped
      expect(manifest.descriptionFor('zh'), '中文');
      expect(manifest.cli?.loginHintFor('zh'), '运行 loc login');
      expect(manifest.protocolMode, 'claude-stream');
      expect(manifest.supportsRemote, isTrue);
      expect(manifest.legacyKernelIds, ['loc-legacy']); // claude-code dropped
      expect(manifest.skillsDir, 'skills');
      expect(manifest.mcpServers.keys, ['docs']);
      expect(manifest.actions.single.id, 'signIn');
      expect(manifest.actions.single.label.resolve('zh'), '登录');
      expect(manifest.actions.single.confirm?.resolve('vi'), 'Chắc không?');

      final field = manifest.configSchema.single;
      expect(field.titleFor('zh'), '模式');
      expect(field.groupFor('zh'), '通用');
      expect(field.enumLabelFor('', 'zh'), '默认');
      expect(field.enumLabelFor('fast', 'zh'), '快速');
      expect(field.enumLabelFor('unknown', 'en'), 'unknown');

      // Round-trip through JSON cache.
      final restored = KernelPluginManifest.fromJson(manifest.toJson());
      expect(restored.labelFor('zh'), '本地化插件');
      expect(restored.protocolMode, 'claude-stream');
      expect(restored.supportsRemote, isTrue);
      expect(restored.legacyKernelIds, ['loc-legacy']);
      expect(restored.skillsDir, 'skills');
      expect(restored.actions.single, manifest.actions.single);
      expect(restored.configSchema.single.enumLabelFor('', 'zh'), '默认');

      // Rejects invalid protocolMode and escaping skillsDir.
      expect(
        () => KernelPluginManifest.parse({
          ...pkg,
          'baocode': {...(pkg['baocode']! as Map), 'protocolMode': 'bogus'},
        }),
        throwsFormatException,
      );
      expect(
        () => KernelPluginManifest.parse({
          ...pkg,
          'baocode': {...(pkg['baocode']! as Map), 'skillsDir': '../escape'},
        }),
        throwsFormatException,
      );
    });

    test('CatalogEntry round-trips localized fields and v2 flags', () {
      final entry = CatalogEntry.fromJson({
        'id': 'antigravity',
        'label': {'en': 'Antigravity', 'zh': 'Antigravity 助手'},
        'description': {'en': 'Desc', 'vi': 'Mô tả'},
        'source': 'bundled:antigravity',
        'bundled': true,
        'supportsRemote': true,
        'protocolMode': 'claude-stream',
        'legacyKernelIds': ['antigravity-acp'],
      });
      expect(entry.labelFor('zh'), 'Antigravity 助手');
      expect(entry.descriptionFor('vi'), 'Mô tả');
      expect(entry.supportsRemote, isTrue);
      expect(entry.protocolMode, 'claude-stream');
      expect(entry.legacyKernelIds, ['antigravity-acp']);

      final restored = CatalogEntry.fromJson(entry.toJson());
      expect(restored.labelFor('zh'), 'Antigravity 助手');
      expect(restored.supportsRemote, isTrue);
      expect(restored.protocolMode, 'claude-stream');
      expect(restored.legacyKernelIds, ['antigravity-acp']);
    });
  });

  group('plugin_status models', () {
    test('round-trips quota, status panel, and model list equality', () {
      final quota = PluginQuotaSnapshot.fromJson({
        'account': 'al***@example.com',
        'updatedAt': 1700000000000,
        'groups': [
          {
            'name': {'en': 'Gemini', 'zh': 'Gemini 模型'},
            'buckets': [
              {
                'id': '5h',
                'window': '5h',
                'name': '5-hour',
                'remainingFraction': 0.25,
                'resetTime': '2026-12-17T05:00:00Z',
              },
              {
                'id': 'wk',
                'window': 'weekly',
                'name': 'Weekly',
                'remainingFraction': 1.5,
              },
            ],
          },
        ],
      });
      expect(quota.groups.single.buckets[0].usedFraction, closeTo(0.75, 1e-9));
      expect(quota.groups.single.buckets[1].remainingFraction, 1.0);
      expect(quota.groups.single.buckets[1].usedFraction, 0.0);
      expect(PluginQuotaSnapshot.fromJson(quota.toJson()), quota);

      final panel = PluginStatusPanel.fromJson({
        'setupStage': 'needsSignIn',
        'setupMessage': {'en': 'Please sign in'},
        'account': null,
        'version': '1.0.0',
        'latestVersion': '1.1.0',
        'cards': [
          {
            'id': 'auth',
            'title': 'Account',
            'badge': {'label': 'Signed out', 'tone': 'warning'},
            'rows': [
              {
                'label': 'User',
                'value': 'None',
                'monospace': true,
                'action': {'id': 'signIn', 'label': 'Sign in'},
              },
            ],
            'progress': {'value': 0.5, 'label': 'Halfway'},
            'banner': {'tone': 'info', 'message': 'Browser required'},
          },
        ],
      });
      expect(panel.setupStage, PluginSetupStage.needsSignIn);
      expect(panel.cards.single.badge?.tone, PluginBadgeTone.warning);
      expect(PluginStatusPanel.fromJson(panel.toJson()), panel);

      expect(
        () => PluginDownloadAssetRequest.fromJson({
          'url': 'file:///etc/passwd',
          'destPath': '/tmp/x',
        }),
        throwsFormatException,
      );
    });
  });

  group('PluginProcess + PluginTransportChannel v2 RPCs', () {
    test('status probe does not idle out a concurrent plugin action', () async {
      final process = PluginProcess(
        pluginId: 'demo',
        pluginDir: '/pkg',
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        idleTtl: const Duration(milliseconds: 20),
        channelFactory: (_) async => _MockChannel(
          onFrame: (ch, msg) {
            final id = msg['id'];
            if (id == null || msg['method'] == 'plugin/action') return;
            ch.sendResult(id, {'protocolVersion': 2, 'setupStage': 'ready'});
          },
        ),
      );
      addTearDown(process.stop);
      final cancel = Completer<void>();
      final action = expectLater(
        process.runAction('slow', cancel: cancel.future),
        throwsA(isA<RpcCancelled>()),
      );
      await process.getStatus();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(process.isRunning, isTrue);
      cancel.complete();
      await action;
    });

    test(
      r'handles v2 RPCs, $/cancel, secret key validation, and host callbacks',
      () async {
        final secrets = <String, String>{};
        final progressEvents = <PluginActionProgress>[];
        final quotaEvents = <PluginQuotaSnapshot?>[];
        final statusEvents = <PluginStatusPanel>[];
        final modelEvents = <PluginModelListResult>[];
        final streamMessages = <Map<String, Object?>>[];
        final storeNotes = <(String, String, Map<String, Object?>)>[];
        final cancelledIds = <Object?>[];
        final closedLoopbacks = <String>[];
        Map<String, Object?>? initParams;
        late _MockChannel channel;

        final process = PluginProcess(
          pluginId: 'demo',
          pluginDir: '/pkg',
          entryPath: 'src/index.ts',
          pluginDataDir: p.join(temp.path, 'data'),
          logsDir: p.join(temp.path, 'logs'),
          hostInfo: const PluginHostInfo(
            isRemote: true,
            hostName: 'devbox',
            platform: 'linux',
            arch: 'x64',
          ),
          channelFactory: (_) async {
            channel = _MockChannel(
              onFrame: (ch, msg) {
                final id = msg['id'];
                final method = msg['method'];
                final params = msg['params'] as Map<String, Object?>?;
                if (method == r'$/cancel') {
                  cancelledIds.add(params?['id']);
                  return;
                }
                if (id == null) return;
                switch (method) {
                  case 'initialize':
                    initParams = params;
                    ch.sendResult(id, {
                      'protocolVersion': 2,
                      'capabilities': ['statusPanel', 'quota'],
                    });
                  case 'plugin/status':
                    ch.sendResult(id, {
                      'setupStage': 'ready',
                      'cards': const <Object?>[],
                    });
                  case 'plugin/action':
                    if (params?['actionId'] == 'slow') {
                      // Hold open until cancelled.
                      return;
                    }
                    ch.sendResult(id, {
                      'ok': true,
                      'message': 'done',
                      'refreshStatus': true,
                    });
                  case 'plugin/models':
                    ch.sendResult(id, {
                      'models': [
                        {'id': 'm1', 'label': 'Model 1'},
                      ],
                      'defaultEfforts': [
                        {'id': 'high', 'label': 'High'},
                      ],
                      'account': 'u@example.com',
                    });
                  case 'plugin/quota':
                    ch.sendResult(id, {
                      'account': 'u@example.com',
                      'groups': [],
                    });
                  case 'plugin/auxiliaryPrompt':
                    ch.sendResult(id, {
                      'text': 'Title',
                      'usage': {'out': 2},
                    });
                  case 'plugin/forgetSession':
                  case 'plugin/warm':
                  case 'session/rawMessage':
                    ch.sendResult(id, {'ok': true});
                  case 'plugin/syncCredentials':
                    ch.sendResult(id, {'changed': true, 'switched': true});
                  case 'plugin/restoreSwarm':
                    ch.sendResult(id, {
                      'snapshot': {'sessionId': 's1'},
                    });
                  case 'plugin/readSwarmTranscript':
                    ch.sendResult(id, {
                      'steps': [
                        {'kind': 'thought'},
                      ],
                    });
                  case 'plugin/exportLocalCredentials':
                    ch.sendResult(id, {
                      'credentials': {'token': 'abc'},
                    });
                  case 'session/rawControl':
                    ch.sendResult(id, {
                      'response': {'mode': 'plan'},
                    });
                  case 'session/contextUsage':
                    ch.sendResult(id, {
                      'usage': {'maxTokens': 1000, 'totalTokens': 200},
                    });
                  case 'shutdown':
                    ch.sendResult(id, {'ok': true});
                }
              },
            );
            return channel;
          },
          onGetSecret: (key) async => secrets[key],
          onSetSecret: (key, value) async => secrets[key] = value,
          onDeleteSecret: (key) async => secrets.remove(key),
          onPromptInput: (req) async => 'typed:${req.title.fallback}',
          onPromptForm: (req) async {
            if (req.title.fallback == 'Cancel') return null;
            return {
              'modelId': 'gpt-4o',
              'apiKey': 'sk-never-logged-secret',
              'maxTokens': 8192,
              'supportsTools': true,
              'protocol': 'openai-chat',
              'extra': 'should-be-dropped',
            };
          },
          onDownloadAsset: (req) async => (path: req.destPath, size: 42),
          onForwardLoopback: (port) async => (localPort: port + 1, id: 'l1'),
          onCloseLoopback: (id) async => closedLoopbacks.add(id),
          onReadLocalCredentials: () async => const {'k': 'v'},
          onMcpCall: (server, msg) async => {'server': server, 'id': msg['id']},
          onStoreNote: (inst, op, entry) => storeNotes.add((inst, op, entry)),
          onReadStoreChain: (inst) async => (
            chain: [
              {'uuid': 'u1'},
            ],
            extras: null,
            file: '/tmp/s.jsonl',
            sessionId: inst,
            leaf: 'u1',
          ),
          onActionProgress: progressEvents.add,
          onQuotaUpdated: quotaEvents.add,
          onStatusUpdated: statusEvents.add,
          onModelsUpdated: modelEvents.add,
        );
        addTearDown(process.stop);

        process.attachSession(
          'inst-1',
          PluginSessionHooks(
            onEvent: (_) {},
            onState: (_) {},
            onProcessExit: (_, _) {},
            onStream: streamMessages.add,
          ),
        );

        await process.ensureStarted();
        expect(process.negotiatedProtocolVersion, 2);
        expect(initParams?['protocolVersion'], 2);
        expect((initParams?['hostInfo'] as Map?)?['hostName'], 'devbox');

        expect((await process.getStatus())?.setupStage, PluginSetupStage.ready);
        expect((await process.runAction('fast')).refreshStatus, isTrue);
        final cancel = Completer<void>();
        final slow = process.runAction('slow', cancel: cancel.future);
        await Future<void>.delayed(Duration.zero);
        cancel.complete();
        await expectLater(slow, throwsA(isA<RpcCancelled>()));
        expect(cancelledIds, isNotEmpty);

        final models = await process.getModels(refresh: true);
        expect(models?.models.single.id, 'm1');
        expect(models?.allEffortsByModel['*']?.single.id, 'high');
        expect(
          (await process.getQuota(refresh: true))?.account,
          'u@example.com',
        );
        expect((await process.auxiliaryPrompt(prompt: 'hi'))?.text, 'Title');
        await process.forgetSession(sessionId: 's1', remoteSessionId: 'r1');
        expect((await process.syncCredentials())?.switched, isTrue);
        await process.warm(cwd: '/tmp');
        expect(
          (await process.restoreSwarm(sessionId: 's1'))?['sessionId'],
          's1',
        );
        expect(
          await process.readSwarmTranscript(conversationId: 'c1'),
          hasLength(1),
        );
        expect((await process.exportLocalCredentials())?['token'], 'abc');
        expect(
          (await process.rawControl(
            'inst-1',
            'set_permission_mode',
            {},
          ))?['mode'],
          'plan',
        );
        await process.rawMessage('inst-1', {'type': 'user'});
        expect((await process.contextUsage('inst-1'))?['totalTokens'], 200);

        // Host secret handlers + invalid key rejection.
        final badSet = await channel.callHost('host/setSecret', {
          'key': 'bad\nkey',
          'value': 'x',
        });
        expect(badSet['error'], isNotNull);
        final emptyGet = await channel.callHost('host/getSecret', {'key': ''});
        expect(emptyGet['error'], isNotNull);

        await channel.callHost('host/setSecret', {
          'key': 'tok',
          'value': 's3cr3t',
        });
        expect(
          ((await channel.callHost('host/getSecret', {'key': 'tok'}))['result']
              as Map)['value'],
          's3cr3t',
        );
        await channel.callHost('host/deleteSecret', {'key': 'tok'});
        expect(
          ((await channel.callHost('host/getSecret', {'key': 'tok'}))['result']
              as Map)['value'],
          isNull,
        );

        // Other host requests.
        expect(
          ((await channel.callHost('host/promptInput', {
                'title': 'Code',
              }))['result']
              as Map)['value'],
          'typed:Code',
        );
        final formRes =
            ((await channel.callHost('host/promptForm', {
                      'title': {'en': 'Add Model', 'zh': '添加模型'},
                      'fields': [
                        {
                          'key': 'modelId',
                          'type': 'string',
                          'label': 'Model ID',
                          'required': true,
                        },
                        {
                          'key': 'apiKey',
                          'type': 'string',
                          'label': 'API Key',
                          'secret': true,
                        },
                        {
                          'key': 'maxTokens',
                          'type': 'number',
                          'label': 'Max Tokens',
                          'min': 1,
                          'max': 200000,
                          'integer': true,
                        },
                        {
                          'key': 'supportsTools',
                          'type': 'boolean',
                          'label': 'Tool Call',
                          'defaultValue': true,
                        },
                        {
                          'key': 'protocol',
                          'type': 'enum',
                          'label': 'Protocol',
                          'options': [
                            {'value': 'openai-chat', 'label': 'OpenAI Chat'},
                            {'value': 'anthropic', 'label': 'Anthropic'},
                          ],
                        },
                      ],
                    }))['result']
                    as Map)['values']
                as Map;
        expect(formRes, {
          'modelId': 'gpt-4o',
          'apiKey': 'sk-never-logged-secret',
          'maxTokens': 8192,
          'supportsTools': true,
          'protocol': 'openai-chat',
        });
        expect(formRes.containsKey('extra'), isFalse);
        expect(
          process.recentLogs.join('\n'),
          isNot(contains('sk-never-logged-secret')),
        );
        expect(
          ((await channel.callHost('host/promptForm', {
                'title': 'Cancel',
                'fields': [
                  {'key': 'a', 'type': 'string', 'label': 'A'},
                ],
              }))['result']
              as Map)['values'],
          isNull,
        );
        for (final invalidPayload in [
          {'title': 'Empty', 'fields': <Object>[]},
          {
            'title': 'Proto',
            'fields': [
              {'key': '__proto__', 'type': 'string', 'label': 'Bad'},
            ],
          },
          {
            'title': 'Ctor',
            'fields': [
              {'key': 'constructor', 'type': 'string', 'label': 'Bad'},
            ],
          },
          {
            'title': 'Dup',
            'fields': [
              {'key': 'x', 'type': 'string', 'label': 'X1'},
              {'key': 'x', 'type': 'boolean', 'label': 'X2'},
            ],
          },
          {
            'title': 'BadType',
            'fields': [
              {'key': 'x', 'type': 'date', 'label': 'X'},
            ],
          },
          {
            'title': 'EmptyEnum',
            'fields': [
              {'key': 'e', 'type': 'enum', 'label': 'E', 'options': <Object>[]},
            ],
          },
          {
            'title': 'BadRange',
            'fields': [
              {'key': 'n', 'type': 'number', 'label': 'N', 'min': 10, 'max': 1},
            ],
          },
        ]) {
          final errRes = await channel.callHost(
            'host/promptForm',
            invalidPayload,
          );
          expect(
            errRes['error'],
            isNotNull,
            reason: 'Expected error for $invalidPayload',
          );
        }
        expect(
          ((await channel.callHost('host/downloadAsset', {
                'url': 'https://example.com/a.tgz',
                'destPath': '/remote/a.tgz',
              }))['result']
              as Map)['size'],
          42,
        );
        expect(
          ((await channel.callHost('host/forwardLoopback', {
                'remotePort': 8080,
              }))['result']
              as Map)['localPort'],
          8081,
        );
        await channel.callHost('host/closeLoopback', {'id': 'l1'});
        expect(closedLoopbacks, ['l1']);
        expect(
          ((await channel.callHost('host/readLocalCredentials', {}))['result']
              as Map)['credentials'],
          {'k': 'v'},
        );
        expect(
          ((await channel.callHost('host/mcpCall', {
                'server': 'baocode',
                'message': {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
              }))['result']
              as Map)['response'],
          {'server': 'baocode', 'id': 1},
        );
        expect(
          ((await channel.callHost('host/readStoreChain', {
                'instanceId': 'inst-1',
              }))['result']
              as Map)['leaf'],
          'u1',
        );

        // Notifications (all payload shapes matching runner.ts).
        channel.sendNotification('host/actionProgress', {
          'actionId': 'install',
          'progress': 0.5,
          'message': 'Downloading',
        });
        channel.sendNotification('plugin/quotaUpdated', {
          'quota': {'account': 'a@b.c', 'groups': []},
        });
        channel.sendNotification('plugin/statusUpdated', {
          'status': {'setupStage': 'ready', 'cards': []},
        });
        channel.sendNotification('plugin/modelsUpdated', {
          'result': {
            'models': [
              {'id': 'm2', 'label': 'Model 2'},
            ],
          },
        });
        channel.sendNotification('session/stream', {
          'instanceId': 'inst-1',
          'message': {
            'type': 'assistant',
            'message': {'role': 'assistant'},
          },
        });
        channel.sendNotification('host/storeNote', {
          'instanceId': 'inst-1',
          'op': 'append',
          'entry': {'type': 'user'},
        });
        channel.sendNotification('host/storeNote', {
          'instanceId': 'inst-1',
          'op': 'note',
          'entry': {
            'op': 'rewindTo',
            'entry': {'uuid': 'u1'},
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(progressEvents.single.progress, 0.5);
        expect(quotaEvents.single?.account, 'a@b.c');
        expect(statusEvents.single.setupStage, PluginSetupStage.ready);
        expect(modelEvents.single.models.single.id, 'm2');
        expect(streamMessages.single['type'], 'assistant');
        expect(storeNotes, hasLength(2));
        expect(storeNotes[0].$2, 'append');
        expect(storeNotes[1].$2, 'rewindTo');
      },
    );
  });

  group('PluginClaudeTransport v2', () {
    test('MCP HTTP pass-through, ForeignBrief, legacy agy marker, and claude-stream', () async {
      final sessionFile = p.join(temp.path, 'sess.jsonl');
      final initialStore = SessionStore(
        sessionId: 'sess-1',
        cwd: temp.path,
        file: sessionFile,
      );
      final u0 = initialStore.append({
        'type': 'user',
        'message': {'role': 'user', 'content': 'earlier'},
      });
      initialStore.note({
        'type': 'antigravity-session',
        'agySessionId': 'agy-legacy-9',
        'syncedUuid': u0['uuid'],
      });
      initialStore.append({
        'type': 'user',
        'message': {'role': 'user', 'content': 'unseen'},
      });

      final resumed = SessionStore.resume(
        sessionId: 'sess-1',
        cwd: temp.path,
        file: sessionFile,
      );

      Map<String, Object?>? createParams;
      final rawMessages = <Map<String, Object?>>[];
      late _MockChannel channel;
      final process = PluginProcess(
        pluginId: 'antigravity',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              final method = msg['method'];
              final params = msg['params'] as Map<String, Object?>?;
              if (id == null) return;
              switch (method) {
                case 'initialize':
                  ch.sendResult(id, {'protocolVersion': 2});
                case 'session/create':
                  createParams = params;
                  ch.sendResult(id, {'sessionId': 'agy-legacy-9'});
                case 'session/rawControl':
                  ch.sendResult(id, {
                    'response': {
                      'commands': [],
                      'current_permission_mode': 'default',
                    },
                  });
                case 'session/rawMessage':
                  rawMessages.add(params!['message']! as Map<String, Object?>);
                  ch.sendResult(id, {'ok': true});
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel;
        },
      );
      addTearDown(process.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: temp.path,
          resume: 'sess-1',
          sdkServers: const ['baocode'],
          instructions: 'Workspace rule',
        ),
        pluginId: 'antigravity',
        label: 'Antigravity',
        protocolMode: 'claude-stream',
        legacyKernelIds: const ['antigravity-acp'],
        handoffDir: p.join(temp.path, 'handoff'),
        store: resumed,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        brief: const ForeignBrief(
          text: 'Brief body',
          files: [(path: '/CLAUDE.md', type: 'project', text: 'Be brief')],
          skills: [
            (name: 'ship', text: '- ship: Deploy (/skills/ship/SKILL.md)'),
          ],
        ),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'antigravity',
            label: 'Antigravity',
            icon: Icons.hub_outlined,
            description: 'Agy',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          instanceId: 'inst-agy',
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final mcpRequests = <Map<String, Object?>>[];
      final sub = transport.messages.listen((msg) {
        emitted.add(msg);
        if (msg['type'] == 'control_request') {
          final req = msg['request']! as Map<String, Object?>;
          if (req['subtype'] == 'mcp_message') {
            mcpRequests.add(req);
            transport.write({
              'type': 'control_response',
              'response': {
                'subtype': 'success',
                'request_id': msg['request_id'],
                'response': {
                  'mcp_response': {
                    'jsonrpc': '2.0',
                    'id': (req['message']! as Map)['id'],
                    'result': {
                      'tools': ['ping'],
                    },
                  },
                },
              },
            });
          }
        }
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-1',
        'request': {
          'subtype': 'initialize',
          'sdkMcpServers': ['baocode'],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(createParams, isNotNull);
      expect((createParams!['resume'] as Map?)?['id'], 'agy-legacy-9');
      final brief = createParams!['brief']! as Map<String, Object?>;
      expect(brief['instructions'], 'Workspace rule');
      expect((brief['files'] as List), hasLength(1));
      expect((brief['skills'] as List).single['path'], '/skills/ship/SKILL.md');

      final mcpServers = createParams!['mcpServers']! as List;
      expect(mcpServers, hasLength(1));
      final ep = mcpServers.single as Map<String, Object?>;
      final url = Uri.parse(ep['url']! as String);
      final authHeader = (ep['headers']! as Map)['Authorization']! as String;

      // Unauthorized request rejected (bypass Flutter test's 400 HttpClient mock).
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _RealHttpOverrides(),
      );
      addTearDown(() => client.close(force: true));
      final badReq = await client.postUrl(url);
      badReq.write('{}');
      final badResp = await badReq.close();
      expect(badResp.statusCode, HttpStatus.notFound);
      await badResp.drain<void>();

      // Authorized JSON-RPC POST forwarded to control_request mcp_message.
      final okReq = await client.postUrl(url);
      okReq.headers.set(HttpHeaders.authorizationHeader, authHeader);
      okReq.headers.contentType = ContentType.json;
      okReq.write(
        jsonEncode({'jsonrpc': '2.0', 'id': 7, 'method': 'tools/list'}),
      );
      final okResp = await okReq.close();
      expect(okResp.statusCode, HttpStatus.ok);
      final body =
          jsonDecode(await okResp.transform(utf8.decoder).join()) as Map;
      expect((body['result'] as Map)['tools'], ['ping']);

      // host/mcpCall uses the same bridge.
      final hostMcp = await channel.callHost('host/mcpCall', {
        'server': 'baocode',
        'message': {'jsonrpc': '2.0', 'id': 8, 'method': 'tools/list'},
      });
      expect(
        (((hostMcp['result'] as Map)['response'] as Map)['result']
            as Map)['tools'],
        ['ping'],
      );
      expect(mcpRequests, hasLength(2));
      // MCP control_responses must NOT leak into session/rawMessage.
      expect(rawMessages, isEmpty);

      // Plugin-initiated control_request response routes to session/rawMessage.
      transport.write({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': 'plugin-perm-1',
          'response': {},
        },
      });
      // User message includes _handoff with unseen transcript & syncedUuid.
      transport.write({
        'type': 'user',
        'uuid': 'u-next',
        'message': {'role': 'user', 'content': 'go'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rawMessages, hasLength(2));
      expect(
        (rawMessages[0]['response'] as Map)['request_id'],
        'plugin-perm-1',
      );
      final handoff = rawMessages[1]['_handoff']! as Map<String, Object?>;
      expect(handoff['remoteSessionId'], 'agy-legacy-9');
      expect(handoff['syncedUuid'], u0['uuid']);
      expect(handoff['reminder'], contains('unseen'));
      expect(handoff['transcriptFile'], isA<String>());

      // session/stream stamps kernelId and host/storeNote appends.
      channel.sendNotification('session/stream', {
        'instanceId': 'inst-agy',
        'message': {
          'type': 'assistant',
          'message': {'role': 'assistant', 'content': []},
        },
      });
      channel.sendNotification('host/storeNote', {
        'instanceId': 'inst-agy',
        'op': 'append',
        'entry': {
          'type': 'assistant',
          'uuid': 'a-1',
          'message': {'role': 'assistant', 'content': []},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final assistant = emitted.lastWhere((m) => m['type'] == 'assistant');
      expect(assistant['kernelId'], 'antigravity');
      expect(resumed.leaf, 'a-1');
    });

    test('claude-stream namespaces plugin control_request IDs against host collisions and drops late baocode-* replies', () async {
      late _MockChannel channel;
      final rawMessages = <Map<String, Object?>>[];
      final process = PluginProcess(
        pluginId: 'agy-ctl',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              if (id == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(id, {'protocolVersion': 2});
                case 'session/create':
                  ch.sendResult(id, {'sessionId': 's1'});
                case 'session/rawMessage':
                  rawMessages.add(
                    ((msg['params']! as Map)['message']! as Map)
                        .cast<String, Object?>(),
                  );
                  ch.sendResult(id, {'ok': true});
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel;
        },
      );
      addTearDown(process.stop);

      final store = SessionStore(sessionId: 's-ctl', cwd: temp.path);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, sdkServers: const ['srv']),
        pluginId: 'agy-ctl',
        label: 'AgyCtl',
        protocolMode: 'claude-stream',
        store: store,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        brief: const ForeignBrief(),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'agy-ctl',
            label: 'AgyCtl',
            icon: Icons.hub_outlined,
            description: 'AgyCtl',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          instanceId: 'inst-ctl',
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      // Kick session creation.
      transport.write({
        'type': 'user',
        'uuid': 'u0',
        'message': {'role': 'user', 'content': 'hi'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      rawMessages.clear();

      // Host emits control_request with request_id = 'baocode-1' (via host/mcpCall).
      var mcpDone = false;
      final mcpFuture = channel
          .callHost('host/mcpCall', {
            'instanceId': 'inst-ctl',
            'server': 'srv',
            'message': {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
          })
          .then((res) {
            mcpDone = true;
            return res;
          });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final hostReq = emitted.lastWhere(
        (m) =>
            m['type'] == 'control_request' &&
            (m['request'] as Map?)?['subtype'] == 'mcp_message',
      );
      expect(hostReq['request_id'], 'baocode-1');

      // Plugin emits concurrent control_request ALSO using 'baocode-1'.
      channel.sendNotification('session/stream', {
        'instanceId': 'inst-ctl',
        'message': {
          'type': 'control_request',
          'request_id': 'baocode-1',
          'request': {'subtype': 'can_use_tool', 'tool_name': 'Bash'},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final pluginReq = emitted.lastWhere(
        (m) =>
            m['type'] == 'control_request' &&
            (m['request'] as Map?)?['subtype'] == 'can_use_tool',
      );
      final wireId = pluginReq['request_id']! as String;
      expect(wireId, startsWith('plugin-ctl-'));
      expect(wireId, isNot('baocode-1'));

      // Answer plugin request first: restored to 'baocode-1' in rawMessage; host MCP stays pending.
      transport.write({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': wireId,
          'response': {'behavior': 'allow'},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(mcpDone, isFalse);
      expect(rawMessages, hasLength(1));
      expect(
        (rawMessages.single['response']! as Map)['request_id'],
        'baocode-1',
      );
      expect(
        ((rawMessages.single['response']! as Map)['response']!
            as Map)['behavior'],
        'allow',
      );

      // Answer host MCP request: resolves mcpFuture without leaking into rawMessage.
      transport.write({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': 'baocode-1',
          'response': {
            'mcp_response': {
              'jsonrpc': '2.0',
              'id': 1,
              'result': {'ok': true},
            },
          },
        },
      });
      final mcpRes = await mcpFuture;
      expect(
        (((mcpRes['result']! as Map)['response']! as Map)['result']!
            as Map)['ok'],
        isTrue,
      );

      // Late/duplicate response for a settled/timed-out host request does not leak.
      transport.write({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': 'baocode-1',
          'response': {},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(rawMessages, hasLength(1));
    });

    test('remote claude-stream omits loopback mcpServers and desktop _handoff.sessionFile', () async {
      Map<String, Object?>? createParams;
      final rawMessages = <Map<String, Object?>>[];
      final process = PluginProcess(
        pluginId: 'agy-rem',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async => _MockChannel(
          onFrame: (ch, msg) {
            final id = msg['id'];
            if (id == null) return;
            switch (msg['method']) {
              case 'initialize':
                ch.sendResult(id, {'protocolVersion': 2});
              case 'session/create':
                createParams = (msg['params']! as Map).cast<String, Object?>();
                ch.sendResult(id, {'sessionId': 's-rem'});
              case 'session/rawMessage':
                rawMessages.add(
                  ((msg['params']! as Map)['message']! as Map)
                      .cast<String, Object?>(),
                );
                ch.sendResult(id, {'ok': true});
              case 'session/dispose':
              case 'shutdown':
                ch.sendResult(id, {'ok': true});
            }
          },
        ),
      );
      addTearDown(process.stop);

      final localSessionFile = p.join(
        temp.path,
        'desktop-secret-session.jsonl',
      );
      final store = SessionStore(
        sessionId: 's-rem',
        cwd: '/remote/work',
        file: localSessionFile,
      );
      store.append({
        'type': 'user',
        'message': {'role': 'user', 'content': 'prior turn'},
      });
      expect(File(localSessionFile).existsSync(), isTrue);

      final transport = await PluginClaudeTransport.start(
        const ClaudeLaunch(cwd: '/remote/work', sdkServers: ['desktop-mcp']),
        pluginId: 'agy-rem',
        label: 'AgyRem',
        protocolMode: 'claude-stream',
        isRemote: true,
        store: store,
        brief: const ForeignBrief(),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'agy-rem',
            label: 'AgyRem',
            icon: Icons.hub_outlined,
            description: 'AgyRem',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          instanceId: 'inst-rem',
        ),
      );
      addTearDown(transport.close);

      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'hello remote'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(createParams, isNotNull);
      expect(createParams!.containsKey('mcpServers'), isFalse);
      expect(createParams!['sdkServers'], ['desktop-mcp']);
      final handoff = rawMessages.single['_handoff']! as Map<String, Object?>;
      expect(handoff.containsKey('sessionFile'), isFalse);
      expect(handoff.containsKey('transcriptFile'), isFalse);
      expect(handoff['reminder'] as String?, isNot(contains(localSessionFile)));
    });

    test('PluginProcess.stop() mid-turn ends claude-stream turn cleanly, avoids passive respawn, and rebinds to fresh process on next turn', () async {
      var process1Starts = 0;
      var process2Starts = 0;
      late _MockChannel channel1;
      late _MockChannel channel2;

      final process1 = PluginProcess(
        pluginId: 'agy-stop',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          process1Starts++;
          channel1 = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              if (id == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(id, {'protocolVersion': 2});
                case 'session/create':
                  ch.sendResult(id, {'sessionId': 's-stop-1'});
                case 'session/rawMessage':
                  ch.sendResult(id, {'ok': true});
                  // Simulate Antigravity emitting running + open tool_use, then
                  // never finishing because PluginProcess.stop() kills it.
                  ch.sendNotification('session/stream', {
                    'instanceId': 'inst-stop-1',
                    'message': {
                      'type': 'system',
                      'subtype': 'session_state_changed',
                      'state': 'running',
                    },
                  });
                  ch.sendNotification('session/stream', {
                    'instanceId': 'inst-stop-1',
                    'message': {
                      'type': 'assistant',
                      'message': {
                        'role': 'assistant',
                        'content': [
                          {
                            'type': 'tool_use',
                            'id': 'toolu_1',
                            'name': 'Bash',
                            'input': {'command': 'flutter analyze'},
                          },
                        ],
                      },
                    },
                  });
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel1;
        },
      );
      addTearDown(process1.stop);

      final process2 = PluginProcess(
        pluginId: 'agy-stop',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          process2Starts++;
          channel2 = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              if (id == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(id, {'protocolVersion': 2});
                case 'session/create':
                  ch.sendResult(id, {'sessionId': 's-stop-2'});
                case 'session/rawMessage':
                  ch.sendResult(id, {'ok': true});
                  ch.sendNotification('session/stream', {
                    'instanceId': 'inst-stop-2',
                    'message': {
                      'type': 'result',
                      'subtype': 'success',
                      'is_error': false,
                      'result': 'recovered',
                    },
                  });
                  ch.sendNotification('session/stream', {
                    'instanceId': 'inst-stop-2',
                    'message': {
                      'type': 'system',
                      'subtype': 'session_state_changed',
                      'state': 'idle',
                    },
                  });
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel2;
        },
      );
      addTearDown(process2.stop);

      var activeProcess = process1;
      var kernelSeq = 0;
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, persist: false),
        pluginId: 'agy-stop',
        label: 'AgyStop',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-stop', cwd: temp.path),
        brief: const ForeignBrief(),
        createKernel: (ctx) {
          kernelSeq++;
          return PluginKernel(
            descriptor: KernelDescriptor(
              id: 'agy-stop',
              label: 'AgyStop',
              icon: Icons.hub_outlined,
              description: 'AgyStop',
              create: (_) => throw UnimplementedError(),
            ),
            context: ctx,
            process: activeProcess,
            instanceId: 'inst-stop-$kernelSeq',
          );
        },
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      transport.write({
        'type': 'user',
        'uuid': 'u1',
        'message': {'role': 'user', 'content': 'run checks'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(process1Starts, 1);
      expect(process1.activeInstances, 1);

      // Simulate KernelPluginManager.reload() dropping process1 and stopping it.
      activeProcess = process2;
      await process1.stop(reason: 'Plugin "agy-stop" was reloaded.');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(process1.activeInstances, 0);
      final errorResult = emitted.firstWhere(
        (m) => m['type'] == 'result' && m['is_error'] == true,
      );
      expect(errorResult['subtype'], 'error_during_execution');
      expect(errorResult['result'], contains('reloaded'));
      expect(
        emitted.any(
          (m) =>
              m['type'] == 'system' &&
              m['subtype'] == 'session_state_changed' &&
              m['state'] == 'idle',
        ),
        isTrue,
      );

      // Passive follow-up control requests (like ClaudeCodeKernel._refreshContext)
      // must not respawn process1 or eagerly spawn process2.
      transport.write({
        'type': 'control_request',
        'request_id': 'ctx-1',
        'request': {'subtype': 'get_context_usage'},
      });
      transport.write({
        'type': 'control_request',
        'request_id': 'int-1',
        'request': {'subtype': 'interrupt'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(process1Starts, 1);
      expect(process2Starts, 0);

      // Next user turn binds cleanly to process2 instead of reviving process1.
      transport.write({
        'type': 'user',
        'uuid': 'u2',
        'message': {'role': 'user', 'content': 'retry'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(process1Starts, 1);
      expect(process2Starts, 1);
      expect(
        emitted.any((m) => m['type'] == 'result' && m['result'] == 'recovered'),
        isTrue,
      );
    });

    test('PluginProcess.stop() before session_state_changed:running still ends claude-stream turn', () async {
      final rawMessageSent = Completer<void>();
      final process = PluginProcess(
        pluginId: 'agy-early-stop',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async => _MockChannel(
          onFrame: (ch, msg) {
            final id = msg['id'];
            if (id == null) return;
            switch (msg['method']) {
              case 'initialize':
                ch.sendResult(id, {'protocolVersion': 2});
              case 'session/create':
                ch.sendResult(id, {'sessionId': 's-early'});
              case 'session/rawMessage':
                // Succeeds without emitting session_state_changed: running yet.
                ch.sendResult(id, {'ok': true});
                if (!rawMessageSent.isCompleted) rawMessageSent.complete();
              case 'session/dispose':
              case 'shutdown':
                ch.sendResult(id, {'ok': true});
            }
          },
        ),
      );
      addTearDown(process.stop);

      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path, persist: false),
        pluginId: 'agy-early-stop',
        label: 'AgyEarly',
        protocolMode: 'claude-stream',
        store: SessionStore(sessionId: 's-early', cwd: temp.path),
        brief: const ForeignBrief(),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'agy-early-stop',
            label: 'AgyEarly',
            icon: Icons.hub_outlined,
            description: 'AgyEarly',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          instanceId: 'inst-early',
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final errorResult = Completer<void>();
      final becameIdle = Completer<void>();
      final sub = transport.messages.listen((m) {
        emitted.add(m);
        if (m['type'] == 'result' &&
            m['is_error'] == true &&
            '${m['result']}'.contains('disabled') &&
            !errorResult.isCompleted) {
          errorResult.complete();
        }
        if (m['type'] == 'system' &&
            m['subtype'] == 'session_state_changed' &&
            m['state'] == 'idle' &&
            !becameIdle.isCompleted) {
          becameIdle.complete();
        }
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'user',
        'uuid': 'u-early',
        'message': {'role': 'user', 'content': 'hello'},
      });
      await rawMessageSent.future.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      await process.stop(reason: 'Plugin "agy-early-stop" was disabled.');
      await Future.wait([errorResult.future, becameIdle.future])
          .timeout(const Duration(seconds: 5));

      expect(
        emitted.any(
          (m) =>
              m['type'] == 'result' &&
              m['is_error'] == true &&
              '${m['result']}'.contains('disabled'),
        ),
        isTrue,
      );
      expect(
        emitted.any(
          (m) =>
              m['type'] == 'system' &&
              m['subtype'] == 'session_state_changed' &&
              m['state'] == 'idle',
        ),
        isTrue,
      );
    });

    test('host/mcpCall routes by instanceId, rejects ambiguous omission, and closes remote channel if stopped mid-start', () async {
      late _MockChannel channel;
      final process = PluginProcess(
        pluginId: 'mcp-route',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              if (id == null) return;
              if (msg['method'] == 'initialize') {
                ch.sendResult(id, {'protocolVersion': 2});
              } else if (msg['method'] == 'shutdown') {
                ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel;
        },
      );
      addTearDown(process.stop);
      await process.ensureStarted();

      process.attachSession(
        's1',
        PluginSessionHooks(
          onEvent: (_) {},
          onState: (_) {},
          onProcessExit: (_, _) {},
          onMcpCall: (srv, _) async => {'from': 's1:$srv'},
        ),
      );
      process.attachSession(
        's2',
        PluginSessionHooks(
          onEvent: (_) {},
          onState: (_) {},
          onProcessExit: (_, _) {},
          onMcpCall: (srv, _) async => {'from': 's2:$srv'},
        ),
      );

      final r1 = await channel.callHost('host/mcpCall', {
        'instanceId': 's1',
        'server': 'tools',
        'message': {'id': 1},
      });
      final r2 = await channel.callHost('host/mcpCall', {
        'instanceId': 's2',
        'server': 'tools',
        'message': {'id': 2},
      });
      expect(((r1['result']! as Map)['response']! as Map)['from'], 's1:tools');
      expect(((r2['result']! as Map)['response']! as Map)['from'], 's2:tools');

      // Omitted instanceId with 2 attached sessions fails as ambiguous.
      final ambig = await channel.callHost('host/mcpCall', {
        'server': 'tools',
        'message': {'id': 3},
      });
      expect(ambig['error'], isNotNull);
      expect((ambig['error']! as Map)['message'], contains('instanceId'));

      // Detaching s2 leaves 1 session: omitted instanceId falls back to s1.
      process.detachSession('s2');
      final single = await channel.callHost('host/mcpCall', {
        'server': 'tools',
        'message': {'id': 4},
      });
      expect(
        ((single['result']! as Map)['response']! as Map)['from'],
        's1:tools',
      );

      // Unknown explicit instanceId does NOT silently fall back to s1.
      final missing = await channel.callHost('host/mcpCall', {
        'instanceId': 'missing',
        'server': 'tools',
        'message': {'id': 5},
      });
      expect(missing['error'], isNotNull);

      // Remote channel returned after stop() during remoteLauncher is closed.
      final launchGate = Completer<RemotePluginLaunch>();
      final leaked = _MockChannel();
      final stopping = PluginProcess(
        pluginId: 'stop-race',
        pluginDir: '',
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        remoteLauncher: () => launchGate.future,
      );
      final startFuture = stopping.ensureStarted();
      final stopFuture = stopping.stop();
      launchGate.complete(
        RemotePluginLaunch(
          channel: leaked,
          hostInfo: const PluginHostInfo(
            isRemote: true,
            hostName: 'box',
            platform: 'linux',
            arch: 'x64',
          ),
          dataDir: '/remote',
          pluginDataDir: '/remote/p',
          pluginDir: '/remote/pkg',
          entryPath: 'src/index.ts',
        ),
      );
      await expectLater(startFuture, throwsStateError);
      await stopFuture;
      expect(leaked.closed, isTrue);
    });

    test('events mode bridges swarmReported, accountSwitched, compactionRecorded, contextUsage', () async {
      late _MockChannel channel;
      final process = PluginProcess(
        pluginId: 'evt',
        pluginDir: temp.path,
        entryPath: 'src/index.ts',
        pluginDataDir: p.join(temp.path, 'data'),
        logsDir: p.join(temp.path, 'logs'),
        channelFactory: (_) async {
          channel = _MockChannel(
            onFrame: (ch, msg) {
              final id = msg['id'];
              if (id == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(id, {'protocolVersion': 2});
                case 'session/create':
                  ch.sendResult(id, {'sessionId': 's1'});
                case 'session/send':
                  ch.sendResult(id, {'ok': true});
                  ch.sendNotification('session/event', {
                    'instanceId': 'inst-evt',
                    'event': {
                      'type': 'swarmReported',
                      'swarm': {
                        'rootConversationId': 'r1',
                        'members': const <Object?>[],
                        'messages': const <Object?>[],
                        'edges': const <Object?>[],
                      },
                    },
                  });
                  ch.sendNotification('session/event', {
                    'instanceId': 'inst-evt',
                    'event': {
                      'type': 'accountSwitched',
                      'account': 'a***@x.com',
                    },
                  });
                  ch.sendNotification('session/event', {
                    'instanceId': 'inst-evt',
                    'event': {
                      'type': 'compactionRecorded',
                      'trigger': 'auto',
                      'beforeUsed': 5000,
                      'summary': 'Sum',
                    },
                  });
                  ch.sendNotification('session/event', {
                    'instanceId': 'inst-evt',
                    'event': {'type': 'turnEnded', 'turnId': 't1'},
                  });
                case 'session/contextUsage':
                  ch.sendResult(id, {
                    'usage': {'maxTokens': 200000, 'totalTokens': 12345},
                  });
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(id, {'ok': true});
              }
            },
          );
          return channel;
        },
      );
      addTearDown(process.stop);

      final store = SessionStore(sessionId: 's1', cwd: temp.path);
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(cwd: temp.path),
        pluginId: 'evt',
        label: 'Evt',
        store: store,
        environment: {
          'HOME': temp.path,
          'CLAUDE_CONFIG_DIR': p.join(temp.path, '.claude'),
        },
        brief: const ForeignBrief(),
        createKernel: (ctx) => PluginKernel(
          descriptor: KernelDescriptor(
            id: 'evt',
            label: 'Evt',
            icon: Icons.hub_outlined,
            description: 'Evt',
            create: (_) => throw UnimplementedError(),
          ),
          context: ctx,
          process: process,
          instanceId: 'inst-evt',
        ),
      );
      addTearDown(transport.close);

      final emitted = <Map<String, Object?>>[];
      final sub = transport.messages.listen(emitted.add);
      addTearDown(sub.cancel);

      transport.write({
        'type': 'user',
        'uuid': 't1',
        'message': {'role': 'user', 'content': 'hi'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(
        emitted.any(
          (m) => m['type'] == 'system' && m['subtype'] == 'swarm_update',
        ),
        isTrue,
      );
      expect(
        emitted.any(
          (m) => m['type'] == 'system' && m['subtype'] == 'account_switch',
        ),
        isTrue,
      );
      expect(
        emitted.any(
          (m) => m['type'] == 'system' && m['subtype'] == 'compact_boundary',
        ),
        isTrue,
      );
      expect(store.chain.any((e) => e['isCompactSummary'] == true), isTrue);

      transport.write({
        'type': 'control_request',
        'request_id': 'cu-1',
        'request': {'subtype': 'get_context_usage'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final cuResp = emitted.lastWhere(
        (m) =>
            m['type'] == 'control_response' &&
            (m['response'] as Map?)?['request_id'] == 'cu-1',
      );
      expect(
        ((cuResp['response']! as Map)['response']! as Map)['totalTokens'],
        12345,
      );
    });
  });

  group('IoKernelPluginManager v2, CustomizationStore & PluginTools', () {
    test('quota cache, status, actions, secret scoping, models RPC & fallback, remote bridge, migration', () async {
      final dataDir = Directory(p.join(temp.path, 'app-data'))
        ..createSync(recursive: true);
      final kernelsDir = p.join(dataDir.path, 'kernels');
      final secrets = MemorySecretStore();

      final agyPkg = _writePkg(
        temp,
        'bundled-agy',
        {
          'name': '@baocode/kernel-antigravity',
          'version': '0.1.0',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'antigravity',
            'label': 'Antigravity',
            'description': 'Agy',
            'entry': './src/index.ts',
            'protocolMode': 'claude-stream',
            'supportsRemote': true,
            'legacyKernelIds': ['antigravity-acp'],
            'skillsDir': './skills',
            'capabilities': [
              'auth',
              'quota',
              'statusPanel',
              'actions',
              'skills',
            ],
          },
        },
        files: {
          'src/index.ts': 'export default {};',
          'skills/agy-helper/SKILL.md':
              '---\nname: agy-helper\ndescription: Helps\n---\nBody',
        },
      );
      final fallbackPkg = _writePkg(
        temp,
        'v1-fallback',
        {
          'name': 'v1-fallback',
          'version': '0.1.0',
          'baocode': {
            'type': 'kernel',
            'apiVersion': 1,
            'id': 'v1-fallback',
            'label': 'V1 Fallback',
            'description': 'Uses prepare',
            'entry': './src/index.ts',
            'capabilities': ['model'],
          },
        },
        files: {'src/index.ts': 'export default {};'},
      );

      final assets = _FakeRuntimeAssets(
        catalogEntries: [
          CatalogEntry.fromJson({
            'id': 'antigravity',
            'label': 'Antigravity',
            'description': 'Agy',
            'source': 'bundled:antigravity',
            'bundled': true,
            'supportsRemote': true,
            'protocolMode': 'claude-stream',
            'legacyKernelIds': ['antigravity-acp'],
          }),
        ],
        bundledSources: {'antigravity': agyPkg.path},
      );

      late _MockChannel agyChannel;
      final openedUrls = <Uri>[];
      var statusCalls = 0;
      var quotaCalls = 0;
      var modelsCalls = 0;

      IoKernelPluginManager makeManager() => IoKernelPluginManager(
        secrets: secrets,
        kernelsDir: kernelsDir,
        dataDir: dataDir.path,
        logsDir: p.join(dataDir.path, 'logs'),
        runtimeAssets: assets,
        onOpenUrl: (uri) async {
          openedUrls.add(uri);
          return true;
        },
        channelFactoryFor: (id) => (_) async {
          if (id == 'antigravity') {
            agyChannel = _MockChannel(
              onFrame: (ch, msg) {
                final reqId = msg['id'];
                if (reqId == null) return;
                switch (msg['method']) {
                  case 'initialize':
                    ch.sendResult(reqId, {'protocolVersion': 2});
                  case 'plugin/status':
                    statusCalls++;
                    ch.sendResult(reqId, {
                      'setupStage': 'ready',
                      'account': 'a***@g.com',
                      'cards': const <Object?>[],
                    });
                  case 'plugin/quota':
                    quotaCalls++;
                    ch.sendResult(reqId, {
                      'account': 'a***@g.com',
                      'updatedAt': 123,
                      'groups': const <Object?>[],
                    });
                  case 'plugin/models':
                    modelsCalls++;
                    ch.sendResult(reqId, {
                      'models': [
                        {'id': 'gemini-3', 'label': 'Gemini 3'},
                      ],
                    });
                  case 'plugin/action':
                    ch.sendNotification('host/actionProgress', {
                      'actionId': 'signIn',
                      'progress': 0.8,
                      'message': 'Almost done',
                    });
                    ch.sendResult(reqId, {
                      'ok': true,
                      'openUrl': 'https://example.com/auth',
                      'refreshStatus': true,
                      'refreshModels': true,
                      'refreshQuota': true,
                    });
                  case 'plugin/auxiliaryPrompt':
                    ch.sendResult(reqId, {'text': 'Short Title'});
                  case 'plugin/exportLocalCredentials':
                    ch.sendResult(reqId, {
                      'credentials': {'refresh': 'r1'},
                    });
                  case 'shutdown':
                    ch.sendResult(reqId, {'ok': true});
                  default:
                    ch.sendError(
                      reqId,
                      RpcError.methodNotFound,
                      'Unhandled agy RPC: ${msg['method']}',
                    );
                }
              },
            );
            return agyChannel;
          }
          return _MockChannel(
            onFrame: (ch, msg) {
              final reqId = msg['id'];
              if (reqId == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(reqId, {'protocolVersion': 2});
                case 'plugin/models':
                  ch.sendError(
                    reqId,
                    RpcError.methodNotFound,
                    'Method not supported: plugin/models',
                  );
                case 'session/create':
                  ch.sendResult(reqId, {'sessionId': 's1'});
                case 'session/prepare':
                  ch.sendResult(reqId, {
                    'state': {
                      'health': {'status': 'ready'},
                      'model': {
                        'options': [
                          {'id': 'legacy-m', 'label': 'Legacy M'},
                        ],
                      },
                    },
                  });
                case 'session/dispose':
                case 'shutdown':
                  ch.sendResult(reqId, {'ok': true});
              }
            },
          );
        },
      );

      final manager = makeManager();
      KernelPluginManager.current = manager;
      await manager.initialize();
      // Legacy migration triggers when legacy data dir exists.
      expect(manager.installed, isEmpty);
      Directory(p.join(dataDir.path, 'antigravity')).createSync();
      await manager.ensureLegacyAntigravityMigrated();
      expect(manager.installedById('antigravity'), isNotNull);
      expect(manager.findByKernelId('antigravity-acp')?.id, 'antigravity');
      expect(manager.endpointOf('antigravity-acp')?.label, 'Antigravity');

      // Run action triggers progress, openUrl, and refreshes status/models/quota.
      var quotaNotified = 0;
      manager.quotaChanges.addListener(() => quotaNotified++);
      final actionRes = await manager.runPluginAction('antigravity', 'signIn');
      expect(actionRes.ok, isTrue);
      expect(openedUrls, [Uri.parse('https://example.com/auth')]);
      expect(statusCalls, 1);
      expect(quotaCalls, 1);
      expect(modelsCalls, 1);
      expect(quotaNotified, greaterThan(0));
      expect(manager.statusOf('antigravity')?.account, 'a***@g.com');
      expect(manager.quotaOf('antigravity')?.account, 'a***@g.com');
      expect(manager.cachedModelsOf('antigravity').single.id, 'gemini-3');
      expect(manager.actionProgressOf('antigravity', 'signIn'), isNull);

      // Secret scoping under kernel-plugin:<id>:kv:<key>.
      await agyChannel.callHost('host/setSecret', {
        'key': 'oauth',
        'value': 'xyz',
      });
      expect(await secrets.read('kernel-plugin:antigravity:kv:oauth'), 'xyz');
      expect(await secrets.read('kernel-plugin:antigravity:oauth'), isNull);

      // Auxiliary prompt & exportLocalCredentials.
      expect(
        await manager.auxiliaryPrompt('antigravity', prompt: 'Summarize'),
        'Short Title',
      );
      expect(
        (await manager.exportLocalCredentials('antigravity'))?['refresh'],
        'r1',
      );

      // plugin_list reports v2 metadata.
      final listed = await PluginTools.listOf({
        'include_catalog': true,
      }, manager: manager);
      final installedItem = (listed['installed']! as List).single as Map;
      expect(installedItem['supportsRemote'], isTrue);
      expect(installedItem['protocolMode'], 'claude-stream');
      expect(installedItem['account'], 'a***@g.com');
      expect(installedItem['version'], '0.1.0');

      // Fallback from plugin/models -32601 to session/prepare.
      await manager.install(LocalPluginSource(fallbackPkg.path, link: true));
      await manager.refreshPluginModels('v1-fallback');
      expect(manager.cachedModelsOf('v1-fallback').single.id, 'legacy-m');

      // Remote bridge integration (downloadAsset, forwardLoopback, readLocalCredentials, startTransport).
      late _MockChannel remoteChannel;
      final bridge = _FakeRemoteBridge(
        channelBuilder: (host, id) {
          remoteChannel = _MockChannel(
            onFrame: (ch, msg) {
              final reqId = msg['id'];
              if (reqId == null) return;
              switch (msg['method']) {
                case 'initialize':
                  ch.sendResult(reqId, {
                    'protocolVersion': 2,
                    'capabilities': ['auth', 'quota', 'claudeStream', 'remote'],
                  });
                case 'plugin/status':
                  ch.sendResult(reqId, {
                    'setupStage': 'needsInstall',
                    'cards': const <Object?>[],
                  });
                case 'plugin/action':
                  ch.sendResult(reqId, {'ok': true, 'refreshModels': true});
                case 'plugin/models':
                  ch.sendResult(reqId, {
                    'models': [
                      {'id': 'remote-g3', 'label': 'Remote G3'},
                    ],
                  });
                case 'shutdown':
                  ch.sendResult(reqId, {'ok': true});
              }
            },
          );
          return remoteChannel;
        },
        customTransport: (_, _, _) => _StubTransport(),
      );
      manager.remoteBridge = bridge;
      final remoteStatus = await manager.refreshPluginStatus(
        'antigravity',
        host: 'devbox',
      );
      expect(remoteStatus?.setupStage, PluginSetupStage.needsInstall);
      expect(
        manager.statusOf('antigravity')?.setupStage,
        PluginSetupStage.ready,
      );
      expect(
        manager.statusOf('antigravity', host: 'devbox')?.setupStage,
        PluginSetupStage.needsInstall,
      );
      final credsResp = await remoteChannel.callHost(
        'host/readLocalCredentials',
        {},
      );
      expect((credsResp['result'] as Map)['credentials'], {'refresh': 'r1'});
      final customTransport = await startPluginTransport(
        'antigravity',
        const ClaudeLaunch(cwd: '/remote/proj'),
        remoteHost: 'devbox',
      );
      expect(customTransport, isA<_StubTransport>());
      customTransport.close();

      // Remote runPluginAction refreshes models, and remote process forwards
      // onCapabilities and plugin/modelsUpdated.
      final remoteAction = await manager.runPluginAction(
        'antigravity',
        'signIn',
        host: 'devbox',
      );
      expect(remoteAction.ok, isTrue);
      expect(manager.cachedModelsOf('antigravity').single.id, 'gemini-3');
      expect(
        manager.cachedModelsOf('antigravity', host: 'devbox').single.id,
        'remote-g3',
      );
      final probeSession = manager.createSession(
        'antigravity',
        KernelContext(cwd: temp.path),
      )!;
      expect(probeSession.capabilities, contains(KernelCapability.remote));
      probeSession.dispose();
      remoteChannel.sendNotification('plugin/modelsUpdated', {
        'result': {
          'models': [
            {'id': 'remote-pushed', 'label': 'Remote Pushed'},
          ],
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(manager.cachedModelsOf('antigravity').single.id, 'gemini-3');
      expect(
        manager.cachedModelsOf('antigravity', host: 'devbox').single.id,
        'remote-pushed',
      );

      // CustomizationStore discovers enabled plugin skills on local host only.
      final claudeCfg = p.join(temp.path, 'claude-cfg');
      final localStore = CustomizationStore(
        configDir: claudeCfg,
        homeDir: temp.path,
      );
      final skills = await localStore.list(CustomizationKind.skills);
      expect(
        skills
            .where((s) => s.scope == CustomizationScope.plugin)
            .map((s) => s.name),
        ['agy-helper'],
      );
      final pluginSkill = skills.singleWhere((s) => s.name == 'agy-helper');
      expect(pluginSkill.editable, isFalse);
      expect(pluginSkill.removePath, isNull);

      // User skill with same name wins over plugin skill (deduplication).
      File(p.join(claudeCfg, 'skills', 'agy-helper', 'SKILL.md'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('---\nname: agy-helper\n---\nUser override');
      final deduped = await localStore.list(CustomizationKind.skills);
      expect(deduped.where((s) => s.name == 'agy-helper'), hasLength(1));
      expect(
        deduped.singleWhere((s) => s.name == 'agy-helper').scope,
        CustomizationScope.user,
      );
      Directory(p.join(claudeCfg, 'skills')).deleteSync(recursive: true);

      // Remote disk does not include local plugin skills.
      final remoteStore = CustomizationStore(
        configDir: claudeCfg,
        homeDir: temp.path,
        disk: _FakeRemoteDisk(claudeCfg),
      );
      expect(await remoteStore.list(CustomizationKind.skills), isEmpty);

      // Disabling removes plugin skills.
      await manager.setEnabled('antigravity', false);
      expect(await localStore.list(CustomizationKind.skills), isEmpty);

      // Quota cache persisted across manager restart.
      await manager.disposeAll();
      manager.dispose();
      final restarted = makeManager();
      await restarted.initialize();
      expect(restarted.quotaOf('antigravity')?.account, 'a***@g.com');
      // Only local model cache is persisted; remote host models stay in-memory.
      expect(restarted.cachedModelsOf('antigravity').single.id, 'gemini-3');
      expect(restarted.cachedModelsOf('antigravity', host: 'devbox'), isEmpty);
      final cacheFile = File(p.join(kernelsDir, 'models-cache.json'));
      expect(cacheFile.existsSync(), isTrue);
      expect(cacheFile.readAsStringSync(), isNot(contains('devbox')));

      // checkHealth sanitizes PluginInstallException message & detail (no Bun / flag leaks).
      final failingManager = IoKernelPluginManager(
        secrets: secrets,
        bun: _FailingBunRuntime(
          'bunx.exe failed with --ignore-scripts',
          errorDetail: 'bun stderr: --ignore-scripts exited 1',
        ),
        kernelsDir: kernelsDir,
        dataDir: dataDir.path,
        logsDir: p.join(dataDir.path, 'logs'),
        runtimeAssets: assets,
      );
      await failingManager.initialize();
      final health = await failingManager.checkHealth('antigravity');
      expect(health.status, KernelHealthStatus.failed);
      expect(health.message, 'Could not prepare the plugin runtime.');
      expect(health.detail, 'Could not prepare the plugin runtime.');
      await failingManager.disposeAll();
      failingManager.dispose();

      // Uninstalling antigravity keeps migration marker so it does not reinstall.
      await restarted.uninstall('antigravity');
      await restarted.ensureLegacyAntigravityMigrated(hasLegacyProvider: true);
      expect(restarted.installedById('antigravity'), isNull);
      await restarted.disposeAll();
      restarted.dispose();
    });

    test('plugin_validate checks locales, skillsDir, actions, and unresolved %key%', () async {
      final dir = _writePkg(
        temp,
        'val-v2',
        {
          'name': 'val-v2',
          'version': '1.0.0',
          'files': ['src', 'icon.svg', 'locales', 'skills'],
          'baocode': {
            'type': 'kernel',
            'apiVersion': 2,
            'id': 'val-v2',
            'label': '%title%',
            'description': '%missingDesc%',
            'entry': './src/index.ts',
            'icon': {'svg': './icon.svg'},
            'skillsDir': './skills',
            'protocolMode': 'events',
            'actions': [
              {'id': 'a1', 'label': 'One', 'style': 'primary'},
              {'id': 'a1', 'label': 'Dup', 'style': 'weird'},
            ],
          },
        },
        files: {
          'src/index.ts': 'export default {};',
          'icon.svg': '<svg viewBox="0 0 1 1"><rect width="1" height="1" fill="#000"/></svg>',
          'locales/en.json': jsonEncode({'title': 'Val V2'}),
          'skills/my-skill/SKILL.md': '# skill',
        },
      );

      final ok = await PluginTools.validateOf({'path': dir.path});
      expect(ok['valid'], isTrue);
      final warnings = (ok['warnings']! as List).cast<String>();
      expect(warnings.any((w) => w.contains('%missingDesc%')), isTrue);
      expect(warnings.any((w) => w.contains('Duplicate action id')), isTrue);
      expect(warnings.any((w) => w.contains('Unknown action style')), isTrue);
      expect((ok['manifest'] as Map)['apiVersion'], 2);

      // Corrupt locale JSON triggers error.
      File(p.join(dir.path, 'locales', 'zh.json')).writeAsStringSync('{bad');
      final bad = await PluginTools.validateOf({'path': dir.path});
      expect(bad['valid'], isFalse);
      expect(
        (bad['errors']! as List).cast<String>().any(
          (e) => e.contains('locales/zh.json'),
        ),
        isTrue,
      );
    });
  });

  group(
    'Real Bun runner.ts v2 handshake',
    skip: _locateBun() == null ? 'no bun' : null,
    () {
      test('round-trips v2 RPCs against kernels/host/src/runner.ts', () async {
        final repoRoot = Directory.current.path;
        final runner = p.join(repoRoot, 'kernels', 'host', 'src', 'runner.ts');
        final sdk = p.join(repoRoot, 'kernels', 'sdk', 'src', 'index.ts');
        final acp = p.join(repoRoot, 'kernels', 'acp', 'src', 'index.ts');
        final pluginDir = _writePkg(
          temp,
          'real-v2',
          {'name': 'real-v2', 'version': '0.1.0'},
          files: {
            'index.ts': r'''
import { defineKernel } from "@baocode/kernel-sdk";

export default defineKernel({
  capabilities: ["statusPanel", "quota", "actions", "claudeStream"],
  async getStatus(ctx) {
    await ctx.setSecret("k", "v");
    const got = await ctx.getSecret("k");
    return {
      setupStage: "ready",
      account: `secret:${got}`,
      cards: [],
    };
  },
  async runAction(ctx, actionId, _params, signal) {
    if (actionId === "wait") {
      await new Promise<void>((_, reject) => {
        signal.addEventListener("abort", () => reject(new Error("aborted")));
      });
    }
    ctx.reportActionProgress(actionId, 1, { en: "Done" });
    return { ok: true, message: { en: "OK" } };
  },
  async createSession(ctx) {
    return {
      async send() {},
      async rawControl(subtype) {
        return { seen: subtype };
      },
      async rawMessage(message) {
        ctx.host.storeNote(ctx.instanceId, { type: "user", uuid: "u1" }, "append");
        const snap = await ctx.host.readStoreChain(ctx.instanceId);
        ctx.emitStream({
          type: "assistant",
          leaf: snap.leaf,
          gotType: message.type,
        });
      },
    };
  },
});
''',
          },
        );

        final secrets = <String, String>{};
        final streamed = <Map<String, Object?>>[];
        final chain = <Map<String, Object?>>[];
        final registry = ChildProcessRegistry(
          file: File(p.join(temp.path, 'procs.json')),
        );
        final process = PluginProcess(
          pluginId: 'real-v2',
          pluginDir: pluginDir.path,
          entryPath: 'index.ts',
          resolveBun: () async => _locateBun()!,
          resolveRuntime: () async => KernelHostRuntimePaths(
            directory: p.join(repoRoot, 'kernels'),
            version: 'test',
            runnerPath: runner,
            sdkPath: sdk,
            acpPath: acp,
          ),
          dataDir: temp.path,
          pluginDataDir: p.join(temp.path, 'data'),
          logsDir: p.join(temp.path, 'logs'),
          processRegistry: registry,
          readEnvironment: () async => Platform.environment,
          readProxyEnvironment: () async => const {},
          onGetSecret: (k) async => secrets[k],
          onSetSecret: (k, v) async => secrets[k] = v,
          onDeleteSecret: (k) async => secrets.remove(k),
        );
        addTearDown(() async {
          await process.stop();
          await registry.flush();
        });

        process.attachSession(
          'i1',
          PluginSessionHooks(
            onEvent: (_) {},
            onState: (_) {},
            onProcessExit: (_, _) {},
            onStream: streamed.add,
            onStoreNote: (op, entry) {
              if (op == 'append') chain.add(entry);
            },
            onReadStoreChain: () async => (
              chain: chain,
              extras: null,
              file: null,
              sessionId: 'i1',
              leaf: chain.isEmpty ? null : chain.last['uuid'] as String?,
            ),
          ),
        );

        await process.ensureStarted();
        expect(process.negotiatedProtocolVersion, 2);
        final status = await process.getStatus();
        expect(status?.account, 'secret:v');

        final res = await process.runAction('ping');
        expect(res.ok, isTrue);

        final cancel = Completer<void>();
        final wait = process.runAction('wait', cancel: cancel.future);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        cancel.complete();
        await expectLater(wait, throwsA(isA<RpcCancelled>()));

        await process.request('session/create', {'instanceId': 'i1'});
        expect((await process.rawControl('i1', 'ping', {}))?['seen'], 'ping');
        await process.rawMessage('i1', {'type': 'user'});
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(streamed.single['leaf'], 'u1');
      });
    },
  );

  test('model/effort caches, loading flags, errors and invalidation are host-scoped', () async {
    final dataDir = Directory(p.join(temp.path, 'scoped-data'))
      ..createSync(recursive: true);
    final kernelsDir = p.join(dataDir.path, 'kernels');
    final pkg = _writePkg(
      temp,
      'scoped-plugin',
      {
        'name': 'scoped-plugin',
        'version': '0.1.0',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'scoped-plugin',
          'label': 'Scoped',
          'description': 'Test',
          'entry': './src/index.ts',
          'supportsRemote': true,
          'capabilities': ['model', 'reasoningEffort', 'remote'],
        },
      },
      files: {'src/index.ts': 'export default {};'},
    );

    final localGate = Completer<void>();

    _MockChannel makeChannel(
      Completer<void> gate, {
      String? modelId,
      String? effortId,
      String? failMessage,
    }) => _MockChannel(
      onFrame: (ch, msg) {
        final reqId = msg['id'];
        if (reqId == null) return;
        switch (msg['method']) {
          case 'initialize':
            ch.sendResult(reqId, {'protocolVersion': 2});
          case 'plugin/models':
            gate.future.then((_) {
              if (failMessage != null) {
                ch.sendError(reqId, RpcError.internalError, failMessage);
                return;
              }
              ch.sendResult(reqId, {
                'models': [
                  {'id': modelId!, 'label': modelId},
                ],
                'effortsByModel': {
                  modelId: [
                    {'id': effortId!, 'label': effortId},
                  ],
                },
                'defaultContexts': [
                  {'id': 'default', 'label': 'Default'},
                  {'id': '872000', 'label': '872K'},
                ],
                'fastByModel': {
                  modelId: [
                    {'id': 'fast', 'label': 'Fast', 'description': '2x speed'},
                  ],
                  'm-no-fast': const <Object?>[],
                },
              });
            });
          case 'shutdown':
            ch.sendResult(reqId, {'ok': true});
        }
      },
    );

    final manager = IoKernelPluginManager(
      secrets: MemorySecretStore(),
      kernelsDir: kernelsDir,
      dataDir: dataDir.path,
      logsDir: p.join(dataDir.path, 'logs'),
      runtimeAssets: _FakeRuntimeAssets(),
      channelFactoryFor: (_) =>
          (_) async =>
              makeChannel(localGate, modelId: 'm-local', effortId: 'low'),
    );
    final remoteCalls = <String>[];
    manager.remoteBridge = _FakeRemoteBridge(
      channelBuilder: (host, _) {
        remoteCalls.add(host);
        throw StateError('Unexpected remote bridge call for $host');
      },
    );
    addTearDown(() async {
      await manager.disposeAll();
      manager.dispose();
    });

    await manager.initialize();
    await manager.install(LocalPluginSource(pkg.path, link: true));

    // Remote ssh:// cwds normalize to the local plugin process & cache.
    final localFuture = manager.refreshPluginModels('scoped-plugin');
    final hostAFuture = manager.refreshPluginModels(
      'scoped-plugin',
      cwd: 'ssh://host-a/repo',
    );
    final hostBFuture = manager.refreshPluginModels(
      'scoped-plugin',
      cwd: 'ssh://host-b/repo',
    );

    expect(manager.isLoadingModels('scoped-plugin'), isTrue);
    expect(manager.isLoadingModels('scoped-plugin', host: 'host-a'), isFalse);
    expect(manager.isLoadingModels('scoped-plugin', host: 'host-b'), isFalse);
    expect(remoteCalls, isEmpty);

    localGate.complete();
    await Future.wait([localFuture, hostAFuture, hostBFuture]);
    expect(remoteCalls, isEmpty);
    expect(manager.isLoadingModels('scoped-plugin'), isFalse);
    expect(manager.hasLoadedModels('scoped-plugin'), isTrue);
    expect(manager.cachedModelsOf('scoped-plugin').single.id, 'm-local');
    expect(
      manager.cachedEffortsOf('scoped-plugin')['m-local']?.single.id,
      'low',
    );
    expect(
      manager
          .cachedContextsOf('scoped-plugin')['*']
          ?.map((option) => option.id),
      ['default', '872000'],
    );
    expect(manager.cachedFastOf('scoped-plugin')['m-local']?.single.id, 'fast');
    expect(
      manager.cachedFastOf('scoped-plugin').containsKey('m-no-fast'),
      isTrue,
    );
    expect(manager.cachedFastOf('scoped-plugin')['m-no-fast'], isEmpty);

    // Explicit host-scoped records remain separate from local cache & disk.
    manager.recordPluginModels(
      'scoped-plugin',
      const [KernelOption('m-b', 'm-b', Icons.hub_outlined, '')],
      efforts: const {
        'm-b': [KernelOption('xhigh', 'xhigh', Icons.speed_rounded, '')],
      },
      host: 'host-b',
    );
    expect(
      manager.cachedModelsOf('scoped-plugin', host: 'host-b').single.id,
      'm-b',
    );
    expect(
      manager
          .cachedEffortsOf('scoped-plugin', host: 'host-b')['m-b']
          ?.single
          .id,
      'xhigh',
    );
    expect(manager.cachedModelsOf('scoped-plugin').single.id, 'm-local');
    expect(
      manager
          .cachedEffortsOf('scoped-plugin', host: 'host-b')['m-b']
          ?.single
          .id,
      'xhigh',
    );
    expect(manager.cachedModelsOf('scoped-plugin').single.id, 'm-local');
    expect(
      manager.cachedEffortsOf('scoped-plugin')['m-local']?.single.id,
      'low',
    );
    expect(
      manager
          .cachedContextsOf('scoped-plugin')['*']
          ?.map((option) => option.id),
      ['default', '872000'],
    );
    expect(manager.cachedFastOf('scoped-plugin')['m-local']?.single.id, 'fast');
    expect(
      manager.cachedFastOf('scoped-plugin').containsKey('m-no-fast'),
      isTrue,
    );
    expect(manager.cachedFastOf('scoped-plugin')['m-no-fast'], isEmpty);

    // Only local cache is written to models-cache.json.
    await manager.updateConfig('scoped-plugin', {'x': 1});
    expect(manager.hasLoadedModels('scoped-plugin'), isFalse);
    expect(manager.hasLoadedModels('scoped-plugin', host: 'host-b'), isFalse);
    final cacheFile = File(p.join(kernelsDir, 'models-cache.json'));
    for (var i = 0; i < 40 && !cacheFile.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    final cacheJson = cacheFile.readAsStringSync();
    expect(cacheJson, contains('m-local'));
    expect(cacheJson, contains('872000'));
    expect(cacheJson, isNot(contains('m-b')));
    expect(cacheJson, isNot(contains('host-b')));

    // Reloading a fresh manager restores cached contexts from models-cache.json.
    final reloaded = IoKernelPluginManager(
      secrets: MemorySecretStore(),
      kernelsDir: kernelsDir,
      dataDir: dataDir.path,
      logsDir: p.join(dataDir.path, 'logs'),
      runtimeAssets: _FakeRuntimeAssets(),
    );
    addTearDown(reloaded.dispose);
    await reloaded.initialize();
    expect(
      reloaded
          .cachedContextsOf('scoped-plugin')['*']
          ?.map((option) => option.id),
      ['default', '872000'],
    );
    expect(
      reloaded.cachedFastOf('scoped-plugin')['m-local']?.single.id,
      'fast',
    );
    expect(
      reloaded.cachedFastOf('scoped-plugin').containsKey('m-no-fast'),
      isTrue,
    );
    expect(reloaded.cachedFastOf('scoped-plugin')['m-no-fast'], isEmpty);

    // Uninstall drops both local and remote caches and clears persisted file.
    await manager.uninstall('scoped-plugin');
    expect(manager.cachedModelsOf('scoped-plugin'), isEmpty);
    expect(manager.cachedModelsOf('scoped-plugin', host: 'host-b'), isEmpty);
    expect(manager.cachedEffortsOf('scoped-plugin', host: 'host-b'), isEmpty);
    expect(manager.cachedContextsOf('scoped-plugin'), isEmpty);
    expect(manager.cachedFastOf('scoped-plugin'), isEmpty);
    expect(manager.modelLoadError('scoped-plugin', host: 'host-a'), isNull);
    final afterUninstall = File(p.join(kernelsDir, 'models-cache.json'))
        .readAsStringSync();
    expect(afterUninstall, isNot(contains('scoped-plugin')));
  });

  test('IoKernelPluginManager pushes proxyEnv updates to running local and remote plugins', () async {
    final dataDir = Directory.systemTemp.createTempSync('baocode-proxy-push-');
    addTearDown(() => dataDir.deleteSync(recursive: true));
    final kernelsDir = p.join(dataDir.path, 'kernels');
    final pluginSrc = _writePkg(
      dataDir,
      'proxy-demo',
      {
        'name': 'proxy-demo',
        'version': '1.0.0',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': 'proxy-demo',
          'label': 'Proxy Demo',
          'entry': 'index.ts',
          'capabilities': ['statusPanel'],
        },
      },
      files: {'index.ts': 'export default { createSession() { return {}; } };'},
    );

    final localUpdates = <Map<String, Object?>>[];
    final remoteUpdates = <Map<String, Object?>>[];
    late _MockChannel localChannel;
    late _MockChannel remoteChannel;

    _MockChannel makeChannel(List<Map<String, Object?>> bucket) {
      return _MockChannel(
        onFrame: (ch, msg) {
          final method = msg['method'];
          final id = msg['id']!;
          if (method == 'initialize') {
            ch.sendResult(id, {
              'protocolVersion': 2,
              'capabilities': ['statusPanel'],
            });
          } else if (method == 'plugin/status') {
            ch.sendResult(id, {'setupStage': 'ready', 'cards': <Object?>[]});
          } else if (method == 'plugin/configUpdated') {
            bucket.add(
              Map<String, Object?>.from(
                msg['params']! as Map<Object?, Object?>,
              ),
            );
            ch.sendResult(id, {'ok': true});
          } else if (method == 'shutdown') {
            ch.sendResult(id, {'ok': true});
          }
        },
      );
    }

    var currentLocalProxy = <String, String>{
      'HTTPS_PROXY': 'http://127.0.0.1:7890',
    };
    var currentRemoteProxy = <String, String>{
      'HTTPS_PROXY': 'http://127.0.0.1:17890',
    };
    final routeChanges = ValueNotifier<int>(0);
    addTearDown(routeChanges.dispose);

    final manager = IoKernelPluginManager(
      secrets: MemorySecretStore(),
      kernelsDir: kernelsDir,
      dataDir: dataDir.path,
      logsDir: p.join(dataDir.path, 'logs'),
      runtimeAssets: _FakeRuntimeAssets(),
      proxyEnvironment: () async => Map.of(currentLocalProxy),
      proxyRouteChanges: routeChanges,
      channelFactoryFor: (_) => (_) async {
        localChannel = makeChannel(localUpdates);
        return localChannel;
      },
    );
    manager.remoteBridge = _FakeRemoteBridge(
      channelBuilder: (host, pluginId) {
        remoteChannel = makeChannel(remoteUpdates);
        return remoteChannel;
      },
      proxyEnvBuilder: (_) async => Map.of(currentRemoteProxy),
    );
    addTearDown(() async {
      await manager.disposeAll();
      manager.dispose();
    });

    await manager.initialize();
    await manager.install(LocalPluginSource(pluginSrc.path));

    // Start both local and remote plugin processes.
    await manager.refreshPluginStatus('proxy-demo');
    await manager.refreshPluginStatus('proxy-demo', host: 'dev-host');
    expect(localUpdates, isEmpty);
    expect(remoteUpdates, isEmpty);

    // Simulate proxy route change.
    currentLocalProxy = {
      'HTTP_PROXY': 'http://127.0.0.1:8888',
      'HTTPS_PROXY': 'http://127.0.0.1:8888',
      'NO_PROXY': '127.0.0.1,localhost',
    };
    currentRemoteProxy = {
      'HTTP_PROXY': 'http://127.0.0.1:18888',
      'HTTPS_PROXY': 'http://127.0.0.1:18888',
      'NO_PROXY': '127.0.0.1,localhost',
    };
    routeChanges.value++;

    for (
      var i = 0;
      i < 40 && (localUpdates.isEmpty || remoteUpdates.isEmpty);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(localUpdates, hasLength(1));
    expect(localUpdates.single, {'proxyEnv': currentLocalProxy});
    expect(remoteUpdates, hasLength(1));
    expect(remoteUpdates.single, {'proxyEnv': currentRemoteProxy});
    expect(localChannel.closed, isFalse);
    expect(remoteChannel.closed, isFalse);
  });
}
