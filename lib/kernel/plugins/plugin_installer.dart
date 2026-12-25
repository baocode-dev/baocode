import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/local.dart' show AppPaths, ClaudeEnvironment;
import 'package:bao_remote/lsp_install.dart'
    show
        CommandRunner,
        LspInstallException,
        ProcessCommandRunner,
        extractTar,
        unpackDownload;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/data_dir.dart' show expandDataDirectory;
import '../../update/update_signature.dart' show updatePublicKey;
import '../../update/version.dart' show AppVersion, currentAppVersion;
import 'bun_runtime.dart';
import 'plugin_manifest.dart';
import 'plugin_registry.dart';
import 'plugin_runtime_assets.dart';
import 'plugin_source.dart';

export 'plugin_manifest.dart' show PluginInstallException;

/// Outcome of installing or updating one kernel plugin.
class PluginInstallResult {
  const PluginInstallResult({required this.record, required this.installDir});

  final InstalledPluginRecord record;
  final String installDir;
}

/// Installs, updates, and removes kernel plugins from GitHub, npm, the bundled
/// official archive, or a local directory.
class PluginInstaller {
  PluginInstaller({
    required this.kernelsDir,
    required BunRuntime bunRuntime,
    required PluginRuntimeAssets runtimeAssets,
    HttpClient Function()? client,
    CommandRunner? runner,
    Future<Map<String, String>> Function()? environment,
    Future<Map<String, String>> Function()? proxyEnvironment,
    String githubApiBaseUrl = 'https://api.github.com',
    String githubCodeloadBaseUrl = 'https://codeload.github.com',
    AppVersion? appVersion,
    this.hostApi = pluginHostApi,
    this.timeout = const Duration(seconds: 60),
    DateTime Function()? clock,
    @visibleForTesting
    Future<void> Function(String from, String to)? moveDirectory,
  }) : _bun = bunRuntime,
       _assets = runtimeAssets,
       _client = client ?? _proxiedClient,
       _runner = runner ?? const ProcessCommandRunner(),
       _environment = environment ?? ClaudeEnvironment.of,
       _proxyEnvironment = proxyEnvironment ?? NetworkProxy.instance.environment,
       _githubApiBaseUrl = _stripTrailingSlash(githubApiBaseUrl),
       _githubCodeloadBaseUrl = _stripTrailingSlash(githubCodeloadBaseUrl),
       _appVersion = appVersion ?? currentAppVersion,
       _clock = clock ?? DateTime.now,
       _moveDirectory = moveDirectory ?? _defaultMoveDirectory;

  static HttpClient _proxiedClient() =>
      HttpClient()..findProxy = NetworkProxy.instance.findProxy;

  static Future<void> _defaultMoveDirectory(String from, String to) async {
    await Directory(from).rename(to);
  }

  static String _stripTrailingSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;

  final String kernelsDir;
  final BunRuntime _bun;
  final PluginRuntimeAssets _assets;
  final HttpClient Function() _client;
  final CommandRunner _runner;
  final Future<Map<String, String>> Function() _environment;
  final Future<Map<String, String>> Function() _proxyEnvironment;
  final String _githubApiBaseUrl;
  final String _githubCodeloadBaseUrl;
  final AppVersion _appVersion;
  final int hostApi;
  final Duration timeout;
  final DateTime Function() _clock;
  final Future<void> Function(String from, String to) _moveDirectory;

  String get installedRoot => p.join(kernelsDir, 'installed');
  String get stagingRoot => p.join(kernelsDir, '.staging');
  String get dataRoot => p.join(kernelsDir, 'data');

  String installDirFor(InstalledPluginRecord record) =>
      record.linkedPath ?? p.join(installedRoot, record.id);

  String dataDirFor(String id) => p.join(dataRoot, id);

  static const int _maxRegistryArchiveBytes = 64 * 1024 * 1024;

  /// Installs [source], optionally calling [verifyStaged] (e.g. a startup
  /// `initialize` handshake) before calling [beforeReplace] and swapping an
  /// existing install of the same id.
  Future<PluginInstallResult> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
    Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
    verifyStaged,
    Future<void> Function(String id)? beforeReplace,
    bool enabled = true,
  }) async {
    switch (source) {
      case LocalPluginSource(:final path, link: true):
        return _installLinkedLocal(
          path,
          onProgress: onProgress,
          beforeReplace: beforeReplace,
          enabled: enabled,
        );
      case LocalPluginSource(:final path, link: false):
        return _installInStaging(
          source,
          onProgress: onProgress,
          verifyStaged: verifyStaged,
          beforeReplace: beforeReplace,
          enabled: enabled,
          populate: (stagingDir) async {
            onProgress?.call('fetching', null);
            final env = await _safeEnvironment();
            final home = AppPaths.home(env);
            final resolved = _resolveLocalDir(path, home);
            final dest = p.join(stagingDir, 'package');
            await _copyLocalDirectory(Directory(resolved), Directory(dest));
            return (packageDir: dest, resolvedRef: null);
          },
        );
      case BundledPluginSource(:final id):
        return _installInStaging(
          source,
          onProgress: onProgress,
          verifyStaged: verifyStaged,
          beforeReplace: beforeReplace,
          enabled: enabled,
          populate: (stagingDir) async {
            onProgress?.call('extracting', null);
            final runtime = await _assets.ensureExtracted();
            final dest = p.join(stagingDir, 'package');
            try {
              await _assets.extractBundledPlugin(id, dest);
            } on Object catch (error) {
              throw PluginInstallException(
                'Could not extract bundled plugin "$id".',
                detail: '$error',
              );
            }
            final rev = computePluginContentRev(dest);
            return (
              packageDir: dest,
              resolvedRef: BundledPluginRef.bundled(
                hostApi,
                runtime?.version ?? 'bundled',
                rev: rev,
              ),
            );
          },
        );
      case GitHubPluginSource():
        return _installInStaging(
          source,
          onProgress: onProgress,
          verifyStaged: verifyStaged,
          beforeReplace: beforeReplace,
          enabled: enabled,
          populate: (stagingDir) =>
              _fetchGitHub(source, stagingDir, onProgress: onProgress),
        );
      case NpmPluginSource(:final spec):
        return _installInStaging(
          source,
          onProgress: onProgress,
          verifyStaged: verifyStaged,
          beforeReplace: beforeReplace,
          enabled: enabled,
          populate: (stagingDir) =>
              _fetchNpm(spec, stagingDir, onProgress: onProgress),
        );
    }
  }

  /// Fetches and verifies a signed per-`hostApi` official plugin registry
  /// index. Returns `null` on HTTP 404 (bucket not published yet).
  Future<PluginRegistryIndex?> fetchRegistryIndex(
    Uri indexUrl, {
    String publicKey = updatePublicKey,
    int? expectedHostApi,
  }) async {
    final download = await _tryDownloadBytes(indexUrl);
    if (download.statusCode == HttpStatus.notFound) return null;
    if (download.statusCode != HttpStatus.ok || download.bytes == null) {
      throw PluginInstallException(
        'Could not fetch plugin registry (HTTP ${download.statusCode}).',
      );
    }
    final PluginRegistryIndex index;
    try {
      final decoded = jsonDecode(utf8.decode(download.bytes!));
      index = PluginRegistryIndex.fromJson(decoded, manifestUrl: indexUrl);
    } on Object catch (error) {
      throw PluginInstallException(
        'Invalid plugin registry index.',
        detail: '$error',
      );
    }
    final targetApi = expectedHostApi ?? hostApi;
    if (index.hostApi != targetApi) {
      throw PluginInstallException(
        'Plugin registry hostApi mismatch: expected $targetApi, '
        'got ${index.hostApi}.',
      );
    }
    if (!index.verifySignature(publicKey: publicKey)) {
      throw const PluginInstallException(
        'Plugin registry signature verification failed.',
      );
    }
    return index;
  }

  /// Downloads, verifies (Ed25519 signature, size, SHA-256, content rev, and
  /// optional [verifyStaged] handshake), and atomically installs an official
  /// plugin from a signed [PluginRegistryEntry].
  ///
  /// Preserves the canonical `bundled:<id>` source so the plugin stays managed
  /// as an official bundled plugin across future app upgrades.
  Future<PluginInstallResult> installFromRegistryEntry(
    PluginRegistryEntry entry, {
    required String runtimeVersion,
    String publicKey = updatePublicKey,
    void Function(String stage, double? progress)? onProgress,
    Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
    verifyStaged,
    Future<void> Function(String id)? beforeReplace,
    bool enabled = true,
  }) async {
    if (entry.hostApi != hostApi) {
      throw PluginInstallException(
        'Refusing to install "${entry.id}" from hostApi ${entry.hostApi} '
        '(current: $hostApi).',
      );
    }
    if (!entry.isCompatibleWithApp(_appVersion)) {
      throw PluginInstallException(
        'Plugin "${entry.id}" requires BaoCode ${entry.minAppVersion} or '
        'newer (current: ${_appVersion.marketing}).',
      );
    }
    if (!entry.verifySignature(publicKey: publicKey)) {
      throw PluginInstallException(
        'Signature verification failed for plugin "${entry.id}".',
      );
    }
    return _installInStaging(
      BundledPluginSource(entry.id),
      onProgress: onProgress,
      verifyStaged: verifyStaged,
      beforeReplace: beforeReplace,
      enabled: enabled,
      populate: (stagingDir) async {
        onProgress?.call('fetching', 0);
        final download = await _tryDownloadBytes(
          entry.url,
          onProgress: (fraction) => onProgress?.call('fetching', fraction),
        );
        if (download.statusCode != HttpStatus.ok || download.bytes == null) {
          throw PluginInstallException(
            'Could not download plugin "${entry.id}" '
            '(HTTP ${download.statusCode}).',
          );
        }
        final bytes = download.bytes!;
        if (bytes.length != entry.size) {
          throw PluginInstallException(
            'Size mismatch for plugin "${entry.id}": expected ${entry.size} B, '
            'got ${bytes.length} B.',
          );
        }
        final actualSha = '${crypto.sha256.convert(bytes)}'.toLowerCase();
        if (actualSha != entry.sha256.toLowerCase()) {
          throw PluginInstallException(
            'SHA-256 mismatch for plugin "${entry.id}".',
          );
        }

        onProgress?.call('extracting', null);
        final extractDir = Directory(p.join(stagingDir, 'extracted'));
        await extractDir.create(recursive: true);
        final tarBytes = gzip.decode(bytes);
        if (tarBytes.length > _maxRegistryArchiveBytes) {
          throw PluginInstallException(
            'Plugin archive for "${entry.id}" exceeds maximum allowed size.',
          );
        }
        await extractTar(tarBytes, extractDir.path);
        final packageDir = _findSingleRoot(extractDir.path);
        _assertNoEscapingSymlinks(packageDir);
        final manifest = readAndValidateManifest(packageDir);
        if (manifest.id != entry.id) {
          throw PluginInstallException(
            'Plugin archive id mismatch: expected "${entry.id}", '
            'got "${manifest.id}".',
          );
        }
        final actualRev = computePluginContentRev(packageDir);
        if (actualRev != entry.rev) {
          throw PluginInstallException(
            'Content revision mismatch for plugin "${entry.id}".',
          );
        }
        return (
          packageDir: packageDir,
          resolvedRef: BundledPluginRef.registry(
            hostApi,
            runtimeVersion,
            entry.generation,
            entry.rev,
          ),
        );
      },
    );
  }

  /// Removes [record]'s installed files (without touching a linked local
  /// directory) and optionally deletes its persistent plugin data directory.
  Future<void> uninstall(
    InstalledPluginRecord record, {
    bool deleteData = false,
  }) async {
    if (!KernelPluginManifest.idPattern.hasMatch(record.id)) {
      throw PluginInstallException('Invalid plugin id: "${record.id}".');
    }
    if (!record.isLinked) {
      final target = p.normalize(p.join(installedRoot, record.id));
      if (p.isWithin(p.normalize(installedRoot), target)) {
        final dir = Directory(target);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    }
    if (deleteData) {
      final data = p.normalize(p.join(dataRoot, record.id));
      if (p.isWithin(p.normalize(dataRoot), data)) {
        final dir = Directory(data);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    }
  }

  Future<PluginInstallResult> _installLinkedLocal(
    String rawPath, {
    void Function(String stage, double? progress)? onProgress,
    Future<void> Function(String id)? beforeReplace,
    required bool enabled,
  }) async {
    onProgress?.call('installing', null);
    final env = await _safeEnvironment();
    final home = AppPaths.home(env);
    final resolved = _resolveLocalDir(rawPath, home);
    final manifest = readAndValidateManifest(resolved);
    _assertAppCompatible(manifest);
    if (beforeReplace != null) await beforeReplace(manifest.id);

    // If replacing a previously copied install with a link, remove the copy.
    final copied = Directory(p.join(installedRoot, manifest.id));
    if (await copied.exists()) {
      await copied.delete(recursive: true);
    }

    final record = InstalledPluginRecord(
      id: manifest.id,
      name: manifest.name,
      version: manifest.version,
      source: LocalPluginSource(resolved, link: true).canonical,
      enabled: enabled,
      linkedPath: resolved,
      installedAt: _clock().toUtc(),
      manifest: manifest,
    );
    onProgress?.call('done', 1);
    return PluginInstallResult(record: record, installDir: resolved);
  }

  void _assertAppCompatible(KernelPluginManifest manifest) {
    if (!manifest.isCompatibleWithApp(_appVersion)) {
      throw PluginInstallException(
        'Plugin "${manifest.id}" requires BaoCode ${manifest.minAppVersion} or '
        'newer (current: ${_appVersion.marketing}).',
      );
    }
  }

  Future<PluginInstallResult> _installInStaging(
    PluginSource source, {
    required Future<({String packageDir, String? resolvedRef})> Function(
      String stagingDir,
    )
    populate,
    void Function(String stage, double? progress)? onProgress,
    Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
    verifyStaged,
    Future<void> Function(String id)? beforeReplace,
    required bool enabled,
  }) async {
    await Directory(stagingRoot).create(recursive: true);
    final stagingDir = Directory(
      p.join(stagingRoot, 'tmp-$pid-${DateTime.now().microsecondsSinceEpoch}'),
    );
    await stagingDir.create(recursive: true);

    try {
      final (:packageDir, :resolvedRef) = await populate(stagingDir.path);
      _assertNoEscapingSymlinks(packageDir);
      final manifest = readAndValidateManifest(packageDir);
      _assertAppCompatible(manifest);

      if (manifest.hasRuntimeDependencies) {
        await _installDependencies(packageDir, onProgress: onProgress);
        _assertNoEscapingSymlinks(packageDir);
      }

      if (verifyStaged != null) {
        onProgress?.call('verifying', null);
        try {
          await verifyStaged(packageDir, manifest);
        } on PluginInstallException {
          rethrow;
        } on Object catch (error) {
          throw PluginInstallException(
            'Staged plugin "${manifest.id}" failed verification.',
            detail: '$error',
          );
        }
      }

      if (beforeReplace != null) await beforeReplace(manifest.id);

      onProgress?.call('installing', null);
      await Directory(installedRoot).create(recursive: true);
      final targetPath = p.normalize(p.join(installedRoot, manifest.id));
      if (!p.isWithin(p.normalize(installedRoot), targetPath)) {
        throw PluginInstallException(
          'Plugin id "${manifest.id}" escapes the installed directory.',
        );
      }
      await _atomicReplace(packageDir, targetPath);

      final record = InstalledPluginRecord(
        id: manifest.id,
        name: manifest.name,
        version: manifest.version,
        source: source.canonical,
        resolvedRef: resolvedRef,
        enabled: enabled,
        installedAt: _clock().toUtc(),
        manifest: manifest,
      );
      onProgress?.call('done', 1);
      return PluginInstallResult(record: record, installDir: targetPath);
    } on PluginInstallException {
      rethrow;
    } on LspInstallException catch (error) {
      throw PluginInstallException(error.message, detail: error.detail);
    } on FormatException catch (error) {
      throw PluginInstallException(error.message);
    } on Object catch (error) {
      throw PluginInstallException(
        'Plugin installation failed.',
        detail: '$error',
      );
    } finally {
      await _deleteQuietly(stagingDir);
    }
  }

  Future<({String packageDir, String? resolvedRef})> _fetchGitHub(
    GitHubPluginSource source,
    String stagingDir, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    onProgress?.call('fetching', 0);
    String? ref = source.ref;
    if (ref == null) {
      final branchResult = await _lookupDefaultBranch(
        source.owner,
        source.repo,
      );
      if (branchResult.needsGitFallback) {
        return _cloneGitHub(source, stagingDir, onProgress: onProgress);
      }
      ref = branchResult.branch;
    }

    final encodedRef = ref.split('/').map(Uri.encodeComponent).join('/');
    final tarUrl = Uri.parse(
      '$_githubCodeloadBaseUrl/${Uri.encodeComponent(source.owner)}/'
      '${Uri.encodeComponent(source.repo)}/tar.gz/$encodedRef',
    );
    final download = await _tryDownloadBytes(
      tarUrl,
      onProgress: (fraction) => onProgress?.call('fetching', fraction),
    );
    if (download.statusCode == HttpStatus.unauthorized ||
        download.statusCode == HttpStatus.forbidden ||
        download.statusCode == HttpStatus.notFound) {
      return _cloneGitHub(source, stagingDir, onProgress: onProgress);
    }
    if (download.statusCode != HttpStatus.ok || download.bytes == null) {
      throw PluginInstallException(
        'Could not download ${source.owner}/${source.repo} '
        '(HTTP ${download.statusCode}).',
      );
    }

    onProgress?.call('extracting', null);
    final extractDir = Directory(p.join(stagingDir, 'extracted'));
    await extractDir.create(recursive: true);
    final tarFile = File(p.join(extractDir.path, 'archive.tar.gz'));
    await tarFile.writeAsBytes(download.bytes!, flush: true);
    await unpackDownload(tarFile.path, runner: _runner);

    final repoRoot = _findSingleRoot(extractDir.path);
    final packageDir = _selectSubdir(repoRoot, source.subdir);
    return (packageDir: packageDir, resolvedRef: ref);
  }

  Future<({String branch, bool needsGitFallback})> _lookupDefaultBranch(
    String owner,
    String repo,
  ) async {
    final url = Uri.parse(
      '$_githubApiBaseUrl/repos/${Uri.encodeComponent(owner)}/'
      '${Uri.encodeComponent(repo)}',
    );
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'baocode-ide');
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      final response = await request.close().timeout(timeout);
      if (response.statusCode == HttpStatus.unauthorized ||
          response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        return (branch: 'HEAD', needsGitFallback: true);
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return (branch: 'HEAD', needsGitFallback: false);
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded case {'default_branch': final String branch}
          when branch.trim().isNotEmpty) {
        return (branch: branch.trim(), needsGitFallback: false);
      }
      return (branch: 'HEAD', needsGitFallback: false);
    } on Object {
      return (branch: 'HEAD', needsGitFallback: false);
    } finally {
      client.close(force: true);
    }
  }

  Future<({String packageDir, String? resolvedRef})> _cloneGitHub(
    GitHubPluginSource source,
    String stagingDir, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    onProgress?.call('fetching', null);
    final repoDir = p.join(stagingDir, 'repo');
    final repoUrl = 'https://github.com/${source.owner}/${source.repo}.git';
    final args = [
      '-c',
      'core.hooksPath=/dev/null',
      'clone',
      '--depth',
      '1',
      if (source.ref case final ref?) ...['--branch', ref],
      '--',
      repoUrl,
      repoDir,
    ];
    final env = await _safeCommandEnvironment();
    final result = await _runner
        .run('git', args, environment: env)
        .timeout(timeout);
    if (result.exitCode != 0) {
      throw PluginInstallException(
        'Could not clone ${source.owner}/${source.repo}.',
        detail: result.stderr.trim().isEmpty
            ? result.stdout.trim()
            : result.stderr.trim(),
      );
    }
    String? resolvedRef = source.ref;
    final rev = await _runner.run(
      'git',
      const ['rev-parse', 'HEAD'],
      workingDirectory: repoDir,
      environment: env,
    );
    if (rev.exitCode == 0 && rev.stdout.trim().isNotEmpty) {
      resolvedRef = rev.stdout.trim();
    }
    final gitDir = Directory(p.join(repoDir, '.git'));
    if (await gitDir.exists()) await gitDir.delete(recursive: true);

    final packageDir = _selectSubdir(repoDir, source.subdir);
    return (packageDir: packageDir, resolvedRef: resolvedRef);
  }

  Future<({String packageDir, String? resolvedRef})> _fetchNpm(
    String spec,
    String stagingDir, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final bun = await _ensureRuntime(onProgress: onProgress);
    onProgress?.call('fetching', null);
    final workspace = Directory(p.join(stagingDir, 'npm'));
    await workspace.create(recursive: true);
    await File(p.join(workspace.path, 'package.json'))
        .writeAsString('{"private":true}\n', flush: true);
    final env = await _safeCommandEnvironment();
    final result = await _runner
        .run(
          bun.executable,
          ['add', '--ignore-scripts', '--no-save', spec],
          workingDirectory: workspace.path,
          environment: env,
        )
        .timeout(timeout);
    if (result.exitCode != 0) {
      throw PluginInstallException(
        'Failed to install npm package "$spec".',
        detail: result.stderr.trim().isEmpty
            ? result.stdout.trim()
            : result.stderr.trim(),
      );
    }
    final packageName = _npmPackageName(spec);
    if (!_npmPackageNamePattern.hasMatch(packageName)) {
      throw PluginInstallException('Invalid npm package name: "$packageName".');
    }
    final nodeModules = p.normalize(p.join(workspace.path, 'node_modules'));
    final installedPkg = p.normalize(
      p.joinAll([nodeModules, ...packageName.split('/')]),
    );
    if (!p.isWithin(nodeModules, installedPkg) ||
        !Directory(installedPkg).existsSync()) {
      throw PluginInstallException(
        'Package "$packageName" was not found after installation.',
      );
    }
    final realNodeModules = Directory(nodeModules).resolveSymbolicLinksSync();
    final realPkg = Directory(installedPkg).resolveSymbolicLinksSync();
    if (!p.isWithin(realNodeModules, realPkg)) {
      throw PluginInstallException(
        'Package "$packageName" resolves outside node_modules.',
      );
    }
    final isolated = p.join(stagingDir, 'package');
    await _copyLocalDirectory(Directory(realPkg), Directory(isolated));
    return (packageDir: isolated, resolvedRef: spec);
  }

  Future<void> _installDependencies(
    String packageDir, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final bun = await _ensureRuntime(onProgress: onProgress);
    onProgress?.call('dependencies', null);
    final env = await _safeCommandEnvironment();
    final result = await _runner
        .run(
          bun.executable,
          const ['install', '--production', '--ignore-scripts', '--no-save'],
          workingDirectory: packageDir,
          environment: env,
        )
        .timeout(timeout);
    if (result.exitCode != 0) {
      throw PluginInstallException(
        'Failed to install plugin dependencies.',
        detail: result.stderr.trim().isEmpty
            ? result.stdout.trim()
            : result.stderr.trim(),
      );
    }
  }

  Future<BunInstall> _ensureRuntime({
    void Function(String stage, double? progress)? onProgress,
  }) async {
    try {
      return await _bun.ensureInstalled(
        onProgress: (progress) => onProgress?.call('runtime', progress),
      );
    } on PluginInstallException {
      rethrow;
    } on Object catch (error) {
      final detail = error is StateError
          ? error.message
          : error is UnsupportedError
          ? error.message
          : '$error';
      throw PluginInstallException(
        'Could not prepare the plugin runtime.',
        detail: detail,
      );
    }
  }

  Future<void> _atomicReplace(String stagedDir, String targetPath) async {
    final target = Directory(targetPath);
    Directory? backup;
    if (await target.exists()) {
      backup = Directory(
        '$targetPath.backup-$pid-${DateTime.now().microsecondsSinceEpoch}',
      );
      await target.rename(backup.path);
    }
    try {
      await _moveDirectory(stagedDir, targetPath);
    } on Object {
      if (backup != null && await backup.exists() && !await target.exists()) {
        try {
          await backup.rename(targetPath);
        } on FileSystemException {
          // Best-effort rollback.
        }
      }
      rethrow;
    }
    if (backup != null) {
      await _deleteQuietly(backup);
    }
  }

  /// Reads and validates `package.json` and ensures the resolved entry file
  /// exists inside [packageDir].
  KernelPluginManifest readAndValidateManifest(String packageDir) {
    final manifestFile = File(p.join(packageDir, 'package.json'));
    if (!manifestFile.existsSync()) {
      throw PluginInstallException('No package.json found in "$packageDir".');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(manifestFile.readAsStringSync());
    } on Object catch (error) {
      throw PluginInstallException('Invalid package.json.', detail: '$error');
    }
    if (decoded is! Map) {
      throw const PluginInstallException('package.json must be a JSON object.');
    }
    final KernelPluginManifest manifest;
    try {
      manifest = KernelPluginManifest.parse(
        decoded,
        packageDir: packageDir,
        fileExists: (path) => File(path).existsSync(),
      );
    } on FormatException catch (error) {
      throw PluginInstallException(error.message);
    }
    final entryFull = KernelPluginManifest.resolveContainedPath(
      packageDir,
      manifest.entry,
      label: 'entry',
    );
    final entryFile = File(entryFull);
    if (!entryFile.existsSync()) {
      throw PluginInstallException(
        'Plugin entry file "${manifest.entry}" does not exist.',
      );
    }
    final realRoot = Directory(packageDir).resolveSymbolicLinksSync();
    final realEntry = entryFile.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realEntry)) {
      throw PluginInstallException(
        'Plugin entry file "${manifest.entry}" resolves outside the package directory.',
      );
    }
    return manifest;
  }

  String _resolveLocalDir(String rawPath, String home) {
    final expanded = home.isEmpty
        ? rawPath
        : expandDataDirectory(rawPath, home);
    final normalized = p.normalize(p.absolute(expanded));
    final dir = Directory(normalized);
    if (!dir.existsSync()) {
      throw PluginInstallException('Directory does not exist: "$normalized".');
    }
    return dir.resolveSymbolicLinksSync();
  }

  String _findSingleRoot(String extractDir) {
    final entries = [
      for (final entity in Directory(extractDir).listSync(followLinks: false))
        if (p.basename(entity.path) != '.DS_Store') entity,
    ];
    if (entries.length == 1 && entries.first is Directory) {
      return entries.first.path;
    }
    return extractDir;
  }

  String _selectSubdir(String repoRoot, String? subdir) {
    if (subdir == null || subdir.isEmpty) return repoRoot;
    final selected = KernelPluginManifest.resolveContainedPath(
      repoRoot,
      subdir,
      label: 'subdirectory',
    );
    final dir = Directory(selected);
    if (!dir.existsSync()) {
      throw PluginInstallException(
        'Subdirectory "$subdir" was not found in repository.',
      );
    }
    final realRoot = Directory(repoRoot).resolveSymbolicLinksSync();
    final realSelected = dir.resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realSelected)) {
      throw PluginInstallException(
        'Subdirectory "$subdir" escapes the repository root.',
      );
    }
    return selected;
  }

  void _assertNoEscapingSymlinks(String rootDir) {
    final realRoot = Directory(rootDir).resolveSymbolicLinksSync();
    final dir = Directory(rootDir);
    if (!dir.existsSync()) return;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is! Link) continue;
      final String target;
      try {
        target = entity.targetSync();
      } on FileSystemException {
        throw PluginInstallException(
          'Unreadable symlink in plugin package: ${p.basename(entity.path)}',
        );
      }
      if (p.isAbsolute(target)) {
        final normalizedTarget = p.normalize(target);
        if (!p.isWithin(realRoot, normalizedTarget)) {
          throw PluginInstallException(
            'Symlink escapes plugin directory: ${p.basename(entity.path)} -> $target',
          );
        }
      } else {
        final linkDir = Directory(p.dirname(entity.path))
            .resolveSymbolicLinksSync();
        final resolved = p.normalize(p.join(linkDir, target));
        if (!p.isWithin(realRoot, resolved) && !p.equals(realRoot, resolved)) {
          throw PluginInstallException(
            'Symlink escapes plugin directory: ${p.basename(entity.path)} -> $target',
          );
        }
      }
      try {
        final finalTarget = entity.resolveSymbolicLinksSync();
        if (!p.isWithin(realRoot, finalTarget) &&
            !p.equals(realRoot, finalTarget)) {
          throw PluginInstallException(
            'Symlink escapes plugin directory: ${p.basename(entity.path)}',
          );
        }
      } on FileSystemException {
        // Broken symlink still inside root: reject for safety.
        throw PluginInstallException(
          'Broken symlink in plugin package: ${p.basename(entity.path)}',
        );
      }
    }
  }

  Future<void> _copyLocalDirectory(Directory source, Directory dest) async {
    await dest.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (name == 'node_modules' || name == '.git' || name == '.DS_Store') {
        continue;
      }
      final targetPath = p.join(dest.path, name);
      if (entity is Directory) {
        await _copyLocalDirectory(entity, Directory(targetPath));
      } else if (entity is File) {
        await entity.copy(targetPath);
      }
    }
  }

  Future<({int statusCode, Uint8List? bytes})> _tryDownloadBytes(
    Uri url, {
    void Function(double fraction)? onProgress,
  }) async {
    final client = _client()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'baocode-ide');
      request.followRedirects = true;
      request.maxRedirects = 10;
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return (statusCode: response.statusCode, bytes: null);
      }
      final total = response.contentLength;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
        if (onProgress != null && total > 0) {
          onProgress((builder.length / total).clamp(0.0, 1.0));
        }
      }
      return (statusCode: response.statusCode, bytes: builder.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, String>> _safeEnvironment() async {
    try {
      return await _environment();
    } on Object {
      return Platform.environment;
    }
  }

  Future<Map<String, String>> _safeProxyEnvironment() async {
    try {
      return await _proxyEnvironment();
    } on Object {
      return const {};
    }
  }

  Future<Map<String, String>> _safeCommandEnvironment() async {
    final base = await _safeEnvironment();
    final proxy = await _safeProxyEnvironment();
    return proxy.isEmpty ? base : {...base, ...proxy};
  }

  static final _npmPackageNamePattern = RegExp(
    r'^(?:@[a-z0-9-~][a-z0-9-._~]*/)?[a-z0-9-~][a-z0-9-._~]*$',
  );

  static String _npmPackageName(String spec) {
    if (spec.startsWith('@')) {
      final slash = spec.indexOf('/');
      if (slash < 0) return spec;
      final at = spec.indexOf('@', slash + 1);
      return at < 0 ? spec : spec.substring(0, at);
    }
    final at = spec.indexOf('@');
    return at < 0 ? spec : spec.substring(0, at);
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }
}
