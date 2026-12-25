import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, McpBridge;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../acp/mcp_endpoint.dart';
import '../acp/mcp_http_server.dart';
import '../claude/claude_environment.dart';
import '../lsp/install/archive.dart' show makeExecutable, unpackDownload;
import '../lsp/install/install_io.dart'
    show CommandRunner, ProcessCommandRunner;
import '../platform/app_paths.dart';
import '../platform/machine_platform.dart';
import '../platform/process_tree.dart';
import '../protocol.dart';
import '../rpc/rpc_peer.dart';
import 'remote_server.dart' show paramsOf;
import 'server_streams.dart';

/// Server-side manager for syncing, bootstrapping, and running generic agent
/// plugins under `<dataDir>/kernels/`.
///
/// Pure Dart (no Flutter imports) so it compiles with `dart compile exe`.
class ServerPlugins {
  ServerPlugins(
    RpcPeer peer,
    this._streams, {
    required this.dataDir,
    RemotePlatform? platform,
    Future<Map<String, String>> Function()? baseEnvironment,
    String releaseBaseUrl = defaultReleaseBaseUrl,
    HttpClient Function(Map<String, String> env)? httpClientFactory,
    CommandRunner? runner,
    bool Function()? hasAvx2,
    this._includeSystemRuntime = true,
    this.maxUploadBytes = defaultMaxUploadBytes,
    this.directDownloadTimeout = const Duration(seconds: 60),
    this.probeVersionTimeout = const Duration(seconds: 3),
    this.shutdownGrace = const Duration(seconds: 2),
    this.installDepsTimeout = const Duration(minutes: 5),
    this.staleUploadAge = const Duration(hours: 1),
  }) : _peer = peer,
       platform = platform ?? machinePlatform(),
       _baseEnvironment = baseEnvironment ?? ClaudeEnvironment.of,
       _releaseBaseUrl = releaseBaseUrl.endsWith('/')
           ? releaseBaseUrl.substring(0, releaseBaseUrl.length - 1)
           : releaseBaseUrl,
       _httpClientFactory = httpClientFactory ?? _defaultHttpClient,
       _runner = runner ?? const ProcessCommandRunner(),
       _hasAvx2 = hasAvx2 ?? detectAvx2 {
    final handlers = peer.handlers;
    handlers[RemoteProtocol.pluginStatus] = (_, _) => _status();
    handlers[RemoteProtocol.pluginEnsureRuntime] = (params, call) =>
        _ensureRuntime(paramsOf(params), call);
    handlers[RemoteProtocol.pluginUploadBegin] = (params, _) =>
        _uploadBegin(paramsOf(params));
    handlers[RemoteProtocol.pluginUploadChunk] = (params, _) =>
        _uploadChunk(paramsOf(params));
    handlers[RemoteProtocol.pluginUploadCommit] = (params, call) =>
        _uploadCommit(paramsOf(params), call);
    handlers[RemoteProtocol.pluginStart] = (params, _) =>
        _start(paramsOf(params));
    // Synchronous so back-to-back writes stay in strict FIFO order on stdin.
    handlers[RemoteProtocol.pluginWrite] = (params, _) =>
        _write(paramsOf(params));
    handlers[RemoteProtocol.pluginClose] = (params, _) =>
        _close(paramsOf(params));
    handlers[RemoteProtocol.pluginBrief] = (params, _) =>
        _brief(paramsOf(params));
    handlers[RemoteProtocol.pluginMcpOpen] = (params, _) =>
        _mcpOpen(paramsOf(params));
    handlers[RemoteProtocol.pluginMcpUpdateSwitches] = (params, _) =>
        _mcpUpdateSwitches(paramsOf(params));
    handlers[RemoteProtocol.pluginMcpClose] = (params, _) =>
        _mcpClose(paramsOf(params));
    unawaited(peer.done.then((_) => _closeAllMcpSessions()));
  }

  /// Default pinned Bun release version for managed remote execution.
  static const pinnedRuntimeVersion = '1.4.2';

  /// Default environment variable overriding the runtime executable path.
  static const runtimeEnvOverrideKey = 'BAOCODE_BUN_PATH';

  /// Official release feed base URL used for direct remote probes.
  static const defaultReleaseBaseUrl =
      'https://github.com/oven-sh/bun/releases/download';

  /// Default fast direct-probe timeout before falling back to desktop upload.
  static const defaultDirectProbeMs = 4000;

  /// Default maximum size of a single uploaded archive or asset (256 MB).
  static const defaultMaxUploadBytes = 256 * 1024 * 1024;

  /// Builds the CLI arguments used to spawn a remote Bun plugin host.
  ///
  /// Passes `--smol` so JavaScriptCore runs GC more aggressively and returns
  /// freed heap pages instead of letting RSS climb monotonically in long-lived
  /// remote host processes.
  static List<String> buildRunnerArgs({
    required String runnerPath,
    required String pluginDir,
    required String entry,
    required String sdkPath,
    required String acpPath,
    List<String> extraArgs = const [],
  }) => [
    'run',
    '--smol',
    runnerPath,
    '--plugin',
    pluginDir,
    '--entry',
    entry,
    '--sdk',
    sdkPath,
    '--acp',
    acpPath,
    ...extraArgs,
  ];

  static const _maxPendingUploads = 16;
  static const _requiredRuntimeFiles = ['runner.js', 'sdk.js', 'acp.js'];
  static const _syncMarkerFile = '.baocode-sync.json';
  static const _currentRuntimeFile = 'current.json';
  static const _managedRuntimeRecord = 'installed.json';
  static const _reservedKernelDirs = {
    'runtime',
    'installed',
    'tools',
    'uploads',
  };

  static final _idPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');
  static final _versionPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$');
  static final _hashPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$');
  static final _controlChars = RegExp(r'[\x00-\x1f\x7f]');
  static final _windowsDrive = RegExp(r'^[A-Za-z]:');
  static final _sha256Pattern = RegExp(r'^[A-Fa-f0-9]{64}$');
  static final _sha512Pattern = RegExp(r'^[A-Fa-f0-9]{128}$');
  static final _shaLinePattern = RegExp(r'^([A-Fa-f0-9]{64})\s+\*?(.+)$');

  final RpcPeer _peer;
  final ServerStreams _streams;
  final String dataDir;
  final RemotePlatform platform;
  final Future<Map<String, String>> Function() _baseEnvironment;
  final String _releaseBaseUrl;
  final HttpClient Function(Map<String, String> env) _httpClientFactory;
  final CommandRunner _runner;
  final bool Function() _hasAvx2;
  final bool _includeSystemRuntime;
  final int maxUploadBytes;
  final Duration directDownloadTimeout;
  final Duration probeVersionTimeout;
  final Duration shutdownGrace;
  final Duration installDepsTimeout;
  final Duration staleUploadAge;

  final Map<String, _PendingUpload> _uploads = {};
  final Map<int, _LivePluginProcess> _live = {};
  final Map<String, _RemoteMcpSession> _mcpSessions = {};
  final Set<HttpClient> _activeHttpClients = {};
  final math.Random _random = math.Random.secure();
  Future<Map<String, Object?>>? _ensuringRuntime;
  bool _disposed = false;
  int _nonce = 0;

  String get kernelsDir => p.join(dataDir, 'kernels');
  String get runtimeRoot => p.join(kernelsDir, 'runtime');
  String get installedRoot => p.join(kernelsDir, 'installed');
  String get toolsRuntimeRoot => p.join(kernelsDir, 'tools', 'bun');
  String get uploadsRoot => p.join(kernelsDir, 'uploads');
  String get assetsRoot => p.join(kernelsDir, 'assets');
  String get pluginDataRoot => p.join(kernelsDir, 'data');

  bool get _isWindows => platform.os == 'win' || platform.os == 'windows';

  static HttpClient _defaultHttpClient(Map<String, String> env) {
    final client = HttpClient()..userAgent = 'baocode-server';
    if (env.isNotEmpty) {
      client.findProxy = (uri) =>
          HttpClient.findProxyFromEnvironment(uri, environment: env);
    }
    return client;
  }

  /// Returns the release target suffix for [platform] (e.g. `linux-x64`,
  /// `linux-x64-musl`, `linux-x64-baseline`, `darwin-aarch64`, `windows-x64`),
  /// or `null` when unsupported.
  static String? runtimeTargetFor(
    RemotePlatform platform, {
    bool hasAvx2 = true,
  }) {
    final arch = switch (platform.arch.toLowerCase()) {
      'arm64' || 'aarch64' => 'aarch64',
      'x64' || 'x86_64' || 'amd64' => 'x64',
      _ => null,
    };
    if (arch == null) return null;
    return switch (platform.os.toLowerCase()) {
      'darwin' || 'macos' => 'darwin-$arch',
      'win' || 'windows' => 'windows-$arch',
      'linux' => () {
        final buffer = StringBuffer('linux-$arch');
        if (platform.libc == 'musl') buffer.write('-musl');
        if (arch == 'x64' && !hasAvx2) buffer.write('-baseline');
        return buffer.toString();
      }(),
      _ => null,
    };
  }

  /// Parses an `oven-sh/bun` `SHASUMS256.txt` document into
  /// `filename -> lowercase sha256 hex`.
  static Map<String, String> parseShaSums(String contents) {
    final result = <String, String>{};
    for (final rawLine in contents.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final match = _shaLinePattern.firstMatch(line);
      if (match == null) continue;
      result[match.group(2)!.trim()] = match.group(1)!.toLowerCase();
    }
    return result;
  }

  /// Whether the host CPU advertises AVX2 (only inspected on Linux).
  static bool detectAvx2() {
    if (!Platform.isLinux) return true;
    try {
      final info = File('/proc/cpuinfo').readAsStringSync();
      return RegExp(r'\bavx2\b').hasMatch(info);
    } on FileSystemException {
      return true;
    }
  }

  static String _protocolPlatform(String os) => switch (os.toLowerCase()) {
    'darwin' || 'macos' => 'macos',
    'win' || 'windows' => 'windows',
    final other => other,
  };

  Future<Map<String, Object?>> _status() async {
    final runtime = await _locateRuntime();
    final runtimeHash = await _currentRuntimeHash();
    final syncedPlugins = await _readSyncedPlugins();
    return {
      'runtimeReady': runtime != null,
      if (runtime != null) 'runtimeVersion': runtime.version,
      'runtimeHash': ?runtimeHash,
      'syncedPlugins': syncedPlugins,
      'dataDir': dataDir,
      'platform': _protocolPlatform(platform.os),
      'arch': platform.arch,
      'libc': ?platform.libc,
    };
  }

  Future<Map<String, Object?>> _ensureRuntime(
    Map<String, Object?> args,
    RpcCall call,
  ) {
    final rawVersion = args['version'];
    final version =
        rawVersion == null ||
            (rawVersion is String && rawVersion.trim().isEmpty)
        ? pinnedRuntimeVersion
        : _validateSegment(rawVersion, 'version', pattern: _versionPattern);
    final rawProbeMs = args['directProbeMs'];
    final directProbeMs = switch (rawProbeMs) {
      null => defaultDirectProbeMs,
      final int ms when ms > 0 => ms.clamp(100, 60000),
      _ => throw const FormatException(
        'directProbeMs must be a positive integer.',
      ),
    };
    final extraEnv = _stringMapOf(args['env']);

    final active = _ensuringRuntime;
    if (active != null) return active;

    final future =
        _runEnsureRuntime(
          version: version,
          directProbeTimeout: Duration(milliseconds: directProbeMs),
          extraEnv: extraEnv,
          call: call,
        ).whenComplete(() {
          _ensuringRuntime = null;
        });
    _ensuringRuntime = future;
    return future;
  }

  Future<Map<String, Object?>> _runEnsureRuntime({
    required String version,
    required Duration directProbeTimeout,
    required Map<String, String> extraEnv,
    required RpcCall call,
  }) async {
    _checkNotDisposed();
    final existing = await _locateRuntime();
    if (existing != null) {
      return {'ready': true, 'version': existing.version};
    }

    final target = runtimeTargetFor(platform, hasAvx2: _hasAvx2());
    if (target == null) {
      throw UnsupportedError(
        'Unsupported platform for plugin runtime: '
        '${platform.os}-${platform.arch}.',
      );
    }

    final asset = 'bun-$target.zip';
    final tag = 'bun-v$version';
    final sumsUrl = Uri.parse('$_releaseBaseUrl/$tag/SHASUMS256.txt');
    final assetUrl = Uri.parse('$_releaseBaseUrl/$tag/$asset');

    await Directory(uploadsRoot).create(recursive: true);
    final tempZip = File(p.join(uploadsRoot, 'runtime-${_nextToken()}.part'));
    final client = _httpClientFactory(extraEnv)
      ..connectionTimeout = directProbeTimeout;
    _activeHttpClients.add(client);
    var cancelled = call.isCancelled;
    unawaited(
      call.cancelled.then((_) {
        cancelled = true;
        client.close(force: true);
      }),
    );

    try {
      if (cancelled || _disposed) throw const RpcCancelled();

      final sumsReq = await client.getUrl(sumsUrl).timeout(directProbeTimeout);
      sumsReq.followRedirects = true;
      sumsReq.maxRedirects = 10;
      final sumsResp = await sumsReq.close().timeout(directProbeTimeout);
      if (sumsResp.statusCode != HttpStatus.ok) {
        await sumsResp.drain<void>().catchError((Object _) {});
        return {'ready': false, 'needsUpload': true, 'target': target};
      }
      final sumsText = await utf8
          .decodeStream(sumsResp)
          .timeout(directProbeTimeout);
      final expectedSha = parseShaSums(sumsText)[asset];
      if (expectedSha == null) {
        return {'ready': false, 'needsUpload': true, 'target': target};
      }

      if (cancelled || _disposed) throw const RpcCancelled();

      final assetReq = await client
          .getUrl(assetUrl)
          .timeout(directProbeTimeout);
      assetReq.followRedirects = true;
      assetReq.maxRedirects = 10;
      final assetResp = await assetReq.close().timeout(directProbeTimeout);
      if (assetResp.statusCode != HttpStatus.ok) {
        await assetResp.drain<void>().catchError((Object _) {});
        return {'ready': false, 'needsUpload': true, 'target': target};
      }
      if (assetResp.contentLength > maxUploadBytes) {
        await assetResp.drain<void>().catchError((Object _) {});
        return {'ready': false, 'needsUpload': true, 'target': target};
      }

      final sink = tempZip.openWrite();
      var received = 0;
      try {
        await for (final chunk in assetResp.timeout(directDownloadTimeout)) {
          if (cancelled || _disposed) throw const RpcCancelled();
          received += chunk.length;
          if (received > maxUploadBytes) {
            return {'ready': false, 'needsUpload': true, 'target': target};
          }
          sink.add(chunk);
        }
      } finally {
        await sink.close().catchError((Object _) {});
      }

      if (cancelled || _disposed) throw const RpcCancelled();

      final digests = await _hashFileAside(
        tempZip.path,
        computeSha256: true,
        computeSha512: false,
      );
      if (digests.sha256 != expectedSha) {
        return {'ready': false, 'needsUpload': true, 'target': target};
      }

      final installed = await _installRuntimeArchive(
        tempZip,
        fileName: asset,
        version: version,
      );
      return {'ready': true, 'version': installed.version};
    } on RpcCancelled {
      rethrow;
    } on TimeoutException {
      if (cancelled || _disposed) throw const RpcCancelled();
      return {'ready': false, 'needsUpload': true, 'target': target};
    } on SocketException {
      if (cancelled || _disposed) throw const RpcCancelled();
      return {'ready': false, 'needsUpload': true, 'target': target};
    } on HandshakeException {
      if (cancelled || _disposed) throw const RpcCancelled();
      return {'ready': false, 'needsUpload': true, 'target': target};
    } on HttpException {
      if (cancelled || _disposed) throw const RpcCancelled();
      return {'ready': false, 'needsUpload': true, 'target': target};
    } finally {
      _activeHttpClients.remove(client);
      client.close(force: true);
      await _deleteFileQuietly(tempZip);
    }
  }

  Future<Map<String, Object?>> _uploadBegin(Map<String, Object?> args) async {
    _checkNotDisposed();
    await _sweepStaleUploads();

    final kind = args['kind'];
    if (kind is! String ||
        (kind != 'runtime' &&
            kind != 'hostRuntime' &&
            kind != 'plugin' &&
            kind != 'asset')) {
      throw const FormatException(
        'Upload kind must be runtime, hostRuntime, plugin, or asset.',
      );
    }

    final fileName = _validateFileName(args['fileName']);
    final size = args['size'];
    if (size is! int || size < 0) {
      throw const FormatException(
        'Upload size must be a non-negative integer.',
      );
    }
    if (size > maxUploadBytes) {
      throw FormatException(
        'Upload size ($size bytes) exceeds limit ($maxUploadBytes bytes).',
      );
    }

    if (_uploads.length >= _maxPendingUploads) {
      throw StateError('Too many concurrent plugin uploads in progress.');
    }

    String? id;
    if (kind == 'plugin') {
      id = _validateSegment(args['id'], 'id', pattern: _idPattern);
    } else if (args['id'] != null) {
      id = _validateSegment(args['id'], 'id', pattern: _idPattern);
    }

    String? version;
    if (kind == 'runtime') {
      version = _validateSegment(
        args['version'],
        'version',
        pattern: _versionPattern,
      );
    } else if (args['version'] != null) {
      version = _validateSegment(
        args['version'],
        'version',
        pattern: _versionPattern,
      );
    }

    final sha256 = _validateDigest(args['sha256'], 'sha256', _sha256Pattern);
    final sha512 = _validateDigest(args['sha512'], 'sha512', _sha512Pattern);
    final installDeps = args['installDeps'] == true;

    String? destPath;
    if (kind == 'asset') {
      final rawDest = args['destPath'];
      if (rawDest != null && rawDest is! String) {
        throw const FormatException('destPath must be a string.');
      }
      // Validate containment eagerly before writing any bytes to disk.
      destPath = _resolveContainedAssetPath(rawDest as String?, fileName);
    } else if (args['destPath'] != null) {
      throw const FormatException(
        'destPath is only allowed for asset uploads.',
      );
    }

    if (kind == 'runtime' || kind == 'hostRuntime' || kind == 'plugin') {
      final lower = fileName.toLowerCase();
      final isSupportedArchive = kind == 'runtime'
          ? lower.endsWith('.zip')
          : lower.endsWith('.tar.gz') ||
                lower.endsWith('.tgz') ||
                lower.endsWith('.tar') ||
                lower.endsWith('.zip');
      if (!isSupportedArchive) {
        throw FormatException('Unsupported archive file name: $fileName.');
      }
    }

    await Directory(uploadsRoot).create(recursive: true);
    final uploadId = _nextToken();
    final partFile = File(p.join(uploadsRoot, '$uploadId.part'));
    final handle = await partFile.open(mode: FileMode.writeOnly);
    _uploads[uploadId] = _PendingUpload(
      id: uploadId,
      kind: kind,
      pluginId: id,
      version: version,
      fileName: fileName,
      destPath: destPath,
      sha256: sha256,
      sha512: sha512,
      installDeps: installDeps,
      size: size,
      partFile: partFile,
      handle: handle,
      createdAt: DateTime.now(),
    );
    return {'uploadId': uploadId};
  }

  Future<Map<String, Object?>> _uploadChunk(Map<String, Object?> args) async {
    _checkNotDisposed();
    final uploadId = args['uploadId'];
    if (uploadId is! String || !_uploads.containsKey(uploadId)) {
      throw const FormatException('Unknown or expired uploadId.');
    }
    final upload = _uploads[uploadId]!;
    if (upload.busy) {
      throw StateError('Upload chunks must be sent sequentially.');
    }
    upload.busy = true;
    try {
      final rawData = args['data'];
      if (rawData is! String) {
        throw const FormatException('Upload chunk data must be base64 text.');
      }
      final List<int> bytes;
      try {
        bytes = base64Decode(rawData);
      } on FormatException {
        throw const FormatException('Upload chunk data is not valid base64.');
      }
      if (upload.received + bytes.length > upload.size ||
          upload.received + bytes.length > maxUploadBytes) {
        throw const FormatException('Upload chunk exceeded declared size.');
      }
      if (bytes.isNotEmpty) {
        await upload.handle.writeFrom(bytes);
        upload.received += bytes.length;
      }
      return {'received': upload.received};
    } on Object {
      await _abortUpload(uploadId);
      rethrow;
    } finally {
      upload.busy = false;
    }
  }

  Future<Map<String, Object?>> _uploadCommit(
    Map<String, Object?> args,
    RpcCall call,
  ) async {
    _checkNotDisposed();
    final uploadId = args['uploadId'];
    if (uploadId is! String) {
      throw const FormatException('Unknown or expired uploadId.');
    }
    final pending = _uploads[uploadId];
    if (pending == null) {
      throw const FormatException('Unknown or expired uploadId.');
    }
    if (pending.busy) {
      throw StateError('Upload chunk write is still in progress.');
    }
    final upload = _uploads.remove(uploadId)!;
    if (args['abort'] == true) {
      await upload.dispose();
      return const {};
    }
    final extraEnv = _stringMapOf(args['env']);
    try {
      await upload.handle.flush();
      await upload.closeHandle();
      if (call.isCancelled || _disposed) throw const RpcCancelled();

      final actualSize = await upload.partFile.length();
      if (upload.received != upload.size || actualSize != upload.size) {
        throw FormatException(
          'Upload size mismatch: expected ${upload.size} bytes, '
          'received $actualSize bytes.',
        );
      }

      final needSha256 =
          upload.sha256 != null ||
          upload.kind == 'hostRuntime' ||
          upload.kind == 'plugin';
      final needSha512 = upload.sha512 != null;
      final digests = (needSha256 || needSha512)
          ? await _hashFileAside(
              upload.partFile.path,
              computeSha256: needSha256,
              computeSha512: needSha512,
            )
          : const (sha256: null, sha512: null);

      if (upload.sha256 != null && digests.sha256 != upload.sha256) {
        throw const FormatException('Upload checksum mismatch (SHA-256).');
      }
      if (upload.sha512 != null && digests.sha512 != upload.sha512) {
        throw const FormatException('Upload checksum mismatch (SHA-512).');
      }
      if (call.isCancelled || _disposed) throw const RpcCancelled();

      switch (upload.kind) {
        case 'runtime':
          final installed = await _installRuntimeArchive(
            upload.partFile,
            fileName: upload.fileName,
            version: upload.version!,
          );
          return {'path': installed.executable, 'version': installed.version};
        case 'hostRuntime':
          return await _installHostRuntime(
            upload.partFile,
            fileName: upload.fileName,
            hash: digests.sha256!,
            version: upload.version,
          );
        case 'plugin':
          return await _installPlugin(
            upload.partFile,
            fileName: upload.fileName,
            pluginId: upload.pluginId!,
            hash: digests.sha256!,
            version: upload.version,
            installDeps: upload.installDeps,
            extraEnv: extraEnv,
          );
        case 'asset':
          final path = await _installAsset(
            upload.partFile,
            destPath: upload.destPath!,
            fileName: upload.fileName,
          );
          return {
            'path': path,
            if (digests.sha256 != null) 'hash': digests.sha256,
          };
        default:
          throw const FormatException('Unsupported upload kind.');
      }
    } finally {
      await upload.dispose();
    }
  }

  Future<Map<String, Object?>> _start(Map<String, Object?> args) async {
    _checkNotDisposed();
    final pluginId = _validateSegment(
      args['pluginId'],
      'pluginId',
      pattern: _idPattern,
    );
    final runtimeHash = _validateSegment(
      args['runtimeHash'],
      'runtimeHash',
      pattern: _hashPattern,
    );
    final entry = _validateRelativeEntry(args['entry']);
    final extraEnv = _stringMapOf(args['env']);
    final extraArgs = _stringListOf(args['extraArgs']);

    final installedDir = Directory(installedRoot);
    if (!installedDir.existsSync()) {
      throw StateError('Plugin "$pluginId" is not synced on the remote host.');
    }
    final realInstalledRoot = installedDir.resolveSymbolicLinksSync();
    final pluginDir = Directory(p.join(realInstalledRoot, pluginId));
    if (!pluginDir.existsSync()) {
      throw StateError('Plugin "$pluginId" is not synced on the remote host.');
    }
    final realPluginDir = pluginDir.resolveSymbolicLinksSync();
    if (!p.isWithin(realInstalledRoot, realPluginDir)) {
      throw const FormatException('Plugin directory escapes installed root.');
    }

    final entryFile = File(p.normalize(p.join(realPluginDir, entry)));
    if (!p.isWithin(realPluginDir, entryFile.path) || !entryFile.existsSync()) {
      throw FormatException('Plugin entry "$entry" was not found.');
    }
    if (FileSystemEntity.typeSync(entryFile.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException('Plugin entry must not be a symbolic link.');
    }
    final realEntry = entryFile.resolveSymbolicLinksSync();
    if (!p.isWithin(realPluginDir, realEntry)) {
      throw const FormatException('Plugin entry escapes plugin directory.');
    }

    final runtimeBase = Directory(runtimeRoot);
    if (!runtimeBase.existsSync()) {
      throw StateError('Plugin host runtime is not synced on the remote host.');
    }
    final realRuntimeRoot = runtimeBase.resolveSymbolicLinksSync();
    final runtimeDir = Directory(p.join(realRuntimeRoot, runtimeHash));
    if (!runtimeDir.existsSync()) {
      throw StateError('Plugin host runtime is not synced on the remote host.');
    }
    final realRuntimeDir = runtimeDir.resolveSymbolicLinksSync();
    if (!p.isWithin(realRuntimeRoot, realRuntimeDir)) {
      throw const FormatException('Runtime directory escapes runtime root.');
    }
    for (final name in _requiredRuntimeFiles) {
      final filePath = p.join(realRuntimeDir, name);
      if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
          FileSystemEntityType.file) {
        throw StateError('Plugin host runtime is incomplete on remote host.');
      }
      final resolved = File(filePath).resolveSymbolicLinksSync();
      if (!p.isWithin(realRuntimeDir, resolved)) {
        throw const FormatException('Runtime file escapes runtime directory.');
      }
    }

    final runtime = await _locateRuntime();
    if (runtime == null) {
      throw StateError('Plugin runtime is not ready on the remote host.');
    }
    if (_disposed) {
      throw StateError('Remote server is shutting down.');
    }

    await Directory(p.join(pluginDataRoot, pluginId)).create(recursive: true);

    final baseEnv = await _safeBaseEnvironment();
    final env = {...baseEnv, ...extraEnv};
    final runnerPath = p.join(realRuntimeDir, 'runner.js');
    final sdkPath = p.join(realRuntimeDir, 'sdk.js');
    final acpPath = p.join(realRuntimeDir, 'acp.js');

    final Process process;
    try {
      process = await Process.start(
        runtime.executable,
        buildRunnerArgs(
          runnerPath: runnerPath,
          pluginDir: realPluginDir,
          entry: entry,
          sdkPath: sdkPath,
          acpPath: acpPath,
          extraArgs: extraArgs,
        ),
        workingDirectory: realPluginDir,
        environment: env,
        includeParentEnvironment: _isWindows,
        runInShell:
            _isWindows &&
            RegExp(
              r'\.(cmd|bat)$',
              caseSensitive: false,
            ).hasMatch(runtime.executable),
      );
    } on ProcessException catch (error) {
      throw StateError('Failed to start plugin "$pluginId": ${error.message}');
    }

    if (_disposed) {
      process.stdin.done.ignore();
      killProcessTree(process.pid, ProcessSignal.sigkill);
      throw StateError('Remote server is shutting down.');
    }

    late final _LivePluginProcess live;
    int? streamId;
    late final StreamController<Object?> controller;
    controller = StreamController<Object?>(
      onCancel: () {
        if (streamId case final id?) {
          _live.remove(id);
        }
        unawaited(live.stop(grace: shutdownGrace));
      },
    );
    live = _LivePluginProcess(
      process: process,
      runtimeHash: runtimeHash,
      controller: controller,
      onExited: () {
        if (streamId case final id?) {
          _live.remove(id);
        }
      },
    );
    streamId = _streams.open(controller.stream);
    if (!live.hasExited) {
      _live[streamId] = live;
    }
    return {'streamId': streamId, 'pid': process.pid};
  }

  Map<String, Object?> _write(Map<String, Object?> args) {
    final streamId = args['streamId'];
    final line = args['line'];
    if (streamId is! int) {
      throw const FormatException('streamId must be an integer.');
    }
    if (line is! String) {
      throw const FormatException('line must be a string.');
    }
    final live = _live[streamId];
    live?.writeLine(line);
    return const {};
  }

  Future<Map<String, Object?>> _close(Map<String, Object?> args) async {
    final streamId = args['streamId'];
    if (streamId is! int) {
      throw const FormatException('streamId must be an integer.');
    }
    final live = _live.remove(streamId);
    if (live != null) {
      await live.stop(grace: shutdownGrace);
    }
    await _streams.cancel(streamId);
    return const {};
  }

  Future<Map<String, Object?>> _brief(Map<String, Object?> args) async {
    _checkNotDisposed();
    if (args['ownPrompt'] == true) {
      return const {'files': <Object?>[], 'skills': <Object?>[]};
    }
    final rawCwd = _validatePathArg(args['cwd'], 'cwd')!;
    final rawAdditional = _stringListOf(
      args['additional'],
      field: 'additional',
    );
    final readAdditional = args['readAdditional'] == true;
    final flagSettings = _mapOf(args['flagSettings'], 'flagSettings');
    final rawSkillsDir = _validatePathArg(
      args['skillsDirectory'],
      'skillsDirectory',
      allowNull: true,
    );

    final base = await _safeBaseEnvironment();
    final env = {...base, ...ClaudeEnvironment.stateDirectory(base)};
    final home = AppPaths.home(env);
    final cwd = _expandHome(rawCwd, home);
    final additional = [
      for (final dir in rawAdditional) _expandHome(dir, home),
    ];
    final skillsDir = rawSkillsDir == null
        ? null
        : _expandHome(rawSkillsDir, home);

    return Isolate.run(() {
      try {
        final extraSkillDirs = <String>[];
        if (skillsDir != null && skillsDir.isNotEmpty) {
          final nested = p.join(skillsDir, '.claude', 'skills');
          if (Directory(nested).existsSync()) {
            extraSkillDirs.add(nested);
          } else if (Directory(skillsDir).existsSync()) {
            extraSkillDirs.add(skillsDir);
          }
        }
        final brief = ForeignBrief.of(
          environment: env,
          cwd: cwd,
          additional: additional,
          readAdditional: readAdditional,
          flagSettings: flagSettings,
          prepareAutoMemory: false,
          extraSkillDirs: extraSkillDirs,
          includeAgentsMd: true,
          includeSyncedSkills: true,
          includeConditionalRules: true,
        );
        return <String, Object?>{
          if (brief.text != null) 'text': brief.text,
          if (brief.autoMemoryDir != null) 'autoMemoryDir': brief.autoMemoryDir,
          'files': [
            for (final file in brief.files)
              {'path': file.path, 'type': file.type, 'text': file.text},
          ],
          'skills': [
            for (final skill in brief.skills)
              {'name': skill.name, 'text': skill.text},
          ],
          'commands': [
            for (final command in brief.commands)
              {
                'name': command.name,
                'description': command.description,
                'path': command.path,
                if (command.argumentHint != null &&
                    command.argumentHint!.isNotEmpty)
                  'argumentHint': command.argumentHint,
                'isSkill': command.isSkill,
                if (command.pluginRoot != null &&
                    command.pluginRoot!.isNotEmpty)
                  'pluginRoot': command.pluginRoot,
              },
          ],
        };
      } on Object {
        return const <String, Object?>{
          'files': <Object?>[],
          'skills': <Object?>[],
          'commands': <Object?>[],
        };
      }
    });
  }

  Future<Map<String, Object?>> _mcpOpen(Map<String, Object?> args) async {
    _checkNotDisposed();
    if (_peer.isClosed) throw const RpcClosed();
    final rawCwd = _validatePathArg(args['cwd'], 'cwd')!;
    final rawSessionId = args['sessionId'];
    final sessionId =
        rawSessionId == null || (rawSessionId is String && rawSessionId.isEmpty)
        ? _nextToken()
        : _validateSegment(rawSessionId, 'sessionId', pattern: _hashPattern);
    final rawAdditional = _stringListOf(
      args['additional'],
      field: 'additional',
    );
    final flagSettings = _mapOf(args['flagSettings'], 'flagSettings');
    final strict = args['strict'] == true;
    final disabledServers = _stringListOf(
      args['disabledServers'],
      field: 'disabledServers',
    ).where((s) => s.isNotEmpty).toSet();
    final disabledTools = _stringSetMapOf(
      args['disabledTools'],
      'disabledTools',
    );
    final deniedRules =
        args.containsKey('deniedRules') && args['deniedRules'] != null
        ? _stringListOf(
            args['deniedRules'],
            field: 'deniedRules',
          ).where((s) => s.isNotEmpty).toSet()
        : null;
    final excludeServers = _stringListOf(
      args['excludeServers'],
      field: 'excludeServers',
    ).where((s) => s.isNotEmpty).toSet();
    final extraEnv = _stringMapOf(args['env']);

    final base = await _safeBaseEnvironment();
    _checkNotDisposed();
    if (_peer.isClosed) throw const RpcClosed();
    final env = {
      ...base,
      ...extraEnv,
      ...ClaudeEnvironment.stateDirectory(base),
    };
    final home = AppPaths.home(env);
    final cwd = _expandHome(rawCwd, home);
    final additional = [
      for (final dir in rawAdditional) _expandHome(dir, home),
    ];

    final previous = _mcpSessions.remove(sessionId);
    if (previous != null) {
      await previous.close().catchError((Object _) {});
      _checkNotDisposed();
      if (_peer.isClosed) throw const RpcClosed();
    }

    final bridge = McpBridge.discover(
      environment: env,
      cwd: cwd,
      flagSettings: flagSettings,
      strictMcpConfig: strict,
      additionalRoots: additional,
      disabledServers: disabledServers,
      disabledTools: disabledTools,
      deniedRules: deniedRules,
    );
    final eligible = bridge.serverNames
        .where((name) => !excludeServers.contains(name))
        .toList();
    if (eligible.isEmpty) {
      await bridge.close().catchError((Object _) {});
      return const {'sessionId': null, 'servers': <Object?>[]};
    }

    final session = _RemoteMcpSession(bridge, excludeServers: excludeServers);
    final replaced = _mcpSessions.remove(sessionId);
    _mcpSessions[sessionId] = session;
    if (replaced != null) {
      unawaited(replaced.close().catchError((Object _) {}));
    }
    final List<Map<String, Object?>> servers;
    try {
      servers = await session.endpoints();
    } on Object {
      if (identical(_mcpSessions[sessionId], session)) {
        _mcpSessions.remove(sessionId);
      }
      await session.close().catchError((Object _) {});
      rethrow;
    }
    if (_disposed ||
        _peer.isClosed ||
        !identical(_mcpSessions[sessionId], session)) {
      if (identical(_mcpSessions[sessionId], session)) {
        _mcpSessions.remove(sessionId);
      }
      await session.close().catchError((Object _) {});
      if (_disposed) _checkNotDisposed();
      if (_peer.isClosed) throw const RpcClosed();
      return const {'sessionId': null, 'servers': <Object?>[]};
    }
    return {'sessionId': sessionId, 'servers': servers};
  }

  Future<Map<String, Object?>> _mcpUpdateSwitches(
    Map<String, Object?> args,
  ) async {
    _checkNotDisposed();
    final sessionId = _validateSegment(
      args['sessionId'],
      'sessionId',
      pattern: _hashPattern,
    );
    final session = _mcpSessions[sessionId];
    if (session == null || session.isClosed) {
      return const {'found': false, 'servers': <Object?>[]};
    }
    if (args.containsKey('flagSettings') && args['flagSettings'] != null) {
      session.bridge.applyFlagSettings(
        _mapOf(args['flagSettings'], 'flagSettings'),
      );
    }
    final hasServers =
        args.containsKey('disabledServers') && args['disabledServers'] != null;
    final hasTools =
        args.containsKey('disabledTools') && args['disabledTools'] != null;
    final hasDenied =
        args.containsKey('deniedRules') && args['deniedRules'] != null;
    if (hasServers || hasTools || hasDenied) {
      session.bridge.updateDisabled(
        disabledServers: hasServers
            ? _stringListOf(
                args['disabledServers'],
                field: 'disabledServers',
              ).where((s) => s.isNotEmpty).toSet()
            : null,
        disabledTools: hasTools
            ? _stringSetMapOf(args['disabledTools'], 'disabledTools')
            : null,
        deniedRules: hasDenied
            ? _stringListOf(
                args['deniedRules'],
                field: 'deniedRules',
              ).where((s) => s.isNotEmpty).toSet()
            : null,
      );
    }
    final servers = await session.endpoints();
    if (_disposed || !identical(_mcpSessions[sessionId], session)) {
      return const {'found': false, 'servers': <Object?>[]};
    }
    return {'found': true, 'servers': servers};
  }

  Future<Map<String, Object?>> _mcpClose(Map<String, Object?> args) async {
    final sessionId = _validateSegment(
      args['sessionId'],
      'sessionId',
      pattern: _hashPattern,
    );
    final session = _mcpSessions.remove(sessionId);
    if (session != null) {
      await session.close().catchError((Object _) {});
    }
    return const {};
  }

  Future<void> _closeAllMcpSessions() async {
    if (_mcpSessions.isEmpty) return;
    final sessions = [..._mcpSessions.values];
    _mcpSessions.clear();
    await Future.wait([
      for (final session in sessions) session.close().catchError((Object _) {}),
    ]);
  }

  /// Stops all running plugin processes and cleans up in-flight uploads.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final client in [..._activeHttpClients]) {
      client.close(force: true);
    }
    _activeHttpClients.clear();
    final processes = [..._live.values];
    _live.clear();
    final uploads = [..._uploads.values];
    _uploads.clear();
    await Future.wait([
      for (final live in processes) live.stop(grace: shutdownGrace),
      for (final upload in uploads) upload.dispose(),
      _closeAllMcpSessions(),
    ]);
    await _sweepOrphanUploadFiles();
  }

  Future<({String executable, String version})> _installRuntimeArchive(
    File archiveFile, {
    required String fileName,
    required String version,
  }) async {
    await Directory(toolsRuntimeRoot).create(recursive: true);
    final staging = Directory(
      p.join(toolsRuntimeRoot, '.staging-${_nextToken()}'),
    );
    try {
      await staging.create(recursive: true);
      final stagedArchive = File(p.join(staging.path, fileName));
      await _moveFile(archiveFile, stagedArchive);
      final executables = await unpackDownload(
        stagedArchive.path,
        runner: _runner,
      );
      _verifyNoEscapingSymlinks(staging.path);
      final stagedExe = _findRuntimeExecutable(staging.path);
      if (stagedExe == null) {
        throw StateError('Uploaded plugin runtime archive is incomplete.');
      }
      await makeExecutable(
        {...executables, stagedExe}.toList(),
        runner: _runner,
        windows: _isWindows,
      );
      final relativeExe = p.relative(stagedExe, from: staging.path);
      final targetDir = Directory(p.join(toolsRuntimeRoot, version));
      await _swapDirectory(staging, targetDir);
      final finalExe = p.join(targetDir.path, relativeExe);
      await _writeFileAtomically(
        File(p.join(toolsRuntimeRoot, _managedRuntimeRecord)),
        jsonEncode({'version': version, 'executable': relativeExe}),
      );
      final probed = await _probeVersion(finalExe) ?? version;
      return (executable: finalExe, version: probed);
    } finally {
      await _deleteDirQuietly(staging);
    }
  }

  Future<Map<String, Object?>> _installHostRuntime(
    File archiveFile, {
    required String fileName,
    required String hash,
    String? version,
  }) async {
    await Directory(runtimeRoot).create(recursive: true);
    final staging = Directory(p.join(runtimeRoot, '.staging-${_nextToken()}'));
    try {
      await staging.create(recursive: true);
      final stagedArchive = File(p.join(staging.path, fileName));
      await _moveFile(archiveFile, stagedArchive);
      await unpackDownload(stagedArchive.path, runner: _runner);
      _verifyNoEscapingSymlinks(staging.path);
      final realStaging = staging.resolveSymbolicLinksSync();
      for (final name in _requiredRuntimeFiles) {
        final filePath = p.join(realStaging, name);
        if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
            FileSystemEntityType.file) {
          throw FormatException('Host runtime archive is missing $name.');
        }
      }
      final targetDir = Directory(p.join(runtimeRoot, hash));
      await _swapDirectory(staging, targetDir);
      await _writeFileAtomically(
        File(p.join(runtimeRoot, _currentRuntimeFile)),
        jsonEncode({'hash': hash, 'version': ?version}),
      );
      unawaited(_pruneInactiveRuntimes(keep: hash));
      return {'path': targetDir.path, 'hash': hash, 'version': ?version};
    } finally {
      await _deleteDirQuietly(staging);
    }
  }

  Future<Map<String, Object?>> _installPlugin(
    File archiveFile, {
    required String fileName,
    required String pluginId,
    required String hash,
    String? version,
    required bool installDeps,
    required Map<String, String> extraEnv,
  }) async {
    await Directory(installedRoot).create(recursive: true);
    final staging = Directory(
      p.join(installedRoot, '.staging-${_nextToken()}'),
    );
    try {
      await staging.create(recursive: true);
      final stagedArchive = File(p.join(staging.path, fileName));
      await _moveFile(archiveFile, stagedArchive);
      final executables = await unpackDownload(
        stagedArchive.path,
        runner: _runner,
      );
      _verifyNoEscapingSymlinks(staging.path);
      if (executables.isNotEmpty) {
        await makeExecutable(executables, runner: _runner, windows: _isWindows);
      }
      if (installDeps) {
        final runtime = await _locateRuntime();
        if (runtime == null) {
          throw StateError('Plugin runtime is not ready on the remote host.');
        }
        final baseEnv = await _safeBaseEnvironment();
        final result = await _runner
            .run(
              runtime.executable,
              const [
                'install',
                '--production',
                '--ignore-scripts',
                '--no-save',
              ],
              workingDirectory: staging.path,
              environment: {...baseEnv, ...extraEnv},
            )
            .timeout(installDepsTimeout);
        if (result.exitCode != 0) {
          final detail = result.stderr.trim().isEmpty
              ? result.stdout.trim()
              : result.stderr.trim();
          throw StateError(
            detail.isEmpty
                ? 'Failed to install plugin dependencies on remote host.'
                : 'Failed to install plugin dependencies on remote host: $detail',
          );
        }
        _verifyNoEscapingSymlinks(staging.path);
      }
      await _writeFileAtomically(
        File(p.join(staging.path, _syncMarkerFile)),
        jsonEncode({'hash': hash, 'version': ?version}),
      );
      final targetDir = Directory(p.join(installedRoot, pluginId));
      await _swapDirectory(staging, targetDir);
      return {'path': targetDir.path, 'hash': hash, 'version': ?version};
    } finally {
      await _deleteDirQuietly(staging);
    }
  }

  Future<String> _installAsset(
    File partFile, {
    required String destPath,
    required String fileName,
  }) async {
    // Re-check containment immediately before moving to mitigate TOCTOU.
    final resolved = _resolveContainedAssetPath(destPath, fileName);
    final realDataDir = Directory(dataDir).resolveSymbolicLinksSync();
    final parent = Directory(p.dirname(resolved));
    await parent.create(recursive: true);
    final realParent = parent.resolveSymbolicLinksSync();
    if (!p.equals(realDataDir, realParent) &&
        !p.isWithin(realDataDir, realParent)) {
      throw const FormatException('Asset destination escapes server data dir.');
    }
    final finalPath = p.join(realParent, p.basename(resolved));
    if (FileSystemEntity.typeSync(finalPath, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException('Asset destination must not be a symlink.');
    }
    if (FileSystemEntity.typeSync(finalPath, followLinks: false) ==
        FileSystemEntityType.directory) {
      throw const FormatException('Asset destination is a directory.');
    }
    final aside = File('$finalPath.${_nextToken()}.tmp');
    try {
      await _moveFile(partFile, aside);
      await aside.rename(finalPath);
      return finalPath;
    } finally {
      await _deleteFileQuietly(aside);
    }
  }

  Future<({String executable, String version})?> _locateRuntime() async {
    final env = await _safeBaseEnvironment();
    final home = AppPaths.home(env);
    final seen = <String>{};

    Future<({String executable, String version})?> probe(String path) async {
      final normalized = p.normalize(path);
      if (!seen.add(normalized)) return null;
      if (!File(normalized).existsSync()) return null;
      final version = await _probeVersion(normalized);
      if (version == null) return null;
      return (executable: normalized, version: version);
    }

    if (env[runtimeEnvOverrideKey]?.trim() case final override?
        when override.isNotEmpty) {
      final expanded = _expandHome(override, home);
      final found = await probe(expanded);
      if (found != null) return found;
    }

    if (_includeSystemRuntime) {
      for (final candidate in _systemRuntimeCandidates(env, home)) {
        final found = await probe(candidate);
        if (found != null) return found;
      }
    }

    return _detectManagedRuntime();
  }

  List<String> _systemRuntimeCandidates(Map<String, String> env, String home) {
    final binary = _isWindows ? 'bun.exe' : 'bun';
    final sep = _isWindows ? ';' : ':';
    final pathValue = env['PATH'] ?? env['Path'] ?? '';
    final bunInstall = env['BUN_INSTALL']?.trim();
    return [
      for (final dir in pathValue.split(sep))
        if (dir.trim().isNotEmpty) p.join(dir.trim(), binary),
      if (bunInstall != null && bunInstall.isNotEmpty)
        p.join(bunInstall, 'bin', binary),
      if (home.isNotEmpty) p.join(home, '.bun', 'bin', binary),
      if (_isWindows) ...[
        if (env['USERPROFILE'] case final profile? when profile.isNotEmpty)
          p.join(profile, '.bun', 'bin', binary),
      ] else ...[
        '/opt/homebrew/bin/bun',
        '/usr/local/bin/bun',
      ],
    ];
  }

  Future<({String executable, String version})?> _detectManagedRuntime() async {
    try {
      final recordFile = File(p.join(toolsRuntimeRoot, _managedRuntimeRecord));
      if (!await recordFile.exists()) return null;
      final decoded = jsonDecode(await recordFile.readAsString());
      if (decoded is! Map) return null;
      final rawVersion = decoded['version'];
      if (rawVersion is! String ||
          !_versionPattern.hasMatch(rawVersion) ||
          rawVersion == '.' ||
          rawVersion == '..') {
        return null;
      }
      final normalizedRoot = p.normalize(toolsRuntimeRoot);
      final versionDir = p.normalize(p.join(toolsRuntimeRoot, rawVersion));
      if (!p.isWithin(normalizedRoot, versionDir)) return null;
      final recordedExe = decoded['executable'];
      final candidate = switch (recordedExe) {
        final String rel when rel.isNotEmpty && !p.isAbsolute(rel) => p.join(
          versionDir,
          rel,
        ),
        _ => _findRuntimeExecutable(versionDir),
      };
      if (candidate == null ||
          !p.isWithin(versionDir, p.normalize(candidate)) ||
          !File(candidate).existsSync()) {
        return null;
      }
      final version = await _probeVersion(candidate);
      if (version == null) return null;
      return (executable: candidate, version: version);
    } on Object {
      return null;
    }
  }

  String? _findRuntimeExecutable(String directory) {
    final name = _isWindows ? 'bun.exe' : 'bun';
    final direct = p.join(directory, name);
    if (File(direct).existsSync()) return direct;
    final dir = Directory(directory);
    if (!dir.existsSync()) return null;
    for (final entry in dir.listSync(followLinks: false)) {
      if (entry is Directory && p.basename(entry.path).startsWith('bun-')) {
        final nested = p.join(entry.path, name);
        if (File(nested).existsSync()) return nested;
      }
    }
    return null;
  }

  Future<String?> _probeVersion(String executable) async {
    try {
      final result = await _runner
          .run(executable, const ['--version'])
          .timeout(probeVersionTimeout);
      if (result.exitCode != 0) return null;
      final line = result.stdout.trim().split('\n').first.trim();
      if (line.isEmpty) return null;
      return line.startsWith('v') ? line.substring(1) : line;
    } on Object {
      return null;
    }
  }

  Future<String?> _currentRuntimeHash() async {
    try {
      final recordFile = File(p.join(runtimeRoot, _currentRuntimeFile));
      if (!await recordFile.exists()) return null;
      final decoded = jsonDecode(await recordFile.readAsString());
      if (decoded is! Map) return null;
      final hash = decoded['hash'];
      if (hash is! String || !_hashPattern.hasMatch(hash)) return null;
      final dir = p.join(runtimeRoot, hash);
      if (!_requiredRuntimeFiles.every(
        (name) =>
            FileSystemEntity.typeSync(p.join(dir, name), followLinks: false) ==
            FileSystemEntityType.file,
      )) {
        return null;
      }
      return hash;
    } on Object {
      return null;
    }
  }

  Future<Map<String, String>> _readSyncedPlugins() async {
    final dir = Directory(installedRoot);
    if (!await dir.exists()) return const {};
    final synced = <String, String>{};
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final id = p.basename(entry.path);
      if (!_idPattern.hasMatch(id)) continue;
      final marker = File(p.join(entry.path, _syncMarkerFile));
      if (!await marker.exists()) continue;
      try {
        final decoded = jsonDecode(await marker.readAsString());
        if (decoded case {'hash': final String hash}
            when _hashPattern.hasMatch(hash)) {
          synced[id] = hash;
        }
      } on Object {
        // Ignore corrupt marker; client will re-sync.
      }
    }
    return synced;
  }

  Future<void> _pruneInactiveRuntimes({required String keep}) async {
    final dir = Directory(runtimeRoot);
    if (!await dir.exists()) return;
    final activeHashes = {for (final live in _live.values) live.runtimeHash};
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name == keep ||
          name.startsWith('.staging-') ||
          activeHashes.contains(name)) {
        continue;
      }
      await _deleteDirQuietly(entry);
    }
  }

  Future<void> _abortUpload(String uploadId) async {
    final upload = _uploads.remove(uploadId);
    await upload?.dispose();
  }

  Future<void> _sweepStaleUploads() async {
    final cutoff = DateTime.now().subtract(staleUploadAge);
    final staleIds = [
      for (final entry in _uploads.entries)
        if (!entry.value.busy && entry.value.createdAt.isBefore(cutoff))
          entry.key,
    ];
    for (final id in staleIds) {
      await _abortUpload(id);
    }
  }

  Future<void> _sweepOrphanUploadFiles() async {
    final dir = Directory(uploadsRoot);
    if (!await dir.exists()) return;
    try {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is File && entry.path.endsWith('.part')) {
          await _deleteFileQuietly(entry);
        }
      }
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  String _resolveContainedAssetPath(String? rawDestPath, String fileName) {
    final base = Directory(dataDir)..createSync(recursive: true);
    final realDataDir = base.resolveSymbolicLinksSync();
    final assetsDir = p.join(realDataDir, 'kernels', 'assets');
    var isRelative = false;
    final String candidate;
    if (rawDestPath == null || rawDestPath.trim().isEmpty) {
      isRelative = true;
      candidate = p.join(assetsDir, fileName);
    } else {
      final trimmed = rawDestPath.trim();
      if (trimmed.contains('\x00') || _controlChars.hasMatch(trimmed)) {
        throw const FormatException('destPath contains invalid characters.');
      }
      if (p.isAbsolute(trimmed)) {
        candidate = p.normalize(trimmed);
      } else {
        isRelative = true;
        if (trimmed.contains(r'\') && !_isWindows) {
          throw const FormatException('destPath must use POSIX separators.');
        }
        if (_windowsDrive.hasMatch(trimmed) && !_isWindows) {
          throw const FormatException('destPath contains an invalid drive.');
        }
        candidate = p.normalize(p.join(assetsDir, trimmed));
      }
    }

    final name = p.basename(candidate);
    if (name.isEmpty || name == '.' || name == '..' || name.startsWith('-')) {
      throw const FormatException('destPath has an invalid file name.');
    }

    final type = FileSystemEntity.typeSync(candidate, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw const FormatException('destPath must not be a symbolic link.');
    }
    if (type == FileSystemEntityType.directory) {
      throw const FormatException('destPath must not be a directory.');
    }

    // Walk up to the nearest existing ancestor and resolve symlinks (handles
    // both symlinked platform prefixes like /var -> /private/var on macOS and
    // rejects symlinked parent directories escaping realDataDir).
    final trailing = <String>[];
    var cursor = candidate;
    while (FileSystemEntity.typeSync(cursor, followLinks: false) ==
        FileSystemEntityType.notFound) {
      trailing.add(p.basename(cursor));
      final parent = p.dirname(cursor);
      if (parent == cursor) break;
      cursor = parent;
    }
    final ancestorType = FileSystemEntity.typeSync(cursor, followLinks: false);
    final String resolvedAncestor;
    if (ancestorType == FileSystemEntityType.notFound) {
      resolvedAncestor = p.normalize(cursor);
    } else {
      try {
        resolvedAncestor = ancestorType == FileSystemEntityType.file
            ? File(cursor).resolveSymbolicLinksSync()
            : Directory(cursor).resolveSymbolicLinksSync();
      } on FileSystemException {
        throw const FormatException(
          'destPath contains an unresolvable symbolic link.',
        );
      }
    }
    if (!p.equals(realDataDir, resolvedAncestor) &&
        !p.isWithin(realDataDir, resolvedAncestor)) {
      throw const FormatException('destPath escapes server dataDir.');
    }
    final resolvedCandidate = p.normalize(
      p.joinAll([resolvedAncestor, ...trailing.reversed]),
    );
    if (!p.isWithin(realDataDir, resolvedCandidate)) {
      throw const FormatException('destPath escapes server dataDir.');
    }
    if (isRelative && !p.isWithin(assetsDir, resolvedCandidate)) {
      throw const FormatException('Relative destPath escapes assets dir.');
    }

    // Protect server-managed plugin runtime/code/upload trees from asset writes.
    final rel = p.split(p.relative(resolvedCandidate, from: realDataDir));
    if (rel.length >= 2 &&
        rel[0] == 'kernels' &&
        _reservedKernelDirs.contains(rel[1])) {
      throw const FormatException(
        'destPath cannot write into a reserved plugin runtime directory.',
      );
    }
    return resolvedCandidate;
  }

  static void _verifyNoEscapingSymlinks(String rootDir) {
    final normalizedRoot = p.normalize(p.absolute(rootDir));
    final realRoot = Directory(normalizedRoot).resolveSymbolicLinksSync();
    for (final entity in Directory(
      realRoot,
    ).listSync(recursive: true, followLinks: false)) {
      if (entity is! Link) continue;
      final target = entity.targetSync();
      if (p.isAbsolute(target) || _windowsDrive.hasMatch(target)) {
        throw const FormatException('Archive contains an absolute symlink.');
      }
      final lexical = p.normalize(p.join(p.dirname(entity.path), target));
      if (!p.isWithin(realRoot, lexical) && !p.equals(realRoot, lexical)) {
        throw const FormatException('Archive contains an escaping symlink.');
      }
      if (FileSystemEntity.typeSync(entity.path) !=
          FileSystemEntityType.notFound) {
        final resolved = entity.resolveSymbolicLinksSync();
        if (!p.isWithin(realRoot, resolved) && !p.equals(realRoot, resolved)) {
          throw const FormatException('Archive contains an escaping symlink.');
        }
      }
    }
  }

  static String _validateSegment(
    Object? raw,
    String field, {
    required RegExp pattern,
  }) {
    if (raw is! String || raw.isEmpty) {
      throw FormatException('$field must be a non-empty string.');
    }
    if (raw == '.' ||
        raw == '..' ||
        raw.startsWith('-') ||
        raw.contains('/') ||
        raw.contains(r'\') ||
        raw.contains('\x00') ||
        raw.contains(':') ||
        !pattern.hasMatch(raw)) {
      throw FormatException('Invalid $field: "$raw".');
    }
    return raw;
  }

  static String _validateFileName(Object? raw) {
    if (raw is! String || raw.isEmpty || raw.length > 255) {
      throw const FormatException('fileName must be a valid file name.');
    }
    if (raw == '.' ||
        raw == '..' ||
        raw.startsWith('-') ||
        raw.contains('/') ||
        raw.contains(r'\') ||
        raw.contains(':') ||
        _controlChars.hasMatch(raw)) {
      throw FormatException('Invalid fileName: "$raw".');
    }
    return raw;
  }

  static String? _validateDigest(Object? raw, String field, RegExp pattern) {
    if (raw == null) return null;
    if (raw is! String || !pattern.hasMatch(raw.trim())) {
      throw FormatException('Invalid $field checksum.');
    }
    return raw.trim().toLowerCase();
  }

  static String _validateRelativeEntry(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      throw const FormatException('entry must be a non-empty relative path.');
    }
    var trimmed = raw.trim();
    if (trimmed.contains(r'\') ||
        trimmed.contains('\x00') ||
        _controlChars.hasMatch(trimmed) ||
        trimmed.startsWith('/') ||
        trimmed.startsWith('-') ||
        _windowsDrive.hasMatch(trimmed)) {
      throw FormatException('Invalid plugin entry: "$raw".');
    }
    while (trimmed.startsWith('./')) {
      trimmed = trimmed.substring(2);
    }
    final segments = trimmed.split('/');
    if (trimmed.isEmpty ||
        segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw FormatException('Invalid plugin entry: "$raw".');
    }
    return segments.join('/');
  }

  static Map<String, String> _stringMapOf(Object? raw) => switch (raw) {
    final Map map => {
      for (final entry in map.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    },
    _ => const {},
  };

  static List<String> _stringListOf(Object? raw, {String field = 'extraArgs'}) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw FormatException('$field must be a list of strings.');
    }
    final result = <String>[];
    for (final item in raw) {
      if (item is! String || item.contains('\x00')) {
        throw FormatException('$field must contain valid strings.');
      }
      result.add(item);
    }
    return result;
  }

  static Map<String, Object?> _mapOf(Object? raw, String field) {
    if (raw == null) return const {};
    if (raw is! Map) {
      throw FormatException('$field must be an object.');
    }
    return {
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  static Map<String, Set<String>> _stringSetMapOf(Object? raw, String field) {
    if (raw == null) return const {};
    if (raw is! Map) {
      throw FormatException('$field must be an object.');
    }
    final out = <String, Set<String>>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String || key.isEmpty) continue;
      final items = _stringListOf(
        entry.value,
        field: '$field.$key',
      ).where((s) => s.isNotEmpty).toSet();
      if (items.isNotEmpty) out[key] = items;
    }
    return out;
  }

  static String? _validatePathArg(
    Object? raw,
    String field, {
    bool allowNull = false,
  }) {
    if (raw == null) {
      if (allowNull) return null;
      throw FormatException('$field must be a non-empty string.');
    }
    if (raw is! String || raw.isEmpty || raw.contains('\x00')) {
      throw FormatException('$field must be a valid path string.');
    }
    return raw;
  }

  static String _expandHome(String path, String home) {
    if (home.isEmpty) return path;
    if (path == '~') return home;
    if (path.startsWith('~/') || path.startsWith(r'~\')) {
      return p.join(home, path.substring(2));
    }
    return path;
  }

  Future<Map<String, String>> _safeBaseEnvironment() async {
    try {
      return await _baseEnvironment();
    } on Object {
      return Platform.environment;
    }
  }

  void _checkNotDisposed() {
    if (_disposed) {
      throw StateError('Remote plugin service has been disposed.');
    }
  }

  String _nextToken() {
    final bytes = List<int>.generate(12, (_) => _random.nextInt(256));
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '$pid-${_nonce++}-$hex';
  }

  Future<void> _swapDirectory(Directory staging, Directory target) async {
    Directory? backup;
    if (await target.exists()) {
      backup = Directory('${target.path}.old-${_nextToken()}');
      await target.rename(backup.path);
    }
    try {
      await staging.rename(target.path);
    } on Object {
      if (backup != null && await backup.exists() && !await target.exists()) {
        await backup.rename(target.path).catchError((_) => backup!);
      }
      rethrow;
    }
    if (backup != null) {
      unawaited(_deleteDirQuietly(backup));
    }
  }

  Future<void> _writeFileAtomically(File file, String content) async {
    await file.parent.create(recursive: true);
    final aside = File('${file.path}.${_nextToken()}.tmp');
    try {
      await aside.writeAsString(content, flush: true);
      try {
        await aside.rename(file.path);
      } on FileSystemException {
        await file.writeAsString(content, flush: true);
      }
    } finally {
      await _deleteFileQuietly(aside);
    }
  }

  static Future<void> _moveFile(File source, File destination) async {
    try {
      await source.rename(destination.path);
    } on FileSystemException {
      await source.copy(destination.path);
      await _deleteFileQuietly(source);
    }
  }

  static Future<void> _deleteFileQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  static Future<void> _deleteDirQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }
}

class _RemoteMcpSession {
  _RemoteMcpSession(this.bridge, {Set<String> excludeServers = const {}})
    : _excludeServers = Set<String>.unmodifiable(excludeServers);

  final McpBridge bridge;
  final Set<String> _excludeServers;
  final Map<String, McpEndpoint> _endpoints = {};
  McpHttpServer? _server;
  Future<McpHttpServer?>? _openingServer;
  Future<void>? _closing;
  bool _closed = false;

  bool get isClosed => _closed;

  Future<McpHttpServer?> _openServer() {
    if (_server case final existing?) return Future.value(existing);
    if (_closed) return Future.value(null);
    return _openingServer ??= McpHttpServer.open().then(
      (server) async {
        _openingServer = null;
        if (_closed) {
          await server.close().catchError((Object _) {});
          return null;
        }
        _server = server;
        return server;
      },
      onError: (Object error, StackTrace stack) {
        _openingServer = null;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  List<String> _enabledNames() => [
    for (final name in bridge.enabledServerNames)
      if (!_excludeServers.contains(name)) name,
  ];

  Future<List<Map<String, Object?>>> endpoints() async {
    if (_closed || _enabledNames().isEmpty) return const [];
    final server = await _openServer();
    if (server == null || _closed) return const [];
    final enabled = _enabledNames();
    if (enabled.isEmpty) return const [];
    for (final name in enabled) {
      _endpoints.putIfAbsent(
        name,
        () => server.serve(
          Uri.encodeComponent(name),
          (message) => bridge.handleMessage(name, message),
        ),
      );
    }
    return [
      for (final name in enabled)
        if (_endpoints[name] case final endpoint?)
          {
            'name': name,
            'type': 'http',
            'url': '${endpoint.url}',
            'headers': Map<String, String>.of(endpoint.headers),
          },
    ];
  }

  Future<void> close() => _closing ??= () async {
    _closed = true;
    final endpoints = List<McpEndpoint>.of(_endpoints.values);
    _endpoints.clear();
    final server = _server;
    _server = null;
    await Future.wait([
      for (final endpoint in endpoints)
        endpoint.close().catchError((Object _) {}),
      if (server != null) server.close().catchError((Object _) {}),
      bridge.close().catchError((Object _) {}),
    ]);
  }();
}

class _PendingUpload {
  _PendingUpload({
    required this.id,
    required this.kind,
    required this.pluginId,
    required this.version,
    required this.fileName,
    required this.destPath,
    required this.sha256,
    required this.sha512,
    required this.installDeps,
    required this.size,
    required this.partFile,
    required this.handle,
    required this.createdAt,
  });

  final String id;
  final String kind;
  final String? pluginId;
  final String? version;
  final String fileName;
  final String? destPath;
  final String? sha256;
  final String? sha512;
  final bool installDeps;
  final int size;
  final File partFile;
  final RandomAccessFile handle;
  final DateTime createdAt;
  int received = 0;
  bool busy = false;
  bool _closed = false;

  Future<void> closeHandle() async {
    if (_closed) return;
    _closed = true;
    try {
      await handle.close();
    } on FileSystemException {
      // Already closed.
    }
  }

  Future<void> dispose() async {
    await closeHandle();
    await ServerPlugins._deleteFileQuietly(partFile);
  }
}

class _LivePluginProcess {
  _LivePluginProcess({
    required this.process,
    required this.runtimeHash,
    required this.controller,
    required this.onExited,
  }) {
    process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    final outDone = process.stdout
        .listen((data) {
          if (!controller.isClosed) {
            controller.add({'type': 'stdout', 'data': encodeBytes(data)});
          }
        }, onError: (Object _) {})
        .asFuture<void>()
        .catchError((Object _) {});
    final errDone = process.stderr
        .listen((data) {
          if (!controller.isClosed) {
            controller.add({'type': 'stderr', 'data': encodeBytes(data)});
          }
        }, onError: (Object _) {})
        .asFuture<void>()
        .catchError((Object _) {});
    unawaited(() async {
      final code = await process.exitCode;
      await Future.wait([outDone, errDone])
          .timeout(const Duration(seconds: 2), onTimeout: () => const []);
      hasExited = true;
      onExited();
      if (!controller.isClosed) {
        controller.add({'type': 'exit', 'code': code});
        await controller.close();
      }
      if (!_exited.isCompleted) _exited.complete();
    }());
  }

  final Process process;
  final String runtimeHash;
  final StreamController<Object?> controller;
  final void Function() onExited;
  final Completer<void> _exited = Completer();
  bool hasExited = false;
  bool _stdinClosed = false;
  Future<void>? _stopping;

  void writeLine(String line) {
    if (hasExited || _stdinClosed) return;
    try {
      final payload = line.endsWith('\n') ? line : '$line\n';
      process.stdin.add(utf8.encode(payload));
    } on StateError {
      // Closed; exit follows.
    }
  }

  Future<void> stop({required Duration grace}) => _stopping ??= () async {
    if (_exited.isCompleted) return;
    _stdinClosed = true;
    unawaited(process.stdin.close().catchError((Object _) {}));
    killProcessTree(process.pid, ProcessSignal.sigterm);
    try {
      await _exited.future.timeout(grace);
    } on TimeoutException {
      killProcessTree(process.pid, ProcessSignal.sigkill);
      await _exited.future.timeout(grace, onTimeout: () {});
    }
    if (!controller.isClosed) {
      await controller.close().catchError((Object _) {});
    }
  }();
}

Future<({String? sha256, String? sha512})> _hashFileAside(
  String path, {
  required bool computeSha256,
  required bool computeSha512,
}) => Isolate.run(
  () => _hashFile(
    path,
    computeSha256: computeSha256,
    computeSha512: computeSha512,
  ),
);

Future<({String? sha256, String? sha512})> _hashFile(
  String path, {
  required bool computeSha256,
  required bool computeSha512,
}) async {
  final sink256 = computeSha256 ? _DigestSink() : null;
  final sink512 = computeSha512 ? _DigestSink() : null;
  final conv256 = sink256 == null
      ? null
      : crypto.sha256.startChunkedConversion(sink256);
  final conv512 = sink512 == null
      ? null
      : crypto.sha512.startChunkedConversion(sink512);
  await for (final chunk in File(path).openRead()) {
    conv256?.add(chunk);
    conv512?.add(chunk);
  }
  conv256?.close();
  conv512?.close();
  return (
    sha256: sink256?.value.toString().toLowerCase(),
    sha512: sink512?.value.toString().toLowerCase(),
  );
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}
