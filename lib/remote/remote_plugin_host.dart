import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, McpBridge;
import 'package:bao_remote/client.dart'
    show RemoteClient, RemoteException, RemotePluginProcess, RpcError;
import 'package:bao_remote/files.dart' show IdeFileExistsException;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart'
    show ChangeNotifier, debugPrint, visibleForTesting;
import 'package:path/path.dart' as p;

import '../kernel/agent_kernel.dart';
import '../kernel/claude_code/claude_code_transport.dart';
import '../kernel/extension_switches.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../kernel/plugins/kernel_plugin_manager_io.dart'
    show IoKernelPluginManager;
import '../kernel/plugins/plugin_claude_transport.dart';
import '../kernel/plugins/plugin_runtime_assets.dart';
import '../models/launch_environment.dart';
import '../network/network_proxy_io.dart';
import '../platform/data_dir.dart' show DataDirectory;
import 'remote_location.dart';
import 'remote_oauth_bridge.dart';
import 'remote_proxy.dart';
import 'ssh_host.dart';

/// [PluginTransportChannel] wrapping a [RemotePluginProcess] over
/// [RemoteClient] with UTF-8 decoding and line splitting on stdout/stderr.
class RemotePluginChannel implements PluginTransportChannel {
  RemotePluginChannel(this._process);

  final RemotePluginProcess _process;

  @override
  late final Stream<String> stdoutLines = _process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  @override
  late final Stream<String> stderrLines = _process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  @override
  void writeLine(String line) => _process.writeLine(line);

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<void> close() => _process.close();
}

/// Metadata returned once a remote host has the runtime, host bundle, and
/// plugin package synced and verified.
class RemotePluginSyncResult {
  const RemotePluginSyncResult({
    required this.pluginId,
    required this.dataDir,
    required this.pluginDataDir,
    required this.pluginDir,
    required this.entryPath,
    required this.runtimeHash,
    required this.pluginHash,
    required this.hostInfo,
    this.proxyEnv = const {},
  });

  final String pluginId;
  final String dataDir;
  final String pluginDataDir;
  final String pluginDir;
  final String entryPath;
  final String runtimeHash;
  final String pluginHash;
  final PluginHostInfo hostInfo;
  final Map<String, String> proxyEnv;
}

/// Remote workspace session hooks (brief loading, remote MCP bridging with
/// optional loopback TCP forwarding, live flag-settings sync, remote handoff
/// transcript writing, and cleanup) bound to one plugin transport lifecycle.
class RemotePluginSessionBridge {
  const RemotePluginSessionBridge({
    required this.loadBrief,
    required this.loadMcpServers,
    required this.onFlagSettingsChanged,
    required this.writeHandoff,
    required this.close,
  });

  final Future<Map<String, Object?>?> Function() loadBrief;
  final Future<List<Map<String, Object?>>> Function() loadMcpServers;
  final Future<void> Function(Map<String, Object?> merged)
  onFlagSettingsChanged;
  final Future<String?> Function(String markdown) writeHandoff;
  final Future<void> Function() close;
}

/// Generic remote SSH/WSL plugin execution engine implementing
/// [RemotePluginBridge].
///
/// Syncs the execution runtime (4-second direct probe on the remote host with
/// automatic desktop download + chunked SHA-256 upload fallback), the host
/// runner bundle (`runner.js`, `sdk.js`, `acp.js`), and each plugin package,
/// deduplicating concurrent syncs per `(host, pluginId)`.
///
/// Also bridges `host/downloadAsset` (desktop HTTPS download with
/// `allowedPrefixes` and SHA-256/SHA-512 verification in a background isolate,
/// cached under `<dataDir>/cache/plugin-assets/`, uploaded in chunks to the
/// remote host) and `host/forwardLoopback` / `host/closeLoopback` via
/// [RemoteOAuthCallbackBridge].
class RemotePluginHost implements RemotePluginBridge {
  RemotePluginHost({
    SshHosts? hosts,
    KernelPluginManager? Function()? manager,
    PluginRuntimeAssets? runtimeAssets,
    String? dataDir,
    this.runtimeVersion = BunRuntime.pinnedVersion,
    String runtimeReleaseBaseUrl = BunRuntime.defaultReleaseBaseUrl,
    this.directProbeTimeout = defaultDirectProbeTimeout,
    this.chunkSize = defaultChunkSize,
    this.maxDownloadBytes = defaultMaxDownloadBytes,
    this.downloadTimeout = const Duration(seconds: 60),
    HttpClient Function()? httpClientFactory,
    Future<Map<String, String>> Function(RemoteClient client)? proxyEnvironment,
    Future<RemoteOAuthCallbackBridge?> Function(
      RemoteClient client,
      int remotePort,
    )?
    loopbackStarter,
    @visibleForTesting
    Future<List<InternetAddress>> Function(String host)? lookupHost,
    @visibleForTesting this._sessionFactory,
    @visibleForTesting this._allowInsecureHttp = false,
  }) : _hostsOverride = hosts,
       _manager = manager ?? _defaultManager,
       _runtimeAssetsOverride = runtimeAssets,
       _dataDirOverride = dataDir,
       _runtimeReleaseBaseUrl = runtimeReleaseBaseUrl.endsWith('/')
           ? runtimeReleaseBaseUrl.substring(
               0,
               runtimeReleaseBaseUrl.length - 1,
             )
           : runtimeReleaseBaseUrl,
       _httpClientFactory = httpClientFactory ?? _proxiedHttpClient,
       _proxyEnvironment = proxyEnvironment ?? _safeRemoteProxyEnv,
       _loopbackStarter = loopbackStarter ?? RemoteOAuthCallbackBridge.start,
       _lookupHost = lookupHost ?? InternetAddress.lookup;

  /// Shared application-wide instance assigned to
  /// `KernelPluginManager.remoteBridge`.
  static RemotePluginHost instance = RemotePluginHost();

  /// Default timeout for probing direct remote runtime download before falling
  /// back to desktop download + chunked upload.
  static const defaultDirectProbeTimeout = Duration(seconds: 4);

  /// Default chunk size (256 KB) for `plugin.uploadChunk` transfers.
  static const defaultChunkSize = 256 * 1024;

  /// Default maximum size of a downloaded runtime archive or plugin asset.
  static const defaultMaxDownloadBytes = 256 * 1024 * 1024;

  static const _maxRedirects = 10;
  static final _targetPattern = RegExp(r'^[a-z0-9-]+$');
  static final _sha256Pattern = RegExp(r'^[A-Fa-f0-9]{64}$');
  static final _sha512Pattern = RegExp(r'^[A-Fa-f0-9]{128}$');
  static final _controlChars = RegExp(r'[\x00-\x1f\x7f]');

  final SshHosts? _hostsOverride;
  final KernelPluginManager? Function() _manager;
  final PluginRuntimeAssets? _runtimeAssetsOverride;
  final String? _dataDirOverride;
  final String runtimeVersion;
  final String _runtimeReleaseBaseUrl;
  final Duration directProbeTimeout;
  final int chunkSize;
  final int maxDownloadBytes;
  final Duration downloadTimeout;
  final HttpClient Function() _httpClientFactory;
  final Future<Map<String, String>> Function(RemoteClient client)
  _proxyEnvironment;
  final Future<RemoteOAuthCallbackBridge?> Function(
    RemoteClient client,
    int remotePort,
  )
  _loopbackStarter;
  final Future<List<InternetAddress>> Function(String host) _lookupHost;
  final AgentKernel? Function(
    String pluginId,
    KernelContext context, {
    String? remoteHost,
  })?
  _sessionFactory;
  final bool _allowInsecureHttp;

  PluginRuntimeAssets? _lazyRuntimeAssets;
  final math.Random _random = math.Random.secure();
  int _nonce = 0;

  final Map<(SshHost, String), Future<RemotePluginSyncResult>> _syncing = {};
  final Map<(SshHost, String), List<void Function(String, double?)>>
  _syncProgress = {};
  final Map<SshHost, Future<void>> _ensuringRuntime = {};
  final Map<SshHost, Future<String>> _syncingHostRuntime = {};
  final Map<String, Future<File>> _downloadingRuntimeZips = {};
  final Map<String, Future<File>> _downloadingAssets = {};
  final Map<String, ({String host, RemoteOAuthCallbackBridge bridge})>
  _loopbacks = {};
  final Map<String, Set<RemotePluginChannel>> _channels = {};
  final Map<String, ({String host, RemoteClient client, String sessionId})>
  _mcpSessions = {};
  int _disposeEpoch = 0;
  final Map<String, int> _hostDisposeEpoch = {};

  ({String key, Uint8List bytes, String sha256})? _packedHostRuntime;

  SshHosts get _hosts => _hostsOverride ?? SshHosts.instance;

  /// Returns the [SshHost] managed by this plugin host for [hostName].
  SshHost hostFor(String hostName) => _hosts[hostName];
  String get _dataDir => _dataDirOverride ?? DataDirectory.current.path;
  PluginRuntimeAssets get _runtimeAssets =>
      _runtimeAssetsOverride ??
      (_lazyRuntimeAssets ??= createPluginRuntimeAssets());

  static KernelPluginManager? _defaultManager() => KernelPluginManager.current;

  static HttpClient _proxiedHttpClient() => HttpClient()
    ..userAgent = 'baocode-ide'
    ..findProxy = NetworkProxy.instance.findProxy;

  static Future<Map<String, String>> _safeRemoteProxyEnv(
    RemoteClient client,
  ) async {
    try {
      return await remoteProxyEnvironment(client);
    } on Object {
      return const {};
    }
  }

  /// Ensures the plugin execution runtime, host runner bundle, and [pluginId]
  /// package are synced on [host]. Concurrent calls for the same
  /// `(host, pluginId)` share a single in-flight operation.
  Future<RemotePluginSyncResult> ensureSynced(
    SshHost host,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
    Future<void>? cancel,
  }) {
    final key = (host, pluginId);
    if (onProgress != null) {
      (_syncProgress[key] ??= []).add(onProgress);
    }
    return _syncing[key] ??= _ensureSynced(host, pluginId, cancel: cancel)
        .whenComplete(() {
          _syncing.remove(key);
          _syncProgress.remove(key);
        });
  }

  void _emitSyncProgress(
    SshHost host,
    String pluginId,
    String stage,
    double? progress,
  ) {
    final listeners = _syncProgress[(host, pluginId)];
    if (listeners == null || listeners.isEmpty) return;
    final clamped = progress?.clamp(0.0, 1.0).toDouble();
    for (final listener in List.of(listeners)) {
      listener(stage, clamped);
    }
  }

  Future<RemotePluginSyncResult> _ensureSynced(
    SshHost host,
    String pluginId, {
    Future<void>? cancel,
  }) async {
    final manager = _manager();
    if (manager == null) {
      throw StateError('Plugin manager is not initialized.');
    }
    await manager.ready;
    final record =
        manager.findByKernelId(pluginId) ?? manager.installedById(pluginId);
    if (record == null) {
      throw StateError('Plugin "$pluginId" is not installed locally.');
    }
    final installDir = manager.installDirOf(record.id);
    if (installDir == null || !Directory(installDir).existsSync()) {
      throw StateError('Plugin "$pluginId" files are missing locally.');
    }

    final client = await host.ready;
    final status = await client.pluginStatus();
    final runtimeReady = status['runtimeReady'] == true;
    final remoteRuntimeHash = status['runtimeHash'] as String?;
    final rawSynced = status['syncedPlugins'];
    final syncedPlugins = <String, String>{
      if (rawSynced is Map)
        for (final entry in rawSynced.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
    };
    final remoteDataDir = (status['dataDir'] as String? ?? '').isNotEmpty
        ? status['dataDir']! as String
        : (host.dataDir ?? '');
    if (remoteDataDir.isEmpty) {
      throw StateError(
        'Remote host ${RemoteLocation.hostName(host.host)} did not report a '
        'data directory.',
      );
    }
    final platform = status['platform'] as String? ?? 'linux';
    final arch = status['arch'] as String? ?? 'x64';
    final remotePaths = platform == 'windows' ? p.windows : p.posix;
    final proxyEnv = await _proxyEnvironment(client);

    if (!runtimeReady) {
      await _ensureRuntimeOnHost(
        host,
        client,
        env: proxyEnv,
        onProgress: (p) => _emitSyncProgress(host, pluginId, 'runtime', p),
        cancel: cancel,
      );
    }

    final runtimeHash = await _ensureHostRuntimeOnHost(
      host,
      client,
      remoteHash: remoteRuntimeHash,
      onProgress: (p) => _emitSyncProgress(host, pluginId, 'syncing', p),
      cancel: cancel,
    );

    final packedPlugin = await _packDirectoryAside(
      installDir,
      excludeNames: const {'node_modules', '.git', '.DS_Store'},
    );
    if (syncedPlugins[record.id] != packedPlugin.sha256) {
      _emitSyncProgress(host, pluginId, 'syncing', 0);
      await _uploadBytesChunked(
        client,
        kind: 'plugin',
        fileName: '${record.id}.tar.gz',
        bytes: packedPlugin.bytes,
        id: record.id,
        version: record.manifest.version,
        sha256: packedPlugin.sha256,
        installDeps: record.manifest.hasRuntimeDependencies,
        commitEnv: record.manifest.hasRuntimeDependencies ? proxyEnv : null,
        onProgress: (fraction) =>
            _emitSyncProgress(host, pluginId, 'syncing', fraction),
        cancel: cancel,
      );
    }

    final kernelsDir = remotePaths.join(remoteDataDir, 'kernels');
    return RemotePluginSyncResult(
      pluginId: record.id,
      dataDir: remoteDataDir,
      pluginDataDir: remotePaths.join(kernelsDir, 'data', record.id),
      pluginDir: remotePaths.join(kernelsDir, 'installed', record.id),
      entryPath: record.manifest.entry,
      runtimeHash: runtimeHash,
      pluginHash: packedPlugin.sha256,
      hostInfo: PluginHostInfo(
        isRemote: true,
        hostName: host.host,
        platform: platform,
        arch: arch,
      ),
      proxyEnv: proxyEnv,
    );
  }

  Future<void> _ensureRuntimeOnHost(
    SshHost host,
    RemoteClient client, {
    Map<String, String> env = const {},
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) => _ensuringRuntime[host] ??=
      _runEnsureRuntimeOnHost(
        host,
        client,
        env: env,
        onProgress: onProgress,
        cancel: cancel,
      ).whenComplete(() {
        _ensuringRuntime.remove(host);
      });

  Future<void> _runEnsureRuntimeOnHost(
    SshHost host,
    RemoteClient client, {
    Map<String, String> env = const {},
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) async {
    final hostLabel = RemoteLocation.hostName(host.host);
    onProgress?.call(null);

    Map<String, Object?> response;
    try {
      response = await client.pluginEnsureRuntime(
        version: runtimeVersion,
        directProbeMs: directProbeTimeout.inMilliseconds,
        env: env.isEmpty ? null : env,
        cancel: cancel,
      );
    } on RemoteException catch (error) {
      throw StateError(
        'Could not prepare plugin runtime on $hostLabel: '
        '${_sanitizeRuntimeMessage(error.message)}',
      );
    }

    if (response['ready'] == true) {
      onProgress?.call(1.0);
      return;
    }
    if (response['needsUpload'] != true) {
      throw StateError('Could not prepare plugin runtime on $hostLabel.');
    }

    final target = response['target'];
    if (target is! String || !_targetPattern.hasMatch(target)) {
      throw StateError(
        'Remote host $hostLabel reported an unsupported runtime target.',
      );
    }
    final asset = 'bun-$target.zip';
    final tag = 'bun-v$runtimeVersion';
    final sumsUrl = Uri.parse('$_runtimeReleaseBaseUrl/$tag/SHASUMS256.txt');
    final assetUrl = Uri.parse('$_runtimeReleaseBaseUrl/$tag/$asset');
    _validateUrl(sumsUrl);
    _validateUrl(assetUrl);

    final String sumsText;
    try {
      sumsText = await _fetchText(sumsUrl, cancel: cancel);
    } on Object catch (error) {
      if (error is StateError && error.message == 'Download was cancelled.') {
        rethrow;
      }
      throw StateError(
        'Could not download the plugin runtime checksum manifest.',
      );
    }
    final expectedSha = BunRuntime.parseShaSums(sumsText)[asset];
    if (expectedSha == null) {
      throw StateError(
        'Plugin runtime checksum manifest is missing an entry for $hostLabel.',
      );
    }

    final cacheFile = File(
      p.join(_dataDir, 'cache', 'runtime-uploads', runtimeVersion, asset),
    );
    final alreadyCached = await _verifyFileDigestsAside(
      cacheFile.path,
      sha256: expectedSha,
    );
    if (!alreadyCached) {
      await _downloadRuntimeZip(
        assetUrl,
        cacheFile,
        expectedSha: expectedSha,
        onProgress: (fraction) => onProgress?.call(
          fraction == null ? null : 0.5 * fraction.clamp(0.0, 1.0),
        ),
        cancel: cancel,
      );
    }

    try {
      await _uploadFileChunked(
        client,
        kind: 'runtime',
        fileName: asset,
        file: cacheFile,
        version: runtimeVersion,
        sha256: expectedSha,
        onProgress: (fraction) => onProgress?.call(
          alreadyCached ? fraction : 0.5 + 0.5 * fraction.clamp(0.0, 1.0),
        ),
        cancel: cancel,
      );
    } on Object catch (error) {
      if (error is StateError && error.message == 'Upload was cancelled.') {
        rethrow;
      }
      throw StateError('Could not transfer the plugin runtime to $hostLabel.');
    }
    onProgress?.call(1.0);
  }

  Future<File> _downloadRuntimeZip(
    Uri url,
    File cacheFile, {
    required String expectedSha,
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) => _downloadingRuntimeZips[cacheFile.path] ??=
      _downloadToFile(
            url,
            cacheFile,
            sha256: expectedSha,
            onProgress: onProgress,
            cancel: cancel,
          )
          .catchError((Object error) {
            if (error is StateError &&
                error.message.toLowerCase().contains('checksum')) {
              throw StateError(
                'Plugin runtime checksum mismatch (SHA-256 verification failed).',
              );
            }
            throw StateError('Could not download the plugin runtime.');
          })
          .whenComplete(() {
            _downloadingRuntimeZips.remove(cacheFile.path);
          });

  Future<String> _ensureHostRuntimeOnHost(
    SshHost host,
    RemoteClient client, {
    required String? remoteHash,
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) => _syncingHostRuntime[host] ??=
      _runEnsureHostRuntimeOnHost(
        client,
        remoteHash: remoteHash,
        onProgress: onProgress,
        cancel: cancel,
      ).whenComplete(() {
        _syncingHostRuntime.remove(host);
      });

  Future<String> _runEnsureHostRuntimeOnHost(
    RemoteClient client, {
    required String? remoteHash,
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) async {
    final runtime = await _runtimeAssets.ensureExtracted();
    if (runtime == null) {
      throw StateError('Plugin host runtime files are not available.');
    }
    final files = {
      'runner.js': runtime.runnerPath,
      'sdk.js': runtime.sdkPath,
      'acp.js': runtime.acpPath,
    };
    final keyParts = <String>[];
    for (final entry in files.entries) {
      if (!entry.value.endsWith('.js')) {
        throw StateError(
          'Bundled plugin host runtime files are required for remote execution.',
        );
      }
      final file = File(entry.value);
      if (!file.existsSync()) {
        throw StateError('Plugin host runtime file is missing: ${entry.key}.');
      }
      final stat = file.statSync();
      keyParts.add(
        '${entry.value}:${stat.size}:${stat.modified.microsecondsSinceEpoch}',
      );
    }
    final cacheKey = keyParts.join('|');
    var packed = _packedHostRuntime;
    if (packed == null || packed.key != cacheKey) {
      final result = await _packNamedFilesAside(files);
      packed = (key: cacheKey, bytes: result.bytes, sha256: result.sha256);
      _packedHostRuntime = packed;
    }
    if (remoteHash == packed.sha256) {
      return packed.sha256;
    }
    await _uploadBytesChunked(
      client,
      kind: 'hostRuntime',
      fileName: 'host-runtime.tar.gz',
      bytes: packed.bytes,
      version: runtime.version,
      sha256: packed.sha256,
      onProgress: onProgress,
      cancel: cancel,
    );
    return packed.sha256;
  }

  @override
  Future<RemotePluginLaunch> openChannel(
    String hostName,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final host = _hosts[hostName];
    final synced = await ensureSynced(host, pluginId, onProgress: onProgress);
    final client = await host.ready;
    final process = await client.pluginStart(
      pluginId: synced.pluginId,
      entry: synced.entryPath,
      runtimeHash: synced.runtimeHash,
      env: synced.proxyEnv,
    );
    final channel = RemotePluginChannel(process);
    final set = _channels[hostName] ??= {};
    set.add(channel);
    unawaited(
      channel.exitCode.whenComplete(() {
        set.remove(channel);
        if (set.isEmpty) _channels.remove(hostName);
      }),
    );
    return RemotePluginLaunch(
      channel: channel,
      hostInfo: synced.hostInfo,
      dataDir: synced.dataDir,
      pluginDataDir: synced.pluginDataDir,
      pluginDir: synced.pluginDir,
      entryPath: synced.entryPath,
      proxyEnv: synced.proxyEnv,
    );
  }

  @override
  Future<PluginDownloadAssetResult> downloadAsset(
    String hostName,
    PluginDownloadAssetRequest request, {
    void Function(double? progress)? onProgress,
  }) => downloadAssetForHost(_hosts[hostName], request, onProgress: onProgress);

  /// Downloads [request.url] on the desktop (validating HTTPS and
  /// [request.allowedPrefixes], verifying [request.sha256]/[request.sha512] in
  /// a background isolate, caching in `<dataDir>/cache/plugin-assets/`) and
  /// uploads it in chunks to [request.destPath] on [host].
  Future<PluginDownloadAssetResult> downloadAssetForHost(
    SshHost host,
    PluginDownloadAssetRequest request, {
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) async {
    final rawUrl = request.url.trim();
    if (rawUrl.isEmpty || _controlChars.hasMatch(rawUrl)) {
      throw const FormatException('Invalid download URL.');
    }
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) {
      throw const FormatException('Invalid download URL.');
    }
    _validateUrl(uri);
    _validateAllowedPrefixes(rawUrl, uri, request.allowedPrefixes);
    if (!_allowInsecureHttp) {
      await _validateHostAddress(uri);
    }

    final expectedSha256 = _normalizeDigest(
      request.sha256,
      'sha256',
      _sha256Pattern,
    );
    final expectedSha512 = _normalizeDigest(
      request.sha512,
      'sha512',
      _sha512Pattern,
    );
    final hasDigest = expectedSha256 != null || expectedSha512 != null;

    final cacheDir = p.join(_dataDir, 'cache', 'plugin-assets');
    final cacheKey =
        '${crypto.sha256.convert(utf8.encode('$rawUrl|${expectedSha512 ?? ''}|${expectedSha256 ?? ''}'))}';
    final safeName = _safeAssetFileName(request.destPath, uri);
    final urlName = _safeAssetFileName('', uri);
    final cacheFile = File(p.join(cacheDir, '$cacheKey-$urlName'));

    final alreadyCached =
        hasDigest &&
        await _verifyFileDigestsAside(
          cacheFile.path,
          sha256: expectedSha256,
          sha512: expectedSha512,
        );
    final File localFile;
    if (alreadyCached) {
      localFile = cacheFile;
    } else if (hasDigest) {
      localFile = await (_downloadingAssets[cacheFile.path] ??=
          _downloadToFile(
            uri,
            cacheFile,
            sha256: expectedSha256,
            sha512: expectedSha512,
            allowedPrefixes: request.allowedPrefixes,
            onProgress: (fraction) => onProgress?.call(
              fraction == null ? null : 0.5 * fraction.clamp(0.0, 1.0),
            ),
            cancel: cancel,
          ).whenComplete(() {
            _downloadingAssets.remove(cacheFile.path);
          }));
    } else {
      final tempFile = File(p.join(cacheDir, '.tmp-${_nextToken()}-$safeName'));
      localFile = await _downloadToFile(
        uri,
        tempFile,
        allowedPrefixes: request.allowedPrefixes,
        onProgress: (fraction) => onProgress?.call(
          fraction == null ? null : 0.5 * fraction.clamp(0.0, 1.0),
        ),
        cancel: cancel,
      );
    }

    try {
      final client = await host.ready;
      final size = await localFile.length();
      final committed = await _uploadFileChunked(
        client,
        kind: 'asset',
        fileName: safeName,
        file: localFile,
        destPath: request.destPath,
        sha256: expectedSha256,
        sha512: expectedSha512,
        onProgress: (fraction) => onProgress?.call(
          alreadyCached ? fraction : 0.5 + 0.5 * fraction.clamp(0.0, 1.0),
        ),
        cancel: cancel,
      );
      onProgress?.call(1.0);
      return (
        path: committed['path'] as String? ?? request.destPath,
        size: size,
      );
    } finally {
      if (!hasDigest && await localFile.exists()) {
        await localFile.delete().catchError((_) => localFile);
      }
    }
  }

  @override
  Future<PluginLoopbackForward> forwardLoopback(
    String hostName,
    int remotePort,
  ) => forwardLoopbackForHost(_hosts[hostName], remotePort);

  /// Binds `127.0.0.1:<localPort ?? remotePort>` on the desktop and forwards
  /// incoming TCP connections to [remotePort] on [host] using
  /// [RemoteOAuthCallbackBridge].
  ///
  /// Pass `localPort: 0` when an ephemeral desktop port is acceptable (for
  /// example when forwarding a remote `McpHttpServer` whose URL is rewritten
  /// for a local plugin); omit it for OAuth callbacks that require an exact
  /// port match.
  Future<PluginLoopbackForward> forwardLoopbackForHost(
    SshHost host,
    int remotePort, {
    int? localPort,
  }) async {
    if (remotePort <= 0 || remotePort > 65535) {
      throw FormatException('Invalid remote loopback port: $remotePort.');
    }
    final client = await host.ready;
    final bridge =
        localPort != null && _loopbackStarter == RemoteOAuthCallbackBridge.start
        ? await RemoteOAuthCallbackBridge.start(
            client,
            remotePort,
            localPort: localPort,
          )
        : await _loopbackStarter(client, remotePort);
    if (bridge == null) {
      throw StateError(
        'Could not bind local loopback port ${localPort ?? remotePort} for '
        'forwarding.',
      );
    }
    final id = _nextToken();
    _loopbacks[id] = (host: host.host, bridge: bridge);
    return (localPort: bridge.localPort, id: id);
  }

  @override
  Future<void> closeLoopback(String id) async {
    final entry = _loopbacks.remove(id);
    await entry?.bridge.close();
  }

  @override
  Future<Map<String, String>> proxyEnvironment(String hostName) async {
    final client = _hosts[hostName].client;
    if (client == null || client.peer.isClosed) return const {};
    return _proxyEnvironment(client);
  }

  /// Creates the remote-workspace session bridge for a plugin running on
  /// [hostName]'s workspace described by [remoteLaunch].
  ///
  /// When [forwardMcpLoopback] is `true` (used when the plugin itself runs
  /// locally on desktop against a remote workspace), loopback URLs returned by
  /// `plugin.mcpOpen` / `plugin.mcpUpdateSwitches` are forwarded over TCP via
  /// [forwardLoopbackForHost] (reusing one forward per remote port) and
  /// rewritten to `http://127.0.0.1:<localPort>/...` while preserving headers.
  ///
  /// [briefLaunch], when supplied, controls the launch metadata passed to
  /// [PluginClaudeTransport.encodeForeignBrief] (for example, local scratch
  /// `cwd`, empty `directories`/`readable`, and injected remote workspace
  /// `instructions`), while `plugin.brief` and `plugin.mcpOpen` still receive
  /// [remoteLaunch]'s remote path, additional directories, and `strict` mode.
  RemotePluginSessionBridge createSessionBridge(
    String hostName,
    ClaudeLaunch remoteLaunch, {
    String? sessionId,
    ClaudeLaunch? briefLaunch,
    List<String> extraExcludeServers = const [],
    bool forwardMcpLoopback = true,
  }) {
    final sshHost = _hosts[hostName];
    final cwd = RemoteLocation.pathOf(remoteLaunch.cwd);
    final effectiveLaunch = cwd == remoteLaunch.cwd
        ? remoteLaunch
        : remoteLaunch.copyWith(cwd: cwd);
    final encodedBriefLaunch = briefLaunch ?? effectiveLaunch;
    final additional = [
      for (final dir in remoteLaunch.directories)
        if (RemoteLocation.hostOf(dir) == hostName)
          RemoteLocation.pathOf(dir)
        else if (!RemoteLocation.isRemote(dir))
          dir,
    ];
    final strict = remoteLaunch.tools != null && !remoteLaunch.userServers;
    final excludeServers = [
      ...{...remoteLaunch.sdkServers, ...extraExcludeServers},
    ];
    var currentFlagSettings = _sanitizeFlagSettings(remoteLaunch.settings);
    var disabledServers = {
      ...McpBridge.disabledServersFromSettings(currentFlagSettings),
      ...remoteLaunch.switches.disabledServers,
    };
    var disabledTools = <String, Set<String>>{
      for (final entry in McpBridge.disabledToolsFromSettings(
        currentFlagSettings,
      ).entries)
        entry.key: Set<String>.of(entry.value),
    };
    for (final entry in remoteLaunch.switches.disabledTools.entries) {
      (disabledTools[entry.key] ??= <String>{}).addAll(entry.value);
    }
    var deniedRules = {
      ...McpBridge.deniedRulesFromSettings(currentFlagSettings),
      ...remoteLaunch.switches.denyRules,
    };

    final mcpToken = _nextToken();
    RemoteClient? mcpClient;
    String? mcpSessionId;
    Future<List<Map<String, Object?>>>? openingMcp;
    RemoteClient? mcpUnsupportedClient;
    RemoteClient? briefUnsupportedClient;
    var transportClosed = false;
    var switchesVersion = 0;

    final mcpForwards = <int, PluginLoopbackForward>{};
    final openingForwards = <int, Future<PluginLoopbackForward>>{};
    RemoteClient? forwardClient;
    var handoffCounter = 0;

    Future<void> closeMcpForwards() async {
      final ids = [for (final forward in mcpForwards.values) forward.id];
      mcpForwards.clear();
      openingForwards.clear();
      forwardClient = null;
      if (ids.isEmpty) return;
      await Future.wait([
        for (final id in ids) closeLoopback(id).catchError((Object _) {}),
      ]);
    }

    Future<List<Map<String, Object?>>> rewriteServers(
      RemoteClient client,
      List<Map<String, Object?>> servers,
      int openGeneration,
    ) async {
      if (!forwardMcpLoopback || servers.isEmpty) return servers;
      if (forwardClient != null && !identical(forwardClient, client)) {
        await closeMcpForwards();
      }
      if (transportClosed || _disposalGeneration(hostName) != openGeneration) {
        return const [];
      }
      forwardClient ??= client;
      final out = <Map<String, Object?>>[];
      for (final server in servers) {
        final rawUrl = server['url'];
        if (rawUrl is! String) {
          out.add(server);
          continue;
        }
        final uri = Uri.tryParse(rawUrl);
        if (uri == null ||
            uri.scheme.toLowerCase() != 'http' ||
            !uri.hasPort ||
            !_isLoopbackHost(uri.host)) {
          out.add(server);
          continue;
        }
        final remotePort = uri.port;
        try {
          final existing = mcpForwards[remotePort];
          final PluginLoopbackForward forward;
          if (existing != null && _loopbacks.containsKey(existing.id)) {
            forward = existing;
          } else {
            forward = await (openingForwards[remotePort] ??=
                () async {
                  final created = await forwardLoopbackForHost(
                    sshHost,
                    remotePort,
                    localPort: 0,
                  );
                  if (transportClosed ||
                      _disposalGeneration(hostName) != openGeneration ||
                      !identical(forwardClient, client)) {
                    unawaited(
                      closeLoopback(created.id).catchError((Object _) {}),
                    );
                    throw StateError('Remote MCP bridge closed.');
                  }
                  mcpForwards[remotePort] = created;
                  return created;
                }().whenComplete(() {
                  openingForwards.remove(remotePort);
                }));
          }
          if (transportClosed ||
              _disposalGeneration(hostName) != openGeneration) {
            return const [];
          }
          final rewritten = Map<String, Object?>.of(server);
          rewritten['url'] = uri
              .replace(host: '127.0.0.1', port: forward.localPort)
              .toString();
          out.add(rewritten);
        } on Object catch (error) {
          if (!transportClosed) {
            debugPrint(
              'Remote MCP loopback forward failed on $hostName for '
              '${server['name']}: $error',
            );
          }
        }
      }
      return out;
    }

    Future<void> closeMcpSession() async {
      transportClosed = true;
      final tracked = _mcpSessions.remove(mcpToken);
      final client = tracked?.client ?? mcpClient;
      final activeSessionId = tracked?.sessionId ?? mcpSessionId;
      mcpClient = null;
      mcpSessionId = null;
      await Future.wait([
        closeMcpForwards(),
        if (client != null && activeSessionId != null && !client.peer.isClosed)
          client.pluginMcpClose(activeSessionId).catchError((Object _) {}),
      ]);
    }

    Future<({bool found, List<Map<String, Object?>> servers})?> pushSwitches(
      RemoteClient client,
      String activeSessionId,
    ) async {
      final version = switchesVersion;
      final result = await client.pluginMcpUpdateSwitches(
        sessionId: activeSessionId,
        disabledServers: disabledServers,
        disabledTools: disabledTools,
        deniedRules: deniedRules,
      );
      if (result == null) {
        mcpUnsupportedClient = client;
        return null;
      }
      if (!result.found) {
        if (identical(mcpClient, client) && mcpSessionId == activeSessionId) {
          _mcpSessions.remove(mcpToken);
          mcpClient = null;
          mcpSessionId = null;
        }
        return result;
      }
      if (version != switchesVersion &&
          !transportClosed &&
          !client.peer.isClosed &&
          identical(mcpClient, client) &&
          mcpSessionId == activeSessionId &&
          _mcpSessions.containsKey(mcpToken)) {
        return pushSwitches(client, activeSessionId);
      }
      return result;
    }

    Future<List<Map<String, Object?>>> loadMcpServers() {
      if (transportClosed) return Future.value(const []);
      if (openingMcp case final inflight?) return inflight;
      final openGeneration = _disposalGeneration(hostName);
      final future =
          () async {
            RemoteClient? client;
            try {
              client = await sshHost.ready;
              if (transportClosed ||
                  _disposalGeneration(hostName) != openGeneration ||
                  client.peer.isClosed ||
                  identical(mcpUnsupportedClient, client)) {
                return const <Map<String, Object?>>[];
              }
              if (mcpSessionId != null && !_mcpSessions.containsKey(mcpToken)) {
                mcpClient = null;
                mcpSessionId = null;
              }
              if (mcpSessionId case final existingId?
                  when identical(mcpClient, client)) {
                final updated = await pushSwitches(client, existingId);
                if (updated == null ||
                    transportClosed ||
                    _disposalGeneration(hostName) != openGeneration) {
                  return const <Map<String, Object?>>[];
                }
                if (updated.found) {
                  return await rewriteServers(
                    client,
                    updated.servers,
                    openGeneration,
                  );
                }
              }
              final openVersion = switchesVersion;
              final proxyEnv = await _proxyEnvironment(client);
              if (transportClosed ||
                  _disposalGeneration(hostName) != openGeneration ||
                  client.peer.isClosed) {
                return const <Map<String, Object?>>[];
              }
              final opened = await client.pluginMcpOpen(
                sessionId: mcpToken,
                cwd: cwd,
                additional: additional,
                flagSettings: currentFlagSettings,
                strict: strict,
                disabledServers: disabledServers,
                disabledTools: disabledTools,
                deniedRules: deniedRules,
                excludeServers: excludeServers,
                env: proxyEnv.isEmpty ? null : proxyEnv,
              );
              if (opened == null) {
                mcpUnsupportedClient = client;
                return const <Map<String, Object?>>[];
              }
              final openedSessionId = opened.sessionId;
              if (openedSessionId == null) {
                return const <Map<String, Object?>>[];
              }
              if (transportClosed ||
                  _disposalGeneration(hostName) != openGeneration ||
                  client.peer.isClosed) {
                if (!client.peer.isClosed) {
                  unawaited(
                    client
                        .pluginMcpClose(openedSessionId)
                        .catchError((Object _) {}),
                  );
                }
                return const <Map<String, Object?>>[];
              }
              mcpClient = client;
              mcpSessionId = openedSessionId;
              _mcpSessions[mcpToken] = (
                host: hostName,
                client: client,
                sessionId: openedSessionId,
              );
              if (openVersion != switchesVersion) {
                final synced = await pushSwitches(client, openedSessionId);
                if (transportClosed ||
                    _disposalGeneration(hostName) != openGeneration) {
                  return const <Map<String, Object?>>[];
                }
                return await rewriteServers(
                  client,
                  synced?.servers ?? const <Map<String, Object?>>[],
                  openGeneration,
                );
              }
              return await rewriteServers(
                client,
                opened.servers,
                openGeneration,
              );
            } on Object catch (error) {
              if (client != null && _isMethodNotFound(error)) {
                mcpUnsupportedClient = client;
              }
              debugPrint('Remote MCP bridge unavailable on $hostName: $error');
              return const <Map<String, Object?>>[];
            }
          }().whenComplete(() {
            openingMcp = null;
          });
      openingMcp = future;
      return future;
    }

    Future<Map<String, Object?>?> loadBrief() async {
      if (encodedBriefLaunch.ownPrompt || transportClosed) {
        return PluginClaudeTransport.encodeForeignBrief(
          encodedBriefLaunch,
          const ForeignBrief(),
        );
      }
      RemoteClient? client;
      try {
        client = await sshHost.ready;
        if (transportClosed ||
            client.peer.isClosed ||
            identical(briefUnsupportedClient, client)) {
          return PluginClaudeTransport.encodeForeignBrief(
            encodedBriefLaunch,
            const ForeignBrief(),
          );
        }
        final raw = await client.pluginBrief(
          cwd: cwd,
          additional: additional,
          readAdditional: remoteLaunch.folderInstructions,
          flagSettings: currentFlagSettings,
          skillsDirectory: encodedBriefLaunch.skillsDirectory,
          ownPrompt: encodedBriefLaunch.ownPrompt,
        );
        if (raw == null) {
          briefUnsupportedClient = client;
          return PluginClaudeTransport.encodeForeignBrief(
            encodedBriefLaunch,
            const ForeignBrief(),
          );
        }
        return PluginClaudeTransport.encodeForeignBrief(
          encodedBriefLaunch,
          decodeForeignBrief(raw),
        );
      } on Object catch (error) {
        if (client != null && _isMethodNotFound(error)) {
          briefUnsupportedClient = client;
        }
        debugPrint('Remote brief unavailable on $hostName: $error');
        return PluginClaudeTransport.encodeForeignBrief(
          encodedBriefLaunch,
          const ForeignBrief(),
        );
      }
    }

    Future<void> onFlagSettingsChanged(Map<String, Object?> merged) async {
      final next = _sanitizeFlagSettings(merged);
      final permsChanged =
          jsonEncode(next['permissions']) !=
          jsonEncode(currentFlagSettings['permissions']);
      final serversChanged =
          jsonEncode(next[ExtensionSwitches.serversKey]) !=
          jsonEncode(currentFlagSettings[ExtensionSwitches.serversKey]);
      final toolsChanged =
          jsonEncode(next[ExtensionSwitches.toolsKey]) !=
          jsonEncode(currentFlagSettings[ExtensionSwitches.toolsKey]);
      currentFlagSettings = next;
      if (!permsChanged && !serversChanged && !toolsChanged) return;
      if (permsChanged) {
        deniedRules = McpBridge.deniedRulesFromSettings(next);
        disabledServers = McpBridge.disabledServersFromSettings(next);
        disabledTools = McpBridge.disabledToolsFromSettings(next);
      } else {
        if (serversChanged) {
          disabledServers = McpBridge.disabledServersFromSettings(next);
        }
        if (toolsChanged) {
          disabledTools = McpBridge.disabledToolsFromSettings(next);
        }
      }
      switchesVersion++;
      if (transportClosed) return;
      final inflight = openingMcp;
      if (inflight != null) {
        await inflight.catchError((Object _) => const <Map<String, Object?>>[]);
        return;
      }
      if (mcpSessionId != null && !_mcpSessions.containsKey(mcpToken)) {
        mcpClient = null;
        mcpSessionId = null;
      }
      final client = mcpClient;
      final activeSessionId = mcpSessionId;
      if (client == null ||
          activeSessionId == null ||
          client.peer.isClosed ||
          identical(mcpUnsupportedClient, client)) {
        return;
      }
      try {
        await pushSwitches(client, activeSessionId);
      } on Object catch (error) {
        if (_isMethodNotFound(error)) {
          mcpUnsupportedClient = client;
        }
        debugPrint('Remote MCP switch update failed on $hostName: $error');
      }
    }

    final rawSessionId = sessionId ?? remoteLaunch.resume ?? mcpToken;
    final sanitizedSessionId = rawSessionId.replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final safeSessionId =
        sanitizedSessionId.isEmpty ||
            sanitizedSessionId == '.' ||
            sanitizedSessionId == '..'
        ? mcpToken
        : sanitizedSessionId;

    Future<String?> writeHandoff(String markdown) async {
      if (transportClosed) return null;
      try {
        final client = await sshHost.ready;
        if (transportClosed || client.peer.isClosed) return null;
        final dataDir = client.hello?.dataDir;
        if (dataDir == null || dataDir.isEmpty) return null;
        final remotePaths = client.hello?.platform.os == 'win'
            ? p.windows
            : p.posix;
        final handoffsDir = remotePaths.join(dataDir, 'handoffs');
        final sessionDir = remotePaths.join(handoffsDir, safeSessionId);
        // Use a dedicated `root` under `dataDir` rather than the project cwd so
        // `LocalFiles` snapshot state is never shared with the IDE editor.
        final fsRoot = handoffsDir;
        for (final dir in [dataDir, handoffsDir, sessionDir]) {
          try {
            await client.create(fsRoot, dir, directory: true);
          } on IdeFileExistsException {
            // Already exists.
          }
        }
        final bytes = utf8.encode(markdown);
        String? writtenPath;
        for (var attempt = 0; attempt < 1000; attempt++) {
          final index = ++handoffCounter;
          final candidate = remotePaths.join(sessionDir, 'handoff-$index.md');
          final firstEnd = math.min(bytes.length, chunkSize);
          try {
            await client.writeBytes(
              fsRoot,
              candidate,
              bytes.sublist(0, firstEnd),
            );
            var offset = firstEnd;
            while (offset < bytes.length) {
              final nextEnd = math.min(bytes.length, offset + chunkSize);
              await client.appendBytes(
                fsRoot,
                candidate,
                offset,
                bytes.sublist(offset, nextEnd),
              );
              offset = nextEnd;
            }
            writtenPath = candidate;
            break;
          } on IdeFileExistsException {
            // Resumed session already wrote this index; try the next one.
          }
        }
        return writtenPath;
      } on Object catch (error) {
        debugPrint('Remote handoff write failed on $hostName: $error');
        return null;
      }
    }

    return RemotePluginSessionBridge(
      loadBrief: loadBrief,
      loadMcpServers: loadMcpServers,
      onFlagSettingsChanged: onFlagSettingsChanged,
      writeHandoff: writeHandoff,
      close: closeMcpSession,
    );
  }

  static bool _isLoopbackHost(String host) {
    final normalized = host.trim().toLowerCase();
    return normalized == '127.0.0.1' ||
        normalized == 'localhost' ||
        normalized == '::1' ||
        normalized == '[::1]';
  }

  @override
  Future<ClaudeCodeTransport?> startTransport(
    String hostName,
    String pluginId,
    ClaudeLaunch launch,
  ) async {
    final manager = _manager();
    final ioManager = manager is IoKernelPluginManager ? manager : null;
    if (manager == null || (ioManager == null && _sessionFactory == null)) {
      return null;
    }
    final record =
        manager.findByKernelId(pluginId) ?? manager.installedById(pluginId);
    if (record == null) return null;
    final canonicalId = record.id;
    final cwd = RemoteLocation.pathOf(launch.cwd);
    final effectiveLaunch = cwd == launch.cwd
        ? launch
        : launch.copyWith(cwd: cwd);
    final sessionBridge = createSessionBridge(
      hostName,
      launch,
      briefLaunch: effectiveLaunch,
      forwardMcpLoopback: false,
    );

    final ClaudeCodeTransport transport;
    try {
      transport = await PluginClaudeTransport.start(
        effectiveLaunch,
        pluginId: canonicalId,
        label: record.manifest.label,
        protocolMode: record.manifest.protocolMode,
        legacyKernelIds: record.manifest.legacyKernelIds,
        handoffDir: ioManager?.handoffDir,
        isRemote: true,
        briefLoader: sessionBridge.loadBrief,
        mcpServersLoader: sessionBridge.loadMcpServers,
        onFlagSettingsChanged: sessionBridge.onFlagSettingsChanged,
        createKernel: (context) {
          final session = _sessionFactory != null
              ? _sessionFactory(canonicalId, context, remoteHost: hostName)
              : ioManager!.createSession(
                  canonicalId,
                  context,
                  remoteHost: hostName,
                );
          if (session == null) {
            throw ClaudeUnavailable('Plugin "$pluginId" is not installed.');
          }
          return session;
        },
        onModelsChanged:
            (models, efforts, {contexts = const {}, fast = const {}}) {
              manager.recordPluginModels(
                canonicalId,
                models,
                efforts: efforts,
                contexts: contexts,
                fast: fast,
                host: hostName,
              );
            },
      );
    } on Object {
      await sessionBridge.close();
      rethrow;
    }
    unawaited(transport.exited.whenComplete(sessionBridge.close));
    return transport;
  }

  static bool _isMethodNotFound(Object error) =>
      (error is RemoteException &&
          (error.code == RpcError.methodNotFound ||
              error.message.startsWith('No such method:'))) ||
      (error is RpcError && error.code == RpcError.methodNotFound);

  static Map<String, Object?> _sanitizeFlagSettings(
    Map<String, Object?> settings,
  ) {
    final copy = Map<String, Object?>.of(settings);
    final rawEnv = copy['env'];
    if (rawEnv is Map) {
      final envCopy = <String, Object?>{
        for (final entry in rawEnv.entries)
          if (entry.key is String &&
              !ClaudeModelVariables.secrets.contains(entry.key))
            entry.key as String: entry.value,
      };
      if (envCopy.isEmpty) {
        copy.remove('env');
      } else {
        copy['env'] = envCopy;
      }
    }
    return copy;
  }

  @visibleForTesting
  static ForeignBrief decodeForeignBrief(Map<String, Object?> raw) {
    final files = <({String path, String type, String text})>[];
    if (raw['files'] case final List rawFiles) {
      for (final item in rawFiles) {
        if (item is! Map) continue;
        final path = item['path'];
        final type = item['type'];
        final text = item['text'];
        if (path is String && type is String && text is String) {
          files.add((path: path, type: type, text: text));
        }
      }
    }
    final skills = <({String name, String text})>[];
    if (raw['skills'] case final List rawSkills) {
      for (final item in rawSkills) {
        if (item is! Map) continue;
        final name = item['name'];
        final text = item['text'];
        if (name is String && text is String) {
          skills.add((name: name, text: text));
        }
      }
    }
    final commands =
        <
          ({
            String name,
            String description,
            String path,
            String? argumentHint,
            bool isSkill,
            String? pluginRoot,
          })
        >[];
    final hasCommands = raw['commands'] is List;
    if (raw['commands'] case final List rawCommands) {
      for (final item in rawCommands) {
        if (item is! Map) continue;
        final name = item['name'];
        final path = item['path'];
        if (name is String && path is String) {
          commands.add((
            name: name,
            description: item['description'] is String
                ? item['description'] as String
                : '',
            path: path,
            argumentHint: item['argumentHint'] is String
                ? item['argumentHint'] as String
                : null,
            isSkill: item['isSkill'] is bool ? item['isSkill'] as bool : true,
            pluginRoot: item['pluginRoot'] is String
                ? item['pluginRoot'] as String
                : null,
          ));
        }
      }
    }
    return ForeignBrief(
      text: raw['text'] as String?,
      autoMemoryDir: raw['autoMemoryDir'] as String?,
      files: files,
      skills: skills,
      commands: commands,
      commandsKnown: hasCommands,
    );
  }

  int _disposalGeneration(String host) =>
      _disposeEpoch + (_hostDisposeEpoch[host] ?? 0);

  @override
  Future<void> dispose([String? host]) async {
    if (host == null) {
      _disposeEpoch++;
    } else {
      _hostDisposeEpoch[host] = (_hostDisposeEpoch[host] ?? 0) + 1;
    }
    final matchingLoopbacks = [
      for (final entry in _loopbacks.entries)
        if (host == null || entry.value.host == host) entry.key,
    ];
    final bridges = <RemoteOAuthCallbackBridge>[
      for (final id in matchingLoopbacks)
        if (_loopbacks.remove(id) case final removed?) removed.bridge,
    ];
    final matchingMcp = [
      for (final entry in _mcpSessions.entries)
        if (host == null || entry.value.host == host) entry.key,
    ];
    final mcpSessions = [
      for (final id in matchingMcp) ?_mcpSessions.remove(id),
    ];
    final channels = <RemotePluginChannel>[];
    if (host == null) {
      for (final set in _channels.values) {
        channels.addAll(set);
      }
      _channels.clear();
    } else if (_channels.remove(host) case final set?) {
      channels.addAll(set);
    }
    await Future.wait([
      for (final bridge in bridges) bridge.close().catchError((Object _) {}),
      for (final mcp in mcpSessions)
        if (!mcp.client.peer.isClosed)
          mcp.client.pluginMcpClose(mcp.sessionId).catchError((Object _) {}),
      for (final channel in channels) channel.close().catchError((Object _) {}),
    ]);
  }

  void _validateUrl(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final allowedScheme =
        scheme == 'https' || (_allowInsecureHttp && scheme == 'http');
    if (!allowedScheme || uri.host.isEmpty) {
      throw FormatException('Download URL must use HTTPS: "$uri".');
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException('Download URL must not embed credentials.');
    }
    if (uri.pathSegments.any((s) => s == '..') ||
        uri.toString().toLowerCase().contains('%2e%2e')) {
      throw const FormatException('Download URL must not contain traversal.');
    }
  }

  void _validateAllowedPrefixes(
    String rawUrl,
    Uri uri,
    List<String> allowedPrefixes,
  ) {
    if (allowedPrefixes.isEmpty) return;
    for (final prefix in allowedPrefixes) {
      final trimmed = prefix.trim();
      if (trimmed.isEmpty) continue;
      final prefixUri = Uri.tryParse(trimmed);
      if (prefixUri == null) continue;
      final prefixScheme = prefixUri.scheme.toLowerCase();
      final schemeOk =
          prefixScheme == 'https' ||
          (_allowInsecureHttp && prefixScheme == 'http');
      if (!schemeOk ||
          prefixUri.host.isEmpty ||
          prefixUri.userInfo.isNotEmpty) {
        continue;
      }
      if (!rawUrl.startsWith(trimmed)) continue;
      if (uri.scheme.toLowerCase() != prefixScheme) continue;
      if (uri.host.toLowerCase() != prefixUri.host.toLowerCase()) continue;
      if (uri.port != prefixUri.port) continue;
      if (prefixUri.path.isNotEmpty) {
        final expectedPath = prefixUri.path;
        final pathOk = expectedPath.endsWith('/')
            ? uri.path.startsWith(expectedPath)
            : (uri.path == expectedPath ||
                  uri.path.startsWith('$expectedPath/'));
        if (!pathOk) continue;
      }
      return;
    }
    throw const FormatException(
      'Download URL is not permitted by allowedPrefixes.',
    );
  }

  bool _usesProxyFor(Uri uri) =>
      _httpClientFactory == _proxiedHttpClient &&
      NetworkProxy.instance.current.findProxy(uri) != 'DIRECT';

  Future<void> _validateHostAddress(Uri uri) async {
    final rawHost = uri.host.trim().toLowerCase().replaceAll(
      RegExp(r'^\[|\]$'),
      '',
    );
    if (rawHost.isEmpty ||
        rawHost.contains('%') ||
        rawHost == 'localhost' ||
        rawHost.endsWith('.localhost') ||
        rawHost.endsWith('.local')) {
      throw const FormatException('Download host is not permitted.');
    }
    final literal = InternetAddress.tryParse(rawHost);
    if (literal != null) {
      if (_isPrivateOrLoopbackAddress(literal)) {
        throw const FormatException('Download host is not permitted.');
      }
      return;
    }
    // When an HTTP proxy is configured, skip local DNS lookup so fake-IP DNS
    // resolvers (e.g. Clash/mihomo 198.18.0.0/15) do not falsely reject valid
    // hosts; literal IP, localhost, and allowedPrefixes checks remain active.
    if (_usesProxyFor(uri)) return;
    final addresses = await _lookupHost(rawHost).timeout(downloadTimeout);
    if (addresses.isEmpty) {
      throw FormatException('Download host could not be resolved: "$rawHost".');
    }
    for (final address in addresses) {
      if (_isPrivateOrLoopbackAddress(address)) {
        throw const FormatException(
          'Download host resolves to a restricted IP address.',
        );
      }
    }
  }

  static bool _isPrivateOrLoopbackAddress(InternetAddress ip) {
    if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
    final b = ip.rawAddress;
    if (ip.type == InternetAddressType.IPv4 && b.length == 4) {
      return _isPrivateIpv4(b, 0);
    }
    if (ip.type == InternetAddressType.IPv6 && b.length == 16) {
      if (_allZero(b, 0, 12)) {
        // :: (unspecified), ::1 (loopback), or deprecated IPv4-compatible ::/96.
        return true;
      }
      // ::ffff:0:0/96 (IPv4-mapped IPv6).
      if (_allZero(b, 0, 10) && b[10] == 0xff && b[11] == 0xff) {
        return _isPrivateIpv4(b, 12);
      }
      // ::ffff:0:0:0/96 (IPv4-translated IPv6).
      if (_allZero(b, 0, 8) &&
          b[8] == 0xff &&
          b[9] == 0xff &&
          b[10] == 0 &&
          b[11] == 0) {
        return _isPrivateIpv4(b, 12);
      }
      // 64:ff9b::/96 (NAT64 well-known prefix).
      if (b[0] == 0x00 &&
          b[1] == 0x64 &&
          b[2] == 0xff &&
          b[3] == 0x9b &&
          _allZero(b, 4, 12)) {
        return _isPrivateIpv4(b, 12);
      }
      // 100::/64 (discard-only).
      if (b[0] == 0x01 && _allZero(b, 1, 8)) return true;
      // 2001:db8::/32 (documentation).
      if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
        return true;
      }
      // fc00::/7 (unique local address).
      if ((b[0] & 0xfe) == 0xfc) return true;
      // fe80::/10 (link-local) and fec0::/10 (deprecated site-local).
      if (b[0] == 0xfe && ((b[1] & 0xc0) == 0x80 || (b[1] & 0xc0) == 0xc0)) {
        return true;
      }
      // ff00::/8 (multicast).
      if (b[0] == 0xff) return true;
    }
    return false;
  }

  static bool _isPrivateIpv4(Uint8List b, int o) {
    final b0 = b[o];
    final b1 = b[o + 1];
    final b2 = b[o + 2];
    if (b0 == 0 || b0 == 10 || b0 == 127 || b0 >= 224) return true;
    if (b0 == 100 && (b1 & 0xc0) == 64) return true; // 100.64.0.0/10 (CGNAT)
    if (b0 == 169 && b1 == 254) return true; // 169.254.0.0/16 (link-local)
    if (b0 == 172 && (b1 & 0xf0) == 16) return true; // 172.16.0.0/12
    if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16
    if (b0 == 192 && b1 == 0 && (b2 == 0 || b2 == 2)) return true;
    if (b0 == 198 && (b1 & 0xfe) == 18) return true; // 198.18.0.0/15
    if (b0 == 198 && b1 == 51 && b2 == 100) return true; // TEST-NET-2
    if (b0 == 203 && b1 == 0 && b2 == 113) return true; // TEST-NET-3
    return false;
  }

  static bool _allZero(Uint8List b, int start, int end) {
    for (var i = start; i < end; i++) {
      if (b[i] != 0) return false;
    }
    return true;
  }

  Future<HttpClientResponse> _getFollowingSafeRedirects(
    HttpClient client,
    Uri initialUrl, {
    List<String> allowedPrefixes = const [],
  }) async {
    var current = initialUrl;
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      _validateUrl(current);
      if (allowedPrefixes.isNotEmpty) {
        _validateAllowedPrefixes(current.toString(), current, allowedPrefixes);
      }
      if (!_allowInsecureHttp) {
        await _validateHostAddress(current);
      }
      final request = await client.getUrl(current).timeout(downloadTimeout);
      request.followRedirects = false;
      final response = await request.close().timeout(downloadTimeout);
      final remoteAddress = response.connectionInfo?.remoteAddress;
      if (!_allowInsecureHttp &&
          !_usesProxyFor(current) &&
          remoteAddress != null &&
          _isPrivateOrLoopbackAddress(remoteAddress)) {
        await response.drain<void>().catchError((Object _) {});
        throw const FormatException(
          'Download connected to a restricted IP address.',
        );
      }
      final code = response.statusCode;
      if (code == HttpStatus.movedPermanently ||
          code == HttpStatus.found ||
          code == HttpStatus.seeOther ||
          code == HttpStatus.temporaryRedirect ||
          code == HttpStatus.permanentRedirect) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>().catchError((Object _) {});
        if (location == null ||
            location.isEmpty ||
            _controlChars.hasMatch(location)) {
          throw HttpException(
            'HTTP $code without valid Location',
            uri: current,
          );
        }
        current = current.resolve(location);
        continue;
      }
      return response;
    }
    throw HttpException('Too many redirects', uri: initialUrl);
  }

  Future<String> _fetchText(Uri url, {Future<void>? cancel}) async {
    final client = _httpClientFactory()..connectionTimeout = downloadTimeout;
    var cancelled = false;
    unawaited(
      cancel?.then((_) {
        cancelled = true;
        client.close(force: true);
      }),
    );
    try {
      final response = await _getFollowingSafeRedirects(client, url);
      if (cancelled) throw StateError('Download was cancelled.');
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((Object _) {});
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      return await utf8.decodeStream(response).timeout(downloadTimeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<File> _downloadToFile(
    Uri url,
    File destination, {
    String? sha256,
    String? sha512,
    List<String> allowedPrefixes = const [],
    void Function(double? progress)? onProgress,
    Future<void>? cancel,
  }) async {
    final client = _httpClientFactory()..connectionTimeout = downloadTimeout;
    var cancelled = false;
    unawaited(
      cancel?.then((_) {
        cancelled = true;
        client.close(force: true);
      }),
    );
    await destination.parent.create(recursive: true);
    final part = File('${destination.path}.${_nextToken()}.part');
    try {
      final response = await _getFollowingSafeRedirects(
        client,
        url,
        allowedPrefixes: allowedPrefixes,
      );
      if (cancelled) throw StateError('Download was cancelled.');
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((Object _) {});
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      final total = response.contentLength;
      if (total > maxDownloadBytes) {
        await response.drain<void>().catchError((Object _) {});
        throw StateError('Download exceeds maximum allowed size.');
      }
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.timeout(downloadTimeout)) {
          if (cancelled) throw StateError('Download was cancelled.');
          received += chunk.length;
          if (received > maxDownloadBytes) {
            throw StateError('Download exceeds maximum allowed size.');
          }
          sink.add(chunk);
          if (total > 0) {
            onProgress?.call((received / total).clamp(0.0, 1.0));
          }
        }
      } finally {
        await sink.close().catchError((Object _) {});
      }
      if (cancelled) throw StateError('Download was cancelled.');

      if (sha256 != null || sha512 != null) {
        final ok = await _verifyFileDigestsAside(
          part.path,
          sha256: sha256,
          sha512: sha512,
        );
        if (!ok) {
          throw StateError('Downloaded asset checksum verification failed.');
        }
      }
      await part.rename(destination.path);
      return destination;
    } finally {
      client.close(force: true);
      if (await part.exists()) {
        await part.delete().catchError((_) => part);
      }
    }
  }

  Future<Map<String, Object?>> _uploadBytesChunked(
    RemoteClient client, {
    required String kind,
    required String fileName,
    required Uint8List bytes,
    String? id,
    String? version,
    String? destPath,
    String? sha256,
    String? sha512,
    bool installDeps = false,
    Map<String, String>? commitEnv,
    void Function(double fraction)? onProgress,
    Future<void>? cancel,
  }) async {
    var cancelled = false;
    unawaited(cancel?.then((_) => cancelled = true));
    final uploadId = await client.pluginUploadBegin(
      kind: kind,
      fileName: fileName,
      size: bytes.length,
      id: id,
      version: version,
      destPath: destPath,
      sha256: sha256,
      sha512: sha512,
      installDeps: installDeps,
      cancel: cancel,
    );
    var committed = false;
    try {
      var offset = 0;
      while (offset < bytes.length) {
        if (cancelled) throw StateError('Upload was cancelled.');
        final end = (offset + chunkSize).clamp(0, bytes.length);
        await client.pluginUploadChunk(
          uploadId,
          Uint8List.sublistView(bytes, offset, end),
          cancel: cancel,
        );
        offset = end;
        onProgress?.call((offset / bytes.length).clamp(0.0, 1.0));
      }
      if (cancelled) throw StateError('Upload was cancelled.');
      final result = await client.pluginUploadCommit(
        uploadId,
        env: commitEnv,
        cancel: cancel,
      );
      committed = true;
      onProgress?.call(1.0);
      return result;
    } finally {
      if (!committed && !client.peer.isClosed) {
        unawaited(
          client
              .pluginUploadCommit(uploadId, abort: true)
              .catchError((Object _) => const <String, Object?>{}),
        );
      }
    }
  }

  Future<Map<String, Object?>> _uploadFileChunked(
    RemoteClient client, {
    required String kind,
    required String fileName,
    required File file,
    String? id,
    String? version,
    String? destPath,
    String? sha256,
    String? sha512,
    bool installDeps = false,
    Map<String, String>? commitEnv,
    void Function(double fraction)? onProgress,
    Future<void>? cancel,
  }) async {
    var cancelled = false;
    unawaited(cancel?.then((_) => cancelled = true));
    final size = await file.length();
    final uploadId = await client.pluginUploadBegin(
      kind: kind,
      fileName: fileName,
      size: size,
      id: id,
      version: version,
      destPath: destPath,
      sha256: sha256,
      sha512: sha512,
      installDeps: installDeps,
      cancel: cancel,
    );
    var committed = false;
    final handle = await file.open();
    try {
      var offset = 0;
      while (offset < size) {
        if (cancelled) throw StateError('Upload was cancelled.');
        final chunk = await handle.read(chunkSize);
        if (chunk.isEmpty) break;
        await client.pluginUploadChunk(uploadId, chunk, cancel: cancel);
        offset += chunk.length;
        onProgress?.call((offset / size).clamp(0.0, 1.0));
      }
      if (cancelled) throw StateError('Upload was cancelled.');
      final result = await client.pluginUploadCommit(
        uploadId,
        env: commitEnv,
        cancel: cancel,
      );
      committed = true;
      onProgress?.call(1.0);
      return result;
    } finally {
      await handle.close().catchError((Object _) {});
      if (!committed && !client.peer.isClosed) {
        unawaited(
          client
              .pluginUploadCommit(uploadId, abort: true)
              .catchError((Object _) => const <String, Object?>{}),
        );
      }
    }
  }

  static String? _normalizeDigest(String? raw, String field, RegExp pattern) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim();
    if (!pattern.hasMatch(trimmed)) {
      throw FormatException('Invalid $field checksum.');
    }
    return trimmed.toLowerCase();
  }

  static String _safeAssetFileName(String destPath, Uri uri) {
    final fromDest = p.basename(destPath.replaceAll(r'\', '/'));
    final candidate = fromDest.isNotEmpty && fromDest != '.' && fromDest != '..'
        ? fromDest
        : (uri.pathSegments.isNotEmpty ? uri.pathSegments.last : 'asset.bin');
    final sanitized = candidate.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (sanitized.isEmpty ||
        sanitized == '.' ||
        sanitized == '..' ||
        sanitized.startsWith('-')) {
      return 'asset.bin';
    }
    return sanitized.length > 120 ? sanitized.substring(0, 120) : sanitized;
  }

  static String _sanitizeRuntimeMessage(String message) =>
      message.replaceAll(RegExp(r'\bbun\b', caseSensitive: false), 'runtime');

  String _nextToken() {
    final bytes = List<int>.generate(8, (_) => _random.nextInt(256));
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '$pid-${_nonce++}-$hex';
  }
}

/// In-conversation setup state machine for any plugin running on one remote
/// [SshHost].
///
/// Tracks [PluginSetupStage] transitions (`idle`, `checking`, `needsInstall`,
/// `installing`, `needsSignIn`, `signingIn`, `ready`, `error`), drives
/// `KernelPluginManager.refreshPluginStatus` and
/// `KernelPluginManager.runPluginAction('install' | 'signIn')`, mirrors live
/// progress updates, and supports cancellation and dismissal.
class RemotePluginSetupController extends ChangeNotifier {
  RemotePluginSetupController(
    this.host,
    this.pluginId, {
    KernelPluginManager? Function()? manager,
  }) : _manager = manager ?? _defaultManager {
    _attachManager();
  }

  final SshHost host;
  final String pluginId;
  final KernelPluginManager? Function() _manager;

  static KernelPluginManager? _defaultManager() => KernelPluginManager.current;

  KernelPluginManager? _listenedManager;
  PluginSetupStage _stage = PluginSetupStage.idle;
  PluginStatusPanel? _status;
  PluginActionProgress? _actionProgress;
  String? _activeActionId;
  String? _error;
  LocalizedText? _errorLocalized;
  bool _dismissed = false;
  int _readyEpoch = 0;
  Future<void>? _checking;
  Completer<void>? _actionCancel;
  bool _disposed = false;

  PluginSetupStage get stage => _stage;
  PluginStatusPanel? get status => _status;
  LocalizedText? get setupMessage => _status?.setupMessage;
  PluginActionProgress? get actionProgress => _actionProgress;
  double? get progress => _actionProgress?.progress;
  LocalizedText? get progressMessage => _actionProgress?.message;
  String? get activeActionId => _activeActionId;
  String? get error => _error;
  String? errorFor(String locale) => _errorLocalized?.resolve(locale) ?? _error;
  bool get dismissed => _dismissed;

  /// Incremented each time this controller reaches [PluginSetupStage.ready]
  /// after an active setup stage so conversations can automatically retry.
  int get readyEpoch => _readyEpoch;

  /// Whether the inline setup card should be displayed above the composer.
  bool get showsCard =>
      !_dismissed &&
      switch (_stage) {
        PluginSetupStage.needsInstall ||
        PluginSetupStage.installing ||
        PluginSetupStage.needsSignIn ||
        PluginSetupStage.signingIn ||
        PluginSetupStage.error => true,
        PluginSetupStage.idle ||
        PluginSetupStage.checking ||
        PluginSetupStage.ready => false,
      };

  void _attachManager() {
    final next = _manager();
    if (identical(_listenedManager, next)) return;
    _listenedManager?.removeListener(_onManagerChanged);
    _listenedManager = next;
    _listenedManager?.addListener(_onManagerChanged);
  }

  void _onManagerChanged() {
    if (_disposed) return;
    final manager = _listenedManager;
    if (manager == null) return;
    var changed = false;
    final actionId = _activeActionId;
    if (actionId != null) {
      final nextProgress = manager.actionProgressOf(
        pluginId,
        actionId,
        host: host.host,
      );
      if (nextProgress != _actionProgress) {
        _actionProgress = nextProgress;
        changed = true;
      }
    }
    final latestStatus = manager.statusOf(pluginId, host: host.host);
    if (latestStatus != null && latestStatus != _status) {
      _status = latestStatus;
      if (_activeActionId == null && latestStatus.setupStage != null) {
        _setStage(latestStatus.setupStage!);
        return;
      }
      changed = true;
    }
    if (changed) _emit();
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void _setStage(PluginSetupStage next) {
    final wasSetupActive =
        _stage == PluginSetupStage.installing ||
        _stage == PluginSetupStage.signingIn ||
        _stage == PluginSetupStage.needsInstall ||
        _stage == PluginSetupStage.needsSignIn;
    _stage = next;
    if (wasSetupActive && next == PluginSetupStage.ready) {
      _readyEpoch++;
    }
    _emit();
  }

  /// Checks this `(host, pluginId)` once if not yet inspected or dismissed.
  void ensureChecked() {
    if (_disposed || _dismissed) return;
    if (_stage != PluginSetupStage.idle) return;
    unawaited(check());
  }

  /// Applies a [PluginStatusPanel] snapshot directly (for example from a live
  /// status update or test).
  void applyStatus(PluginStatusPanel panel) {
    if (_disposed) return;
    _status = panel;
    if (panel.setupStage case final next?) {
      if (next != PluginSetupStage.error) {
        _error = null;
        _errorLocalized = null;
      }
      _setStage(next);
    } else {
      _emit();
    }
  }

  /// Refreshes status for [pluginId] on [host].
  Future<void> check({bool force = false, bool refresh = true}) {
    if (!force &&
        (_stage == PluginSetupStage.installing ||
            _stage == PluginSetupStage.signingIn)) {
      return Future.value();
    }
    return _checking ??= _runCheck(refresh: refresh).whenComplete(() {
      _checking = null;
    });
  }

  Future<void> _runCheck({required bool refresh}) async {
    _attachManager();
    final manager = _listenedManager;
    if (manager == null) return;
    final wasSetupActive =
        _stage == PluginSetupStage.installing ||
        _stage == PluginSetupStage.signingIn ||
        _stage == PluginSetupStage.needsInstall ||
        _stage == PluginSetupStage.needsSignIn;
    _dismissed = false;
    _error = null;
    _errorLocalized = null;
    _stage = PluginSetupStage.checking;
    _emit();
    try {
      final panel = await manager.refreshPluginStatus(
        pluginId,
        refresh: refresh,
        host: host.host,
      );
      if (_disposed) return;
      _status = panel;
      final next = panel?.setupStage ?? PluginSetupStage.idle;
      _stage = next;
      if (wasSetupActive && next == PluginSetupStage.ready) {
        _readyEpoch++;
      }
      _emit();
    } on Object catch (err) {
      if (_disposed) return;
      _error = '$err';
      _errorLocalized = null;
      _stage = PluginSetupStage.error;
      _emit();
    }
  }

  /// Marks this plugin as requiring installation on [host].
  void markNeedsInstall() {
    if (_disposed || _stage == PluginSetupStage.installing) return;
    _dismissed = false;
    _error = null;
    _stage = PluginSetupStage.needsInstall;
    _emit();
  }

  /// Marks this plugin as requiring sign-in on [host].
  void markNeedsSignIn() {
    if (_disposed || _stage == PluginSetupStage.signingIn) return;
    _dismissed = false;
    _error = null;
    _stage = PluginSetupStage.needsSignIn;
    _emit();
  }

  /// Triggers the plugin's `'install'` action on [host].
  Future<void> install() => _runAction(
    'install',
    activeStage: PluginSetupStage.installing,
    fallbackStage: PluginSetupStage.needsInstall,
  );

  /// Triggers the plugin's `'signIn'` action on [host].
  Future<void> signIn() => _runAction(
    'signIn',
    activeStage: PluginSetupStage.signingIn,
    fallbackStage: PluginSetupStage.needsSignIn,
  );

  /// Runs an arbitrary plugin [actionId] on [host].
  Future<PluginActionResult?> runAction(
    String actionId, {
    Map<String, Object?> params = const {},
  }) => _runAction(
    actionId,
    params: params,
    activeStage: _stage == PluginSetupStage.needsSignIn
        ? PluginSetupStage.signingIn
        : PluginSetupStage.installing,
    fallbackStage: _stage == PluginSetupStage.idle
        ? PluginSetupStage.error
        : _stage,
  );

  Future<PluginActionResult?> _runAction(
    String actionId, {
    Map<String, Object?> params = const {},
    required PluginSetupStage activeStage,
    required PluginSetupStage fallbackStage,
  }) async {
    if (_disposed) return null;
    if (_activeActionId != null) return null;
    _attachManager();
    final manager = _listenedManager;
    if (manager == null) return null;

    final cancel = _actionCancel = Completer<void>();
    _activeActionId = actionId;
    _actionProgress = null;
    _dismissed = false;
    _error = null;
    _errorLocalized = null;
    _stage = activeStage;
    _emit();

    try {
      final result = await manager.runPluginAction(
        pluginId,
        actionId,
        params: params,
        host: host.host,
        cancel: cancel.future,
      );
      if (_disposed) return null;
      _activeActionId = null;
      _actionCancel = null;
      _actionProgress = null;
      if (cancel.isCompleted) {
        _stage = fallbackStage;
        _error = null;
        _emit();
        return result;
      }
      if (!result.ok) {
        _errorLocalized = result.message;
        _error = result.message?.fallback;
        _stage = fallbackStage;
        _emit();
        return result;
      }
      await check(force: true, refresh: true);
      if (!_disposed && _stage == PluginSetupStage.idle) {
        _stage = PluginSetupStage.ready;
        _readyEpoch++;
        _emit();
      }
      return result;
    } on Object catch (err) {
      if (_disposed) return null;
      final wasCancelled = cancel.isCompleted;
      _activeActionId = null;
      _actionCancel = null;
      _actionProgress = null;
      _stage = fallbackStage;
      _error = wasCancelled ? null : '$err';
      _errorLocalized = null;
      _emit();
      return null;
    }
  }

  /// Cancels any in-flight install or sign-in action.
  void cancel() {
    final cancel = _actionCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
  }

  /// Dismisses the inline card (cancelling any active action).
  void dismiss() {
    cancel();
    _dismissed = true;
    _error = null;
    _errorLocalized = null;
    _actionProgress = null;
    if (_stage == PluginSetupStage.installing) {
      _stage = PluginSetupStage.needsInstall;
    } else if (_stage == PluginSetupStage.signingIn) {
      _stage = PluginSetupStage.needsSignIn;
    }
    _emit();
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    _listenedManager?.removeListener(_onManagerChanged);
    _listenedManager = null;
    super.dispose();
  }
}

/// Shared registry of [RemotePluginSetupController]s, one per
/// `(host, pluginId)`.
class RemotePluginSetups {
  RemotePluginSetups({SshHosts? hosts, this._manager}) : _hostsOverride = hosts;

  static RemotePluginSetups instance = RemotePluginSetups();

  final SshHosts? _hostsOverride;
  final KernelPluginManager? Function()? _manager;
  final Map<(String, String), RemotePluginSetupController> _controllers = {};

  SshHosts get _hosts => _hostsOverride ?? SshHosts.instance;

  RemotePluginSetupController of(String host, String pluginId) =>
      _controllers[(host, pluginId)] ??= RemotePluginSetupController(
        _hosts[host],
        pluginId,
        manager: _manager,
      );

  void disposeHost(String host) {
    final keys = [
      for (final key in _controllers.keys)
        if (key.$1 == host) key,
    ];
    for (final key in keys) {
      _controllers.remove(key)?.dispose();
    }
  }

  void reset() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
  }
}

Future<bool> _verifyFileDigestsAside(
  String path, {
  String? sha256,
  String? sha512,
}) =>
    Isolate.run(() => _verifyFileDigests(path, sha256: sha256, sha512: sha512));

Future<bool> _verifyFileDigests(
  String path, {
  String? sha256,
  String? sha512,
}) async {
  final file = File(path);
  if (!file.existsSync()) return false;
  final sink256 = sha256 != null ? _DigestSink() : null;
  final sink512 = sha512 != null ? _DigestSink() : null;
  final conv256 = sink256 == null
      ? null
      : crypto.sha256.startChunkedConversion(sink256);
  final conv512 = sink512 == null
      ? null
      : crypto.sha512.startChunkedConversion(sink512);
  await for (final chunk in file.openRead()) {
    conv256?.add(chunk);
    conv512?.add(chunk);
  }
  conv256?.close();
  conv512?.close();
  if (sha256 != null &&
      '${sink256!.value}'.toLowerCase() != sha256.trim().toLowerCase()) {
    return false;
  }
  if (sha512 != null &&
      '${sink512!.value}'.toLowerCase() != sha512.trim().toLowerCase()) {
    return false;
  }
  return true;
}

Future<({Uint8List bytes, String sha256})> _packDirectoryAside(
  String rootDir, {
  required Set<String> excludeNames,
}) => Isolate.run(() => _packDirectory(rootDir, excludeNames));

({Uint8List bytes, String sha256}) _packDirectory(
  String rootDir,
  Set<String> excludeNames,
) {
  final root = Directory(rootDir);
  final entries = <({String tarPath, File file})>[];
  void walk(Directory dir, String prefix) {
    final children = dir.listSync(followLinks: false)
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    for (final entity in children) {
      final name = p.basename(entity.path);
      if (excludeNames.contains(name)) continue;
      final next = prefix.isEmpty ? name : '$prefix/$name';
      if (entity is Directory) {
        walk(entity, next);
      } else if (entity is File) {
        entries.add((tarPath: next, file: entity));
      }
    }
  }

  walk(root, '');
  entries.sort((a, b) => a.tarPath.compareTo(b.tarPath));
  return _encodeDeterministicTarGz([
    for (final entry in entries)
      (
        tarPath: entry.tarPath,
        data: entry.file.readAsBytesSync(),
        executable: (entry.file.statSync().mode & 0x49) != 0,
      ),
  ]);
}

Future<({Uint8List bytes, String sha256})> _packNamedFilesAside(
  Map<String, String> files,
) => Isolate.run(() => _packNamedFiles(files));

({Uint8List bytes, String sha256}) _packNamedFiles(Map<String, String> files) {
  final names = files.keys.toList()..sort();
  return _encodeDeterministicTarGz([
    for (final name in names)
      (
        tarPath: name,
        data: File(files[name]!).readAsBytesSync(),
        executable: false,
      ),
  ]);
}

({Uint8List bytes, String sha256}) _encodeDeterministicTarGz(
  List<({String tarPath, Uint8List data, bool executable})> entries,
) {
  final tar = BytesBuilder(copy: false);
  for (final entry in entries) {
    _writeTarEntry(
      tar,
      entry.tarPath,
      entry.data,
      mode: entry.executable ? 0x1ed : 0x1a4, // 0755 : 0644
    );
  }
  tar.add(Uint8List(1024));
  final compressed = Uint8List.fromList(gzip.encode(tar.takeBytes()));
  if (compressed.length >= 10 &&
      compressed[0] == 0x1f &&
      compressed[1] == 0x8b) {
    compressed[4] = 0;
    compressed[5] = 0;
    compressed[6] = 0;
    compressed[7] = 0;
    compressed[9] = 3; // Unix OS byte
  }
  final digest = '${crypto.sha256.convert(compressed)}';
  return (bytes: compressed, sha256: digest);
}

void _writeTarEntry(
  BytesBuilder out,
  String path,
  Uint8List data, {
  required int mode,
}) {
  final nameBytes = utf8.encode(path);
  var nameField = path;
  var prefixField = '';
  if (nameBytes.length > 100) {
    final split = _splitUstar(path);
    if (split != null) {
      prefixField = split.$1;
      nameField = split.$2;
    } else {
      final longBytes = Uint8List.fromList([...nameBytes, 0]);
      out.add(_tarHeader('././@LongLink', '', longBytes.length, 0x4c, 0x1a4));
      out.add(longBytes);
      _padTarBlock(out, longBytes.length);
      nameField = utf8.decode(nameBytes.sublist(0, 100), allowMalformed: true);
    }
  }
  out.add(_tarHeader(nameField, prefixField, data.length, 0x30, mode));
  out.add(data);
  _padTarBlock(out, data.length);
}

(String, String)? _splitUstar(String path) {
  for (var i = path.lastIndexOf('/'); i > 0; i = path.lastIndexOf('/', i - 1)) {
    final prefix = path.substring(0, i);
    final name = path.substring(i + 1);
    if (utf8.encode(prefix).length <= 155 && utf8.encode(name).length <= 100) {
      return (prefix, name);
    }
  }
  return null;
}

Uint8List _tarHeader(
  String name,
  String prefix,
  int size,
  int typeFlag,
  int mode,
) {
  final header = Uint8List(512);
  void writeString(int offset, int length, String value) {
    final bytes = utf8.encode(value);
    final count = bytes.length < length ? bytes.length : length;
    header.setRange(offset, offset + count, bytes);
  }

  void writeOctal(int offset, int length, int value) {
    final digits = value.toRadixString(8).padLeft(length - 1, '0');
    writeString(offset, length - 1, digits);
    header[offset + length - 1] = 0;
  }

  writeString(0, 100, name);
  writeOctal(100, 8, mode);
  writeOctal(108, 8, 0);
  writeOctal(116, 8, 0);
  writeOctal(124, 12, size);
  writeOctal(136, 12, 0);
  for (var i = 148; i < 156; i++) {
    header[i] = 0x20;
  }
  header[156] = typeFlag;
  writeString(257, 6, 'ustar\x00');
  writeString(263, 2, '00');
  writeString(345, 155, prefix);

  var checksum = 0;
  for (final byte in header) {
    checksum += byte;
  }
  writeString(148, 6, checksum.toRadixString(8).padLeft(6, '0'));
  header[154] = 0;
  header[155] = 0x20;
  return header;
}

void _padTarBlock(BytesBuilder out, int length) {
  final rem = length % 512;
  if (rem != 0) out.add(Uint8List(512 - rem));
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}
