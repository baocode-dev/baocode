import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Default pinned Bun release version used when lazily downloading a local
/// single-file runtime.
const defaultBunVersion = '1.3.14';

/// Where [BunRuntime.resolve] obtained the Bun executable.
enum BunResolutionSource {
  /// Explicit `$BAOCODE_BUN` environment variable override.
  envOverride,

  /// Discovered on `PATH` (or custom [BunRuntime.whichResolver]).
  systemPath,

  /// Discovered in a well-known user installation location (e.g. `~/.bun/bin`).
  standardLocation,

  /// Previously downloaded and cached in [BunRuntime.cacheDir].
  cached,

  /// Downloaded on demand and verified via SHA-256.
  downloaded,
}

/// Result of resolving a usable Bun binary.
class BunResolution {
  const BunResolution({
    required this.executablePath,
    required this.source,
    this.version,
  });

  final String executablePath;
  final BunResolutionSource source;
  final String? version;

  @override
  String toString() =>
      'BunResolution(path: $executablePath, source: $source, version: $version)';
}

/// Describes a locked Bun release artifact for lazy download with mandatory
/// SHA-256 verification.
class BunDownloadSpec {
  const BunDownloadSpec({
    required this.url,
    required this.sha256Hex,
    this.archiveEntry,
  });

  /// Download URL for the binary or archive.
  final Uri url;

  /// Expected 64-character hex SHA-256 digest of the downloaded payload.
  final String sha256Hex;

  /// When non-null, the downloaded payload is treated as a `.zip` archive and
  /// this relative entry path (e.g. `bun-darwin-aarch64/bun`) is extracted as
  /// the executable. When null, the downloaded payload itself is installed
  /// directly as a single-file executable.
  final String? archiveEntry;
}

/// Raised when Bun cannot be located, downloaded, or executed.
class BunRuntimeException implements Exception {
  const BunRuntimeException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'BunRuntimeException: $message'
      : 'BunRuntimeException: $message ($cause)';
}

/// Raised when a downloaded Bun binary fails SHA-256 integrity verification.
class BunIntegrityException extends BunRuntimeException {
  const BunIntegrityException({
    required this.url,
    required this.expectedSha256,
    required this.actualSha256,
  }) : super(
         'SHA-256 verification failed for $url: '
         'expected $expectedSha256, got $actualSha256',
       );

  final Uri url;
  final String expectedSha256;
  final String actualSha256;
}

typedef BunWhichResolver = String? Function(String executable);
typedef BunDownloadSpecResolver =
    BunDownloadSpec? Function(String platformKey, String version);

/// Resolves a local Bun executable for the plugin host:
///
/// 1. `$BAOCODE_BUN` environment variable override.
/// 2. `PATH` lookup (via [whichResolver] or scanning `PATH`).
/// 3. Standard user install locations (`~/.bun/bin/bun`, `/opt/homebrew/bin/bun`,
///    `/usr/local/bin/bun`) when [searchStandardDirs] is enabled.
/// 4. Local cache (`<cacheDir>/bun-<version>/<platform>/bun[.exe]`).
/// 5. Lazy download of a pinned version with mandatory SHA-256 verification.
///
/// Crucially, constructing [BunRuntime] performs zero I/O and spawns no
/// processes; [resolve] is only called by [PluginHost] when at least one
/// plugin is enabled.
class BunRuntime {
  BunRuntime({
    this.cacheDir,
    this.version = defaultBunVersion,
    this.environment,
    this.whichResolver,
    this.downloadSpecResolver,
    this.httpClientFactory,
    this.allowDownload = true,
    this.searchStandardDirs = true,
    this.platformKey,
    this.downloadTimeout = const Duration(minutes: 2),
  });

  /// Environment variable name that overrides Bun resolution.
  static const envVarName = 'BAOCODE_BUN';

  final String? cacheDir;
  final String version;
  final Map<String, String>? environment;
  final BunWhichResolver? whichResolver;
  final BunDownloadSpecResolver? downloadSpecResolver;
  final HttpClient Function()? httpClientFactory;
  final bool allowDownload;
  final bool searchStandardDirs;
  final String? platformKey;
  final Duration downloadTimeout;

  BunResolution? _resolved;
  Future<BunResolution>? _inFlight;

  /// Whether [resolve] has already found a Bun binary.
  bool get hasResolved => _resolved != null;

  /// Cached resolution result, if [resolve] has completed.
  BunResolution? get currentResolution => _resolved;

  /// Clears any memoized resolution (e.g. after updating `$BAOCODE_BUN` or
  /// refreshing caches).
  void reset() {
    _resolved = null;
  }

  /// Resolves the Bun binary on demand. Concurrent callers share one flight.
  Future<BunResolution> resolve({bool? allowDownload}) {
    final existing = _resolved;
    if (existing != null && File(existing.executablePath).existsSync()) {
      return Future.value(existing);
    }
    return _inFlight ??= _resolveInternal(
      allowDownload: allowDownload ?? this.allowDownload,
    ).whenComplete(() => _inFlight = null);
  }

  /// Computes the cache path where a lazily downloaded Bun binary is stored.
  String cachedBinaryPath() {
    final root = cacheDir ?? defaultCacheDir(environment: _env);
    final plat = platformKey ?? currentPlatformKey();
    final exe = _executableName(plat);
    return p.join(root, 'bun-$version', plat, exe);
  }

  Map<String, String> get _env => environment ?? Platform.environment;

  Future<BunResolution> _resolveInternal({required bool allowDownload}) async {
    final env = _env;
    final plat = platformKey ?? currentPlatformKey();
    final exeName = _executableName(plat);

    // 1. $BAOCODE_BUN explicit override.
    final override = env[envVarName]?.trim();
    if (override != null && override.isNotEmpty) {
      final file = File(override);
      if (!file.existsSync()) {
        throw BunRuntimeException(
          '$envVarName points to a non-existent file: $override',
        );
      }
      final resolution = BunResolution(
        executablePath: p.normalize(file.absolute.path),
        source: BunResolutionSource.envOverride,
      );
      _resolved = resolution;
      return resolution;
    }

    // 2. PATH lookup.
    final fromPath = whichResolver != null
        ? whichResolver!(exeName)
        : _findInPath(exeName, env, isWindows: plat.startsWith('windows'));
    if (fromPath != null && File(fromPath).existsSync()) {
      final resolution = BunResolution(
        executablePath: p.normalize(File(fromPath).absolute.path),
        source: BunResolutionSource.systemPath,
      );
      _resolved = resolution;
      return resolution;
    }

    // 3. Well-known install locations (helpful for macOS/Linux GUI apps where
    // login-shell PATH omits ~/.bun/bin or /opt/homebrew/bin).
    if (searchStandardDirs) {
      for (final candidate in _standardLocations(env, plat)) {
        if (File(candidate).existsSync()) {
          final resolution = BunResolution(
            executablePath: p.normalize(File(candidate).absolute.path),
            source: BunResolutionSource.standardLocation,
          );
          _resolved = resolution;
          return resolution;
        }
      }
    }

    // 4. Previously cached binary.
    final cachedPath = cachedBinaryPath();
    if (File(cachedPath).existsSync()) {
      final resolution = BunResolution(
        executablePath: p.normalize(File(cachedPath).absolute.path),
        source: BunResolutionSource.cached,
        version: version,
      );
      _resolved = resolution;
      return resolution;
    }

    // 5. On-demand lazy download with SHA-256 verification.
    if (!allowDownload) {
      throw const BunRuntimeException(
        'Bun executable was not found on PATH or cache, and lazy download is disabled.',
      );
    }

    final spec = _resolveDownloadSpec(plat, version);
    if (spec == null) {
      throw BunRuntimeException(
        'No pinned Bun download artifact configured for platform "$plat" '
        'and version "$version". Install Bun locally or set $envVarName.',
      );
    }

    final downloadedPath = await _downloadAndVerify(spec, cachedPath, plat);
    final resolution = BunResolution(
      executablePath: p.normalize(File(downloadedPath).absolute.path),
      source: BunResolutionSource.downloaded,
      version: version,
    );
    _resolved = resolution;
    return resolution;
  }

  BunDownloadSpec? _resolveDownloadSpec(String plat, String ver) {
    if (downloadSpecResolver != null) {
      return downloadSpecResolver!(plat, ver);
    }
    return defaultDownloadSpecs[ver]?[plat];
  }

  Future<String> _downloadAndVerify(
    BunDownloadSpec spec,
    String targetPath,
    String plat,
  ) async {
    final expected = spec.sha256Hex.trim().toLowerCase();
    if (!_sha256Pattern.hasMatch(expected)) {
      throw BunRuntimeException(
        'Invalid SHA-256 checksum in BunDownloadSpec: "${spec.sha256Hex}"',
      );
    }

    final targetFile = File(targetPath);
    await targetFile.parent.create(recursive: true);

    final nonce =
        '${pid}_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(1 << 20)}';
    final tempFile = File(p.join(targetFile.parent.path, '.bun-$nonce.tmp'));
    final client = (httpClientFactory ?? HttpClient.new)();
    client.connectionTimeout = const Duration(seconds: 30);

    try {
      final request = await client.getUrl(spec.url).timeout(downloadTimeout);
      final response = await request.close().timeout(downloadTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw BunRuntimeException(
          'Failed to download Bun from ${spec.url}: HTTP ${response.statusCode}',
        );
      }

      final digestSink = _SingleDigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);
      final out = tempFile.openWrite();
      try {
        await for (final chunk in response.timeout(downloadTimeout)) {
          hashInput.add(chunk);
          out.add(chunk);
        }
        await out.flush();
      } finally {
        await out.close();
      }
      hashInput.close();

      final actual = digestSink.digest.toString().toLowerCase();
      if (actual != expected) {
        await _safeDelete(tempFile);
        throw BunIntegrityException(
          url: spec.url,
          expectedSha256: expected,
          actualSha256: actual,
        );
      }

      if (spec.archiveEntry == null) {
        await _installBinary(tempFile, targetFile, plat);
      } else {
        await _extractArchiveBinary(
          tempFile,
          spec.archiveEntry!,
          targetFile,
          plat,
        );
        await _safeDelete(tempFile);
      }

      return targetFile.path;
    } catch (_) {
      await _safeDelete(tempFile);
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _installBinary(
    File source,
    File target,
    String plat,
  ) async {
    if (target.existsSync()) {
      await target.delete();
    }
    await source.rename(target.path);
    if (!plat.startsWith('windows')) {
      final chmod = await Process.run('chmod', ['+x', target.path]);
      if (chmod.exitCode != 0) {
        throw BunRuntimeException(
          'Failed to mark downloaded Bun binary executable: ${chmod.stderr}',
        );
      }
    }
  }

  Future<void> _extractArchiveBinary(
    File archiveFile,
    String archiveEntry,
    File targetFile,
    String plat,
  ) async {
    final extractDir = await targetFile.parent.createTemp('.bun-extract-');
    try {
      final result = plat.startsWith('linux')
          ? await Process.run('unzip', [
              '-q',
              archiveFile.path,
              '-d',
              extractDir.path,
            ])
          : await Process.run('tar', [
              '-xf',
              archiveFile.path,
              '-C',
              extractDir.path,
            ]);
      if (result.exitCode != 0) {
        throw BunRuntimeException(
          'Failed to extract Bun archive ${archiveFile.path}: ${result.stderr}',
        );
      }
      final extracted = File(p.join(extractDir.path, archiveEntry));
      if (!extracted.existsSync()) {
        throw BunRuntimeException(
          'Expected entry "$archiveEntry" was not found inside Bun archive.',
        );
      }
      await _installBinary(extracted, targetFile, plat);
    } finally {
      if (extractDir.existsSync()) {
        await extractDir.delete(recursive: true);
      }
    }
  }

  /// Queries `bun --version` for diagnostics. Returns null on failure.
  Future<String?> probeVersion(
    String executablePath, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      final result = await Process.run(
        executablePath,
        const ['--version'],
      ).timeout(timeout);
      if (result.exitCode != 0) return null;
      final out = (result.stdout as String).trim();
      return out.isEmpty ? null : out;
    } on Object {
      return null;
    }
  }

  /// Computes lowercase hex SHA-256 of [file].
  static Future<String> sha256File(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  /// Returns the normalized platform key for the current machine, matching Bun
  /// release naming (`darwin-aarch64`, `darwin-x64`, `linux-aarch64`,
  /// `linux-x64`, `windows-x64`).
  static String currentPlatformKey() {
    final version = Platform.version.toLowerCase();
    final isArm64 = version.contains('arm64') || version.contains('aarch64');
    if (Platform.isMacOS) {
      return isArm64 ? 'darwin-aarch64' : 'darwin-x64';
    }
    if (Platform.isLinux) {
      return isArm64 ? 'linux-aarch64' : 'linux-x64';
    }
    if (Platform.isWindows) {
      return 'windows-x64';
    }
    return '${Platform.operatingSystem}-${isArm64 ? 'aarch64' : 'x64'}';
  }

  /// Default per-user cache directory for downloaded Bun runtimes.
  static String defaultCacheDir({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    if (Platform.isMacOS) {
      final home = env['HOME'] ?? '';
      return p.join(home, 'Library', 'Caches', 'baocode', 'runtime');
    }
    if (Platform.isWindows) {
      final localAppData = env['LOCALAPPDATA'] ?? env['USERPROFILE'] ?? '';
      return p.join(localAppData, 'baocode', 'cache', 'runtime');
    }
    final xdg = env['XDG_CACHE_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      return p.join(xdg, 'baocode', 'runtime');
    }
    final home = env['HOME'] ?? '';
    return p.join(home, '.cache', 'baocode', 'runtime');
  }

  static String _executableName(String plat) =>
      plat.startsWith('windows') ? 'bun.exe' : 'bun';

  static String? _findInPath(
    String exeName,
    Map<String, String> env, {
    required bool isWindows,
  }) {
    final rawPath = env['PATH'] ?? env['Path'] ?? '';
    if (rawPath.isEmpty) return null;
    final sep = isWindows ? ';' : ':';
    for (final rawDir in rawPath.split(sep)) {
      final dir = rawDir.trim();
      if (dir.isEmpty) continue;
      final candidate = p.join(dir, exeName);
      final file = File(candidate);
      if (file.existsSync()) {
        return file.path;
      }
    }
    return null;
  }

  static List<String> _standardLocations(
    Map<String, String> env,
    String plat,
  ) {
    final exeName = _executableName(plat);
    if (plat.startsWith('windows')) {
      final profile = env['USERPROFILE'] ?? '';
      return [
        if (profile.isNotEmpty) p.join(profile, '.bun', 'bin', exeName),
      ];
    }
    final home = env['HOME'] ?? '';
    return [
      if (home.isNotEmpty) p.join(home, '.bun', 'bin', exeName),
      p.join('/opt/homebrew/bin', exeName),
      p.join('/usr/local/bin', exeName),
    ];
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } on Object {
      // Best-effort cleanup.
    }
  }

  static final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

  /// Optional pinned release table (version -> platformKey -> download spec).
  /// Callers embedding a distribution mirror or pinned release checksums can
  /// supply [downloadSpecResolver] to provide locked URLs and SHA-256 hashes.
  static final Map<String, Map<String, BunDownloadSpec>> defaultDownloadSpecs =
      const {};
}

class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest => _digest!;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}

/// Decodes UTF-8 lines safely, tolerating partial trailing lines.
Stream<String> decodeUtf8Lines(Stream<List<int>> bytes) =>
    bytes.transform(const Utf8Decoder(allowMalformed: true)).transform(
      const LineSplitter(),
    );
