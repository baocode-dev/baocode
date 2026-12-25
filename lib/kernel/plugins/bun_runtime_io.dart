import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:bao_remote/local.dart'
    show AppPaths, ClaudeEnvironment, machinePlatform;
import 'package:bao_remote/lsp_install.dart'
    show CommandRunner, ProcessCommandRunner, makeExecutable, unpackDownload;
import 'package:bao_remote/protocol.dart' show RemotePlatform;
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/data_dir.dart'
    show DataDirectory, expandDataDirectory, writeFileAtomically;
import 'bun_runtime.dart';

BunRuntime createBunRuntime() => IoBunRuntime();

/// Desktop [BunRuntime] supporting configured path, managed release downloads
/// in `<data>/tools/bun/`, and system PATH discovery.
class IoBunRuntime extends BunRuntime {
  IoBunRuntime({
    String? root,
    this.version = BunRuntime.pinnedVersion,
    String releaseBaseUrl = BunRuntime.defaultReleaseBaseUrl,
    HttpClient Function()? client,
    CommandRunner? runner,
    Future<Map<String, String>> Function()? environment,
    RemotePlatform Function()? platform,
    bool Function()? hasAvx2,
    this.timeout = const Duration(seconds: 30),
    this.probeTimeout = const Duration(seconds: 3),
    this._includeSystemFallbacks = true,
  }) : _rootOverride = root,
       _releaseBaseUrl = releaseBaseUrl.endsWith('/')
           ? releaseBaseUrl.substring(0, releaseBaseUrl.length - 1)
           : releaseBaseUrl,
       _client = client ?? _proxiedClient,
       _runner = runner ?? const ProcessCommandRunner(),
       _environment = environment ?? ClaudeEnvironment.of,
       _platform = platform ?? machinePlatform,
       _hasAvx2 = hasAvx2 ?? _detectAvx2;

  static HttpClient _proxiedClient() =>
      HttpClient()..findProxy = NetworkProxy.instance.findProxy;

  final String? _rootOverride;
  final String version;
  final String _releaseBaseUrl;
  final HttpClient Function() _client;
  final CommandRunner _runner;
  final Future<Map<String, String>> Function() _environment;
  final RemotePlatform Function() _platform;
  final bool Function() _hasAvx2;
  final Duration timeout;
  final Duration probeTimeout;
  final bool _includeSystemFallbacks;

  BunInstall? _current;
  bool _downloading = false;
  double _progress = 0;
  String? _error;
  String? _configuredPath;
  bool _disposed = false;
  Future<BunInstall>? _activeDownload;
  final List<void Function(double)> _progressListeners = [];

  String get root => _rootOverride ?? DataDirectory.current.bunDir;
  File get _recordFile => File(p.join(root, 'installed.json'));

  @override
  BunInstall? get current => _current;

  @override
  bool get downloading => _downloading;

  @override
  double get progress => _progress;

  @override
  String? get error => _error;

  @override
  String? get configuredPath => _configuredPath;

  @override
  set configuredPath(String? path) {
    final trimmed = path?.trim();
    final next = trimmed == null || trimmed.isEmpty ? null : trimmed;
    if (next == _configuredPath) return;
    _configuredPath = next;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Future<BunInstall?> detect() async {
    final env = await _safeEnvironment();
    final home = AppPaths.home(env);
    final isWindows = _platform().os == 'win';

    if (_configuredPath case final configured?) {
      final expanded = home.isEmpty
          ? configured
          : expandDataDirectory(configured, home);
      final probed = await _probeCandidate(expanded, BunSource.configured);
      if (probed != null) return _setCurrent(probed);
    }

    if (env[BunRuntime.envOverrideKey]?.trim() case final envPath?
        when envPath.isNotEmpty) {
      final expanded = home.isEmpty
          ? envPath
          : expandDataDirectory(envPath, home);
      final probed = await _probeCandidate(expanded, BunSource.configured);
      if (probed != null) return _setCurrent(probed);
    }

    final managed = await _detectManaged(isWindows: isWindows);
    if (managed != null) return _setCurrent(managed);

    final candidates = _systemCandidates(env, home, isWindows: isWindows);
    final seen = <String>{};
    for (final candidate in candidates) {
      final normalized = p.normalize(candidate);
      if (!seen.add(normalized)) continue;
      final probed = await _probeCandidate(normalized, BunSource.system);
      if (probed != null) return _setCurrent(probed);
    }

    return _setCurrent(null);
  }

  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) async {
    final existing = await detect();
    if (existing != null) return existing;
    return download(onProgress: onProgress);
  }

  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) {
    if (onProgress != null) _progressListeners.add(onProgress);
    final active = _activeDownload;
    if (active != null) return active;

    final future = _download().whenComplete(() {
      _activeDownload = null;
      _progressListeners.clear();
    });
    _activeDownload = future;
    return future;
  }

  Future<BunInstall> _download() async {
    final platform = _platform();
    final isWindows = platform.os == 'win';
    final asset = BunRuntime.assetNameFor(
      os: platform.os,
      arch: platform.arch,
      libc: platform.libc,
      hasAvx2: _hasAvx2(),
    );
    if (asset == null) {
      final message =
          'Unsupported platform for plugin runtime: ${platform.os}-${platform.arch}.';
      _error = message;
      _notify();
      throw UnsupportedError(message);
    }

    _downloading = true;
    _progress = 0;
    _error = null;
    _notify();
    _emitProgress(0);

    final tag = 'bun-v$version';
    final sumsUrl = Uri.parse('$_releaseBaseUrl/$tag/SHASUMS256.txt');
    final assetUrl = Uri.parse('$_releaseBaseUrl/$tag/$asset');
    Directory? staging;

    try {
      final sumsBytes = await _fetchBytes(sumsUrl);
      final sums = BunRuntime.parseShaSums(utf8.decode(sumsBytes));
      final expectedSha = sums[asset];
      if (expectedSha == null) {
        throw StateError(
          'Plugin runtime checksum manifest is missing an entry for this platform.',
        );
      }

      final zipBytes = await _fetchBytes(
        assetUrl,
        onProgress: (fraction) {
          _progress = fraction;
          _notify();
          _emitProgress(fraction);
        },
      );

      final actualSha = await _sha256HexAside(zipBytes);
      if (actualSha != expectedSha) {
        throw StateError(
          'Plugin runtime checksum mismatch (SHA-256 verification failed).',
        );
      }

      await Directory(root).create(recursive: true);
      staging = Directory(
        p.join(root, '.staging-$pid-${DateTime.now().microsecondsSinceEpoch}'),
      );
      await staging.create(recursive: true);
      final zipFile = File(p.join(staging.path, asset));
      await zipFile.writeAsBytes(zipBytes, flush: true);

      final executables = await unpackDownload(zipFile.path, runner: _runner);
      final stagedExe = _findBunExecutable(staging.path, isWindows: isWindows);
      if (stagedExe == null) {
        throw StateError('Downloaded plugin runtime archive is incomplete.');
      }
      final toChmod = <String>{...executables, stagedExe}.toList();
      await makeExecutable(toChmod, runner: _runner, windows: isWindows);

      final relativeExe = p.relative(stagedExe, from: staging.path);
      final targetDir = Directory(p.join(root, version));
      Directory? backup;
      if (await targetDir.exists()) {
        backup = Directory(
          '${targetDir.path}.old-$pid-${DateTime.now().microsecondsSinceEpoch}',
        );
        await targetDir.rename(backup.path);
      }
      try {
        await staging.rename(targetDir.path);
        staging = null;
      } on Object {
        if (backup != null &&
            await backup.exists() &&
            !await targetDir.exists()) {
          await backup.rename(targetDir.path);
        }
        rethrow;
      }
      if (backup != null) {
        unawaited(_deleteQuietly(backup));
      }

      final finalExe = p.join(targetDir.path, relativeExe);
      await writeFileAtomically(
        _recordFile,
        jsonEncode({'version': version, 'executable': relativeExe}),
      );

      final probedVersion = await _probeVersion(finalExe) ?? version;
      final install = BunInstall(
        executable: finalExe,
        version: probedVersion,
        source: BunSource.managed,
      );
      _current = install;
      _downloading = false;
      _progress = 1;
      _error = null;
      _notify();
      _emitProgress(1);
      unawaited(_pruneOtherVersions(keep: version));
      return install;
    } on Object catch (error) {
      _downloading = false;
      final friendly = _friendlyError(error);
      _error = friendly;
      _notify();
      if (error is StateError || error is UnsupportedError) rethrow;
      throw StateError(friendly);
    } finally {
      if (staging != null) {
        unawaited(_deleteQuietly(staging));
      }
    }
  }

  void _emitProgress(double value) {
    for (final listener in List.of(_progressListeners)) {
      listener(value);
    }
  }

  BunInstall? _setCurrent(BunInstall? install) {
    if (_current != install) {
      _current = install;
      _notify();
    }
    return install;
  }

  Future<Map<String, String>> _safeEnvironment() async {
    try {
      return await _environment();
    } on Object {
      return Platform.environment;
    }
  }

  Future<BunInstall?> _detectManaged({required bool isWindows}) async {
    try {
      if (!await _recordFile.exists()) return null;
      final decoded = jsonDecode(await _recordFile.readAsString());
      if (decoded is! Map) return null;
      final recordedVersion = decoded['version'];
      if (recordedVersion is! String ||
          recordedVersion.isEmpty ||
          recordedVersion == '.' ||
          recordedVersion == '..') {
        return null;
      }
      final normalizedRoot = p.normalize(root);
      final versionDir = p.normalize(p.join(root, recordedVersion));
      if (!p.isWithin(normalizedRoot, versionDir)) return null;
      final recordedExe = decoded['executable'];
      final candidate = switch (recordedExe) {
        final String rel when rel.isNotEmpty && !p.isAbsolute(rel) => p.join(
          versionDir,
          rel,
        ),
        _ => _findBunExecutable(versionDir, isWindows: isWindows),
      };
      if (candidate == null ||
          !p.isWithin(p.normalize(versionDir), p.normalize(candidate))) {
        return null;
      }
      return await _probeCandidate(candidate, BunSource.managed);
    } on Object {
      return null;
    }
  }

  List<String> _systemCandidates(
    Map<String, String> env,
    String home, {
    required bool isWindows,
  }) {
    final binary = isWindows ? 'bun.exe' : 'bun';
    final separator = isWindows ? ';' : ':';
    final pathValue = env['PATH'] ?? env['Path'] ?? '';
    final bunInstall = env['BUN_INSTALL']?.trim();
    return [
      for (final dir in pathValue.split(separator))
        if (dir.trim().isNotEmpty) p.join(dir.trim(), binary),
      if (bunInstall != null && bunInstall.isNotEmpty)
        p.join(bunInstall, 'bin', binary),
      if (_includeSystemFallbacks) ...[
        if (isWindows) ...[
          if (env['USERPROFILE'] case final profile? when profile.isNotEmpty)
            p.join(profile, '.bun', 'bin', binary),
          if (home.isNotEmpty) p.join(home, '.bun', 'bin', binary),
        ] else ...[
          if (home.isNotEmpty) p.join(home, '.bun', 'bin', binary),
          '/opt/homebrew/bin/bun',
          '/usr/local/bin/bun',
        ],
      ],
    ];
  }

  Future<BunInstall?> _probeCandidate(String path, BunSource source) async {
    if (!File(path).existsSync()) return null;
    final foundVersion = await _probeVersion(path);
    if (foundVersion == null) return null;
    return BunInstall(executable: path, version: foundVersion, source: source);
  }

  Future<String?> _probeVersion(String executable) async {
    try {
      final result = await _runner
          .run(executable, const ['--version'])
          .timeout(probeTimeout);
      if (result.exitCode != 0) return null;
      final line = result.stdout.trim().split('\n').first.trim();
      if (line.isEmpty) return null;
      return line.startsWith('v') ? line.substring(1) : line;
    } on Object {
      return null;
    }
  }

  Future<Uint8List> _fetchBytes(
    Uri url, {
    void Function(double fraction)? onProgress,
  }) async {
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.followRedirects = true;
      request.maxRedirects = 10;
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      final total = response.contentLength;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
        if (onProgress != null && total > 0) {
          onProgress((builder.length / total).clamp(0.0, 1.0));
        }
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  String? _findBunExecutable(String directory, {required bool isWindows}) {
    final name = isWindows ? 'bun.exe' : 'bun';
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

  Future<void> _pruneOtherVersions({required String keep}) async {
    final dir = Directory(root);
    if (!await dir.exists()) return;
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name == keep || name.startsWith('.staging-')) continue;
      await _deleteQuietly(entry);
    }
  }

  static String _friendlyError(Object error) {
    if (error is StateError) return error.message;
    if (error is UnsupportedError) {
      return error.message ?? 'Unsupported platform for plugin runtime.';
    }
    if (error is HttpException && error.message.isNotEmpty) {
      return 'Could not download plugin runtime (${error.message}).';
    }
    if (error is TimeoutException) {
      return 'Timed out while downloading plugin runtime.';
    }
    return 'Could not download plugin runtime.';
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  static bool _detectAvx2() {
    if (!Platform.isLinux) return true;
    try {
      final info = File('/proc/cpuinfo').readAsStringSync();
      return RegExp(r'\bavx2\b').hasMatch(info);
    } on FileSystemException {
      return true;
    }
  }
}

Future<String> _sha256HexAside(List<int> bytes) =>
    Isolate.run(() => _sha256Hex(bytes));

String _sha256Hex(List<int> bytes) => '${crypto.sha256.convert(bytes)}';
