import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show Shell, ShellKind, isSafeId, randomId;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../platform/machine_platform.dart';
import '../protocol.dart';
import '../rpc/rpc_error.dart';

/// Pure-Dart manager for locating, downloading, verifying, and installing
/// BaoCode Bash (`bash-exe`) on a remote Windows host, plus shell lookup on
/// POSIX and Windows.
class ServerBashExe {
  ServerBashExe({
    required this.dataDir,
    this._arch,
    bool? windows,
    HttpClient Function()? httpClient,
    bool Function(String path)? exists,
    this.timeout = const Duration(seconds: 30),
    this.uploadTtl = defaultUploadTtl,
    this.maxCompressedBytes = defaultMaxCompressedBytes,
    this.maxUnpackedBytes = defaultMaxUnpackedBytes,
    this.allowInsecureHttp = false,
  }) : _windows = windows ?? Platform.isWindows,
       _httpClient = httpClient ?? HttpClient.new,
       _exists = exists ?? ((path) => File(path).existsSync());

  /// Maximum compressed `.exe.gz` size accepted (64 MiB; real builds ~13 MiB).
  static const defaultMaxCompressedBytes = 64 * 1024 * 1024;

  /// Maximum unpacked `bash.exe` size accepted (128 MiB; guards gzip bombs).
  static const defaultMaxUnpackedBytes = 128 * 1024 * 1024;

  /// Idle TTL after which an abandoned chunked `tool/installBash` upload is
  /// evicted and its staging file deleted.
  static const defaultUploadTtl = Duration(minutes: 5);

  static const _maxManifestBytes = 1024 * 1024;
  static const _maxPendingUploads = 8;
  static const _maxRedirects = 5;
  static const _redirectStatuses = {
    HttpStatus.movedPermanently,
    HttpStatus.found,
    HttpStatus.seeOther,
    HttpStatus.temporaryRedirect,
    HttpStatus.permanentRedirect,
  };

  static final _sha256Hex = RegExp(r'^[0-9a-fA-F]{64}$');

  /// Whether [version] is valid for installation under `<dataDir>/tools/bash-exe/`
  /// (aligned with [BaoBashRelease.isSafeVersion]).
  static bool isSafeInstallVersion(String version) =>
      BaoBashRelease.isSafeVersion(version);

  final String dataDir;
  final String? _arch;
  final bool _windows;
  final HttpClient Function() _httpClient;
  final bool Function(String path) _exists;
  final Duration timeout;
  final Duration uploadTtl;
  final int maxCompressedBytes;
  final int maxUnpackedBytes;

  /// Permits plain `http://` manifest/archive/redirect URLs. Only for local
  /// tests; production defaults to HTTPS-only.
  final bool allowInsecureHttp;

  String get installRoot => p.join(dataDir, 'tools', 'bash-exe');
  String get _uploadsRoot => p.join(installRoot, '.uploads');

  Shell? _cachedShell;
  Future<Map<String, Object?>>? _inFlightDownload;
  final Map<String, _PendingUpload> _uploads = {};
  bool _disposed = false;

  /// The cached shell resolved by [ensure] or [install], if any.
  Shell? get cachedShell => _cachedShell;

  /// Reads `installed.json` under [root] and returns the installed entry if its
  /// version is safe and its `bash.exe` exists within [root].
  BaoBashInstall? installedIn(String root) {
    try {
      final record = File(p.join(root, 'installed.json'));
      if (!record.existsSync()) return null;
      final decoded = jsonDecode(record.readAsStringSync());
      if (decoded case {'version': final String version}) {
        final dir = _safeVersionDir(root, version);
        if (dir == null) return null;
        final executable = p.join(dir, 'bash.exe');
        if (_exists(executable)) {
          return (version: version, executable: executable);
        }
      }
    } on Object {
      // Missing, unreadable, or malformed record.
    }
    return null;
  }

  /// Resolves the best already-available shell synchronously (without hitting
  /// the network). Used by `tool/bash`.
  Shell resolvedShell(Map<String, String> environment) {
    if (!_windows) {
      return Shell.find(environment, windows: false, exists: _exists);
    }
    final cached = _cachedShell;
    if (cached != null && _exists(cached.executable)) return cached;
    final local = _findLocal(environment);
    if (local != null) return local.shell;
    return _fallback(environment).shell;
  }

  /// Resolves a shell for `tool/ensureBash`. On Windows, downloads and installs
  /// `bash-exe` when missing and [allowDownload] is true (deduplicating
  /// concurrent downloads), returning `needsUpload: true` plus the fallback
  /// shell if download fails or is disabled.
  Future<Map<String, Object?>> ensure(
    Map<String, String> environment, {
    bool allowDownload = true,
    String? manifestUrl,
  }) async {
    if (!_windows) {
      final shell = Shell.find(environment, windows: false, exists: _exists);
      return {
        'kind': shell.kind.name,
        'executable': shell.executable,
        'source': 'system',
        'note': null,
        'version': null,
        'needsUpload': false,
        'arch': null,
        'error': null,
      };
    }

    final local = _findLocal(environment);
    if (local != null) {
      _cachedShell = local.shell;
      return local.json;
    }

    final arch = _resolveArch(environment);
    final fallback = _fallback(environment);
    if (arch == null || (arch != 'x64' && arch != 'arm64')) {
      _cachedShell = fallback.shell;
      return {
        ...fallback.json,
        'needsUpload': false,
        'arch': arch,
        'error': 'Unsupported Windows architecture: ${arch ?? 'unknown'}',
      };
    }

    if (!allowDownload) {
      _cachedShell = fallback.shell;
      return {
        ...fallback.json,
        'needsUpload': true,
        'arch': arch,
        'error': null,
      };
    }

    final existing = _inFlightDownload;
    if (existing != null) return existing;

    final future = _downloadAndInstall(
      arch: arch,
      manifestUrl: manifestUrl,
      fallback: fallback,
    );
    _inFlightDownload = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightDownload, future)) {
        _inFlightDownload = null;
      }
    }
  }

  Future<Map<String, Object?>> _downloadAndInstall({
    required String arch,
    required String? manifestUrl,
    required _ResolvedShell fallback,
  }) async {
    try {
      final uri = Uri.tryParse(manifestUrl ?? '${BaoBashRelease.latestUrl}');
      if (uri == null || !uri.hasScheme) {
        throw const FormatException('Invalid manifest URL');
      }
      _checkUrlScheme(uri, label: 'Manifest URL');
      final manifestBytes = await _httpGet(uri, maxBytes: _maxManifestBytes);
      final decoded = jsonDecode(utf8.decode(manifestBytes));
      final release = BaoBashRelease.parse(decoded, arch);
      if (release == null || !isSafeInstallVersion(release.version)) {
        throw StateError('No valid bash-exe release for $arch in manifest');
      }
      _checkUrlScheme(release.url, label: 'Release URL');
      if (release.size <= 0 || release.size > maxCompressedBytes) {
        throw StateError('Release archive size exceeds allowed limit');
      }
      if (!_sha256Hex.hasMatch(release.sha256)) {
        throw StateError('Release manifest contains invalid SHA-256');
      }
      final gzipped = await _httpGet(release.url, maxBytes: release.size);
      final exe = await _verifyAndUnpackAside(
        gzipped,
        expectedSha256: release.sha256,
        expectedSize: release.size,
        expectedUnpacked: release.unpacked,
      );
      final executable = await _atomicInstall(release.version, exe);
      if (!_disposed) _cachedShell = Shell(executable, baoBash: true);
      return _baoBashResult(executable: executable, version: release.version);
    } on Object catch (error) {
      if (!_disposed && (_cachedShell == null || !_cachedShell!.baoBash)) {
        _cachedShell = fallback.shell;
      }
      return {
        ...fallback.json,
        'needsUpload': true,
        'arch': arch,
        'error': sanitizeError(error),
      };
    }
  }

  /// Handles single-shot or chunked gzipped upload for `tool/installBash`.
  ///
  /// Verifies the SHA-256 of the compressed `.exe.gz` (matching `latest.json`'s
  /// `sha256`), validates `version` and path containment, unpacks via gzip in a
  /// worker isolate, writes atomically to
  /// `<dataDir>/tools/bash-exe/<version>/bash.exe`, and updates `installed.json`.
  Future<Map<String, Object?>> install(Map<String, Object?> args) async {
    if (_disposed) {
      throw const RemoteException(
        'Server is shutting down',
        code: RpcError.internalError,
      );
    }
    _evictExpiredUploads();

    final uploadIdRaw = args['uploadId'];
    if (uploadIdRaw == null) {
      final version = _requireVersion(args['version']);
      final sha256 = _requireSha256(args['sha256']);
      final unpackedSize = _optionalPositiveInt(args['unpackedSize']);
      final chunk = _decodeOptionalChunk(args['dataBase64']);
      if (chunk == null) {
        throw const RemoteException(
          'dataBase64 is required for single-shot installBash',
          code: RpcError.invalidParams,
        );
      }
      if (chunk.length > maxCompressedBytes) {
        throw const RemoteException(
          'Upload exceeds maximum compressed archive size',
          code: RpcError.invalidParams,
        );
      }
      final exe = await _verifyAndUnpackAside(
        chunk,
        expectedSha256: sha256,
        expectedUnpacked: unpackedSize,
      );
      final executable = await _atomicInstall(version, exe);
      if (!_disposed) _cachedShell = Shell(executable, baoBash: true);
      return _baoBashResult(executable: executable, version: version);
    }

    if (uploadIdRaw is! String || !isSafeId(uploadIdRaw)) {
      throw const RemoteException(
        'Invalid uploadId',
        code: RpcError.invalidParams,
      );
    }
    final uploadId = uploadIdRaw;
    if (args['abort'] == true) {
      final existing = _uploads[uploadId];
      if (existing != null) {
        await existing.run(() => _discardUpload(uploadId, existing));
      }
      return {'uploadId': uploadId, 'aborted': true};
    }

    // Reserve the slot synchronously before any `await` so concurrent chunks
    // for the same `uploadId` share one `_PendingUpload` and serialize cleanly.
    var pending = _uploads[uploadId];
    if (pending == null) {
      final chunkIndex = _optionalNonNegativeInt(args['chunkIndex']);
      if (_uploads.length >= _maxPendingUploads) {
        throw const RemoteException(
          'Too many concurrent bash-exe uploads',
          code: RpcError.invalidParams,
        );
      }
      if (chunkIndex != null && chunkIndex != 0) {
        throw const RemoteException(
          'Missing initial chunk for uploadId',
          code: RpcError.invalidParams,
        );
      }
      pending = _PendingUpload(
        id: uploadId,
        file: File(p.join(_uploadsRoot, '$uploadId.part')),
      );
      _uploads[uploadId] = pending;
      _touchUpload(pending);
    }

    final current = pending;
    return current.run(() => _processChunk(current, args));
  }

  Future<Map<String, Object?>> _processChunk(
    _PendingUpload pending,
    Map<String, Object?> args,
  ) async {
    if (_disposed || pending.discarded || _uploads[pending.id] != pending) {
      throw const RemoteException(
        'Upload is no longer active',
        code: RpcError.invalidParams,
      );
    }
    _touchUpload(pending);

    try {
      final chunkIndex = _optionalNonNegativeInt(args['chunkIndex']);
      final totalChunks = _optionalPositiveInt(args['totalChunks']);
      final finish = args['finish'] == true;
      final chunk = _decodeOptionalChunk(args['dataBase64']);

      if (args['version'] != null) {
        pending.version = _requireVersion(args['version']);
      }
      if (args['sha256'] != null) {
        pending.sha256 = _requireSha256(args['sha256']);
      }
      if (args['unpackedSize'] != null) {
        pending.unpackedSize = _optionalPositiveInt(args['unpackedSize']);
      }
      if (totalChunks != null) {
        pending.totalChunks = totalChunks;
      }

      if (chunk != null) {
        if (chunkIndex != null && chunkIndex != pending.nextChunkIndex) {
          throw const RemoteException(
            'Out-of-order upload chunk',
            code: RpcError.invalidParams,
          );
        }
        if (pending.receivedBytes + chunk.length > maxCompressedBytes) {
          throw const RemoteException(
            'Upload exceeds maximum compressed archive size',
            code: RpcError.invalidParams,
          );
        }
        if (!pending.initialized) {
          await pending.file.parent.create(recursive: true);
          await pending.file.writeAsBytes(chunk, flush: true);
          pending.initialized = true;
        } else {
          await pending.file.writeAsBytes(
            chunk,
            mode: FileMode.append,
            flush: true,
          );
        }
        pending.receivedBytes += chunk.length;
        pending.nextChunkIndex++;
        _touchUpload(pending);
      } else if (!finish) {
        throw const RemoteException(
          'dataBase64 is required unless finish is true',
          code: RpcError.invalidParams,
        );
      }

      final done =
          finish ||
          (pending.totalChunks != null &&
              pending.nextChunkIndex >= pending.totalChunks!);
      if (!done) {
        return {
          'uploadId': pending.id,
          'received': pending.receivedBytes,
          'chunkIndex': chunkIndex ?? (pending.nextChunkIndex - 1),
          'complete': false,
        };
      }

      final version = _requireVersion(pending.version);
      final sha256 = _requireSha256(pending.sha256);
      final unpackedSize = pending.unpackedSize;
      final gzipped = pending.initialized
          ? await pending.file.readAsBytes()
          : Uint8List(0);
      await _discardUpload(pending.id, pending);

      final exe = await _verifyAndUnpackAside(
        gzipped,
        expectedSha256: sha256,
        expectedUnpacked: unpackedSize,
      );
      final executable = await _atomicInstall(version, exe);
      if (!_disposed) _cachedShell = Shell(executable, baoBash: true);
      return {
        ..._baoBashResult(executable: executable, version: version),
        'complete': true,
      };
    } on Object {
      await _discardUpload(pending.id, pending);
      rethrow;
    }
  }

  static Uint8List? _decodeOptionalChunk(Object? raw) {
    if (raw == null) return null;
    if (raw is! String) {
      throw const RemoteException(
        'dataBase64 must be a string',
        code: RpcError.invalidParams,
      );
    }
    try {
      return base64Decode(raw);
    } on FormatException {
      throw const RemoteException(
        'Invalid base64 in dataBase64',
        code: RpcError.invalidParams,
      );
    }
  }

  void _touchUpload(_PendingUpload pending) {
    pending.lastActivity = DateTime.now();
    pending.expiry?.cancel();
    pending.expiry = Timer(uploadTtl, () {
      if (pending.discarded) return;
      if (identical(_uploads[pending.id], pending)) {
        _uploads.remove(pending.id);
      }
      pending.discarded = true;
      unawaited(pending.run(() => _discardUpload(pending.id, pending)));
    });
  }

  void _evictExpiredUploads() {
    final now = DateTime.now();
    for (final pending in [..._uploads.values]) {
      if (now.difference(pending.lastActivity) >= uploadTtl) {
        _uploads.remove(pending.id);
        pending.discarded = true;
        pending.expiry?.cancel();
        pending.expiry = null;
        unawaited(pending.run(() => _discardUpload(pending.id, pending)));
      }
    }
  }

  /// Removes any in-progress upload staging files and cancels expiry timers.
  Future<void> dispose() async {
    _disposed = true;
    final entries = [..._uploads.values];
    _uploads.clear();
    for (final pending in entries) {
      pending.discarded = true;
      pending.expiry?.cancel();
      pending.expiry = null;
    }
    await Future.wait([
      for (final pending in entries)
        pending.run(() => _discardUpload(pending.id, pending)),
    ]);
  }

  Future<void> _discardUpload(String uploadId, _PendingUpload pending) async {
    if (identical(_uploads[uploadId], pending)) {
      _uploads.remove(uploadId);
    }
    pending.discarded = true;
    pending.expiry?.cancel();
    pending.expiry = null;
    try {
      if (await pending.file.exists()) await pending.file.delete();
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  _ResolvedShell? _findLocal(Map<String, String> environment) {
    final baoEnv = _env(environment, Shell.baoBashVariable);
    final chosenEnv = _env(environment, Shell.chosenVariable);
    if (chosenEnv != null && chosenEnv.isNotEmpty && _exists(chosenEnv)) {
      final kind = ShellKind.of(chosenEnv);
      final isBao = baoEnv != null && chosenEnv == baoEnv;
      return _ResolvedShell(
        shell: Shell(chosenEnv, kind: kind, baoBash: isBao),
        json: {
          'kind': isBao ? 'bash' : kind.name,
          'executable': chosenEnv,
          'source': isBao ? 'bao-bash' : 'env',
          'note': isBao
              ? Shell.baoBashNote
              : kind == ShellKind.powershell
              ? Shell.powershellNote
              : null,
          'version': null,
          'needsUpload': false,
          'arch': null,
          'error': null,
        },
      );
    }
    if (baoEnv != null && baoEnv.isNotEmpty && _exists(baoEnv)) {
      return _ResolvedShell(
        shell: Shell(baoEnv, baoBash: true),
        json: _baoBashResult(executable: baoEnv, version: null),
      );
    }
    final roots = <String>[installRoot];
    final appData = _env(environment, 'APPDATA');
    if (appData != null && appData.isNotEmpty) {
      roots.add(p.join(appData, 'BaoCode', 'tools', 'bash-exe'));
      final lower = p.join(appData, 'baocode', 'tools', 'bash-exe');
      if (!roots.contains(lower)) roots.add(lower);
    }
    for (final root in roots) {
      if (installedIn(root) case final install?) {
        return _ResolvedShell(
          shell: Shell(install.executable, baoBash: true),
          json: _baoBashResult(
            executable: install.executable,
            version: install.version,
          ),
        );
      }
    }
    return null;
  }

  _ResolvedShell _fallback(Map<String, String> environment) {
    final gitEnv = _env(environment, 'CLAUDE_CODE_GIT_BASH_PATH');
    if (gitEnv != null && gitEnv.isNotEmpty && _exists(gitEnv)) {
      return _ResolvedShell(
        shell: Shell(gitEnv),
        json: {
          'kind': 'bash',
          'executable': gitEnv,
          'source': 'git-bash',
          'note': null,
          'version': null,
        },
      );
    }
    final git = Shell.gitBash(environment, exists: _exists);
    if (git != null) {
      return _ResolvedShell(
        shell: Shell(git),
        json: {
          'kind': 'bash',
          'executable': git,
          'source': 'git-bash',
          'note': null,
          'version': null,
        },
      );
    }
    final powershell = _findPowerShell(environment);
    if (powershell != null) {
      return _ResolvedShell(
        shell: Shell(powershell, kind: ShellKind.powershell),
        json: {
          'kind': 'powershell',
          'executable': powershell,
          'source': 'powershell',
          'note': Shell.powershellNote,
          'version': null,
        },
      );
    }
    final systemRoot = _env(environment, 'SYSTEMROOT') ?? r'C:\Windows';
    final comspec = _env(environment, 'COMSPEC');
    final cmd = comspec != null && comspec.isNotEmpty
        ? comspec
        : p.windows.join(systemRoot, 'System32', 'cmd.exe');
    return _ResolvedShell(
      shell: Shell(cmd, kind: ShellKind.cmd),
      json: {
        'kind': 'cmd',
        'executable': cmd,
        'source': 'cmd',
        'note': null,
        'version': null,
      },
    );
  }

  String? _findPowerShell(Map<String, String> environment) {
    final pathEnv = _env(environment, 'PATH') ?? '';
    for (final dir in pathEnv.split(';')) {
      if (dir.isEmpty) continue;
      final pwsh = _joinWindowsOrNative(dir, 'pwsh.exe');
      if (_exists(pwsh)) return pwsh;
    }
    final systemRoot = _env(environment, 'SYSTEMROOT') ?? r'C:\Windows';
    final winPs = p.windows.join(
      systemRoot,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    if (_exists(winPs)) return winPs;
    return null;
  }

  static String _joinWindowsOrNative(String dir, String name) =>
      dir.contains(r'\') || RegExp(r'^[A-Za-z]:').hasMatch(dir)
      ? p.windows.join(dir, name)
      : p.join(dir, name);

  String? _resolveArch(Map<String, String> environment) {
    if (_arch case final arch?) return arch.toLowerCase();
    final names = [
      _env(environment, 'PROCESSOR_ARCHITEW6432'),
      _env(environment, 'PROCESSOR_ARCHITECTURE'),
    ].whereType<String>().map((name) => name.toUpperCase());
    if (names.contains('ARM64')) return 'arm64';
    if (names.contains('AMD64')) return 'x64';
    final detected = machinePlatform().arch;
    return detected == 'x64' || detected == 'arm64' ? detected : null;
  }

  static String? _env(Map<String, String> environment, String name) {
    if (environment[name] case final exact?) return exact;
    final upper = name.toUpperCase();
    for (final MapEntry(:key, :value) in environment.entries) {
      if (key.toUpperCase() == upper) return value;
    }
    return null;
  }

  static Map<String, Object?> _baoBashResult({
    required String executable,
    required String? version,
  }) => {
    'kind': 'bash',
    'executable': executable,
    'source': 'bao-bash',
    'note': Shell.baoBashNote,
    'version': version,
    'needsUpload': false,
    'arch': null,
    'error': null,
  };

  static String _requireVersion(Object? value) {
    if (value is! String || !isSafeInstallVersion(value)) {
      throw const RemoteException(
        r'Invalid version: must match ^[A-Za-z0-9._-]+$ without path traversal',
        code: RpcError.invalidParams,
      );
    }
    return value;
  }

  static String _requireSha256(Object? value) {
    if (value is! String || !_sha256Hex.hasMatch(value)) {
      throw const RemoteException(
        'Invalid sha256: expected 64 hex characters',
        code: RpcError.invalidParams,
      );
    }
    return value.toLowerCase();
  }

  static int? _optionalNonNegativeInt(Object? value) {
    if (value == null) return null;
    if (value is int && value >= 0) return value;
    throw const RemoteException(
      'Expected a non-negative integer',
      code: RpcError.invalidParams,
    );
  }

  static int? _optionalPositiveInt(Object? value) {
    if (value == null) return null;
    if (value is int && value > 0) return value;
    throw const RemoteException(
      'Expected a positive integer',
      code: RpcError.invalidParams,
    );
  }

  static String? _safeVersionDir(String root, String version) {
    if (!isSafeInstallVersion(version)) return null;
    final normalizedRoot = p.normalize(p.absolute(root));
    final candidate = p.normalize(p.join(normalizedRoot, version));
    if (!p.isWithin(normalizedRoot, candidate)) return null;
    return candidate;
  }

  void _checkUrlScheme(Uri uri, {required String label}) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') return;
    if (allowInsecureHttp && scheme == 'http') return;
    throw FormatException('$label must use https');
  }

  Future<Uint8List> _httpGet(Uri uri, {required int maxBytes}) async {
    final client = _httpClient()..connectionTimeout = timeout;
    try {
      var current = uri;
      for (var redirects = 0; ; redirects++) {
        _checkUrlScheme(current, label: redirects == 0 ? 'URL' : 'Redirect URL');
        final request = await client.getUrl(current).timeout(timeout);
        request.followRedirects = false;
        final response = await request.close().timeout(timeout);
        if (_redirectStatuses.contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().catchError((Object _) {});
          if (location == null || location.isEmpty) {
            throw HttpException('Redirect without Location header', uri: current);
          }
          if (redirects >= _maxRedirects) {
            throw HttpException('Too many redirects', uri: current);
          }
          current = current.resolve(location);
          continue;
        }
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>().catchError((Object _) {});
          throw HttpException('HTTP ${response.statusCode}', uri: current);
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(timeout)) {
          if (builder.length + chunk.length > maxBytes) {
            throw StateError(
              'Response exceeds maximum allowed size ($maxBytes)',
            );
          }
          builder.add(chunk);
        }
        return builder.takeBytes();
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> _verifyAndUnpackAside(
    Uint8List gzipped, {
    required String expectedSha256,
    int? expectedSize,
    int? expectedUnpacked,
  }) {
    final limit = maxUnpackedBytes;
    return Isolate.run(
      () => verifyAndUnpackBashGz(
        gzipped,
        expectedSha256: expectedSha256,
        expectedSize: expectedSize,
        expectedUnpacked: expectedUnpacked,
        maxUnpackedBytes: limit,
      ),
    );
  }

  Future<String> _atomicInstall(String version, Uint8List exe) async {
    final dir = _safeVersionDir(installRoot, version);
    if (dir == null) {
      throw const RemoteException(
        'Version escapes bash-exe install root',
        code: RpcError.invalidParams,
      );
    }
    final exePath = p.join(dir, 'bash.exe');
    final file = File(exePath);
    await file.parent.create(recursive: true);
    final part = File('$exePath.$pid.${randomId(6)}.part');
    try {
      await part.writeAsBytes(exe, flush: true);
      if (Platform.isWindows && await file.exists()) await file.delete();
      await part.rename(exePath);
    } on Object {
      try {
        if (await part.exists()) await part.delete();
      } on FileSystemException {
        // Best-effort cleanup.
      }
      rethrow;
    }
    final record = File(p.join(installRoot, 'installed.json'));
    final recordPart = File('${record.path}.$pid.${randomId(6)}.part');
    try {
      await recordPart.writeAsString(
        jsonEncode({'version': version}),
        flush: true,
      );
      if (Platform.isWindows && await record.exists()) await record.delete();
      await recordPart.rename(record.path);
    } on Object {
      try {
        if (await recordPart.exists()) await recordPart.delete();
      } on FileSystemException {
        // Best-effort cleanup.
      }
      rethrow;
    }
    await _prune(keep: version);
    return exePath;
  }

  Future<void> _prune({required String keep}) async {
    final root = Directory(installRoot);
    if (!await root.exists()) return;
    await for (final entry in root.list()) {
      final name = p.basename(entry.path);
      if (entry is! Directory || name == keep || name == '.uploads') continue;
      try {
        await entry.delete(recursive: true);
      } on FileSystemException {
        // A running bash.exe may still be held open; clean up next time.
      }
    }
  }

  /// Strips query parameters, userinfo credentials, and stack traces from an
  /// error message returned to the client.
  static String sanitizeError(Object error) {
    final raw = switch (error) {
      HttpException(:final message) => message,
      SocketException(:final message) => 'Network error: $message',
      TimeoutException() => 'Download timed out',
      FormatException(:final message) => message,
      StateError(:final message) => message,
      RemoteException(:final message) => message,
      _ => error.runtimeType.toString(),
    };
    var clean = raw.split('\n').first.trim();
    clean = clean.replaceAllMapped(
      RegExp(r'(https?://)([^@\s/]+)@', caseSensitive: false),
      (m) => m[1]!,
    );
    clean = clean.replaceAllMapped(
      RegExp(r'(https?://[^\s?#)]+)\?[^\s)]*', caseSensitive: false),
      (m) => m[1]!,
    );
    if (clean.length > 240) clean = '${clean.substring(0, 240)}…';
    return clean.isEmpty ? 'Download failed' : clean;
  }
}

/// Verifies the size and SHA-256 of a compressed `bash.exe.gz` archive and
/// inflates it up to [maxUnpackedBytes]. Throws [StateError] on mismatch or
/// corruption.
Uint8List verifyAndUnpackBashGz(
  Uint8List gzipped, {
  required String expectedSha256,
  int? expectedSize,
  int? expectedUnpacked,
  int maxUnpackedBytes = ServerBashExe.defaultMaxUnpackedBytes,
}) {
  if (expectedSize != null && gzipped.length != expectedSize) {
    throw StateError('Downloaded bash-exe size mismatch');
  }
  final actualSha = '${crypto.sha256.convert(gzipped)}';
  if (actualSha != expectedSha256.toLowerCase()) {
    throw StateError('SHA-256 checksum mismatch for bash-exe archive');
  }
  final sink = _CappedBytesSink(maxUnpackedBytes);
  final decoder = gzip.decoder.startChunkedConversion(sink);
  try {
    for (var i = 0; i < gzipped.length; i += 65536) {
      final end = (i + 65536).clamp(0, gzipped.length);
      decoder.add(gzipped.sublist(i, end));
    }
    decoder.close();
  } on FormatException {
    throw StateError('Downloaded bash-exe archive is not valid gzip');
  }
  final exe = sink.takeBytes();
  if (expectedUnpacked != null && exe.length != expectedUnpacked) {
    throw StateError('Unpacked bash-exe size mismatch');
  }
  return exe;
}

class _CappedBytesSink implements Sink<List<int>> {
  _CappedBytesSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_builder.length + data.length > maxBytes) {
      throw StateError('Unpacked bash-exe exceeds maximum allowed size');
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

class _ResolvedShell {
  const _ResolvedShell({required this.shell, required this.json});

  final Shell shell;
  final Map<String, Object?> json;
}

class _PendingUpload {
  _PendingUpload({required this.id, required this.file})
    : lastActivity = DateTime.now();

  final String id;
  final File file;
  DateTime lastActivity;
  Timer? expiry;
  bool initialized = false;
  bool discarded = false;
  String? version;
  String? sha256;
  int? unpackedSize;
  int? totalChunks;
  int nextChunkIndex = 0;
  int receivedBytes = 0;
  Future<void> _queue = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }
}
