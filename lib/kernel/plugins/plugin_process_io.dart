import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart'
    show
        ClaudeEnvironment,
        IsolateProcess,
        WindowsChildJob,
        isolateProcessJobTerminator,
        machinePlatform,
        stopProcessTree,
        trackManagedChildProcess;
import 'package:bao_remote/protocol.dart'
    show RemoteException, RpcCancelled, RpcPeer;
import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/child_process_registry.dart';
import '../../platform/data_dir.dart' show DataDirectory;
import '../../scheduler/builtin_scheduler.dart';
import '../../update/version.dart' show appVersionString;
import '../../workspace/editor_launcher.dart' show openExternal;
import '../agent_kernel.dart';
import 'plugin_channel.dart';
import 'plugin_event_codec.dart';
import 'plugin_manifest.dart';
import 'plugin_runtime_assets.dart';
import 'plugin_status.dart';

/// Callbacks delivered to one attached `PluginKernel` session instance.
class PluginSessionHooks {
  const PluginSessionHooks({
    required this.onEvent,
    required this.onState,
    required this.onProcessExit,
    this.onBeforeEdit,
    this.onAfterEdit,
    this.onStream,
    this.onMcpCall,
    this.onStoreNote,
    this.onReadStoreChain,
  });

  final void Function(Object? event) onEvent;
  final void Function(Object? state) onState;
  final void Function(String message, String detail) onProcessExit;
  final Future<void> Function(String path)? onBeforeEdit;
  final Future<void> Function(String path)? onAfterEdit;
  final void Function(Map<String, Object?> message)? onStream;
  final Future<Map<String, Object?>?> Function(
    String server,
    Map<String, Object?> message,
  )?
  onMcpCall;
  final void Function(String op, Map<String, Object?> entry)? onStoreNote;
  final Future<PluginStoreChainSnapshot> Function()? onReadStoreChain;
}

/// Reaps leftover plugin host processes from a previous crashed run.
Future<void> reapKernelPluginProcesses() => PluginProcess.registry.reaped;

/// Gracefully shuts down every live [PluginProcess].
Future<void> disposeAllPluginProcesses() =>
    PluginProcess.disposeAllPluginProcesses();

/// Manages one lazily-started runner connection per kernel plugin (local child
/// process by default, or remote channel via [channelFactory]/[remoteLauncher]),
/// multiplexing sessions by `instanceId` over JSON-RPC 2.0 NDJSON.
class PluginProcess {
  PluginProcess({
    required this.pluginId,
    required this.pluginDir,
    required this.entryPath,
    Future<String> Function()? resolveBun,
    Future<KernelHostRuntimePaths> Function()? resolveRuntime,
    required this.pluginDataDir,
    required this.logsDir,
    PluginChannelFactory? channelFactory,
    Future<RemotePluginLaunch> Function()? remoteLauncher,
    this._hostInfo,
    this._readConfig,
    this._readSecrets,
    this._readLocale,
    Future<Map<String, String>> Function()? readEnvironment,
    Future<Map<String, String>> Function()? readProxyEnvironment,
    Future<bool> Function(Uri url)? onOpenUrl,
    this._onCapabilities,
    this._onGetSecret,
    this._onSetSecret,
    this._onDeleteSecret,
    this._onDownloadAsset,
    this._onForwardLoopback,
    this._onCloseLoopback,
    this._onReadLocalCredentials,
    this._onPromptInput,
    this._onPromptForm,
    this.onModelProxy,
    this._onMcpCall,
    this._onStoreNote,
    this._onReadStoreChain,
    this._onActionProgress,
    this._onQuotaUpdated,
    this._onAccountsUpdated,
    this._onStatusUpdated,
    this._onModelsUpdated,
    this.idleTtl = const Duration(seconds: 60),
    this.shutdownGrace = const Duration(seconds: 3),
    this.initializeTimeout = const Duration(seconds: 15),
    ChildProcessRegistry? processRegistry,
    this._dataDir,
    String? appVersion,
  }) : assert(
         (resolveBun != null && resolveRuntime != null) ||
             channelFactory != null ||
             remoteLauncher != null,
         'Provide resolveBun+resolveRuntime, channelFactory, or remoteLauncher.',
       ),
       _resolveBun = resolveBun,
       _resolveRuntime = resolveRuntime,
       _channelFactory = channelFactory,
       _remoteLauncher = remoteLauncher,
       _readEnvironment = readEnvironment ?? ClaudeEnvironment.of,
       _readProxyEnvironment =
           readProxyEnvironment ?? NetworkProxy.instance.environment,
       _onOpenUrl = onOpenUrl ?? ((uri) => openExternal(uri.toString())),
       _registry = processRegistry,
       _appVersion = appVersion ?? appVersionString;

  static const protocolVersion = 2;
  static const maxBufferedLines = 500;
  static const maxLogFileBytes = 2 * 1024 * 1024;
  static const _retainedLogBytes = 1024 * 1024;
  static const maxSecretKeyLength = 256;
  static final _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  /// Builds the CLI arguments used to spawn the local Bun plugin host.
  ///
  /// Passes `--smol` so JavaScriptCore runs GC more aggressively and returns
  /// freed heap pages instead of letting RSS climb monotonically in long-lived
  /// host processes.
  static List<String> buildRunnerArgs(
    KernelHostRuntimePaths runtime, {
    required String pluginDir,
    required String entryPath,
  }) => [
    'run',
    '--smol',
    runtime.runnerPath,
    '--plugin',
    pluginDir,
    '--entry',
    entryPath,
    '--sdk',
    runtime.sdkPath,
    '--acp',
    runtime.acpPath,
  ];

  static final ChildProcessRegistry registry = ChildProcessRegistry(
    file: File(DataDirectory.current.processRegistryFile('kernel-plugins')),
  );

  static final Set<PluginProcess> _live = {};

  static Future<void> disposeAllPluginProcesses() async {
    await Future.wait([
      for (final proc in [..._live]) proc.stop(),
    ]);
    await registry.flush();
  }

  /// Validates a per-plugin KV secret key (`host/{get,set,delete}Secret`).
  static bool isValidSecretKey(String key) =>
      key.isNotEmpty &&
      key.length <= maxSecretKeyLength &&
      !_controlChars.hasMatch(key);

  final String pluginId;
  final String pluginDir;
  final String entryPath;
  final String pluginDataDir;
  final String logsDir;
  final Duration idleTtl;
  final Duration shutdownGrace;
  final Duration initializeTimeout;

  final Future<String> Function()? _resolveBun;
  final Future<KernelHostRuntimePaths> Function()? _resolveRuntime;
  final PluginChannelFactory? _channelFactory;
  final Future<RemotePluginLaunch> Function()? _remoteLauncher;
  final PluginHostInfo? _hostInfo;
  final Map<String, Object?> Function()? _readConfig;
  final Future<Map<String, String>> Function()? _readSecrets;
  final String Function()? _readLocale;
  final Future<Map<String, String>> Function() _readEnvironment;
  final Future<Map<String, String>> Function() _readProxyEnvironment;
  final Future<bool> Function(Uri url) _onOpenUrl;
  final void Function(Set<KernelCapability> capabilities)? _onCapabilities;
  final Future<String?> Function(String key)? _onGetSecret;
  final Future<void> Function(String key, String value)? _onSetSecret;
  final Future<void> Function(String key)? _onDeleteSecret;
  final Future<PluginDownloadAssetResult> Function(
    PluginDownloadAssetRequest request,
  )?
  _onDownloadAsset;
  final Future<PluginLoopbackForward> Function(int remotePort)?
  _onForwardLoopback;
  final Future<void> Function(String id)? _onCloseLoopback;
  final Future<Map<String, Object?>?> Function()? _onReadLocalCredentials;
  final Future<String?> Function(PluginPromptRequest request)? _onPromptInput;
  final Future<Map<String, Object?>?> Function(PluginPromptFormRequest request)?
  _onPromptForm;
  final Future<Map<String, Object?>?> Function({required bool prompt})?
  onModelProxy;
  final Future<Map<String, Object?>?> Function(
    String server,
    Map<String, Object?> message,
  )?
  _onMcpCall;
  final void Function(String instanceId, String op, Map<String, Object?> entry)?
  _onStoreNote;
  final Future<PluginStoreChainSnapshot> Function(String instanceId)?
  _onReadStoreChain;
  final void Function(PluginActionProgress progress)? _onActionProgress;
  final void Function(PluginQuotaSnapshot? quota)? _onQuotaUpdated;
  final void Function(PluginAccountsSnapshot? accounts)? _onAccountsUpdated;
  final void Function(PluginStatusPanel status)? _onStatusUpdated;
  final void Function(PluginModelListResult result)? _onModelsUpdated;
  final ChildProcessRegistry? _registry;
  final String? _dataDir;
  final String _appVersion;

  ChildProcessRegistry get _processRegistry => _registry ?? registry;

  PluginTransportChannel? _channel;
  RpcPeer? _peer;
  StreamController<String>? _rpcLines;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  Future<void>? _starting;
  Future<void>? _stopping;
  Timer? _idleTimer;
  int _activeRequests = 0;
  int _generation = 0;
  bool _initialized = false;
  int _negotiatedProtocolVersion = 1;
  PluginHostInfo? _activeHostInfo;

  final Map<String, PluginSessionHooks> _sessions = {};
  final ListQueue<String> _logBuffer = ListQueue();
  Future<void> _logWrite = Future.value();

  bool get isRunning =>
      _initialized &&
      _starting == null &&
      _channel != null &&
      _peer != null &&
      !_peer!.isClosed &&
      _stopping == null;

  /// Protocol version returned by the runner's `initialize` response (defaults
  /// to `1` for v1 runners before handshake).
  int get negotiatedProtocolVersion => _negotiatedProtocolVersion;

  /// Active host info negotiated for the current or configured runner.
  PluginHostInfo? get hostInfo => _activeHostInfo ?? _hostInfo;

  int get activeInstances => _sessions.length;

  List<String> get recentLogs => List.unmodifiable(_logBuffer);

  File get logFile => File(p.join(logsDir, 'kernel-$pluginId.log'));

  String stderrTail([int maxLines = 40]) {
    if (_logBuffer.isEmpty) return '';
    final list = _logBuffer.toList(growable: false);
    final start = list.length > maxLines ? list.length - maxLines : 0;
    return list.sublist(start).join('\n');
  }

  void attachSession(String instanceId, PluginSessionHooks hooks) {
    _sessions[instanceId] = hooks;
    _cancelIdleTimer();
  }

  void detachSession(String instanceId) {
    _sessions.remove(instanceId);
    if (_sessions.isEmpty && isRunning) {
      _scheduleIdleTimer();
    }
  }

  Future<void> ensureStarted() async {
    if (_stopping case final stopping?) {
      await stopping;
    }
    if (_starting case final starting?) {
      return starting;
    }
    if (isRunning) return;
    final starting = _starting ??= _start().whenComplete(() {
      _starting = null;
    });
    return starting;
  }

  Future<void> _start() async {
    final gen = ++_generation;
    void checkActive() {
      if (_generation != gen) {
        throw StateError('Plugin "$pluginId" was stopped while starting.');
      }
    }

    final Map<String, Object?> config;
    final Map<String, String> secrets;
    try {
      config = _readConfig?.call() ?? const <String, Object?>{};
      secrets = _readSecrets == null
          ? const <String, String>{}
          : await _readSecrets();
    } on Object catch (error) {
      throw StateError('Plugin "$pluginId" failed to initialize: $error');
    }
    checkActive();

    final PluginTransportChannel channel;
    final PluginHostInfo resolvedHostInfo;
    final String resolvedDataDir;
    final String resolvedPluginDataDir;
    final Map<String, String> resolvedProxyEnv;

    if (_remoteLauncher case final remoteLauncher?) {
      final launch = await remoteLauncher();
      if (_generation != gen) {
        unawaited(launch.channel.close().catchError((Object _) {}));
        checkActive();
      }
      channel = launch.channel;
      resolvedHostInfo = launch.hostInfo;
      resolvedDataDir = launch.dataDir;
      resolvedPluginDataDir = launch.pluginDataDir;
      resolvedProxyEnv = launch.proxyEnv;
    } else if (_channelFactory case final channelFactory?) {
      final platform = _safePlatform();
      resolvedHostInfo =
          _hostInfo ??
          PluginHostInfo(
            isRemote: false,
            platform: _protocolPlatform(platform.os),
            arch: platform.arch,
          );
      resolvedDataDir = _dataDir ?? DataDirectory.current.path;
      resolvedPluginDataDir = pluginDataDir;
      resolvedProxyEnv = await _safeReadEnv(_readProxyEnvironment, const {});
      checkActive();
      channel = await channelFactory(
        PluginChannelRequest(
          pluginId: pluginId,
          pluginDir: pluginDir,
          entryPath: entryPath,
          hostInfo: resolvedHostInfo,
        ),
      );
      if (_generation != gen) {
        unawaited(channel.close().catchError((Object _) {}));
        checkActive();
      }
    } else {
      await _processRegistry.reaped;
      checkActive();
      final bun = await _resolveBun!();
      checkActive();
      final runtime = await _resolveRuntime!();
      checkActive();
      await Directory(pluginDataDir).create(recursive: true);
      checkActive();

      final baseEnv = await _safeReadEnv(
        _readEnvironment,
        Platform.environment,
      );
      checkActive();
      resolvedProxyEnv = await _safeReadEnv(_readProxyEnvironment, const {});
      checkActive();
      final mergedEnv = {...baseEnv, ...resolvedProxyEnv};
      final env = {
        ...mergedEnv,
        ...BuiltinScheduler.environmentOverlay(baseEnvironment: mergedEnv),
      };

      final args = buildRunnerArgs(
        runtime,
        pluginDir: pluginDir,
        entryPath: entryPath,
      );

      final Process process;
      try {
        process = await IsolateProcess.start(
          bun,
          args,
          workingDirectory: pluginDir,
          environment: env,
          includeParentEnvironment: Platform.isWindows,
          runInShell:
              Platform.isWindows &&
              RegExp(r'\.(cmd|bat)$', caseSensitive: false).hasMatch(bun),
        );
      } on ProcessException catch (error) {
        throw StateError(
          'Failed to start plugin "$pluginId": ${error.message}',
        );
      }

      final childJob = process is IsolateProcess
          ? null
          : WindowsChildJob.attach(process.pid);
      if (process is! IsolateProcess && childJob == null) {
        trackManagedChildProcess(process.pid);
      }
      if (_generation != gen) {
        process.stdin.done.ignore();
        unawaited(
          stopProcessTree(
            process.pid,
            exited: process.exitCode.then<void>((_) {}),
            force: true,
            childJob: childJob,
            terminateJob: isolateProcessJobTerminator(process),
          ).whenComplete(() => childJob?.close()),
        );
        throw StateError('Plugin "$pluginId" was stopped while starting.');
      }
      final platform = _safePlatform();
      resolvedHostInfo =
          _hostInfo ??
          PluginHostInfo(
            isRemote: false,
            platform: _protocolPlatform(platform.os),
            arch: platform.arch,
          );
      resolvedDataDir = _dataDir ?? DataDirectory.current.path;
      resolvedPluginDataDir = pluginDataDir;
      channel = _LocalProcessChannel(
        process,
        registry: _processRegistry,
        shutdownGrace: shutdownGrace,
        childJob: childJob,
      );
      unawaited(_processRegistry.add(process.pid));
    }

    if (_generation != gen) {
      unawaited(channel.close().catchError((Object _) {}));
      throw StateError('Plugin "$pluginId" was stopped while starting.');
    }

    final rpcLines = StreamController<String>();
    final peer = RpcPeer(rpcLines.stream, channel.writeLine);

    _channel = channel;
    _peer = peer;
    _rpcLines = rpcLines;
    _activeHostInfo = resolvedHostInfo;
    _negotiatedProtocolVersion = 1;
    _live.add(this);

    _registerHandlers(peer);

    _stdoutSub = channel.stdoutLines.listen(
      (line) {
        if (line.trimLeft().startsWith('{')) {
          if (!rpcLines.isClosed) rpcLines.add(line);
        } else if (line.isNotEmpty) {
          _appendLog('[stdout] $line');
        }
      },
      onDone: () {
        if (!rpcLines.isClosed) unawaited(rpcLines.close());
      },
      onError: (Object error) {
        _appendLog('[stdout:error] $error');
        if (!rpcLines.isClosed) unawaited(rpcLines.close());
      },
    );

    _stderrSub = channel.stderrLines.listen(
      (line) {
        if (line.isNotEmpty) _appendLog('[stderr] $line');
      },
      onError: (Object error) {
        _appendLog('[stderr:error] $error');
      },
    );

    unawaited(
      channel.exitCode.then(
        (code) => _handleExit(gen, code),
        onError: (Object _) => _handleExit(gen, -1),
      ),
    );

    try {
      final result = await peer
          .request('initialize', {
            'protocolVersion': protocolVersion,
            'appVersion': _appVersion,
            'platform': resolvedHostInfo.platform,
            'arch': resolvedHostInfo.arch,
            'dataDir': resolvedDataDir,
            'pluginDataDir': resolvedPluginDataDir,
            'locale': _readLocale?.call() ?? Platform.localeName,
            'config': config,
            'secrets': secrets,
            'proxyEnv': resolvedProxyEnv,
            'hostInfo': resolvedHostInfo.toJson(),
          })
          .timeout(initializeTimeout);

      if (_generation != gen) {
        await _terminateChannel(
          gen,
          channel,
          peer,
          rpcLines,
          notifySessions: false,
        );
        throw StateError('Plugin "$pluginId" was stopped while starting.');
      }

      if (result is Map) {
        if (result['protocolVersion'] case final num ver) {
          _negotiatedProtocolVersion = ver.toInt();
        }
        if (result['capabilities'] case final List rawCaps) {
          final parsed = KernelPluginManifest.parseCapabilities(rawCaps);
          if (parsed.isNotEmpty) _onCapabilities?.call(parsed);
        }
      }
      _initialized = true;
      if (channel is _LocalProcessChannel) {
        // Refresh registry metadata after initialize so the child's isolated
        // POSIX PGID (set by runner.ts at startup) is captured reliably.
        unawaited(_processRegistry.add(channel.pid));
      }
    } on Object catch (error) {
      if (_generation != gen) rethrow;
      await _terminateChannel(
        gen,
        channel,
        peer,
        rpcLines,
        notifySessions: false,
      );
      final tail = stderrTail(20);
      final suffix = tail.isEmpty ? '' : '\n$tail';
      throw StateError(
        'Plugin "$pluginId" failed to initialize: $error$suffix',
      );
    }

    if (_sessions.isEmpty) {
      _scheduleIdleTimer();
    }
  }

  void _registerHandlers(RpcPeer peer) {
    peer.handlers['host/beforeEdit'] = (params, _) async {
      if (params case {
        'instanceId': final String instanceId,
        'path': final String path,
      }) {
        await _sessions[instanceId]?.onBeforeEdit?.call(path);
      }
      return const {'ok': true};
    };

    peer.handlers['host/afterEdit'] = (params, _) async {
      if (params case {
        'instanceId': final String instanceId,
        'path': final String path,
      }) {
        await _sessions[instanceId]?.onAfterEdit?.call(path);
      }
      return const {'ok': true};
    };

    peer.handlers['host/openUrl'] = (params, _) async {
      final rawUrl = switch (params) {
        {'url': final String url} => url,
        final String url => url,
        _ => null,
      };
      if (rawUrl == null || rawUrl.trim().isEmpty) {
        throw const FormatException('Missing URL.');
      }
      final uri = Uri.tryParse(rawUrl.trim());
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        throw FormatException('Blocked non-http(s) URL: "$rawUrl".');
      }
      final opened = await _onOpenUrl(uri);
      return {'opened': opened};
    };

    peer.handlers['host/getSecret'] = (params, _) async {
      final key = _requireSecretKey(params);
      final reader = _onGetSecret;
      if (reader == null) {
        throw UnsupportedError('Plugin secret storage is not configured.');
      }
      final value = await reader(key);
      return {'value': value};
    };

    peer.handlers['host/setSecret'] = (params, _) async {
      final key = _requireSecretKey(params);
      if (params is! Map || params['value'] is! String) {
        throw const FormatException('host/setSecret requires a string value.');
      }
      final writer = _onSetSecret;
      if (writer == null) {
        throw UnsupportedError('Plugin secret storage is not configured.');
      }
      await writer(key, params['value']! as String);
      return const {'ok': true};
    };

    peer.handlers['host/deleteSecret'] = (params, _) async {
      final key = _requireSecretKey(params);
      final deleter = _onDeleteSecret;
      if (deleter == null) {
        throw UnsupportedError('Plugin secret storage is not configured.');
      }
      await deleter(key);
      return const {'ok': true};
    };

    peer.handlers['host/promptInput'] = (params, _) async {
      if (params is! Map) {
        throw const FormatException('host/promptInput requires an object.');
      }
      final request = PluginPromptRequest.fromJson(params);
      final handler = _onPromptInput;
      if (handler == null) return const {'value': null};
      final value = await handler(request);
      return {'value': value};
    };

    peer.handlers['host/promptForm'] = (params, _) async {
      if (params is! Map) {
        throw const FormatException('host/promptForm requires an object.');
      }
      final request = PluginPromptFormRequest.fromJson(params);
      final handler = _onPromptForm;
      if (handler == null) return const {'values': null};
      final values = await handler(request);
      if (values == null) return const {'values': null};
      return {'values': _sanitizePromptFormValues(request, values)};
    };

    peer.handlers['host/modelProxy'] = (params, _) async {
      final prompt = params is Map && params['prompt'] == false ? false : true;
      final handler = onModelProxy;
      if (handler == null) {
        throw const RemoteException(
          'PERMISSION_NOT_DECLARED: Plugin does not declare usesAppModels.',
          code: -32001,
        );
      }
      final proxy = await handler(prompt: prompt);
      return {'proxy': proxy};
    };

    peer.handlers['host/downloadAsset'] = (params, _) async {
      if (params is! Map) {
        throw const FormatException('host/downloadAsset requires an object.');
      }
      final request = PluginDownloadAssetRequest.fromJson(params);
      final handler = _onDownloadAsset;
      if (handler == null) {
        throw UnsupportedError(
          'Asset download forwarding is not supported on this host.',
        );
      }
      final result = await handler(request);
      return {
        'path': result.path,
        if (result.size != null) 'size': result.size,
      };
    };

    peer.handlers['host/forwardLoopback'] = (params, _) async {
      final rawPort = params is Map ? params['remotePort'] : null;
      if (rawPort is! num) {
        throw const FormatException(
          'host/forwardLoopback requires numeric "remotePort".',
        );
      }
      final port = rawPort.toInt();
      if (port < 1 || port > 65535) {
        throw FormatException('Invalid remotePort: $port.');
      }
      final handler = _onForwardLoopback;
      if (handler == null) {
        throw UnsupportedError(
          'Loopback port forwarding is not supported on this host.',
        );
      }
      final result = await handler(port);
      return {'localPort': result.localPort, 'id': result.id};
    };

    peer.handlers['host/closeLoopback'] = (params, _) async {
      final id = params is Map ? params['id'] : null;
      if (id is! String || id.trim().isEmpty) {
        throw const FormatException(
          'host/closeLoopback requires non-empty "id".',
        );
      }
      await _onCloseLoopback?.call(id.trim());
      return const {'ok': true};
    };

    peer.handlers['host/readLocalCredentials'] = (_, _) async {
      final handler = _onReadLocalCredentials;
      if (handler == null) return const {'credentials': null};
      final credentials = await handler();
      return {'credentials': credentials};
    };

    peer.handlers['host/mcpCall'] = (params, _) async {
      if (params is! Map) {
        throw const FormatException('host/mcpCall requires an object.');
      }
      final server = params['server'];
      final rawMessage = params['message'];
      if (server is! String || server.isEmpty || rawMessage is! Map) {
        throw const FormatException(
          'host/mcpCall requires "server" string and "message" object.',
        );
      }
      final message = _stringKeyedMap(rawMessage);
      final instanceId = params['instanceId'];
      final Future<Map<String, Object?>?> Function(
        String,
        Map<String, Object?>,
      )?
      handler;
      if (instanceId is String && instanceId.isNotEmpty) {
        handler = _sessions[instanceId]?.onMcpCall ?? _onMcpCall;
        if (handler == null) {
          throw UnsupportedError(
            'No MCP handler is attached for "$server" on session "$instanceId".',
          );
        }
      } else if (_onMcpCall case final fallback?) {
        handler = fallback;
      } else if (_sessions.length == 1) {
        handler = _sessions.values.single.onMcpCall;
        if (handler == null) {
          throw UnsupportedError('No MCP handler is attached for "$server".');
        }
      } else if (_sessions.length > 1) {
        throw StateError(
          'host/mcpCall requires "instanceId" when multiple sessions are attached.',
        );
      } else {
        throw UnsupportedError('No MCP handler is attached for "$server".');
      }
      final response = await handler(server, message);
      return {'response': response};
    };

    peer.handlers['host/readStoreChain'] = (params, _) async {
      final instanceId = params is Map ? params['instanceId'] : null;
      if (instanceId is! String || instanceId.isEmpty) {
        throw const FormatException(
          'host/readStoreChain requires non-empty "instanceId".',
        );
      }
      final sessionHandler = _sessions[instanceId]?.onReadStoreChain;
      final PluginStoreChainSnapshot snapshot;
      if (sessionHandler != null) {
        snapshot = await sessionHandler();
      } else if (_onReadStoreChain case final fallback?) {
        snapshot = await fallback(instanceId);
      } else {
        snapshot = (
          chain: const <Map<String, Object?>>[],
          extras: const <Map<String, Object?>>[],
          file: null,
          sessionId: null,
          leaf: null,
        );
      }
      final knownLength = params is Map ? params['knownLength'] : null;
      final hasKnownLeaf = params is Map && params.containsKey('knownLeaf');
      final knownLeaf = hasKnownLeaf ? params['knownLeaf'] : null;
      if (knownLength is int &&
          knownLength == snapshot.chain.length &&
          (!hasKnownLeaf
              ? snapshot.leaf == null
              : knownLeaf == snapshot.leaf)) {
        return {
          'unchanged': true,
          'file': snapshot.file,
          'sessionId': snapshot.sessionId,
          'leaf': snapshot.leaf,
        };
      }
      return {
        'chain': _projectStoreChainForPlugin(snapshot.chain),
        if (snapshot.extras != null) 'extras': snapshot.extras,
        'file': snapshot.file,
        'sessionId': snapshot.sessionId,
        'leaf': snapshot.leaf,
      };
    };

    peer.notificationHandlers['host/storeNote'] = (params) {
      if (params is! Map) return;
      final instanceId = params['instanceId'];
      if (instanceId is! String || instanceId.isEmpty) return;
      final rawPayload = params['note'] ?? params['entry'];
      if (rawPayload is! Map) return;
      final payload = _stringKeyedMap(rawPayload);
      var op = params['op'] is String ? params['op']! as String : 'note';
      var entry = payload;
      // Support 2-arg SDK signature `storeNote(instanceId, { op, entry })`
      // as well as `storeNote(instanceId, entry, 'append' | 'note')`.
      if (op == 'note' && payload['op'] is String && payload['entry'] is Map) {
        op = payload['op']! as String;
        entry = _stringKeyedMap(payload['entry']);
      }
      final hooks = _sessions[instanceId];
      if (hooks?.onStoreNote case final handler?) {
        handler(op, entry);
      } else {
        _onStoreNote?.call(instanceId, op, entry);
      }
    };

    peer.notificationHandlers['session/event'] = (params) {
      if (params case {
        'instanceId': final String instanceId,
        'event': final Object? event,
      }) {
        _sessions[instanceId]?.onEvent(event);
      }
    };

    peer.notificationHandlers['session/state'] = (params) {
      if (params case {
        'instanceId': final String instanceId,
        'state': final Object? state,
      }) {
        _sessions[instanceId]?.onState(state);
      }
    };

    peer.notificationHandlers['session/stream'] = (params) {
      if (params case {
        'instanceId': final String instanceId,
        'message': final Map message,
      }) {
        _sessions[instanceId]?.onStream?.call(_stringKeyedMap(message));
      }
    };

    peer.notificationHandlers['host/actionProgress'] = (params) {
      if (params is! Map) return;
      final progress = PluginActionProgress.fromJson(params);
      if (progress.actionId.isEmpty) return;
      _onActionProgress?.call(progress);
    };

    peer.notificationHandlers['plugin/quotaUpdated'] = (params) {
      final raw = params is Map && params.containsKey('quota')
          ? params['quota']
          : params;
      final snapshot = raw == null
          ? null
          : PluginQuotaSnapshot.tryFromJson(raw);
      if (raw == null || snapshot != null) {
        _onQuotaUpdated?.call(snapshot);
      }
    };

    peer.notificationHandlers['plugin/accountsUpdated'] = (params) {
      final raw = params is Map && params.containsKey('accounts')
          ? params['accounts']
          : params;
      final snapshot = raw == null
          ? null
          : PluginAccountsSnapshot.tryFromJson(raw);
      if (raw == null || snapshot != null) {
        _onAccountsUpdated?.call(snapshot);
      }
    };

    peer.notificationHandlers['plugin/statusUpdated'] = (params) {
      final raw =
          params is Map &&
              params.containsKey('status') &&
              !params.containsKey('cards')
          ? params['status']
          : params;
      final panel = PluginStatusPanel.tryFromJson(raw);
      if (panel != null) _onStatusUpdated?.call(panel);
    };

    peer.notificationHandlers['plugin/modelsUpdated'] = (params) {
      final raw =
          params is Map &&
              params.containsKey('result') &&
              !params.containsKey('models')
          ? params['result']
          : params;
      final result = PluginEventCodec.decodeModelListResult(raw);
      if (result != null) _onModelsUpdated?.call(result);
    };

    peer.notificationHandlers['host/log'] = (params) {
      if (params is! Map) return;
      final level = params['level'] is String ? params['level'] : 'info';
      final message = params['message'] is String ? params['message'] : '';
      final data = params['data'];
      final suffix = data == null ? '' : ' ${_safeJson(data)}';
      _appendLog('[$level] $message$suffix');
    };
  }

  Future<Object?> request(
    String method, [
    Object? params,
    Duration? timeout,
    Future<void>? cancel,
  ]) async {
    var cancelled = false;
    cancel?.then((_) => cancelled = true, onError: (Object _) {});
    await ensureStarted();
    if (cancelled) throw const RpcCancelled();
    final peer = _peer;
    if (peer == null || peer.isClosed) {
      throw StateError('Plugin "$pluginId" process is not running.');
    }
    _cancelIdleTimer();
    _activeRequests++;
    try {
      final future = peer.request(method, params, cancel);
      return timeout == null ? await future : await future.timeout(timeout);
    } finally {
      _activeRequests--;
      if (_sessions.isEmpty && isRunning) {
        _scheduleIdleTimer();
      }
    }
  }

  void notify(String method, [Object? params]) {
    final peer = _peer;
    if (peer == null || peer.isClosed) return;
    peer.notify(method, params);
  }

  // --- Wire Protocol v2 RPC callers ------------------------------------------

  Future<PluginStatusPanel?> getStatus({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/status', {
      'refresh': refresh,
    }, timeout);
    return PluginStatusPanel.tryFromJson(result);
  }

  Future<PluginActionResult> runAction(
    String actionId, {
    Map<String, Object?> params = const {},
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final result = await request(
      'plugin/action',
      {'actionId': actionId, 'params': params},
      timeout,
      cancel,
    );
    if (result is Map) return PluginActionResult.fromJson(result);
    return const PluginActionResult(ok: true);
  }

  Future<PluginModelListResult?> getModels({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/models', {
      'refresh': refresh,
    }, timeout);
    return PluginEventCodec.decodeModelListResult(result);
  }

  Future<PluginQuotaSnapshot?> getQuota({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/quota', {'refresh': refresh}, timeout);
    return PluginQuotaSnapshot.tryFromJson(result);
  }

  Future<PluginAccountsSnapshot?> getAccounts({
    bool refresh = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/accounts', {
      'refresh': refresh,
    }, timeout);
    return PluginAccountsSnapshot.tryFromJson(result);
  }

  Future<PluginAccountActionResult> runAccountAction({
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final result = await request(
      'plugin/accountAction',
      {
        'action': action,
        'accountId': ?accountId,
        'enabled': ?enabled,
        'label': ?label,
        'order': ?order,
        'strategy': ?strategy,
        if (params.isNotEmpty) 'params': params,
      },
      timeout,
      cancel,
    );
    if (result is Map) return PluginAccountActionResult.fromJson(result);
    return const PluginAccountActionResult(ok: true);
  }

  Future<PluginAccountSelectResult?> selectAccount({
    String? sessionId,
    String? model,
    String? strategy,
    List<String>? exclude,
    bool peek = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/selectAccount', {
      'sessionId': ?sessionId,
      'model': ?model,
      'strategy': ?strategy,
      if (exclude != null && exclude.isNotEmpty) 'exclude': exclude,
      if (peek) 'peek': true,
    }, timeout);
    return PluginAccountSelectResult.tryFromJson(result);
  }

  Future<({String text, Map<String, Object?>? usage})?> auxiliaryPrompt({
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final result = await request(
      'plugin/auxiliaryPrompt',
      {
        'prompt': prompt,
        'systemPrompt': ?systemPrompt,
        'model': ?model,
        'effort': ?effort,
        'maxTokens': ?maxTokens,
        'cwd': ?cwd,
      },
      timeout,
      cancel,
    );
    if (result case {'text': final String text}) {
      return (
        text: text,
        usage: result['usage'] is Map ? _stringKeyedMap(result['usage']) : null,
      );
    }
    return null;
  }

  Future<void> forgetSession({
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await request('plugin/forgetSession', {
      'sessionId': sessionId,
      'remoteSessionId': ?remoteSessionId,
      'cwd': ?cwd,
    }, timeout);
  }

  Future<PluginCredentialSyncResult?> syncCredentials({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request(
      'plugin/syncCredentials',
      const <String, Object?>{},
      timeout,
    );
    return PluginCredentialSyncResult.tryFromJson(result);
  }

  Future<void> warm({
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await request('plugin/warm', {'cwd': ?cwd}, timeout);
  }

  Future<Map<String, Object?>?> restoreSwarm({
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/restoreSwarm', {
      'sessionId': sessionId,
      'remoteSessionId': ?remoteSessionId,
      'cwd': ?cwd,
    }, timeout);
    final raw = result is Map && result.containsKey('snapshot')
        ? result['snapshot']
        : result;
    return raw is Map ? _stringKeyedMap(raw) : null;
  }

  Future<List<Map<String, Object?>>> readSwarmTranscript({
    required String conversationId,
    String? cwd,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request('plugin/readSwarmTranscript', {
      'conversationId': conversationId,
      'cwd': ?cwd,
    }, timeout);
    final raw = result is Map && result['steps'] is List
        ? result['steps']! as List
        : result is List
        ? result
        : const <Object?>[];
    return [
      for (final item in raw)
        if (item is Map) _stringKeyedMap(item),
    ];
  }

  Future<Map<String, Object?>?> exportLocalCredentials({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final result = await request(
      'plugin/exportLocalCredentials',
      const <String, Object?>{},
      timeout,
    );
    final raw = result is Map && result.containsKey('credentials')
        ? result['credentials']
        : result;
    return raw is Map ? _stringKeyedMap(raw) : null;
  }

  Future<Map<String, Object?>?> rawControl(
    String instanceId,
    String subtype,
    Map<String, Object?> requestPayload, {
    String? requestId,
    Duration? timeout,
  }) async {
    final result = await request('session/rawControl', {
      'instanceId': instanceId,
      'subtype': subtype,
      'request': requestPayload,
      'requestId': ?requestId,
    }, timeout);
    final raw = result is Map && result.containsKey('response')
        ? result['response']
        : result;
    return raw is Map ? _stringKeyedMap(raw) : null;
  }

  Future<void> rawMessage(
    String instanceId,
    Map<String, Object?> message, {
    Duration? timeout,
  }) async {
    await request('session/rawMessage', {
      'instanceId': instanceId,
      'message': message,
    }, timeout);
  }

  Future<Map<String, Object?>?> contextUsage(
    String instanceId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final result = await request('session/contextUsage', {
      'instanceId': instanceId,
    }, timeout);
    final raw = result is Map && result.containsKey('usage')
        ? result['usage']
        : result;
    return raw is Map ? _stringKeyedMap(raw) : null;
  }

  // --- Lifecycle -------------------------------------------------------------

  Future<void> notifyConfigUpdated(
    Map<String, Object?> config,
    Map<String, String> secrets, {
    Map<String, String>? proxyEnv,
  }) async {
    if (!isRunning) return;
    try {
      await request('plugin/configUpdated', {
        'config': config,
        'secrets': secrets,
        'proxyEnv': ?proxyEnv,
      }, const Duration(seconds: 5));
    } on Object catch (error) {
      _appendLog('[warn] plugin/configUpdated failed: $error');
    }
  }

  Future<void> notifyProxyUpdated(Map<String, String> proxyEnv) async {
    if (!isRunning) return;
    try {
      await request('plugin/configUpdated', {
        'proxyEnv': proxyEnv,
      }, const Duration(seconds: 5));
    } on Object catch (error) {
      _appendLog('[warn] plugin/configUpdated (proxy) failed: $error');
    }
  }

  Future<void> stop({String? reason}) {
    if (_stopping case final stopping?) return stopping;
    final channel = _channel;
    final peer = _peer;
    final rpcLines = _rpcLines;
    if (channel == null || peer == null || rpcLines == null) {
      _generation++;
      _initialized = false;
      _cancelIdleTimer();
      _live.remove(this);
      final starting = _starting;
      if (starting != null) {
        return starting.catchError((Object _) {});
      }
      return Future.value();
    }
    final gen = _generation;
    final future =
        _terminateChannel(
          gen,
          channel,
          peer,
          rpcLines,
          reason: reason,
        ).whenComplete(() {
          _stopping = null;
        });
    _stopping = future;
    return future;
  }

  Future<void> _terminateChannel(
    int gen,
    PluginTransportChannel channel,
    RpcPeer peer,
    StreamController<String> rpcLines, {
    bool notifySessions = true,
    String? reason,
  }) async {
    _cancelIdleTimer();
    final stdoutSub = _stdoutSub;
    final stderrSub = _stderrSub;
    if (_generation == gen) {
      _generation++;
      _initialized = false;
      _channel = null;
      _peer = null;
      _rpcLines = null;
      _stdoutSub = null;
      _stderrSub = null;
    }
    _live.remove(this);

    if (!peer.isClosed) {
      try {
        await peer.request('shutdown').timeout(shutdownGrace);
      } on Object {
        // Proceed to close channel and terminate process.
      }
      peer.close();
    }
    unawaited(stdoutSub?.cancel());
    unawaited(stderrSub?.cancel());
    if (!rpcLines.isClosed) {
      unawaited(rpcLines.close());
    }
    try {
      await channel.close();
    } on Object {
      // Channel already closed.
    }
    await _logWrite;
    if (notifySessions && _sessions.isNotEmpty) {
      final message = reason ?? 'Plugin "$pluginId" was stopped.';
      final detail = stderrTail(40);
      for (final hooks in List.of(_sessions.values)) {
        hooks.onProcessExit(message, detail);
      }
    }
  }

  void _handleExit(int gen, int code) {
    if (_generation != gen || _channel == null) return;
    _cancelIdleTimer();
    final peer = _peer;
    final rpcLines = _rpcLines;
    final stdoutSub = _stdoutSub;
    final stderrSub = _stderrSub;
    _initialized = false;
    _channel = null;
    _peer = null;
    _rpcLines = null;
    _stdoutSub = null;
    _stderrSub = null;
    _live.remove(this);
    unawaited(stdoutSub?.cancel());
    unawaited(stderrSub?.cancel());
    if (peer != null && !peer.isClosed) peer.close();
    if (rpcLines != null && !rpcLines.isClosed) unawaited(rpcLines.close());

    if (_stopping != null) return;
    final message = 'Plugin "$pluginId" exited unexpectedly (code $code).';
    _appendLog('[error] $message');
    final detail = stderrTail(40);
    for (final hooks in List.of(_sessions.values)) {
      hooks.onProcessExit(message, detail);
    }
  }

  void _scheduleIdleTimer() {
    _cancelIdleTimer();
    // Finishing a concurrent status probe must not stop a long-running action.
    if (_activeRequests > 0 || idleTtl <= Duration.zero) return;
    _idleTimer = Timer(idleTtl, () {
      if (_sessions.isEmpty && isRunning) {
        unawaited(stop());
      }
    });
  }

  void _cancelIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _appendLog(String line) {
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final formatted = '$timestamp $line';
    _logBuffer.addLast(formatted);
    while (_logBuffer.length > maxBufferedLines) {
      _logBuffer.removeFirst();
    }
    final file = logFile;
    _logWrite = _logWrite.then((_) async {
      try {
        await file.parent.create(recursive: true);
        if (await file.exists()) {
          final size = await file.length();
          if (size > maxLogFileBytes) {
            final bytes = await file.readAsBytes();
            final tail = bytes.length > _retainedLogBytes
                ? bytes.sublist(bytes.length - _retainedLogBytes)
                : bytes;
            await file.writeAsBytes(tail, flush: false);
          }
        }
        await file.writeAsString('$formatted\n', mode: FileMode.append);
      } on FileSystemException {
        // Best-effort logging.
      }
    });
  }

  static String _requireSecretKey(Object? params) {
    final raw = params is Map ? params['key'] : params;
    if (raw is! String || !isValidSecretKey(raw)) {
      throw const FormatException(
        'Secret key must be a non-empty string without control characters.',
      );
    }
    return raw;
  }

  static Map<String, Object?> _stringKeyedMap(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String) key: value,
    };
  }

  static Future<Map<String, String>> _safeReadEnv(
    Future<Map<String, String>> Function() reader,
    Map<String, String> fallback,
  ) async {
    try {
      return await reader();
    } on Object {
      return fallback;
    }
  }

  static ({String os, String arch}) _safePlatform() {
    try {
      final plat = machinePlatform();
      return (os: plat.os, arch: plat.arch);
    } on Object {
      return (os: Platform.operatingSystem, arch: 'x64');
    }
  }

  static String _protocolPlatform(String os) => switch (os) {
    'darwin' => 'macos',
    'win' => 'windows',
    _ => os,
  };

  static String _safeJson(Object? value) {
    try {
      return jsonEncode(value);
    } on Object {
      return '$value';
    }
  }

  static Map<String, Object?> _sanitizePromptFormValues(
    PluginPromptFormRequest request,
    Map<String, Object?> raw,
  ) {
    final sanitized = <String, Object?>{};
    for (final field in request.fields) {
      if (!raw.containsKey(field.key)) continue;
      final value = raw[field.key];
      switch (field.type) {
        case PluginPromptFormFieldType.string:
          if (value is String) sanitized[field.key] = value;
        case PluginPromptFormFieldType.number:
          if (value is num && value.isFinite) sanitized[field.key] = value;
        case PluginPromptFormFieldType.boolean:
          if (value is bool) sanitized[field.key] = value;
        case PluginPromptFormFieldType.enumeration:
          if (value is String) sanitized[field.key] = value;
      }
    }
    return sanitized;
  }
}

class _LocalProcessChannel implements PluginTransportChannel {
  _LocalProcessChannel(
    this._process, {
    required this._registry,
    required this._shutdownGrace,
    this.childJob,
  }) {
    _process.stdin.done.ignore();
    unawaited(
      _process.exitCode.whenComplete(() {
        final job = childJob;
        childJob = null;
        job?.close();
        unawaited(_registry.remove(_process.pid));
      }),
    );
  }

  final Process _process;
  final ChildProcessRegistry _registry;
  final Duration _shutdownGrace;
  WindowsChildJob? childJob;

  int get pid => _process.pid;

  @override
  late final Stream<String> stdoutLines = _process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  @override
  late final Stream<String> stderrLines = _process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void writeLine(String line) {
    try {
      _process.stdin.add(utf8.encode('$line\n'));
    } on Object {
      // Process exited; exitCode listener handles cleanup.
    }
  }

  @override
  Future<void> close() async {
    final job = childJob;
    childJob = null;
    await stopProcessTree(
      _process.pid,
      exited: _process.exitCode.then<void>((_) {}),
      timeout: const Duration(seconds: 1),
      childJob: job,
      terminateJob: isolateProcessJobTerminator(_process),
      gracefulClose: () => _process.stdin
          .close()
          .timeout(const Duration(milliseconds: 500))
          .catchError((Object _) {}),
      gracefulTimeout: _shutdownGrace,
    );
    job?.close();
    await _registry.remove(_process.pid);
  }
}

/// Projects a host session chain into a lightweight view for plugin RPCs
/// without mutating the underlying [SessionStore] or JSONL file:
/// - Entries before the last `compact_boundary` are replaced by minimal stubs
///   (keeping `uuid`, `type`, `subtype`, `agyLocalOnly`, plus tiny
///   `goal_status` attachments needed by plugins such as Codex `/goal`).
/// - Entries after the last `compact_boundary` have `toolUseResult` (e.g.
///   full `originalFile` blobs for Edit UI diffs) stripped.
List<Map<String, Object?>> _projectStoreChainForPlugin(
  List<Map<String, Object?>> chain,
) {
  var lastBoundary = -1;
  for (var i = chain.length - 1; i >= 0; i--) {
    final entry = chain[i];
    if (entry['type'] == 'system' && entry['subtype'] == 'compact_boundary') {
      lastBoundary = i;
      break;
    }
  }
  return [
    for (var i = 0; i < chain.length; i++)
      _projectStoreEntryForPlugin(chain[i], beforeCompaction: i < lastBoundary),
  ];
}

Map<String, Object?> _projectStoreEntryForPlugin(
  Map<String, Object?> entry, {
  required bool beforeCompaction,
}) {
  if (beforeCompaction) {
    if (entry['type'] == 'attachment' &&
        entry['attachment'] is Map &&
        (entry['attachment']! as Map)['type'] == 'goal_status') {
      return entry;
    }
    return <String, Object?>{
      '_agyStub': true,
      if (entry['uuid'] case final Object uuid) 'uuid': uuid,
      if (entry['type'] case final Object type) 'type': type,
      if (entry['subtype'] case final Object subtype) 'subtype': subtype,
      if (entry['agyLocalOnly'] == true) 'agyLocalOnly': true,
    };
  }
  if (!entry.containsKey('toolUseResult')) return entry;
  return <String, Object?>{
    for (final MapEntry(:key, :value) in entry.entries)
      if (key != 'toolUseResult') key: value,
  };
}
