import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart'
    show ClaudeEnvironment, runCommandOnProcessIsolate;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import 'host_server_platform.dart'
    if (dart.library.ffi) 'host_server_platform_ffi.dart';

/// The server builds in [directory] (tool/build_remote_server.dart writes
/// them): `baocode-server-<platform>` (`linux-x64`, `darwin-arm64`, …), and
/// `VERSION`, which names them.
class DirectoryServerBinaries implements RemoteServerBinaries {
  DirectoryServerBinaries(this.directory, this.version);

  /// Those in [directory], if it has a `VERSION` and a build.
  static DirectoryServerBinaries? at(String directory) {
    final version = readVersion(directory);
    if (version == null) return null;
    final built = platforms.any(
      (platform) => File(p.join(directory, fileName(platform))).existsSync(),
    );
    return built ? DirectoryServerBinaries(directory, version) : null;
  }

  /// [directory]'s `VERSION`; null when it has none, or not one that can
  /// name a folder.
  static String? readVersion(String directory) {
    final file = File(p.join(directory, 'VERSION'));
    if (!file.existsSync()) return null;
    final version = file.readAsStringSync().trim();
    if (!_isSafeBundleVersion(version)) {
      return null;
    }
    return version;
  }

  final String directory;

  @override
  final String version;

  static String fileName(String platform) => 'baocode-server-$platform';

  /// Those there are builds for.
  static const platforms = [
    'linux-x64',
    'linux-arm64',
    'linux-riscv64',
    'darwin-x64',
    'darwin-arm64',
    'windows-x64',
    'windows-arm64',
  ];

  @override
  Future<List<int>?> read(String platform) async {
    final file = File(p.join(directory, fileName(platform)));
    return await file.exists() ? file.readAsBytes() : null;
  }
}

/// One build `servers.json` names: where it is downloaded from, gzipped,
/// and the size and SHA-256 (lowercase hex) of what is downloaded.
class ServerDownload extends RemoteServerDownload {
  const ServerDownload({
    required super.url,
    required super.size,
    required super.sha256,
  });

  /// Whether [bytes] are this download.
  bool matches(List<int> bytes) =>
      bytes.length == size && '${crypto.sha256.convert(bytes)}' == sha256;

  /// Whether [bytes] are this download, verifying SHA-256 on a background
  /// isolate so multi-MB binaries do not block the UI thread.
  Future<bool> matchesAsync(List<int> bytes) async {
    if (bytes.length != size) return false;
    return await _sha256HexAside(bytes) == sha256;
  }
}

/// The server builds the app downloads as hosts need them, instead of
/// carrying them: those `servers.json` beside `VERSION` names
/// (tool/build_remote_server.dart writes it; the installers carry the two
/// alone). Each is checked against the size and SHA-256 there, so it can
/// only be the build this app was made with, and kept in
/// `<cacheDir>/<version>/` for the next host; it is sent to the host as the
/// carried builds were (see [SshLauncher]).
class DownloadedServerBinaries
    implements
        GzippedRemoteServerBinaries,
        DownloadableRemoteServerBinaries,
        CachedRemoteServerBinaries {
  DownloadedServerBinaries(
    this.version,
    this.downloads, {
    required this.cacheDir,
    HttpClient Function()? client,
    this.timeout = const Duration(seconds: 30),
    this.offlineOnly = false,
  }) : _client = client ?? HttpClient.new;

  /// What [directory]'s `servers.json` names; null when it has none, or
  /// one not for its `VERSION`.
  static DownloadedServerBinaries? at(
    String directory, {
    required String cacheDir,
    HttpClient Function()? client,
    bool offlineOnly = false,
  }) {
    final version = DirectoryServerBinaries.readVersion(directory);
    final file = File(p.join(directory, fileName));
    if (version == null || !file.existsSync()) return null;
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      if (json['version'] != version) return null;
      final files = json['files'] as Map<String, Object?>;
      return DownloadedServerBinaries(
        version,
        {
          for (final MapEntry(:key, :value) in files.entries)
            if (value case {
              'url': final String url,
              'size': final int size,
              'sha256': final String sha256,
            })
              // An architecture alone: Linux, as the first builds were.
              key.contains('-') ? key : 'linux-$key': ServerDownload(
                url: Uri.parse(url),
                size: size,
                sha256: sha256.toLowerCase(),
              ),
        },
        cacheDir: cacheDir,
        client: client,
        offlineOnly: offlineOnly,
      );
    } on Object {
      // Not one tool/build_remote_server.dart wrote.
      return null;
    }
  }

  static const fileName = 'servers.json';

  @override
  final String version;

  /// By platform (`linux-x64`, `darwin-arm64`, …).
  final Map<String, ServerDownload> downloads;

  /// Where the downloads are kept, a folder per [version].
  final String cacheDir;

  /// For connecting, and for a response that stops sending.
  final Duration timeout;

  /// When true, cache misses fail immediately without performing HTTP requests.
  final bool offlineOnly;

  final HttpClient Function() _client;

  /// Those being fetched, so that two hosts connecting at once download
  /// one build once.
  final Map<String, Future<List<int>>> _fetching = {};

  /// Path where [platform]'s gzipped build is cached locally.
  String cachePathFor(String platform) =>
      p.join(cacheDir, version, 'baocode-server-$platform.gz');

  /// Synchronous check whether a cache file exists for [platform].
  bool isCached(String platform) => File(cachePathFor(platform)).existsSync();

  @override
  Future<bool> hasCached(String platform) async {
    final download = downloads[platform];
    if (download == null) return false;
    final file = File(cachePathFor(platform));
    if (!await file.exists()) return false;
    final kept = await file.readAsBytes();
    return download.matchesAsync(kept);
  }

  /// Pre-fetches and verifies each requested platform archive into [cacheDir]
  /// (for preparing an app before moving to an air-gapped network). Returns a
  /// map of platform -> true when cached successfully, false when unavailable.
  Future<Map<String, bool>> precachePlatforms(
    Iterable<String> platforms, {
    void Function(String platform, int done, int total)? onProgress,
  }) async {
    final list = platforms.toList();
    final results = <String, bool>{};
    for (var i = 0; i < list.length; i++) {
      final platform = list[i];
      if (!downloads.containsKey(platform)) {
        results[platform] = false;
      } else {
        await readGzipped(platform);
        results[platform] = true;
      }
      onProgress?.call(platform, i + 1, list.length);
    }
    return results;
  }

  @override
  RemoteServerDownload? downloadFor(String platform) => downloads[platform];

  @override
  Future<List<int>?> readGzipped(String platform) async {
    final download = downloads[platform];
    if (download == null) return null;
    final fetching = _fetching[platform] ??= _fetch(platform, download)
        .whenComplete(() {
          // Not returned: whenComplete would wait for it, itself.
          _fetching.remove(platform);
        });
    return fetching;
  }

  @override
  Future<List<int>?> read(String platform) async {
    final gzipped = await readGzipped(platform);
    if (gzipped == null) return null;
    return _gunzipAside(gzipped);
  }

  Future<List<int>> _fetch(String platform, ServerDownload download) async {
    final file = File(cachePathFor(platform));
    final name = SshLauncher.describe(platform);
    if (await file.exists()) {
      final kept = await file.readAsBytes();
      if (await download.matchesAsync(kept)) return kept;
    }
    if (offlineOnly) {
      throw SshConnectException(
        SshFailure.server,
        'The BaoCode server for $name is not in the local cache (offline mode)',
        detail: file.path,
      );
    }
    final List<int> bytes;
    try {
      bytes = await _download(download);
    } on Object catch (error) {
      throw SshConnectException(
        SshFailure.server,
        'The BaoCode server for $name could not be downloaded',
        detail: '${download.url}: $error',
      );
    }
    if (!await download.matchesAsync(bytes)) {
      throw SshConnectException(
        SshFailure.server,
        'The BaoCode server downloaded for $name is not the one this '
        'app was built with',
        detail: '${download.url}',
      );
    }
    try {
      await file.parent.create(recursive: true);
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      await _removeOtherVersions();
    } on FileSystemException {
      // Not kept: downloaded again for the next host.
    }
    return bytes;
  }

  Future<List<int>> _download(ServerDownload download) async {
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(download.url).timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}', uri: download.url);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > download.size) {
          throw HttpException('more than ${download.size} bytes');
        }
      }
      return bytes.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  /// The builds of other versions kept before: only this app's is wanted.
  Future<void> _removeOtherVersions() async {
    await for (final entry in Directory(cacheDir).list(followLinks: false)) {
      if (entry is Directory && p.basename(entry.path) != version) {
        try {
          await entry.delete(recursive: true);
        } on FileSystemException {
          // Next time.
        }
      }
    }
  }
}

/// The server builds the app carries, or downloads (see
/// [DownloadedServerBinaries], keeping them in [cacheDir], the data
/// folder's cache by default): in the bundle's resources on macOS
/// (`Contents/Resources/remote`), beside the executable elsewhere
/// (`remote/`); `BAOCODE_REMOTE_SERVER_DIR`, else `build/remote` of the
/// checkout (the working folder's, or one the executable is built under),
/// in development. Null when there are none.
RemoteServerBinaries? bundledServerBinaries({
  Map<String, String>? environment,
  String? executable,
  String? current,
  String? cacheDir,
}) {
  environment ??= Platform.environment;
  executable ??= Platform.resolvedExecutable;
  current ??= Directory.current.path;
  final exeDir = p.dirname(executable);
  final directories = [
    ?environment['BAOCODE_REMOTE_SERVER_DIR'],
    if (Platform.isMacOS) p.join(p.dirname(exeDir), 'Resources', 'remote'),
    p.join(exeDir, 'remote'),
    p.join(exeDir, 'data', 'remote'),
    p.join(current, 'build', 'remote'),
    // A debug build's executable is under the checkout's build/.
    for (var dir = exeDir, i = 0; i < 10; dir = p.dirname(dir), i++)
      if (p.basename(dir) == 'build') p.join(dir, 'remote'),
  ];
  for (final (i, directory) in directories.indexed) {
    if (DirectoryServerBinaries.at(directory) case final found?) return found;
    if (DownloadedServerBinaries.at(
          directory,
          cacheDir:
              cacheDir ??
              p.join(DataDirectory.current.cacheDir, 'remote-server'),
        )
        case final found?) {
      // The same builds at hand (an installer's app run from the checkout
      // it was built in, its builds not yet released): not downloaded.
      for (final other in directories.skip(i + 1)) {
        if (DirectoryServerBinaries.at(other) case final carried?
            when carried.version == found.version) {
          return carried;
        }
      }
      return found;
    }
  }
  return null;
}

/// The server built from the checkout's sources as a host needs it: for a
/// development run of the app, which carries no build. Named by its
/// sources, so that a host is given it anew once they change.
class SourceServerBinaries implements RemoteServerBinaries {
  SourceServerBinaries._(
    this.root,
    this.version,
    this._dart,
    this._environment,
  );

  /// The checkout the app runs from: the working folder's, or one the
  /// executable is built under; null for none (an installed app).
  static Future<SourceServerBinaries?> find({
    String? current,
    String? executable,
    Map<String, String>? environment,
  }) async {
    current ??= Directory.current.path;
    executable ??= Platform.resolvedExecutable;
    String? root;
    for (final start in [current, p.dirname(executable)]) {
      for (var dir = start, i = 0; i < 12; dir = p.dirname(dir), i++) {
        if (File(p.join(dir, _source)).existsSync()) {
          root = dir;
          break;
        }
        if (p.dirname(dir) == dir) break;
      }
      if (root != null) break;
    }
    if (root == null) return null;
    // The login shell's, as the user's terminal has it: an app started
    // from the Dock has little of a PATH.
    environment ??= await ClaudeEnvironment.of();
    final dart = _findDart(environment);
    if (dart == null) return null;
    final hash = await _hashSourcesAside(root);
    return SourceServerBinaries._(root, 'dev-$hash', dart, environment);
  }

  static const _source = 'packages/bao_remote/bin/baocode_server.dart';

  /// The packages the server is built from.
  static const _serverPackages = ['bao_remote', 'bao_agent'];

  final String root;
  final String _dart;
  final Map<String, String> _environment;

  @override
  final String version;

  final Map<String, Future<List<int>?>> _built = {};

  @override
  Future<List<int>?> read(String platform) =>
      _built[platform] ??= _build(platform);

  /// Linux builds are cross-compiled; a macOS one only on a Mac of its
  /// architecture, a Windows one only on Windows of its, as `dart compile
  /// exe` builds for them.
  Future<List<int>?> _build(String platform) async {
    final [os, arch] = platform.split('-');
    final name = SshLauncher.describe(platform);
    final host = hostServerPlatform();
    if (os != 'linux' && platform != host) {
      throw SshConnectException(
        SshFailure.server,
        'The BaoCode server for $name can only be built on '
        '${os == 'darwin' ? 'a Mac' : 'Windows'} of that architecture: run '
        'tool/build_remote_server.dart there (--only $platform), and give '
        'its build to this one with --from',
      );
    }
    final out = File(
      p.join(root, 'build', 'remote', 'dev', '$version-$platform'),
    );
    if (!await out.exists()) {
      await out.parent.create(recursive: true);
      final result = await runCommandOnProcessIsolate(
        _dart,
        [
          'compile',
          'exe',
          '--target-os',
          os == 'darwin' ? 'macos' : os,
          '--target-arch',
          arch,
          '-Dbaocode.version=$version',
          '-o',
          out.path,
          _source,
        ],
        workingDirectory: root,
        environment: _environment,
      );
      if (result.exitCode != 0) {
        _built.remove(platform);
        throw SshConnectException(
          SshFailure.server,
          'The BaoCode server could not be built for $name',
          detail: '${result.stdout}\n${result.stderr}'.trim(),
        );
      }
    }
    return out.readAsBytes();
  }

  /// `dart`: Flutter's, else the PATH's.
  static String? _findDart(Map<String, String> environment) {
    final separator = Platform.isWindows ? ';' : ':';
    final name = Platform.isWindows ? 'dart.exe' : 'dart';
    for (final candidate in [
      if (environment['FLUTTER_ROOT'] case final flutter?)
        p.join(flutter, 'bin', name),
      for (final dir in (environment['PATH'] ?? '').split(separator))
        if (dir.isNotEmpty) p.join(dir, name),
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// The server's sources, hashed: its package's Dart and pubspec, and
  /// those of the core it carries (package:bao_agent).
  static String _hashSources(String root) {
    final packages = Directory(p.join(root, 'packages'));
    final files = [
      for (final name in _serverPackages)
        if (Directory(p.join(packages.path, name)) case final dir
            when dir.existsSync())
          for (final entry in dir.listSync(recursive: true))
            if (entry is File &&
                (entry.path.endsWith('.dart') ||
                    p.basename(entry.path) == 'pubspec.yaml') &&
                !p
                    .split(p.relative(entry.path, from: packages.path))
                    .any((part) => part == '.dart_tool' || part == 'test'))
              entry,
    ]..sort((a, b) => a.path.compareTo(b.path));
    final bytes = BytesBuilder(copy: false);
    for (final file in files) {
      bytes
        ..add(utf8.encode(p.relative(file.path, from: packages.path)))
        ..add(file.readAsBytesSync());
    }
    return '${crypto.sha256.convert(bytes.takeBytes())}'.substring(0, 12);
  }
}

Future<String> _sha256HexAside(List<int> bytes) =>
    Isolate.run(() => _sha256Hex(bytes));

String _sha256Hex(List<int> bytes) => '${crypto.sha256.convert(bytes)}';

Future<List<int>> _gunzipAside(List<int> bytes) =>
    Isolate.run(() => _gunzip(bytes));

List<int> _gunzip(List<int> bytes) => gzip.decode(bytes);

Future<String> _hashSourcesAside(String root) =>
    Isolate.run(() => SourceServerBinaries._hashSources(root));

/// Result of importing an offline `baocode-remote-bundle-<VERSION>.tar` archive
/// into the local remote-server cache (#1732).
class RemoteServerBundleImportResult {
  const RemoteServerBundleImportResult({
    required this.version,
    required this.cacheDirectory,
    required this.importedPlatforms,
  });

  final String version;
  final String cacheDirectory;
  final List<String> importedPlatforms;
}

/// Exception thrown when an offline server bundle is malformed, tampered with,
/// or incompatible with the requested version.
class RemoteBundleException implements Exception {
  const RemoteBundleException(this.message);

  final String message;

  @override
  String toString() => 'RemoteBundleException: $message';
}

final _strictVersionPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$');
final _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
final _octalPattern = RegExp(r'^[0-7]+$');

bool _isSafeBundleVersion(String version) =>
    _strictVersionPattern.hasMatch(version) &&
    version != '.' &&
    version != '..' &&
    !version.contains('..');

/// Imports and verifies an offline `baocode-remote-bundle-<VERSION>.tar`
/// archive (produced by `tool/bundle_remote_servers.dart` or POSIX `tar`) into
/// `<cacheDir>/<version>/`.
///
/// Every entry type/path, manifest version, platform allowlist, mandatory
/// `SHA256SUMS`, and platform `.gz` size + SHA-256 digest is verified BEFORE
/// any file is written to [cacheDir]. Throws [RemoteBundleException] on any
/// tampering, unsafe tar entry, or mismatch.
Future<RemoteServerBundleImportResult> importRemoteServerBundle(
  String bundlePath, {
  required String cacheDir,
  String? expectedVersion,
}) async {
  final file = File(bundlePath);
  if (!await file.exists()) {
    throw RemoteBundleException('Bundle not found: $bundlePath');
  }
  final tarBytes = await file.readAsBytes();
  final entries = _decodeBundleTar(tarBytes);

  final versionBytes = entries['VERSION'];
  final manifestBytes = entries[DownloadedServerBinaries.fileName];
  final sumsBytes = entries['SHA256SUMS'];
  if (versionBytes == null || manifestBytes == null) {
    throw const RemoteBundleException(
      'Bundle is missing VERSION or servers.json',
    );
  }
  if (sumsBytes == null) {
    throw const RemoteBundleException('Bundle is missing required SHA256SUMS');
  }
  final version = utf8.decode(versionBytes).trim();
  if (!_isSafeBundleVersion(version)) {
    throw RemoteBundleException('Invalid bundle VERSION "$version"');
  }
  if (expectedVersion != null && version != expectedVersion) {
    throw RemoteBundleException(
      'Bundle version "$version" does not match expected "$expectedVersion"',
    );
  }
  final Map<String, Object?> manifest;
  try {
    final decoded = jsonDecode(utf8.decode(manifestBytes));
    if (decoded is! Map<String, Object?>) {
      throw const RemoteBundleException('servers.json must be a JSON object');
    }
    manifest = decoded;
  } on RemoteBundleException {
    rethrow;
  } on Object catch (error) {
    throw RemoteBundleException('Invalid servers.json: $error');
  }
  if (manifest['version'] != version) {
    throw RemoteBundleException(
      'servers.json version "${manifest['version']}" != VERSION "$version"',
    );
  }

  // Verify mandatory SHA256SUMS (covers VERSION, servers.json, and all .gz).
  final sumsCovered = <String>{};
  for (final raw in const LineSplitter().convert(utf8.decode(sumsBytes))) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final sep = line.indexOf('  ');
    if (sep != 64) {
      throw RemoteBundleException('Malformed SHA256SUMS line: $line');
    }
    final expectedSha = line.substring(0, 64).toLowerCase();
    if (!_sha256HexPattern.hasMatch(expectedSha)) {
      throw RemoteBundleException('Invalid SHA-256 digest in SHA256SUMS');
    }
    final name = line.substring(66);
    if (!sumsCovered.add(name)) {
      throw RemoteBundleException('Duplicate entry in SHA256SUMS: $name');
    }
    final content = entries[name];
    if (content == null) {
      throw RemoteBundleException('SHA256SUMS references missing file: $name');
    }
    final actualSha = await _sha256HexAside(content);
    if (actualSha != expectedSha) {
      throw RemoteBundleException(
        'SHA-256 mismatch for $name (expected $expectedSha, got $actualSha)',
      );
    }
  }

  final filesMap = manifest['files'];
  if (filesMap is! Map<String, Object?> || filesMap.isEmpty) {
    throw const RemoteBundleException('servers.json contains no files');
  }

  final allowedPlatforms = DirectoryServerBinaries.platforms.toSet();
  final requiredSums = <String>{'VERSION', DownloadedServerBinaries.fileName};

  // Verify every referenced archive before modifying the cache directory.
  final verified = <String, Uint8List>{};
  for (final MapEntry(:key, :value) in filesMap.entries) {
    final platform = key.contains('-') ? key : 'linux-$key';
    if (!allowedPlatforms.contains(platform)) {
      throw RemoteBundleException('Unsupported platform in manifest: $key');
    }
    if (verified.containsKey(platform)) {
      throw RemoteBundleException(
        'Duplicate platform entry in manifest: $platform',
      );
    }
    if (value is! Map<String, Object?>) {
      throw RemoteBundleException('Invalid manifest entry for $platform');
    }
    final size = value['size'];
    final sha = value['sha256'];
    if (size is! int ||
        size < 0 ||
        sha is! String ||
        !_sha256HexPattern.hasMatch(sha.toLowerCase())) {
      throw RemoteBundleException('Incomplete manifest entry for $platform');
    }
    final gzName = 'baocode-server-$platform.gz';
    final content = entries[gzName];
    if (content == null) {
      throw RemoteBundleException('Bundle is missing $gzName');
    }
    if (content.length != size) {
      throw RemoteBundleException(
        '$gzName size mismatch (expected $size, got ${content.length})',
      );
    }
    final actualSha = await _sha256HexAside(content);
    if (actualSha != sha.toLowerCase()) {
      throw RemoteBundleException(
        '$gzName SHA-256 mismatch (expected ${sha.toLowerCase()}, '
        'got $actualSha)',
      );
    }
    requiredSums.add(gzName);
    verified[platform] = content;
  }

  for (final name in requiredSums) {
    if (!sumsCovered.contains(name)) {
      throw RemoteBundleException(
        'SHA256SUMS is missing required entry: $name',
      );
    }
  }

  final normalizedCache = p.normalize(cacheDir);
  final versionDir = Directory(p.normalize(p.join(normalizedCache, version)));
  if (!p.isWithin(normalizedCache, versionDir.path)) {
    throw RemoteBundleException('Resolved cache path escapes cacheDir');
  }
  await versionDir.create(recursive: true);
  final imported = <String>[];
  for (final MapEntry(:key, :value) in verified.entries) {
    final target = File(
      p.normalize(p.join(versionDir.path, 'baocode-server-$key.gz')),
    );
    if (!p.isWithin(versionDir.path, target.path)) {
      throw RemoteBundleException('Resolved archive path escapes versionDir');
    }
    final part = File('${target.path}.part');
    var renamed = false;
    try {
      await part.writeAsBytes(value, flush: true);
      await part.rename(target.path);
      renamed = true;
    } finally {
      if (!renamed) {
        try {
          if (await part.exists()) await part.delete();
        } on Object {
          // Best-effort cleanup.
        }
      }
    }
    imported.add(key);
  }
  return RemoteServerBundleImportResult(
    version: version,
    cacheDirectory: versionDir.path,
    importedPlatforms: imported,
  );
}

Map<String, Uint8List> _decodeBundleTar(Uint8List bytes) {
  final entries = <String, Uint8List>{};
  var offset = 0;
  while (offset + 512 <= bytes.length) {
    final header = Uint8List.sublistView(bytes, offset, offset + 512);
    offset += 512;
    if (header.every((b) => b == 0)) break;

    var expectedChecksum = 0;
    for (var i = 0; i < 512; i++) {
      expectedChecksum += (i >= 148 && i < 156) ? 0x20 : header[i];
    }
    final storedChecksum = _readTarOctal(header, 148, 8);
    if (storedChecksum != expectedChecksum) {
      throw const RemoteBundleException('Corrupted tar header checksum');
    }

    final rawName = _readTarString(header, 0, 100);
    final prefix = _readTarString(header, 345, 155);
    final fullName = prefix.isEmpty ? rawName : '$prefix/$rawName';
    if (fullName.isEmpty ||
        fullName.startsWith('/') ||
        fullName.endsWith('/') ||
        fullName.contains('/') ||
        fullName.contains('\\') ||
        fullName == '.' ||
        fullName == '..' ||
        fullName.contains('..')) {
      throw RemoteBundleException('Unsafe tar entry path: $fullName');
    }
    final typeFlag = header[156];
    if (typeFlag != 0 && typeFlag != 0x30 /* '0' regular file */ ) {
      throw RemoteBundleException(
        'Unsupported tar entry type ($typeFlag) for $fullName '
        '(symlinks, hardlinks, and special files are rejected)',
      );
    }
    if (entries.containsKey(fullName)) {
      throw RemoteBundleException('Duplicate tar entry: $fullName');
    }
    final size = _readTarOctal(header, 124, 12);
    if (size < 0 || size > bytes.length - offset) {
      throw RemoteBundleException('Truncated tar entry: $fullName');
    }
    entries[fullName] = Uint8List.fromList(
      Uint8List.sublistView(bytes, offset, offset + size),
    );
    offset += size;
    final pad = (512 - (size % 512)) % 512;
    if (pad > bytes.length - offset) {
      throw RemoteBundleException('Truncated tar padding for $fullName');
    }
    offset += pad;
  }
  return entries;
}

String _readTarString(Uint8List bytes, int offset, int length) {
  var end = offset;
  final limit = offset + length;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(Uint8List.sublistView(bytes, offset, end));
}

int _readTarOctal(Uint8List bytes, int offset, int length) {
  final text = _readTarString(bytes, offset, length).trim();
  if (text.isEmpty) return 0;
  if (!_octalPattern.hasMatch(text)) {
    throw RemoteBundleException('Invalid octal value in tar header: $text');
  }
  final value = int.parse(text, radix: 8);
  if (value < 0) {
    throw RemoteBundleException('Negative octal value in tar header: $text');
  }
  return value;
}
