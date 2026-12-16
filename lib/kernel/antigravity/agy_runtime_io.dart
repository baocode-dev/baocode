import 'dart:async';
import 'dart:io';

import 'package:bao_remote/acp.dart'
    show
        AcpProcessTransport,
        AgyOnboardingLogWatcher,
        AgyRelease,
        AgySignInBrowserShim,
        ManagedAgy,
        adoptLegacyAgyRoot,
        isAgyWebSocketOnboardingRegression,
        runAgyModels,
        runAgyQuota;
import 'package:bao_remote/local.dart' show AppPaths, ClaudeEnvironment;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../network/network_proxy_io.dart';
import '../../platform/child_process_registry.dart';
import '../../platform/data_dir.dart';
import '../../workspace/editor_launcher.dart' show openExternal;
import '../acp/acp_connection.dart';
import 'agy_local_credentials_io.dart';
import 'agy_runtime.dart';

AgyRuntime localAgyRuntime() => LocalAgyRuntime();

String? localAgyBrainDir() => LocalAgyRuntime()._managed.brainDir;

Stream<AgyQuota?> get localAgyQuotaUpdates => LocalAgyRuntime.quotaUpdates;

/// agy on this machine, kept under `<data>/antigravity`: its builds in
/// `bin/<version>`, its conversations and settings in `home` (agy's
/// `--gemini-dir`).
class LocalAgyRuntime implements AgyRuntime, AgyCredentialSync {
  LocalAgyRuntime({
    String? root,
    Future<Map<String, String>> Function()? environment,
    Future<({List<AgyModel> models, String? account})> Function({
      required String executable,
      required Map<String, String> environment,
      Duration timeout,
    })?
    runModels,
    Future<AgyQuota> Function({
      required String executable,
      required Map<String, String> environment,
      Duration timeout,
    })?
    runQuota,
    @visibleForTesting this.probeCredential,
    @visibleForTesting Future<void> Function(String url)? openUrl,
  }) : _rootOverride = root,
       _environment = environment ?? ClaudeEnvironment.of,
       _runModelsOverride = runModels,
       _runQuotaOverride = runQuota,
       _openUrlOverride = openUrl;

  final String? _rootOverride;
  final Future<Map<String, String>> Function() _environment;
  final Future<({List<AgyModel> models, String? account})> Function({
    required String executable,
    required Map<String, String> environment,
    Duration timeout,
  })?
  _runModelsOverride;
  final Future<AgyQuota> Function({
    required String executable,
    required Map<String, String> environment,
    Duration timeout,
  })?
  _runQuotaOverride;
  @visibleForTesting
  final Future<LocalAgyCredential?> Function({
    required Map<String, String> environment,
    required String geminiDir,
  })?
  probeCredential;
  final Future<void> Function(String url)? _openUrlOverride;

  String? _lastCredentialFingerprint;
  String? _lastCredentialAccount;
  String? _effectiveFingerprint;
  Future<AgyCredentialSyncResult>? _syncInFlight;

  static String? _adoptedForTarget;

  String get root {
    if (_rootOverride case final override?) return override;
    final dir = p.join(DataDirectory.current.path, 'antigravity');
    if (_adoptedForTarget != dir &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      _adoptedForTarget = dir;
      final home = AppPaths.home(Platform.environment);
      if (home.isNotEmpty) {
        adoptLegacyAgyRoot(
          legacyRoot: p.join(home, '.baocode-server', 'data', 'antigravity'),
          targetRoot: dir,
        );
      }
    }
    return dir;
  }

  ManagedAgy get _managed => ManagedAgy(root);

  /// agy's `--gemini-dir`: what it keeps, apart from the terminal's.
  String get home => _managed.home;

  /// The processes running, kept track of across runs (see
  /// [ChildProcessRegistry]).
  static final registry = ChildProcessRegistry(
    file: File(DataDirectory.current.processRegistryFile('antigravity')),
    recognizes: (command) =>
        command.contains(' acp') && command.contains('antigravity'),
  );

  /// The running ones, to end as the app quits.
  static final Set<Process> _live = {};

  @override
  Future<String?> version() => _managed.version();

  Future<String> _executable() => _managed.executable();

  Future<Map<String, String>> _runEnvironment() async => {
    ...await _environment(),
    ...await NetworkProxy.instance.environment(),
    // BaoCode updates it (see [install]): agy's own updater checks for exact
    // `'true'` (not `'1'`), and when enabled it both swaps the binary under
    // running sessions and spawns a background updater that flashes a console
    // window on Windows every 15 minutes.
    'AGY_CLI_DISABLE_AUTO_UPDATE': 'true',
  };

  /// `agy acp` as each conversation runs it: its conversations in [home].
  List<String> get _acpArguments => [
    'acp',
    '--disable-telemetry',
    '--gemini-dir',
    home,
  ];

  @override
  Future<AgyCredentialSyncResult> syncCredentials() => _syncInFlight ??=
      _syncCredentials().whenComplete(() => _syncInFlight = null);

  Future<AgyCredentialSyncResult> _syncCredentials() async {
    final env = await _runEnvironment();
    final probed = await (probeCredential ?? probeLocalAgyCredential)(
      environment: env,
      geminiDir: home,
    );
    if (probed == null) return AgyCredentialSyncResult.unchanged;

    final prevProbe = _lastCredentialFingerprint;
    final prevAccount = _lastCredentialAccount ?? signedInAccount;
    _lastCredentialFingerprint = probed.fingerprint;

    if (prevProbe == null) {
      final account = probed.email ?? prevAccount;
      if (account != null) _lastCredentialAccount = account;
      _effectiveFingerprint ??= probed.email != null
          ? probed.fingerprint
          : (account != null ? 'account:$account' : probed.fingerprint);
      // If disk caches were written for a different account before this app
      // started (e.g. switched externally while BaoCode was closed), clear the
      // stale caches so models/quota/settings reflect the current account.
      final staleCache =
          probed.email != null &&
          prevAccount != null &&
          probed.email != prevAccount;
      if (staleCache) {
        dropSpare();
        _cacheRoot = root;
        _cache = null;
        _quotaCache = null;
        await AgyAccountCache(root).clear();
        await AgyQuotaCache(root).clear();
        _quotaUpdates.add(null);
      }
      return AgyCredentialSyncResult(
        changed: staleCache,
        switched: false,
        account: account,
        fingerprint: _effectiveFingerprint,
      );
    }

    if (probed.fingerprint == prevProbe) {
      return AgyCredentialSyncResult(
        changed: false,
        account: probed.email ?? _lastCredentialAccount ?? signedInAccount,
        fingerprint: _effectiveFingerprint ?? probed.fingerprint,
      );
    }

    var account = probed.email;
    var refreshedModels = false;
    if (account == null) {
      // Metadata-only probe (macOS Keychain mdat without -w): refresh models
      // once to distinguish a true account switch from a same-account access
      // token refresh.
      try {
        await (_modelsInFlight ??= _fetchModels().whenComplete(
          () => _modelsInFlight = null,
        ));
        account = _cache?.account;
        refreshedModels = true;
      } on Object {
        // Best-effort lookup; proceed with switch handling below.
      }
      if (prevAccount != null && account != null && account == prevAccount) {
        return AgyCredentialSyncResult(
          changed: false,
          account: account,
          fingerprint: _effectiveFingerprint,
        );
      }
    }

    dropSpare();
    _cacheRoot = root;
    if (!refreshedModels) {
      _cache = null;
      await AgyAccountCache(root).clear();
    }
    _quotaCache = null;
    await AgyQuotaCache(root).clear();
    _quotaUpdates.add(null);
    _lastCredentialAccount = account;
    _effectiveFingerprint = probed.email != null
        ? probed.fingerprint
        : (account != null ? 'account:$account' : probed.fingerprint);
    return AgyCredentialSyncResult(
      changed: true,
      switched: true,
      account: account,
      fingerprint: _effectiveFingerprint,
    );
  }

  @override
  Future<AcpTransport> start(String cwd) async {
    if (!Directory(cwd).existsSync()) {
      throw AgyUnavailable('The folder $cwd is gone');
    }
    await syncCredentials();
    if (_takeSpare() case final spare?) {
      warm();
      return spare;
    }
    final transport = await _launch(cwd);
    warm();
    return transport;
  }

  Future<AgyProcessTransport> _launch(
    String cwd, {
    Map<String, String>? environment,
    List<String> extraArguments = const [],
  }) async {
    await registry.reaped;
    final executable = await _executable();
    await Directory(home).create(recursive: true);
    try {
      final process = await Process.start(
        executable,
        [..._acpArguments, ...extraArguments],
        workingDirectory: cwd,
        environment: environment ?? await _runEnvironment(),
        includeParentEnvironment: Platform.isWindows,
      );
      return AgyProcessTransport(process);
    } on ProcessException catch (error) {
      throw AgyUnavailable(
        'Antigravity could not start',
        detail: '$executable\n${error.message}',
      );
    }
  }

  // --- A spare -------------------------------------------------------------------

  /// An agy up and booted, kept a while for the next conversation to start
  /// on at once: its backend boots on the first session asked of it,
  /// asking Google for the account and its models (seconds). Made as one
  /// is started, and on [warm].
  static AgyProcessTransport? _spare;
  static Timer? _spareEnds;
  static bool _warming = false;
  static const _spareFor = Duration(minutes: 10);
  static const _wait = Duration(seconds: 60);

  static AgyProcessTransport? _takeSpare() {
    _spareEnds?.cancel();
    final spare = _spare;
    _spare = null;
    return spare == null || spare.ended ? null : spare;
  }

  static void _keepSpare(AgyProcessTransport transport) {
    if (_spare case final kept? when !kept.ended) {
      transport.close();
      return;
    }
    _spare = transport;
    _spareEnds?.cancel();
    _spareEnds = Timer(_spareFor, dropSpare);
  }

  /// Ends the spare: one booted before a sign-in has the account before.
  static void dropSpare() => _takeSpare()?.close();

  @override
  void warm() => unawaited(_warm());

  Future<void> _warm() async {
    if (_warming || (_spare?.ended == false)) return;
    _warming = true;
    try {
      if (await version() == null) return;
      await Directory(home).create(recursive: true);
      final transport = await _launch(home);
      final connection = _query(transport);
      try {
        await connection.request('initialize', agyHello).timeout(_wait);
        // Its backend boots on the first session asked of it.
        await connection.request('session/list', {}).timeout(_wait);
      } on Object {
        connection.close();
        return;
      }
      connection.detach();
      _keepSpare(transport);
    } on Object {
      // None then: the next starts its own.
    } finally {
      _warming = false;
    }
  }

  /// A connection that answers nothing agy asks.
  static AcpConnection _query(AcpTransport transport) => AcpConnection(
    transport,
    onRequest: (method, _) async =>
        throw AcpError(-32601, 'Method not found: $method'),
    onNotification: (_, _) {},
  );

  // --- Installing ----------------------------------------------------------------

  /// Google's release feed: `<feed>/<os>_<arch>.json` tells the version,
  /// its download and its SHA-512 (as `agy update` reads it).
  static const feed = AgyRelease.defaultFeed;

  @override
  Future<String> latestVersion() async =>
      (await AgyRelease().latest(AgyRelease.currentTarget())).version;

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {
    final release = AgyRelease();
    final build = await release.latest(AgyRelease.currentTarget());
    final managed = _managed;
    final target = File(managed.executableOf(build.version));
    final part = managed.partOf(build);
    if (!target.existsSync()) {
      await release.download(
        build,
        part,
        onProgress: onProgress == null
            ? null
            : (received, total) {
                if (total > 0) onProgress(received / total);
              },
      );
    }
    await managed.installArchive(build, part, prunePrevious: _live.isEmpty);
    dropSpare();
  }

  // --- The account -----------------------------------------------------------------

  String? _cacheRoot;
  AgyModelsCache? _cache;
  Future<List<AgyModel>>? _modelsInFlight;
  AgyQuota? _quotaCache;
  Future<AgyQuota>? _quotaInFlight;

  /// How long a fetched [AgyQuota] stays fresh before non-forced [quota]
  /// calls re-run `agy --print /usage --output-format json`.
  static const quotaMaxAge = Duration(seconds: 60);

  /// Broadcasts quota updates (or `null` after sign-out) so both the settings
  /// page and open chat context panels stay in sync without re-spawning `agy`.
  static final StreamController<AgyQuota?> _quotaUpdates =
      StreamController<AgyQuota?>.broadcast();

  static Stream<AgyQuota?> get quotaUpdates => _quotaUpdates.stream;

  void _ensureCacheLoaded() {
    final currentRoot = root;
    if (_cacheRoot == currentRoot) return;
    _cacheRoot = currentRoot;
    _cache = AgyAccountCache(currentRoot).readSync();
    _quotaCache = AgyQuotaCache(currentRoot).readSync();
  }

  @override
  String? get signedInAccount {
    _ensureCacheLoaded();
    return _cache?.account ?? _lastCredentialAccount;
  }

  @override
  List<AgyModel>? get cachedModels {
    _ensureCacheLoaded();
    final models = _cache?.models;
    return models == null || models.isEmpty ? null : models;
  }

  @override
  AgyQuota? get cachedQuota {
    _ensureCacheLoaded();
    final quota = _quotaCache;
    return quota == null || quota.isEmpty ? null : quota;
  }

  @override
  Future<AgyQuota> quota({bool refresh = false}) async {
    _ensureCacheLoaded();
    final synced = (await syncCredentials()).changed;
    if (!refresh && !synced) {
      final cached = _quotaCache;
      if (cached != null &&
          cached.isNotEmpty &&
          DateTime.now().difference(cached.fetchedAt) < quotaMaxAge) {
        return cached;
      }
    }
    return _quotaInFlight ??= _fetchQuota().whenComplete(
      () => _quotaInFlight = null,
    );
  }

  Future<AgyQuota> _fetchQuota() async {
    final currentRoot = root;
    final executable = await _executable();
    try {
      final env = await _runEnvironment();
      final fetched = _runQuotaOverride != null
          ? await _runQuotaOverride(
              executable: executable,
              environment: env,
              timeout: _wait,
            )
          : await runAgyQuota(
              executable: executable,
              environment: env,
              geminiDir: home,
              timeout: _wait,
            );
      _cacheRoot = currentRoot;
      _quotaCache = fetched;
      await AgyQuotaCache(currentRoot).write(fetched);
      _quotaUpdates.add(fetched);
      return fetched;
    } on AgyUnavailable catch (error) {
      if (error.signIn) {
        _cacheRoot = currentRoot;
        _quotaCache = null;
        await AgyQuotaCache(currentRoot).clear();
        _quotaUpdates.add(null);
      }
      rethrow;
    }
  }

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async {
    _ensureCacheLoaded();
    await syncCredentials();
    if (!refresh) {
      final cached = _cache?.models;
      if (cached != null && cached.isNotEmpty) return cached;
    }
    return _modelsInFlight ??= _fetchModels().whenComplete(
      () => _modelsInFlight = null,
    );
  }

  Future<List<AgyModel>> _fetchModels() async {
    final currentRoot = root;
    final executable = await _executable();
    try {
      final env = await _runEnvironment();
      final result = _runModelsOverride != null
          ? await _runModelsOverride(
              executable: executable,
              environment: env,
              timeout: _wait,
            )
          : await runAgyModels(
              executable: executable,
              environment: env,
              geminiDir: home,
              timeout: _wait,
            );
      final updated = AgyModelsCache(
        models: result.models,
        account: result.account,
      );
      _cacheRoot = currentRoot;
      _cache = updated;
      await AgyAccountCache(currentRoot).write(updated);
      return result.models;
    } on AgyUnavailable catch (error) {
      if (error.signIn) {
        _cacheRoot = currentRoot;
        _cache = null;
        _quotaCache = null;
        await AgyAccountCache(currentRoot).clear();
        await AgyQuotaCache(currentRoot).clear();
        _quotaUpdates.add(null);
      }
      rethrow;
    }
  }

  /// Runs [use] on an agy of its own, initialized, and ends it.
  Future<T> _session<T>(
    Future<T> Function(AcpConnection connection) use, {
    Map<String, String>? environment,
    List<String> extraArguments = const [],
  }) async {
    dropSpare();
    await Directory(home).create(recursive: true);
    final transport = await _launch(
      home,
      environment: environment,
      extraArguments: extraArguments,
    );
    final connection = _query(transport);
    try {
      await connection.request('initialize', agyHello).timeout(_wait);
      return await use(connection);
    } finally {
      connection.close();
    }
  }

  @override
  Future<void> signIn({Future<void>? cancel}) async {
    final baseEnv = await _runEnvironment();
    final shim = await AgySignInBrowserShim.prepare(baseEnv);
    AgyOnboardingLogWatcher? logWatcher;
    if (shim == null &&
        Platform.isWindows &&
        isAgyWebSocketOnboardingRegression(await version())) {
      logWatcher = await AgyOnboardingLogWatcher.start(
        onUrl: (url) async {
          if (_openUrlOverride case final open?) {
            await open(url);
          } else {
            await openExternal(url);
          }
        },
      );
    }
    try {
      await _session(
        (connection) async {
          // Given up: its agy ended, the browser's sign-in with it.
          unawaited(cancel?.then((_) => connection.close()));
          try {
            await connection
                .request('authenticate', {'methodId': 'oauth-personal'})
                .timeout(const Duration(minutes: 10));
          } on TimeoutException {
            throw const AgyUnavailable('Signing in to Antigravity timed out');
          } on AcpError catch (error) {
            throw AgyUnavailable(
              'Signing in to Antigravity did not finish',
              detail: error.message,
            );
          }
        },
        environment: shim?.environment ?? baseEnv,
        extraArguments: logWatcher?.arguments ?? const [],
      );
    } finally {
      await logWatcher?.dispose();
      await shim?.dispose();
    }
  }

  @override
  Future<void> signOut() => _session((connection) async {
    try {
      await connection.request('logout', {}).timeout(_wait);
      _lastCredentialFingerprint = null;
      _lastCredentialAccount = null;
      _effectiveFingerprint = null;
      _cacheRoot = root;
      _cache = null;
      _quotaCache = null;
      await AgyAccountCache(root).clear();
      await AgyQuotaCache(root).clear();
      _quotaUpdates.add(null);
    } on AcpError catch (error) {
      throw AgyUnavailable(
        'Signing out of Antigravity did not finish',
        detail: error.message,
      );
    }
  });

  @override
  Future<void> deleteSession(String sessionId) =>
      _managed.deleteSession(sessionId);

  @override
  Future<void> stopAll() async {
    _spareEnds?.cancel();
    _spare = null;
    for (final process in [..._live]) {
      process.kill();
    }
    _live.clear();
    await registry.flush();
  }
}

/// An `agy acp` process registered in [LocalAgyRuntime.registry], wrapping
/// [AcpProcessTransport].
class AgyProcessTransport extends AcpProcessTransport {
  AgyProcessTransport(Process process)
    : super(
        process,
        onExit: (_) {
          LocalAgyRuntime._live.remove(process);
          unawaited(LocalAgyRuntime.registry.remove(process.pid));
        },
      ) {
    LocalAgyRuntime._live.add(process);
    unawaited(LocalAgyRuntime.registry.add(process.pid));
  }
}
