import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bao_remote/local.dart' show AppPaths, ClaudeEnvironment;
import 'package:bao_remote/protocol.dart' show RemoteException, RpcCancelled;
import 'package:flutter/foundation.dart'
    show ChangeNotifier, Listenable, debugPrint, listEquals;
import 'package:flutter/material.dart' show Icons;
import 'package:path/path.dart' as p;

import '../../models/model_provider.dart' show ModelProvider, builtinProviderId;
import '../../models/model_providers.dart' show ModelProviders;
import '../../models/model_runtime.dart'
    show
        issuePluginModelProxyToken,
        revokePluginModelProxyToken,
        updatePluginModelProxyProviders;
import '../../models/secret_store.dart';
import '../../network/network_proxy_io.dart';
import '../../platform/data_dir.dart'
    show DataDirectory, expandDataDirectory, writeFileAtomically;
import '../../remote/remote_location.dart' show RemoteLocation;
import '../../settings/user_settings.dart';
import '../../update/update_settings.dart' show UpdateMode;
import '../../update/update_signature.dart' show updatePublicKey;
import '../../update/version.dart' show AppVersion, currentAppVersion;
import '../../workspace/editor_launcher.dart' show openExternal;
import '../agent_kernel.dart';
import '../kernel_event.dart';
import '../kernel_types.dart';
import 'kernel_plugin_manager.dart';
import 'plugin_event_codec.dart';
import 'plugin_icon.dart';
import 'plugin_installer.dart';
import 'plugin_kernel.dart';
import 'plugin_model_proxy_grants.dart';
import 'plugin_process.dart';
import 'plugin_registry.dart';
import 'plugin_runtime_assets.dart';

KernelPluginManager createKernelPluginManager({
  UserSettings? settings,
  SecretStore? secrets,
  BunRuntime? bun,
  String? kernelsDir,
  String? logsDir,
  String? dataDir,
  String? hostDirOverride,
  String Function()? readLocale,
  bool autoCheckRegistry = false,
}) => IoKernelPluginManager(
  settings: settings,
  secrets: secrets,
  bun: bun,
  kernelsDir: kernelsDir,
  logsDir: logsDir,
  dataDir: dataDir,
  hostDirOverride: hostDirOverride,
  readLocale: readLocale,
  autoCheckRegistry: autoCheckRegistry,
);

/// Desktop [KernelPluginManager] storing metadata in
/// `<kernelsDir>/installed.json`, cached models in
/// `<kernelsDir>/models-cache.json`, non-secret config in [UserSettings], and
/// secret fields in [SecretStore].
class IoKernelPluginManager extends KernelPluginManager {
  IoKernelPluginManager({
    this._settings,
    SecretStore? secrets,
    BunRuntime? bun,
    String? kernelsDir,
    String? logsDir,
    String? dataDir,
    String? hostDirOverride,
    PluginRuntimeAssets? runtimeAssets,
    PluginInstaller? installer,
    this._readLocale,
    Future<Map<String, String>> Function()? environment,
    Future<Map<String, String>> Function()? proxyEnvironment,
    Listenable? proxyRouteChanges,
    Future<bool> Function(Uri url)? onOpenUrl,
    this._channelFactoryFor,
    this.modelRefreshTimeout = const Duration(seconds: 5),
    AppVersion? appVersion,
    this._hostApi = pluginHostApi,
    this._baselineGeneration = pluginBaselineGeneration,
    Uri? pluginRegistryUrl,
    this._registryPublicKey = updatePublicKey,
    this._autoCheckRegistry = false,
    this._registryCheckInterval = const Duration(hours: 6),
    this._communityPrimaryFeed,
    this._communityFallbackFeed,
    String? communityCacheDir,
    this._communityHttpClient,
    bool? autoCheckCommunity,
    this._communityRefreshInterval = const Duration(minutes: 15),
    DateTime Function()? clock,
    Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
    verifyStaged,
  }) : _secrets = secrets ?? SecretStore.instance,
       bun = bun ?? BunRuntime.instance,
       _kernelsDirOverride = kernelsDir,
       _logsDirOverride = logsDir,
       _dataDirOverride = dataDir,
       _communityCacheDirOverride = communityCacheDir,
       _environment = environment ?? ClaudeEnvironment.of,
       _proxyEnvironment =
           proxyEnvironment ?? NetworkProxy.instance.environment,
       _proxyRouteChanges =
           proxyRouteChanges ?? NetworkProxy.instance.routeChanges,
       _onOpenUrl = onOpenUrl ?? ((uri) => openExternal(uri.toString())),
       _appVersion = appVersion ?? currentAppVersion,
       _autoCheckCommunity =
           autoCheckCommunity ??
           !Platform.environment.containsKey('FLUTTER_TEST'),
       _clock = clock ?? DateTime.now,
       _verifyStagedOverride = verifyStaged {
    final envRegistry = Platform.environment[pluginRegistryUrlVariable]?.trim();
    final parsedEnvRegistry = envRegistry != null && envRegistry.isNotEmpty
        ? Uri.tryParse(envRegistry)
        : null;
    if (pluginRegistryUrl != null) {
      _pluginRegistryUrl = pluginRegistryUrl;
      _hasExplicitRegistryUrl = true;
    } else if (parsedEnvRegistry != null) {
      _pluginRegistryUrl = parsedEnvRegistry;
      _hasExplicitRegistryUrl = true;
    } else {
      _pluginRegistryUrl = defaultPluginRegistryIndexUrl(hostApi: _hostApi);
      _hasExplicitRegistryUrl = false;
    }
    _assets =
        runtimeAssets ??
        createPluginRuntimeAssets(
          kernelsDir: kernelsDir,
          hostDirOverride: hostDirOverride,
        );
    _installer =
        installer ??
        PluginInstaller(
          kernelsDir: kernelsDirPath,
          bunRuntime: this.bun,
          runtimeAssets: _assets,
          environment: _environment,
          proxyEnvironment: _proxyEnvironment,
          appVersion: _appVersion,
          hostApi: _hostApi,
        );
    _proxyRouteChanges.addListener(_onProxyRouteChanged);
    _modelProvidersListener = _syncModelProxyGrantsWithProviders;
    ModelProviders.current.addListener(_modelProvidersListener!);
  }

  final UserSettings? _settings;
  final SecretStore _secrets;
  @override
  final BunRuntime bun;
  final String? _kernelsDirOverride;
  final String? _logsDirOverride;
  final String? _dataDirOverride;
  final String Function()? _readLocale;
  final Future<Map<String, String>> Function() _environment;
  final Future<Map<String, String>> Function() _proxyEnvironment;
  final Listenable _proxyRouteChanges;
  final Future<bool> Function(Uri url) _onOpenUrl;
  final PluginChannelFactory? Function(String pluginId)? _channelFactoryFor;
  final Duration modelRefreshTimeout;
  final AppVersion _appVersion;
  final int _hostApi;
  final int _baselineGeneration;
  final String _registryPublicKey;
  final bool _autoCheckRegistry;
  final Duration _registryCheckInterval;
  final Uri? _communityPrimaryFeed;
  final Uri? _communityFallbackFeed;
  final String? _communityCacheDirOverride;
  final HttpClient Function()? _communityHttpClient;
  final bool _autoCheckCommunity;
  final Duration _communityRefreshInterval;
  final DateTime Function() _clock;
  final Future<void> Function(String stagedDir, KernelPluginManifest manifest)?
  _verifyStagedOverride;
  late final Uri _pluginRegistryUrl;
  late final bool _hasExplicitRegistryUrl;

  late final PluginRuntimeAssets _assets;
  late final PluginInstaller _installer;
  late final PluginModelProxyGrantsStore _modelProxyGrants =
      PluginModelProxyGrantsStore(kernelsDirPath);
  final Map<String, Future<Map<String, Object?>?>> _pendingModelProxyConsent =
      {};
  void Function()? _modelProvidersListener;

  final List<InstalledPluginRecord> _installed = [];
  List<InstalledPluginRecord>? _enabledPluginsCache;
  List<CatalogEntry> _catalog = const [];
  String? _catalogIconDir;
  List<CatalogEntry> _communityCatalog = const [];
  String? _communityCatalogIconDir;
  bool _communityCatalogLoading = false;
  DateTime? _lastCommunityRefreshAt;
  Future<void>? _communityRefreshInFlight;
  bool _communityForceQueued = false;
  final Map<String, PluginUpdateInfo> _availableUpdates = {};
  Map<String, PluginCliProbe> _cliProbes = const {};
  final Map<String, PluginProcess> _processes = {};
  final Map<(String, String), PluginProcess> _remoteProcesses = {};
  final Map<String, Set<KernelCapability>> _liveCapabilities = {};
  final Map<String, Map<String, Object?>> _memoryConfig = {};
  final Map<String, List<KernelOption>> _cachedModels = {};
  final Map<String, Map<String, List<KernelOption>>> _cachedEfforts = {};
  final Map<String, Map<String, List<KernelOption>>> _cachedContexts = {};
  final Map<String, Map<String, List<KernelOption>>> _cachedFast = {};
  final Set<String> _loadedModels = {};
  final Set<String> _loadingModels = {};
  final Map<String, String> _modelLoadErrors = {};
  final Map<String, Future<void>> _modelRefreshes = {};
  final Map<String, PluginQuotaSnapshot> _quotas = {};
  final Set<String> _loadingQuotas = {};
  final Map<String, String> _quotaErrors = {};
  final Map<String, Future<PluginQuotaSnapshot?>> _quotaRefreshes = {};
  final Map<String, PluginAccountsSnapshot> _accounts = {};
  final Set<String> _loadingAccounts = {};
  final Map<String, String> _accountsErrors = {};
  final Map<String, Future<PluginAccountsSnapshot?>> _accountsRefreshes = {};
  final Map<String, PluginStatusPanel> _statuses = {};
  final Set<String> _loadingStatuses = {};
  final Map<String, String> _statusErrors = {};
  final Map<String, Future<PluginStatusPanel?>> _statusRefreshes = {};
  final Map<String, Map<String, PluginActionProgress>> _actionProgress = {};
  final _QuotaNotifier _quotaChanges = _QuotaNotifier();
  Future<void> _cacheWrite = Future.value();
  Future<void> _quotaCacheWrite = Future.value();
  bool _initialized = false;
  bool _disposed = false;
  Future<void>? _initializing;
  int _lastRegistryGeneration = 0;
  int _proxyPushGeneration = 0;
  Future<List<InstalledPluginRecord>>? _registryCheckInFlight;
  Timer? _registryCheckTimer;

  /// Root directory for installed plugins, caches, and runtime host assets.
  String get kernelsDirPath =>
      _kernelsDirOverride ?? DataDirectory.current.kernelsDir;

  String get _dataDir =>
      _dataDirOverride ??
      (_kernelsDirOverride == null
          ? DataDirectory.current.path
          : p.dirname(_kernelsDirOverride));

  /// Directory where cross-kernel handoff transcripts are written.
  String get handoffDir => p.join(kernelsDirPath, 'handoff');

  String get _logsDir => _logsDirOverride ?? DataDirectory.current.logsDir;
  File get _installedFile => File(p.join(kernelsDirPath, 'installed.json'));
  File get _modelsCacheFile =>
      File(p.join(kernelsDirPath, 'models-cache.json'));
  File get _quotaCacheFile => File(p.join(kernelsDirPath, 'quota-cache.json'));
  File get _antigravityMigrationMarker =>
      File(p.join(kernelsDirPath, '.antigravity-migrated'));

  @override
  List<InstalledPluginRecord> get installed => List.unmodifiable(_installed);

  List<InstalledPluginRecord> _computeEnabledPlugins() => List.unmodifiable([
    for (final record in _installed)
      if (record.enabled &&
          record.manifest.supportsPlatform(Platform.operatingSystem) &&
          record.manifest.isCompatibleWithApp(_appVersion))
        record,
  ]);

  @override
  List<InstalledPluginRecord> get enabledPlugins => _initialized
      ? (_enabledPluginsCache ??= _computeEnabledPlugins())
      : _computeEnabledPlugins();

  @override
  List<CatalogEntry> get catalog => _catalog;

  @override
  List<CatalogEntry> get communityCatalog => _communityCatalog;

  @override
  String? get communityCatalogIconDir => _communityCatalogIconDir;

  @override
  bool get communityCatalogLoading => _communityCatalogLoading;

  @override
  Map<String, PluginUpdateInfo> get availableUpdates =>
      Map.unmodifiable(_availableUpdates);

  @override
  String? get catalogIconDir => _catalogIconDir;

  String get _communityCacheDirPath =>
      _communityCacheDirOverride ??
      p.join(DataDirectory.current.cacheDir, 'community-plugins');

  Set<String> get _officialCatalogIds => {
    for (final entry in _catalog) entry.id.toLowerCase(),
  };

  @override
  Map<String, PluginCliProbe> get cliProbes => _cliProbes;

  @override
  bool get initialized => _initialized;

  @override
  Future<void> get ready {
    final init = _initializing;
    if (init == null || _initialized) return Future.value();
    return init.catchError((Object _) {});
  }

  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      _cachedModels[_scopeKey(_canonicalId(pluginId), host)] ?? const [];

  @override
  Map<String, List<KernelOption>> cachedEffortsOf(
    String pluginId, {
    String? host,
  }) => _cachedEfforts[_scopeKey(_canonicalId(pluginId), host)] ?? const {};

  @override
  Map<String, List<KernelOption>> cachedContextsOf(
    String pluginId, {
    String? host,
  }) => _cachedContexts[_scopeKey(_canonicalId(pluginId), host)] ?? const {};

  @override
  Map<String, List<KernelOption>> cachedFastOf(
    String pluginId, {
    String? host,
  }) => _cachedFast[_scopeKey(_canonicalId(pluginId), host)] ?? const {};

  @override
  bool isLoadingModels(String pluginId, {String? host}) =>
      _loadingModels.contains(_scopeKey(_canonicalId(pluginId), host));

  @override
  String? modelLoadError(String pluginId, {String? host}) =>
      _modelLoadErrors[_scopeKey(_canonicalId(pluginId), host)];

  @override
  bool hasLoadedModels(String pluginId, {String? host}) =>
      _loadedModels.contains(_scopeKey(_canonicalId(pluginId), host));

  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) =>
      _quotas[_scopeKey(_canonicalId(id), host)];

  @override
  bool isLoadingQuota(String id, {String? host}) =>
      _loadingQuotas.contains(_scopeKey(_canonicalId(id), host));

  @override
  String? quotaError(String id, {String? host}) =>
      _quotaErrors[_scopeKey(_canonicalId(id), host)];

  @override
  Listenable get quotaChanges => _quotaChanges;

  @override
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) =>
      _accounts[_scopeKey(_canonicalId(id), host)];

  @override
  bool isLoadingAccounts(String id, {String? host}) =>
      _loadingAccounts.contains(_scopeKey(_canonicalId(id), host));

  @override
  String? accountsError(String id, {String? host}) =>
      _accountsErrors[_scopeKey(_canonicalId(id), host)];

  @override
  PluginStatusPanel? statusOf(String id, {String? host}) =>
      _statuses[_scopeKey(_canonicalId(id), host)];

  @override
  bool isLoadingStatus(String id, {String? host}) =>
      _loadingStatuses.contains(_scopeKey(_canonicalId(id), host));

  @override
  String? statusError(String id, {String? host}) =>
      _statusErrors[_scopeKey(_canonicalId(id), host)];

  @override
  PluginActionProgress? actionProgressOf(
    String id,
    String actionId, {
    String? host,
  }) => _actionProgress[_scopeKey(_canonicalId(id), host)]?[actionId];

  @override
  List<({String pluginId, String pluginLabel, String skillsDir})>
  get enabledPluginSkillDirs {
    final out = <({String pluginId, String pluginLabel, String skillsDir})>[];
    final locale = _readLocale?.call() ?? 'en';
    for (final record in enabledPlugins) {
      final rel = record.manifest.skillsDir;
      if (rel == null || rel.isEmpty) continue;
      final pkgDir = _installer.installDirFor(record);
      try {
        final resolved = KernelPluginManifest.resolveContainedPath(
          pkgDir,
          rel,
          label: 'skillsDir',
        );
        if (FileSystemEntity.isLinkSync(resolved)) continue;
        final dir = Directory(resolved);
        if (!dir.existsSync()) continue;
        final realRoot = Directory(pkgDir).resolveSymbolicLinksSync();
        final realSkills = dir.resolveSymbolicLinksSync();
        if (!p.isWithin(realRoot, realSkills)) continue;
        out.add((
          pluginId: record.id,
          pluginLabel: record.manifest.labelFor(locale),
          skillsDir: realSkills,
        ));
      } on Object {
        // Skip invalid or unreadable bundled skill directories.
      }
    }
    return out;
  }

  @override
  void dispose() {
    _disposed = true;
    _proxyRouteChanges.removeListener(_onProxyRouteChanged);
    if (_modelProvidersListener case final listener?) {
      ModelProviders.current.removeListener(listener);
      _modelProvidersListener = null;
    }
    _registryCheckTimer?.cancel();
    _registryCheckTimer = null;
    _quotaChanges.dispose();
    super.dispose();
  }

  void _onProxyRouteChanged() {
    if (_disposed) return;
    final localRunning = [
      for (final proc in _processes.values)
        if (proc.isRunning) proc,
    ];
    final remoteRunning = <String, List<PluginProcess>>{};
    for (final MapEntry(:key, :value) in _remoteProcesses.entries) {
      if (value.isRunning) {
        (remoteRunning[key.$1] ??= []).add(value);
      }
    }
    if (localRunning.isEmpty && remoteRunning.isEmpty) return;
    final gen = ++_proxyPushGeneration;
    unawaited(_pushProxyUpdate(gen, localRunning, remoteRunning));
  }

  Future<void> _pushProxyUpdate(
    int gen,
    List<PluginProcess> localRunning,
    Map<String, List<PluginProcess>> remoteRunning,
  ) async {
    final tasks = <Future<void>>[];
    if (localRunning.isNotEmpty) {
      tasks.add(() async {
        final proxyEnv = await _safeProxyEnvironment();
        if (_disposed || gen != _proxyPushGeneration) return;
        await Future.wait([
          for (final proc in localRunning)
            if (proc.isRunning) proc.notifyProxyUpdated(proxyEnv),
        ]);
      }());
    }
    final bridge = remoteBridge;
    if (bridge != null && remoteRunning.isNotEmpty) {
      for (final MapEntry(key: host, value: procs) in remoteRunning.entries) {
        tasks.add(() async {
          Map<String, String> remoteProxyEnv;
          try {
            remoteProxyEnv = await bridge.proxyEnvironment(host);
          } on Object {
            return;
          }
          if (_disposed || gen != _proxyPushGeneration) return;
          await Future.wait([
            for (final proc in procs)
              if (proc.isRunning) proc.notifyProxyUpdated(remoteProxyEnv),
          ]);
        }());
      }
    }
    await Future.wait(tasks);
  }

  Future<Map<String, String>> _safeProxyEnvironment() async {
    try {
      return await _proxyEnvironment();
    } on Object {
      return const {};
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _notifyQuota() {
    if (_disposed) return;
    _quotaChanges.notify();
    notifyListeners();
  }

  @override
  Future<void> initialize() =>
      _initializing ??= _initialize().catchError((Object error, StackTrace st) {
        _initializing = null;
        Error.throwWithStackTrace(error, st);
      });

  Future<void> _initialize() async {
    await _loadInstalled();
    await _modelProxyGrants.load();
    await _loadModelsCache();
    await _loadQuotaCache();
    _catalog = await _assets.loadCatalog();
    final prevCatalogIconDir = _catalogIconDir;
    _catalogIconDir = await _assets.ensureCatalogIcons();
    if (prevCatalogIconDir != null) {
      invalidatePluginIconCache(prevCatalogIconDir);
    }
    if (_catalogIconDir case final dir? when dir != prevCatalogIconDir) {
      invalidatePluginIconCache(dir);
    }
    await _syncBundledPluginsOnStartup();
    _enabledPluginsCache = null;
    _initialized = true;
    _notify();
    if (!_disposed) {
      unawaited(probeClis().catchError((Object _) {}));
    }
    if (_autoCheckRegistry && !_disposed) {
      unawaited(checkRegistryUpdates());
      _registryCheckTimer?.cancel();
      _registryCheckTimer = Timer.periodic(
        _registryCheckInterval,
        (_) => unawaited(checkRegistryUpdates()),
      );
    }
    if (_autoCheckCommunity && !_disposed) {
      unawaited(refreshCommunityCatalog().catchError((Object _) {}));
    }
  }

  @override
  Future<void> refreshCommunityCatalog({bool force = false}) {
    final inFlight = _communityRefreshInFlight;
    if (inFlight != null) {
      if (force) _communityForceQueued = true;
      return inFlight;
    }
    late final Future<void> future;
    future = _drainCommunityRefresh(force: force).whenComplete(() {
      if (identical(_communityRefreshInFlight, future)) {
        _communityRefreshInFlight = null;
      }
    });
    _communityRefreshInFlight = future;
    return future;
  }

  Future<void> _drainCommunityRefresh({required bool force}) async {
    await _refreshCommunityCatalog(force: force);
    while (_communityForceQueued && !_disposed) {
      _communityForceQueued = false;
      await _refreshCommunityCatalog(force: true);
    }
  }

  Future<void> _refreshCommunityCatalog({required bool force}) async {
    if (_disposed) return;
    final officialIds = _officialCatalogIds;
    if (_communityCatalog.isEmpty) {
      try {
        final cached = await readCachedCommunityCatalog(
          cacheDir: _communityCacheDirPath,
          officialIds: officialIds,
        );
        if (_disposed) return;
        if (cached.entries.isNotEmpty) {
          _communityCatalog = cached.entries;
          _communityCatalogIconDir = cached.iconDir;
          _recomputeCommunityUpdates();
          _notify();
        }
      } on Object catch (error) {
        debugPrint('Could not read cached community catalog: $error');
      }
    }

    final lastRefresh = _lastCommunityRefreshAt;
    if (!force &&
        lastRefresh != null &&
        _clock().difference(lastRefresh) < _communityRefreshInterval) {
      if (_recomputeCommunityUpdates()) _notify();
      return;
    }

    _communityCatalogLoading = true;
    _notify();
    try {
      final result = await fetchCommunityCatalog(
        primaryFeed: _communityPrimaryFeed,
        fallbackFeed: _communityFallbackFeed,
        cacheDir: _communityCacheDirPath,
        officialIds: officialIds,
        client: _communityHttpClient,
      );
      if (_disposed) return;
      final prevIconDir = _communityCatalogIconDir;
      if (!result.fromCache || _communityCatalog.isEmpty) {
        _communityCatalog = result.entries;
        _communityCatalogIconDir = result.iconDir;
      }
      if (!result.fromCache) {
        _lastCommunityRefreshAt = _clock();
        if (prevIconDir != null) invalidatePluginIconCache(prevIconDir);
        if (result.iconDir case final dir? when dir != prevIconDir) {
          invalidatePluginIconCache(dir);
        }
      }
      _recomputeCommunityUpdates();
    } on Object catch (error) {
      debugPrint('Community plugin catalog refresh failed: $error');
    } finally {
      _communityCatalogLoading = false;
      _notify();
    }
  }

  @override
  Future<void> checkCommunityUpdates({bool force = false}) =>
      refreshCommunityCatalog(force: force);

  @override
  Future<String?> loadPluginReadme(CatalogEntry entry, String locale) =>
      fetchCommunityReadme(
        entry,
        locale,
        primaryFeed: _communityPrimaryFeed,
        fallbackFeed: _communityFallbackFeed,
        cacheDir: _communityCacheDirPath,
        client: _communityHttpClient,
      );

  @override
  Future<String?> loadInstalledPluginReadme(String id) async {
    final record = _find(id);
    if (record == null) return null;
    return readInstalledPluginReadme(_installer.installDirFor(record));
  }

  bool _recomputeCommunityUpdates() {
    final prev = Map<String, PluginUpdateInfo>.of(_availableUpdates);
    final installedIds = {
      for (final record in _installed)
        if (!record.isLinked) record.id,
    };
    _availableUpdates.removeWhere(
      (id, info) => info.isCommunity || !installedIds.contains(id),
    );
    final byId = {for (final entry in _communityCatalog) entry.id: entry};
    for (final record in _installed) {
      if (record.isLinked) continue;
      final entry = byId[record.id];
      if (entry == null) continue;
      final commit = entry.commit;
      if (commit == null) continue;
      if (!PluginUpdateInfo.isSameGitHubPackage(record.source, entry.source)) {
        continue;
      }
      if (record.resolvedRef == commit) continue;
      if (PluginUpdateInfo.isNewerVersion(record.version, entry.version)) {
        continue;
      }
      _availableUpdates[record.id] = PluginUpdateInfo(
        pluginId: record.id,
        currentVersion: record.version,
        latestVersion: entry.version,
        currentRef: record.resolvedRef,
        latestRef: commit,
        source: entry.source,
        isCommunity: true,
        releaseUrl: entry.repository == null
            ? null
            : Uri.tryParse(entry.repository!),
      );
    }
    if (prev.length != _availableUpdates.length) return true;
    for (final MapEntry(:key, :value) in _availableUpdates.entries) {
      if (prev[key] != value) return true;
    }
    return false;
  }

  /// Silently aligns installed official bundled plugins with the running app's
  /// `hostApi` and extracted `bundled.tar.gz`, stopping any already-running
  /// process for a synced plugin before replacing its package directory.
  ///
  /// Also migrates legacy unpinned `github:baocode-dev/baocode/kernels/plugins/<id>`
  /// records (created by older builds' `update()`) back to `bundled:<id>`.
  Future<void> _syncBundledPluginsOnStartup() async {
    if (_installed.isEmpty || _catalog.isEmpty) return;
    final runtime = await _assets.ensureExtracted();
    if (runtime == null || runtime.version == 'dev-source') return;

    var changed = false;
    final snapshot = List.of(_installed);
    for (final record in snapshot) {
      if (record.isLinked) continue;
      final catalogEntry = _findCatalog(record.id);
      if (catalogEntry == null || !catalogEntry.bundled) continue;
      final isLegacyGitHub = isLegacyOfficialGitHubSource(
        record.source,
        record.id,
      );
      if (!isLegacyGitHub && record.source != 'bundled:${record.id}') continue;

      final parsed = BundledPluginRef.tryParse(record.resolvedRef);
      final needsSync =
          isLegacyGitHub ||
          parsed == null ||
          parsed.hostApi != _hostApi ||
          parsed.runtimeVersion != runtime.version;
      if (!needsSync) continue;

      try {
        final result = await _installer.install(
          BundledPluginSource(record.id),
          enabled: record.enabled,
          beforeReplace: (id) =>
              _stopAndDropProcess(id, reason: 'Plugin "$id" was updated.'),
        );
        final current = _find(record.id);
        if (current == null || current.isLinked) continue;
        _upsertRecord(result.record.copyWith(enabled: current.enabled));
        _clearModelState(record.id);
        changed = true;
      } on Object catch (error) {
        debugPrint(
          'Could not sync bundled plugin "${record.id}" on startup: $error',
        );
      }
    }
    if (changed) {
      await _saveInstalled();
    }
  }

  bool _allowRegistryForRuntime(KernelHostRuntimePaths runtime) =>
      _hasExplicitRegistryUrl ||
      (runtime.version != 'dev' && runtime.version != 'dev-source');

  bool _autoUpdatesAllowedBySettings() =>
      _settings == null ||
      UpdateMode.parse(_settings[UpdateMode.settingKey]) != UpdateMode.none;

  int _minAcceptedRegistryGeneration() {
    var minGen = _lastRegistryGeneration;
    for (final record in _installed) {
      final parsed = BundledPluginRef.tryParse(record.resolvedRef);
      if (parsed != null &&
          parsed.hostApi == _hostApi &&
          parsed.generation > minGen) {
        minGen = parsed.generation;
      }
    }
    return minGen;
  }

  ({int generation, String? rev, BundledPluginRef? parsed})
  _currentBundledState(InstalledPluginRecord record, String? runtimeVersion) {
    final parsed = BundledPluginRef.tryParse(record.resolvedRef);
    final sameRuntime =
        parsed != null &&
        parsed.hostApi == _hostApi &&
        (runtimeVersion == null || parsed.runtimeVersion == runtimeVersion);
    return (
      generation: sameRuntime
          ? math.max(_baselineGeneration, parsed.generation)
          : _baselineGeneration,
      rev: sameRuntime ? parsed.rev : null,
      parsed: parsed,
    );
  }

  bool _hasActiveSessions(String id) {
    final local = _processes[id];
    if (local != null && local.activeInstances > 0) return true;
    for (final entry in _remoteProcesses.entries) {
      if (entry.key.$2 == id && entry.value.activeInstances > 0) return true;
    }
    return false;
  }

  /// Checks the signed `api-<hostApi>/index.json` registry and silently applies
  /// newer compatible hotfixes for idle official bundled plugins.
  ///
  /// Never throws; plugins with active sessions are skipped until idle, and any
  /// signature, hash, or startup-handshake failure leaves the existing install
  /// untouched.
  Future<List<InstalledPluginRecord>> checkRegistryUpdates({
    bool respectSettings = true,
  }) => _registryCheckInFlight ??= _checkRegistryUpdates(
    respectSettings: respectSettings,
  ).whenComplete(() => _registryCheckInFlight = null);

  Future<List<InstalledPluginRecord>> _checkRegistryUpdates({
    required bool respectSettings,
  }) async {
    if (_disposed) return const [];
    final canAutoApply = !respectSettings || _autoUpdatesAllowedBySettings();
    if (!_hasExplicitRegistryUrl && _baselineGeneration <= 0) return const [];

    final runtime = await _assets.ensureExtracted();
    if (runtime == null || !_allowRegistryForRuntime(runtime)) return const [];

    final targets = [
      for (final record in _installed)
        if (!record.isLinked && record.source == 'bundled:${record.id}') record,
    ];
    if (targets.isEmpty) return const [];

    final PluginRegistryIndex? index;
    try {
      index = await _installer.fetchRegistryIndex(
        _pluginRegistryUrl,
        publicKey: _registryPublicKey,
        expectedHostApi: _hostApi,
      );
    } on Object catch (error) {
      debugPrint('Plugin registry check failed: $error');
      return const [];
    }
    if (index == null || _disposed) return const [];

    var shouldSave = false;
    var updatesChanged = false;
    if (index.generation < _minAcceptedRegistryGeneration()) {
      return const [];
    }
    if (canAutoApply && index.generation > _lastRegistryGeneration) {
      _lastRegistryGeneration = index.generation;
      shouldSave = true;
    }

    final updated = <InstalledPluginRecord>[];
    for (final snapshot in targets) {
      if (_disposed) break;
      final current = _find(snapshot.id);
      if (current == null ||
          current.isLinked ||
          current.source != 'bundled:${current.id}') {
        continue;
      }
      final entry = index.plugins[current.id];
      final state = _currentBundledState(current, runtime.version);
      final hasUpdate =
          entry != null &&
          entry.hostApi == _hostApi &&
          entry.isCompatibleWithApp(_appVersion) &&
          entry.generation > state.generation &&
          (state.rev == null || entry.rev != state.rev);
      if (!hasUpdate) {
        if (_availableUpdates[current.id]?.isCommunity == false) {
          _availableUpdates.remove(current.id);
          updatesChanged = true;
        }
        continue;
      }
      if (!canAutoApply || _hasActiveSessions(current.id)) {
        final info = PluginUpdateInfo(
          pluginId: current.id,
          currentVersion: current.version,
          latestVersion: entry.version,
          currentRef: current.resolvedRef,
          latestRef: entry.rev,
          source: current.source,
          isCommunity: false,
          releaseUrl: entry.url,
        );
        if (_availableUpdates[current.id] != info) {
          _availableUpdates[current.id] = info;
          updatesChanged = true;
        }
        continue;
      }

      try {
        final result = await _installer.installFromRegistryEntry(
          entry,
          runtimeVersion: runtime.version,
          publicKey: _registryPublicKey,
          verifyStaged: (dir, manifest) =>
              _verifyStagedForId(current.id, dir, manifest),
          beforeReplace: (newId) async {
            if (_hasActiveSessions(current.id)) {
              throw PluginInstallException(
                'Skipping background update for busy plugin "${current.id}".',
              );
            }
            if (newId != current.id) {
              throw PluginInstallException(
                'Refusing to update "${current.id}": manifest changed id to '
                '"$newId".',
              );
            }
            await _stopAndDropProcess(
              current.id,
              reason: 'Plugin "${current.id}" was updated.',
            );
          },
          enabled: current.enabled,
        );
        final latest = _find(current.id);
        if (latest == null ||
            latest.isLinked ||
            latest.source != 'bundled:${current.id}') {
          continue;
        }
        final saved = result.record.copyWith(enabled: latest.enabled);
        _upsertRecord(saved);
        _clearModelState(current.id);
        if (_availableUpdates.remove(current.id) != null) {
          updatesChanged = true;
        }
        updated.add(saved);
        shouldSave = true;
      } on Object catch (error) {
        debugPrint(
          'Background plugin update skipped for "${current.id}": $error',
        );
      }
    }
    if (shouldSave && !_disposed) {
      await _saveInstalled();
    }
    if ((updated.isNotEmpty || updatesChanged) && !_disposed) {
      _notify();
    }
    return updated;
  }

  Future<void> _verifyStagedForId(
    String expectedId,
    String stagedDir,
    KernelPluginManifest manifest,
  ) async {
    if (manifest.id != expectedId) {
      throw PluginInstallException(
        'Refusing to update "$expectedId": package manifest changed id to '
        '"${manifest.id}".',
      );
    }
    await _verifyStagedPlugin(stagedDir, manifest);
  }

  /// Runs an isolated `initialize` handshake against [stagedDir] before an
  /// existing installation is stopped or replaced. Skipped when the local host
  /// runtime is not yet installed or under unit tests with fake channels.
  Future<void> _verifyStagedPlugin(
    String stagedDir,
    KernelPluginManifest manifest,
  ) async {
    if (_verifyStagedOverride case final override?) {
      await override(stagedDir, manifest);
      return;
    }
    if (_channelFactoryFor != null) return;
    final bunInstall = bun.current ?? await bun.detect();
    if (bunInstall == null) return;
    final runtime = await _assets.ensureExtracted();
    if (runtime == null) return;

    final smokeRoot = Directory(
      p.join(
        p.dirname(stagedDir),
        '.smoke-$pid-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await smokeRoot.create(recursive: true);
    final smokeData = Directory(p.join(smokeRoot.path, 'data'))..createSync();
    final smokeLogs = Directory(p.join(smokeRoot.path, 'logs'))..createSync();
    final probe = PluginProcess(
      pluginId: manifest.id,
      pluginDir: stagedDir,
      entryPath: manifest.entry,
      resolveBun: () async => bunInstall.executable,
      resolveRuntime: () async => runtime,
      dataDir: smokeRoot.path,
      pluginDataDir: smokeData.path,
      logsDir: smokeLogs.path,
      initializeTimeout: const Duration(seconds: 10),
      readConfig: () => configOf(manifest.id),
      readSecrets: () async => const {},
      readLocale: _readLocale,
      readEnvironment: _environment,
      readProxyEnvironment: _proxyEnvironment,
      onModelProxy: manifest.usesAppModels
          ? ({required bool prompt}) async => null
          : null,
    );
    try {
      await probe.ensureStarted();
    } finally {
      await probe.stop().catchError((Object _) {});
      if (await smokeRoot.exists()) {
        await smokeRoot
            .delete(recursive: true)
            .catchError((Object _) => smokeRoot);
      }
    }
  }

  @override
  Future<void> ensureLegacyAntigravityMigrated({
    bool hasLegacyProvider = false,
  }) async {
    if (_antigravityMigrationMarker.existsSync()) return;
    if (_find('antigravity') != null) {
      await _writeAntigravityMigrationMarker();
      return;
    }
    final hasLegacyDir = Directory(p.join(_dataDir, 'antigravity'))
        .existsSync();
    if (!hasLegacyProvider && !hasLegacyDir) return;
    final catalogEntry = _findCatalog('antigravity');
    if (catalogEntry == null || !catalogEntry.bundled) return;
    try {
      await install(const BundledPluginSource('antigravity'));
      await _writeAntigravityMigrationMarker();
    } on Object catch (error) {
      debugPrint('Could not migrate legacy Antigravity plugin: $error');
    }
  }

  Future<void> _writeAntigravityMigrationMarker() async {
    try {
      await Directory(kernelsDirPath).create(recursive: true);
      await writeFileAtomically(
        _antigravityMigrationMarker,
        '${DateTime.now().toUtc().toIso8601String()}\n',
      );
    } on Object {
      // Best-effort marker write.
    }
  }

  /// Creates a [PluginKernel] session for an installed plugin [pluginId],
  /// reusing its shared [PluginProcess]. Returns null when [pluginId] is not
  /// installed.
  PluginKernel? createSession(
    String pluginId,
    KernelContext context, {
    PluginProcess? process,
    String? remoteHost,
  }) {
    final record = _find(pluginId);
    if (record == null) return null;
    final dir = _installer.installDirFor(record);
    final resolvedProcess =
        process ??
        (remoteHost != null && remoteHost.isNotEmpty
            ? _remoteProcessFor(remoteHost, record)
            : _processFor(record));
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: record.id,
      label: record.manifest.label,
      icon: Icons.hub_outlined,
      description: record.manifest.description,
      iconBuilder: buildPluginIcon(record.manifest.icon, packageDir: dir),
      create: (ctx) => createSession(
        record.id,
        ctx,
        process: process,
        remoteHost: remoteHost,
      )!,
    );
    return PluginKernel(
      descriptor: descriptor,
      context: context,
      process: resolvedProcess,
      initialCapabilities:
          _liveCapabilities[record.id] ?? record.manifest.capabilities,
    );
  }

  @override
  Future<void> refreshPluginModels(String pluginId, {String? cwd}) {
    final (host, _) = _resolveScope(cwd);
    if (host == null && !_initialized && _initializing != null) {
      return ready.then<void>((_) {
        if (_disposed) return Future<void>.value();
        return refreshPluginModels(pluginId, cwd: cwd);
      });
    }
    final canonicalId = _canonicalId(pluginId);
    final key = _scopeKey(canonicalId, host);
    final existing = _modelRefreshes[key];
    if (existing != null) return existing;
    late final Future<void> future;
    future = _refreshPluginModels(canonicalId, cwd: cwd).whenComplete(() {
      if (identical(_modelRefreshes[key], future)) {
        _modelRefreshes.remove(key);
      }
    });
    _modelRefreshes[key] = future;
    return future;
  }

  Future<void> _refreshPluginModels(String pluginId, {String? cwd}) async {
    final record = _find(pluginId);
    if (record == null || _disposed) return;
    final (host, scopedCwd) = _resolveScope(cwd);
    final isRemote = host != null && host.isNotEmpty;
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);

    _loadingModels.add(key);
    _modelLoadErrors.remove(key);
    _notify();

    PluginKernel? kernel;
    StreamSubscription<KernelEvent>? sub;
    Timer? timer;
    Timer? settleTimer;
    try {
      if (!isRemote) {
        await _ensureLocalRuntimeIfNeeded(canonicalId);
        if (_disposed) return;
      }

      final current = _find(canonicalId);
      if (current == null) return;
      final process = _processForScope(current, host);
      if (process == null) return;
      await process.ensureStarted();
      if (_disposed) return;

      final shouldTryRpc =
          process.negotiatedProtocolVersion >= 2 ||
          current.manifest.capabilities.contains(KernelCapability.auth);
      if (shouldTryRpc) {
        try {
          final rpcResult = await process.getModels(
            refresh: true,
            timeout: modelRefreshTimeout,
          );
          if (_disposed) return;
          if (rpcResult != null) {
            final efforts = rpcResult.allEffortsByModel;
            final contexts = rpcResult.allContextsByModel;
            final fast = rpcResult.allFastByModel;
            if (rpcResult.models.isNotEmpty ||
                efforts.isNotEmpty ||
                contexts.isNotEmpty ||
                fast.isNotEmpty) {
              recordPluginModels(
                canonicalId,
                rpcResult.models,
                efforts: efforts,
                contexts: contexts,
                fast: fast,
                host: host,
              );
            } else {
              _loadedModels.add(key);
            }
            return;
          }
          if (current.manifest.protocolMode ==
              KernelPluginManifest.claudeStreamProtocolMode) {
            _loadedModels.add(key);
            return;
          }
        } on Object catch (error) {
          if (!_isMethodUnsupported(error)) rethrow;
          // Plugin does not implement `plugin/models`; fall back to a temp
          // `session/create` + `prepare()`.
        }
      }

      if (current.manifest.protocolMode ==
          KernelPluginManifest.claudeStreamProtocolMode) {
        _loadedModels.add(key);
        return;
      }

      final String resolvedCwd;
      if (isRemote) {
        resolvedCwd = (scopedCwd != null && scopedCwd.trim().isNotEmpty)
            ? scopedCwd
            : '/';
      } else {
        final env = await _safeEnvironment();
        final home = AppPaths.home(env);
        resolvedCwd = (scopedCwd != null && scopedCwd.trim().isNotEmpty)
            ? scopedCwd
            : (home.isNotEmpty ? home : Directory.current.path);
      }

      kernel = createSession(
        canonicalId,
        KernelContext(cwd: resolvedCwd),
        remoteHost: isRemote ? host : null,
      );
      if (kernel == null) return;

      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      void check() {
        final k = kernel!;
        final status = k.health.status;
        if (status == KernelHealthStatus.failed) {
          finish();
        } else if (status == KernelHealthStatus.ready) {
          if (k.model.options.isNotEmpty) {
            finish();
          } else {
            settleTimer ??= Timer(const Duration(milliseconds: 150), finish);
          }
        }
      }

      sub = kernel.events.listen((event) {
        if (event is KernelInfoChanged) check();
      });
      timer = Timer(modelRefreshTimeout, finish);
      kernel.prepare();
      await done.future;

      if (_disposed) return;
      final models = kernel.model.options;
      final efforts = kernel.effortOptionsByModel;
      final contexts = kernel.contextOptionsByModel;
      final fast = kernel.fastOptionsByModel;
      final failed = kernel.health.status == KernelHealthStatus.failed;
      if (models.isNotEmpty ||
          efforts.isNotEmpty ||
          contexts.isNotEmpty ||
          fast.isNotEmpty) {
        recordPluginModels(
          canonicalId,
          models,
          efforts: efforts,
          contexts: contexts,
          fast: fast,
          host: host,
        );
      } else if (failed) {
        _modelLoadErrors[key] = _sanitizeMessage(
          kernel.health.message ?? 'Could not load models.',
        );
      } else {
        _loadedModels.add(key);
      }
    } on PluginInstallException catch (error) {
      _modelLoadErrors[key] = _sanitizeMessage(error.message);
    } on Object catch (error) {
      _modelLoadErrors[key] = _sanitizeMessage('$error');
    } finally {
      timer?.cancel();
      settleTimer?.cancel();
      await sub?.cancel();
      kernel?.dispose();
      _loadingModels.remove(key);
      _notify();
    }
  }

  @override
  void recordPluginModels(
    String pluginId,
    List<KernelOption> models, {
    Map<String, List<KernelOption>> efforts = const {},
    Map<String, List<KernelOption>> contexts = const {},
    Map<String, List<KernelOption>> fast = const {},
    String? host,
  }) {
    final canonicalId = _canonicalId(pluginId);
    final key = _scopeKey(canonicalId, host);
    final normalizedModels = List<KernelOption>.unmodifiable(models);
    final normalizedEfforts = Map<String, List<KernelOption>>.unmodifiable({
      for (final MapEntry(:key, :value) in efforts.entries)
        if (value.isNotEmpty) key: List<KernelOption>.unmodifiable(value),
    });
    final normalizedContexts = Map<String, List<KernelOption>>.unmodifiable({
      for (final MapEntry(:key, :value) in contexts.entries)
        if (value.isNotEmpty) key: List<KernelOption>.unmodifiable(value),
    });
    final normalizedFast = Map<String, List<KernelOption>>.unmodifiable({
      for (final MapEntry(:key, :value) in fast.entries)
        key: List<KernelOption>.unmodifiable(value),
    });
    final prevModels = _cachedModels[key];
    final prevEfforts = _cachedEfforts[key];
    final prevContexts = _cachedContexts[key];
    final prevFast = _cachedFast[key];
    final modelsChanged = !listEquals(prevModels, normalizedModels);
    final effortsChanged =
        normalizedEfforts.isNotEmpty &&
        !_effortMapsEqual(prevEfforts, normalizedEfforts);
    final contextsChanged =
        normalizedContexts.isNotEmpty &&
        !_effortMapsEqual(prevContexts, normalizedContexts);
    final fastChanged =
        normalizedFast.isNotEmpty &&
        !_effortMapsEqual(prevFast, normalizedFast);
    final wasLoaded = _loadedModels.contains(key);
    final hadError = _modelLoadErrors.remove(key) != null;

    _loadedModels.add(key);
    if (modelsChanged) _cachedModels[key] = normalizedModels;
    if (effortsChanged) _cachedEfforts[key] = normalizedEfforts;
    if (contextsChanged) _cachedContexts[key] = normalizedContexts;
    if (fastChanged) _cachedFast[key] = normalizedFast;
    if ((modelsChanged || effortsChanged || contextsChanged || fastChanged) &&
        (host == null || host.isEmpty)) {
      _scheduleSaveModelsCache();
    }
    if (modelsChanged ||
        effortsChanged ||
        contextsChanged ||
        fastChanged ||
        !wasLoaded ||
        hadError) {
      _notify();
    }
  }

  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final result = await _installer.install(
      source,
      onProgress: onProgress,
      beforeReplace: (id) =>
          _stopAndDropProcess(id, reason: 'Plugin "$id" was updated.'),
    );
    _upsertRecord(result.record);
    _clearModelState(result.record.id);
    _availableUpdates.remove(result.record.id);
    await _saveInstalled();
    _notify();
    return result.record;
  }

  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final existing = _find(id);
    if (existing == null) {
      throw PluginInstallException('Plugin "$id" is not installed.');
    }

    Future<void> beforeReplace(String newId) async {
      if (newId != id) {
        throw PluginInstallException(
          'Refusing to update "$id": package manifest changed id to "$newId".',
        );
      }
      await _stopAndDropProcess(id, reason: 'Plugin "$id" was updated.');
    }

    final parsedSource = PluginSource.parse(existing.source);
    final isLegacyOfficial =
        !existing.isLinked &&
        (_findCatalog(existing.id)?.bundled ?? false) &&
        isLegacyOfficialGitHubSource(existing.source, existing.id);

    if (parsedSource is BundledPluginSource || isLegacyOfficial) {
      final runtime = await _assets.ensureExtracted();
      final state = _currentBundledState(existing, runtime?.version);
      if (runtime != null && _allowRegistryForRuntime(runtime)) {
        PluginRegistryIndex? index;
        try {
          index = await _installer.fetchRegistryIndex(
            _pluginRegistryUrl,
            publicKey: _registryPublicKey,
            expectedHostApi: _hostApi,
          );
        } on Object catch (error) {
          debugPrint('Plugin registry lookup failed for "$id": $error');
        }
        if (index != null &&
            index.generation >= _minAcceptedRegistryGeneration()) {
          if (index.generation > _lastRegistryGeneration) {
            _lastRegistryGeneration = index.generation;
          }
          final entry = index.plugins[existing.id];
          if (entry != null &&
              entry.generation > state.generation &&
              entry.rev != state.rev) {
            if (!entry.isCompatibleWithApp(_appVersion)) {
              throw PluginInstallException(
                'A newer version of "${existing.id}" requires BaoCode '
                '${entry.minAppVersion} or newer '
                '(current: ${_appVersion.marketing}).',
              );
            }
            final result = await _installer.installFromRegistryEntry(
              entry,
              runtimeVersion: runtime.version,
              publicKey: _registryPublicKey,
              onProgress: onProgress,
              verifyStaged: (dir, manifest) =>
                  _verifyStagedForId(id, dir, manifest),
              beforeReplace: beforeReplace,
              enabled: existing.enabled,
            );
            _upsertRecord(result.record);
            _clearModelState(id);
            _availableUpdates.remove(existing.id);
            _availableUpdates.remove(id);
            await _saveInstalled();
            _notify();
            return result.record;
          }
        }
      }

      if (!isLegacyOfficial &&
          state.parsed != null &&
          state.parsed!.isRegistry &&
          state.parsed!.hostApi == _hostApi &&
          runtime != null &&
          state.parsed!.runtimeVersion == runtime.version) {
        return existing;
      }

      final result = await _installer.install(
        BundledPluginSource(existing.id),
        onProgress: onProgress,
        verifyStaged: (dir, manifest) => _verifyStagedForId(id, dir, manifest),
        beforeReplace: beforeReplace,
        enabled: existing.enabled,
      );
      _upsertRecord(result.record);
      _clearModelState(id);
      _availableUpdates.remove(existing.id);
      _availableUpdates.remove(id);
      await _saveInstalled();
      _notify();
      return result.record;
    }

    final pendingUpdate = _availableUpdates[existing.id];
    final PluginSource source;
    if (pendingUpdate != null &&
        pendingUpdate.isCommunity &&
        PluginUpdateInfo.isSameGitHubPackage(
          existing.source,
          pendingUpdate.source,
        )) {
      source = PluginSource.parse(pendingUpdate.source);
    } else if (parsedSource is LocalPluginSource) {
      source = parsedSource.copyWith(link: existing.isLinked);
    } else {
      source = parsedSource;
    }
    final result = await _installer.install(
      source,
      onProgress: onProgress,
      verifyStaged: (dir, manifest) => _verifyStagedForId(id, dir, manifest),
      beforeReplace: beforeReplace,
      enabled: existing.enabled,
    );
    _upsertRecord(result.record);
    _clearModelState(id);
    _availableUpdates.remove(existing.id);
    _availableUpdates.remove(result.record.id);
    await _saveInstalled();
    _notify();
    return result.record;
  }

  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {
    final existing = _find(id);
    if (existing == null) return;
    final canonicalId = existing.id;
    await _stopAndDropProcess(
      canonicalId,
      reason: 'Plugin "$canonicalId" was uninstalled.',
    );
    _liveCapabilities.remove(canonicalId);
    revokePluginModelProxyToken(canonicalId);
    await _modelProxyGrants.remove(canonicalId);
    final removedCache = _clearModelState(canonicalId, includeCache: true);
    final removedQuota = _quotas.remove(canonicalId) != null;
    _clearScopedState(canonicalId);
    final removedDir = _installer.installDirFor(existing);
    await _installer.uninstall(existing, deleteData: deleteData);
    _installed.removeWhere((record) => record.id == canonicalId);
    _availableUpdates.remove(canonicalId);
    _enabledPluginsCache = null;
    invalidatePluginIconCache(removedDir);
    await _saveInstalled();
    if (removedCache) await _saveModelsCacheNow();
    if (removedQuota) await _saveQuotaCacheNow();
    if (canonicalId == 'antigravity') {
      await _writeAntigravityMigrationMarker();
    }
    if (deleteData) {
      for (final key in existing.manifest.secretKeys) {
        await _secrets.delete(
          KernelPluginManager.secretKeyOf(canonicalId, key),
        );
      }
      _memoryConfig.remove(canonicalId);
      if (_settings case final settings?) {
        await settings.update(
          KernelPluginManager.configKeyOf(canonicalId),
          null,
        );
      }
    }
    if (removedQuota) {
      _notifyQuota();
    } else {
      _notify();
    }
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    final index = _installed.indexWhere((record) => record.id == id);
    if (index < 0) return;
    final current = _installed[index];
    if (current.enabled == enabled) return;
    if (!enabled) {
      revokePluginModelProxyToken(id);
      await _stopAndDropProcess(id, reason: 'Plugin "$id" was disabled.');
    }
    _installed[index] = current.copyWith(enabled: enabled);
    _enabledPluginsCache = null;
    await _saveInstalled();
    _notify();
  }

  @override
  Future<void> reload(String id) async {
    final index = _installed.indexWhere((record) => record.id == id);
    if (index < 0) return;
    final current = _installed[index];
    await _stopAndDropProcess(id, reason: 'Plugin "$id" was reloaded.');
    _liveCapabilities.remove(id);
    _clearModelState(id);
    final dir = _installer.installDirFor(current);
    final refreshed = _installer.readAndValidateManifest(dir);
    if (!refreshed.usesAppModels) {
      revokePluginModelProxyToken(id);
      await _modelProxyGrants.remove(id);
    }
    _installed[index] = current.copyWith(
      name: refreshed.name,
      version: refreshed.version,
      manifest: refreshed,
    );
    _enabledPluginsCache = null;
    invalidatePluginIconCache(dir);
    await _saveInstalled();
    _notify();
  }

  // --- Plugin model proxy authorization ------------------------------------

  List<ModelProvider> _eligibleModelProxyProviders() => [
    for (final provider in ModelProviders.current.providers)
      if (provider.enabled &&
          provider.id != builtinProviderId &&
          provider.connected)
        provider,
  ];

  void _syncModelProxyGrantsWithProviders() {
    if (_disposed) return;
    final existingIds = {
      for (final provider in ModelProviders.current.providers) provider.id,
    };
    final enabledIds = {
      for (final provider in _eligibleModelProxyProviders()) provider.id,
    };
    var changed = false;
    for (final MapEntry(key: pluginId, value: record)
        in _modelProxyGrants.entries.entries.toList()) {
      if (record.state != PluginModelProxyGrantState.granted) continue;
      final liveIds = record.providers.intersection(existingIds);
      if (liveIds.length != record.providers.length) changed = true;
      final remaining = liveIds.intersection(enabledIds);
      if (remaining.isEmpty) {
        revokePluginModelProxyToken(pluginId);
      } else {
        updatePluginModelProxyProviders(pluginId, remaining);
      }
    }
    if (changed) {
      unawaited(_modelProxyGrants.pruneDeletedProviders(existingIds));
      _notify();
    }
  }

  @override
  Set<String> modelProxyAllowedProvidersOf(String pluginId) =>
      _modelProxyGrants.allowedProvidersOf(pluginId);

  @override
  Future<void> setModelProxyProviders(
    String pluginId,
    Set<String> providers,
  ) async {
    final record = _find(pluginId);
    if (record == null || !record.manifest.usesAppModels) return;
    final enabledIds = {for (final p in _eligibleModelProxyProviders()) p.id};
    final allowed = providers.intersection(enabledIds);
    if (allowed.isEmpty) {
      revokePluginModelProxyToken(pluginId);
      await _modelProxyGrants.setRefused(pluginId);
    } else {
      await _modelProxyGrants.setGranted(pluginId, allowed);
      if (record.enabled) {
        updatePluginModelProxyProviders(pluginId, allowed);
      }
    }
    _notify();
  }

  @override
  Future<void> revokeModelProxyAccess(String pluginId) async {
    revokePluginModelProxyToken(pluginId);
    await _modelProxyGrants.setRefused(pluginId);
    _notify();
  }

  /// Resolves a `host/modelProxy` request for [pluginId], enforcing manifest
  /// declaration (`-32001`), single-flight consent prompting, provider
  /// allowlist filtering, and scoped token issuance.
  Future<Map<String, Object?>?> resolveModelProxy(
    String pluginId, {
    required bool prompt,
    required bool isRemote,
  }) async {
    final record = _find(pluginId);
    if (record == null || !record.manifest.usesAppModels) {
      throw const RemoteException(
        'PERMISSION_NOT_DECLARED: Plugin must declare baocode.usesAppModels: true.',
        code: -32001,
      );
    }
    if (isRemote || !record.enabled) return null;

    final eligible = _eligibleModelProxyProviders();
    if (eligible.isEmpty) return null;
    final eligibleById = {for (final p in eligible) p.id: p};

    final existing = _modelProxyGrants[pluginId];
    if (existing != null) {
      if (existing.state == PluginModelProxyGrantState.refused) return null;
      final allowed = existing.providers.intersection(
        eligibleById.keys.toSet(),
      );
      if (allowed.isEmpty) {
        revokePluginModelProxyToken(pluginId);
        return null;
      }
      return _buildModelProxyPayload(record, eligible, allowed);
    }

    if (!prompt) return null;

    final inflight = _pendingModelProxyConsent[pluginId];
    if (inflight != null) return inflight;

    final future = _requestModelProxyConsent(record, eligible).whenComplete(() {
      _pendingModelProxyConsent.remove(pluginId);
    });
    _pendingModelProxyConsent[pluginId] = future;
    return future;
  }

  Future<Map<String, Object?>?> _requestModelProxyConsent(
    InstalledPluginRecord record,
    List<ModelProvider> eligible,
  ) async {
    final handler = modelProxyConsentHandler;
    if (handler == null) return null;
    final locale = _readLocale?.call() ?? 'en';
    final request = PluginModelProxyConsentRequest(
      pluginId: record.id,
      pluginLabel: record.manifest.labelFor(locale),
      providers: [
        for (final provider in eligible)
          (
            id: provider.id,
            name: provider.name,
            protocol: provider.protocol.name,
            count: provider.protocol.usesAccounts
                ? provider.accounts.where((a) => a.enabled).length
                : provider.models.where((m) => m.enabled).length,
            isPool: provider.protocol.usesAccounts,
          ),
      ],
    );
    final picked = await handler(request);
    if (_disposed) return null;
    final current = _find(record.id);
    if (current == null ||
        !current.enabled ||
        !current.manifest.usesAppModels) {
      return null;
    }
    if (picked == null || picked.isEmpty) {
      await _modelProxyGrants.setRefused(current.id);
      _notify();
      return null;
    }
    final currentEligible = _eligibleModelProxyProviders();
    final eligibleIds = {for (final p in currentEligible) p.id};
    final allowed = picked.intersection(eligibleIds);
    if (allowed.isEmpty) return null;
    await _modelProxyGrants.setGranted(current.id, allowed);
    _notify();
    return _buildModelProxyPayload(current, currentEligible, allowed);
  }

  Future<Map<String, Object?>?> _buildModelProxyPayload(
    InstalledPluginRecord record,
    List<ModelProvider> eligible,
    Set<String> allowed,
  ) async {
    final locale = _readLocale?.call() ?? 'en';
    final issued = await issuePluginModelProxyToken(
      record.id,
      pluginLabel: record.manifest.labelFor(locale),
      allowedProviders: allowed,
    );
    if (issued == null) return null;
    final filtered = [
      for (final provider in eligible)
        if (allowed.contains(provider.id)) provider,
    ];
    if (filtered.isEmpty) {
      revokePluginModelProxyToken(record.id);
      return null;
    }
    final defaultProvider = filtered.firstWhere(
      (p) => p.models.any((m) => m.enabled),
      orElse: () => filtered.first,
    );
    final defaultModel =
        defaultProvider.roles.main ??
        defaultProvider.models.where((m) => m.enabled).firstOrNull?.id;
    return {
      'baseUrl': issued.baseUrl,
      'token': issued.token,
      if (defaultModel != null)
        'default': {
          'providerId': defaultProvider.id,
          'model': defaultModel,
          'baseUrl': '${issued.baseUrl}/p/${defaultProvider.id}',
        },
      'providers': [
        for (final provider in filtered)
          {
            'id': provider.id,
            'name': provider.name,
            'protocol': provider.protocol.name,
            'baseUrl': '${issued.baseUrl}/p/${provider.id}',
            'models': [
              for (final m in provider.models)
                if (m.enabled) m.id,
            ],
            'modelDetails': [
              for (final m in provider.models)
                if (m.enabled)
                  {
                    'id': m.id,
                    if (m.label != null && m.label!.trim().isNotEmpty)
                      'label': m.label!.trim(),
                    if (m.contextWindow != null)
                      'contextWindow': m.contextWindow,
                    'efforts': m.effortLevels,
                    'images': m.images,
                  },
            ],
            'mainModel': provider.roles.main,
            'connected': provider.connected,
          },
      ],
    };
  }

  @override
  Map<String, Object?> configOf(String id) {
    final fromSettings = _settings?[KernelPluginManager.configKeyOf(id)];
    if (fromSettings is Map) {
      return {
        for (final MapEntry(:key, :value) in fromSettings.entries)
          if (key is String) key: value,
      };
    }
    return Map<String, Object?>.of(_memoryConfig[id] ?? const {});
  }

  @override
  Future<Map<String, String>> secretsOf(String id) async {
    final record = _find(id);
    if (record == null) return const {};
    final secrets = <String, String>{};
    for (final key in record.manifest.secretKeys) {
      try {
        final value = await _secrets.read(
          KernelPluginManager.secretKeyOf(id, key),
        );
        if (value != null && value.isNotEmpty) {
          secrets[key] = value;
        }
      } on Object {
        // Skip unreadable keychain entries; plugin checkHealth surfaces missing keys.
      }
    }
    return secrets;
  }

  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {
    final record = _find(id);
    if (record == null) return;
    final secretKeys = record.manifest.secretKeys;
    final nonSecrets = configOf(id)
      ..removeWhere((key, _) => secretKeys.contains(key));
    for (final MapEntry(:key, :value) in values.entries) {
      if (secretKeys.contains(key)) {
        final secretKey = KernelPluginManager.secretKeyOf(id, key);
        if (value == null || (value is String && value.isEmpty)) {
          await _secrets.delete(secretKey);
        } else {
          await _secrets.write(secretKey, '$value');
        }
      } else if (value == null) {
        nonSecrets.remove(key);
      } else {
        nonSecrets[key] = value;
      }
    }

    if (nonSecrets.isEmpty) {
      _memoryConfig.remove(id);
    } else {
      _memoryConfig[id] = nonSecrets;
    }
    if (_settings case final settings?) {
      await settings.update(
        KernelPluginManager.configKeyOf(id),
        nonSecrets.isEmpty ? null : nonSecrets,
      );
    }

    _loadedModels.removeWhere((key) => _matchesScope(key, record.id));
    final updatedConfig = configOf(record.id);
    final runningProcesses = [
      if (_processes[record.id] case final proc? when proc.isRunning) proc,
      for (final MapEntry(:key, :value) in _remoteProcesses.entries)
        if (key.$2 == record.id && value.isRunning) value,
    ];
    if (runningProcesses.isNotEmpty) {
      final secrets = await secretsOf(record.id);
      await Future.wait([
        for (final proc in runningProcesses)
          proc.notifyConfigUpdated(updatedConfig, secrets),
      ]);
    }
    _notify();
  }

  @override
  Future<PluginHealthCheck> checkHealth(String id) async {
    await ready;
    if (_disposed) {
      return PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: 'Plugin "$id" is not installed.',
      );
    }
    final record = _find(id);
    if (record == null) {
      return PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: 'Plugin "$id" is not installed.',
      );
    }
    var activeRecord = record;
    PluginProcess? process;
    try {
      await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) {
        return PluginHealthCheck(
          status: KernelHealthStatus.failed,
          message: 'Plugin "$id" is not installed.',
        );
      }
      final current = _find(record.id);
      if (current == null) {
        return PluginHealthCheck(
          status: KernelHealthStatus.failed,
          message: 'Plugin "$id" is not installed.',
        );
      }
      activeRecord = current;
      process = _processFor(current);
      final result = await process.request(
        'plugin/checkHealth',
        null,
        const Duration(seconds: 15),
      );
      return PluginEventCodec.decodeHealthCheck(result);
    } on PluginInstallException catch (error) {
      final tail = process?.stderrTail(20) ?? '';
      final rawDetail = error.detail?.trim();
      final detail = rawDetail != null && rawDetail.isNotEmpty
          ? _sanitizeMessage(rawDetail)
          : (tail.isEmpty ? null : tail);
      return PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: _sanitizeMessage(error.message),
        detail: detail,
        installCommand: activeRecord.manifest.cli?.installCommand,
        loginHint: activeRecord.manifest.cli?.loginHint,
      );
    } on Object catch (error) {
      final tail = process?.stderrTail(20) ?? '';
      return PluginHealthCheck(
        status: KernelHealthStatus.failed,
        message: _sanitizeMessage('$error'),
        detail: tail.isEmpty ? null : tail,
        installCommand: activeRecord.manifest.cli?.installCommand,
        loginHint: activeRecord.manifest.cli?.loginHint,
      );
    }
  }

  @override
  Future<void> probeClis() async {
    final specs = <String, PluginCliSpec>{};
    for (final entry in _catalog) {
      if (entry.cli case final cli?) specs[entry.id] = cli;
    }
    for (final record in _installed) {
      if (record.manifest.cli case final cli?) specs[record.id] = cli;
    }
    if (specs.isEmpty) return;

    final env = await _safeEnvironment();
    if (_disposed) return;
    final home = AppPaths.home(env);
    final searchDirs = _binarySearchDirs(env, home);
    final next = <String, PluginCliProbe>{};
    for (final MapEntry(:key, :value) in specs.entries) {
      final override = _configuredBinaryPath(id: key);
      final found = _findBinary(
        value.binary,
        alternates: value.alternates,
        configuredPath: override,
        home: home,
        searchDirs: searchDirs,
      );
      next[key] = PluginCliProbe(
        binary: value.binary,
        available: found != null,
        executable: found,
      );
    }
    _cliProbes = Map.unmodifiable(next);
    _notify();
  }

  @override
  Future<String> readLogs(String id) async {
    if (!KernelPluginManifest.idPattern.hasMatch(id)) return '';
    final file = File(p.join(_logsDir, 'kernel-$id.log'));
    try {
      if (await file.exists()) {
        return await file.readAsString();
      }
    } on FileSystemException {
      // Fall back to in-memory ring buffer if present.
    }
    return _processes[id]?.recentLogs.join('\n') ?? '';
  }

  @override
  String? installDirOf(String id) {
    final record = _find(id);
    return record == null ? null : _installer.installDirFor(record);
  }

  @override
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) {
    if ((host == null || host.isEmpty) &&
        !_initialized &&
        _initializing != null) {
      return ready.then((_) {
        if (_disposed) return null;
        return refreshPluginQuota(id, force: force, host: host);
      });
    }
    final record = _find(id);
    if (record == null || _disposed) return Future.value(null);
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);
    if (!force) {
      if (_quotaRefreshes[key] case final existing?) return existing;
    }
    late final Future<PluginQuotaSnapshot?> future;
    future = _refreshPluginQuota(record, force: force, host: host).whenComplete(
      () {
        if (identical(_quotaRefreshes[key], future)) {
          _quotaRefreshes.remove(key);
        }
      },
    );
    _quotaRefreshes[key] = future;
    return future;
  }

  Future<PluginQuotaSnapshot?> _refreshPluginQuota(
    InstalledPluginRecord record, {
    required bool force,
    required String? host,
  }) async {
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);
    final isRemote = host != null && host.isNotEmpty;
    _loadingQuotas.add(key);
    _quotaErrors.remove(key);
    _notifyQuota();
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(canonicalId);
      final current = _find(canonicalId);
      if (current == null || _disposed) return _quotas[key];
      final process = _processForScope(current, host);
      if (process == null) return _quotas[key];
      final snapshot = await process.getQuota(refresh: force);
      if (_disposed) return snapshot;
      if (snapshot != null) {
        _quotas[key] = snapshot;
        if (!isRemote) _scheduleSaveQuotaCache();
      }
      return snapshot ?? _quotas[key];
    } on Object catch (error) {
      if (!_isMethodUnsupported(error) && !_disposed) {
        _quotaErrors[key] = _sanitizeMessage(
          error is PluginInstallException ? error.message : '$error',
        );
      }
      return _quotas[key];
    } finally {
      _loadingQuotas.remove(key);
      _notifyQuota();
    }
  }

  @override
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) {
    if ((host == null || host.isEmpty) &&
        !_initialized &&
        _initializing != null) {
      return ready.then((_) {
        if (_disposed) return null;
        return refreshPluginAccounts(id, refresh: refresh, host: host);
      });
    }
    final record = _find(id);
    if (record == null || _disposed) return Future.value(null);
    final key = _scopeKey(record.id, host);
    if (!refresh) {
      if (_accountsRefreshes[key] case final existing?) return existing;
    }
    late final Future<PluginAccountsSnapshot?> future;
    future = _refreshPluginAccounts(record, refresh: refresh, host: host)
        .whenComplete(() {
          if (identical(_accountsRefreshes[key], future)) {
            _accountsRefreshes.remove(key);
          }
        });
    _accountsRefreshes[key] = future;
    return future;
  }

  Future<PluginAccountsSnapshot?> _refreshPluginAccounts(
    InstalledPluginRecord record, {
    required bool refresh,
    required String? host,
  }) async {
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);
    final isRemote = host != null && host.isNotEmpty;
    _loadingAccounts.add(key);
    _accountsErrors.remove(key);
    _notify();
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(canonicalId);
      final current = _find(canonicalId);
      if (current == null || _disposed) return _accounts[key];
      final process = _processForScope(current, host);
      if (process == null) return _accounts[key];
      final snapshot = await process.getAccounts(refresh: refresh);
      if (_disposed) return snapshot;
      if (snapshot != null) {
        _accounts[key] = snapshot;
        _notifyQuota();
      }
      return snapshot ?? _accounts[key];
    } on Object catch (error) {
      if (!_isMethodUnsupported(error) && !_disposed) {
        _accountsErrors[key] = _sanitizeMessage(
          error is PluginInstallException ? error.message : '$error',
        );
      }
      return _accounts[key];
    } finally {
      _loadingAccounts.remove(key);
      _notify();
    }
  }

  @override
  Future<PluginAccountActionResult> runPluginAccountAction(
    String id, {
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    final isRemote = host != null && host.isNotEmpty;
    if (!isRemote) await ready;
    if (_disposed) {
      return const PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain('Cancelled.'),
      );
    }
    final record = _find(id);
    if (record == null) {
      return PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain('Plugin "$id" is not installed.'),
      );
    }
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(canonicalId);
      if (_disposed) {
        return const PluginAccountActionResult(
          ok: false,
          message: LocalizedText.plain('Cancelled.'),
        );
      }
      final current = _find(canonicalId);
      if (current == null) {
        return PluginAccountActionResult(
          ok: false,
          message: LocalizedText.plain('Plugin "$id" is not installed.'),
        );
      }
      final process = _processForScope(current, host);
      if (process == null) {
        return const PluginAccountActionResult(
          ok: false,
          message: LocalizedText.plain(
            'Remote plugins are not configured on this host.',
          ),
        );
      }
      final result = await process.runAccountAction(
        action: action,
        accountId: accountId,
        enabled: enabled,
        label: label,
        order: order,
        strategy: strategy,
        params: params,
        cancel: cancel,
      );
      if (result.accounts case final updated?) {
        _accounts[key] = updated;
        _accountsErrors.remove(key);
        _notifyQuota();
        _notify();
      }
      if (result.openUrl case final rawUrl? when rawUrl.isNotEmpty) {
        final uri = Uri.tryParse(rawUrl);
        if (uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty) {
          unawaited(_onOpenUrl(uri).catchError((Object _) => false));
        }
      }
      final followUps = <Future<void>>[
        if (result.accounts == null && result.ok)
          refreshPluginAccounts(
            canonicalId,
            refresh: false,
            host: host,
          ).then((_) {}, onError: (Object _) {}),
        if (result.refreshStatus)
          refreshPluginStatus(
            canonicalId,
            refresh: true,
            host: host,
          ).then((_) {}, onError: (Object _) {}),
        if (result.refreshModels)
          (host != null && host.isNotEmpty
                  ? _refreshRemotePluginModels(current, host)
                  : refreshPluginModels(canonicalId))
              .catchError((Object _) {}),
        if (result.refreshQuota)
          refreshPluginQuota(
            canonicalId,
            force: true,
            host: host,
          ).then((_) {}, onError: (Object _) {}),
      ];
      if (followUps.isNotEmpty) {
        await Future.wait(followUps);
      }
      return result;
    } on RpcCancelled {
      return const PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain('Cancelled.'),
      );
    } on PluginInstallException catch (error) {
      return PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain(_sanitizeMessage(error.message)),
      );
    } on Object catch (error) {
      return PluginAccountActionResult(
        ok: false,
        message: LocalizedText.plain(_sanitizeMessage('$error')),
      );
    } finally {
      _actionProgress[key]?.remove(action);
      if (!_disposed) _notify();
    }
  }

  @override
  Future<PluginAccountSelectResult?> selectPluginAccount(
    String id, {
    String? sessionId,
    String? model,
    String? strategy,
    List<String>? exclude,
    bool peek = false,
    String? host,
  }) async {
    final isRemote = host != null && host.isNotEmpty;
    if (!isRemote) await ready;
    if (_disposed) return null;
    final record = _find(id);
    if (record == null) return null;
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return null;
      final current = _find(record.id);
      if (current == null) return null;
      final process = _processForScope(current, host);
      if (process == null) return null;
      return await process.selectAccount(
        sessionId: sessionId,
        model: model,
        strategy: strategy,
        exclude: exclude,
        peek: peek,
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) {
    if ((host == null || host.isEmpty) &&
        !_initialized &&
        _initializing != null) {
      return ready.then((_) {
        if (_disposed) return null;
        return refreshPluginStatus(id, refresh: refresh, host: host);
      });
    }
    final record = _find(id);
    if (record == null || _disposed) return Future.value(null);
    final key = _scopeKey(record.id, host);
    if (!refresh) {
      if (_statusRefreshes[key] case final existing?) return existing;
    }
    late final Future<PluginStatusPanel?> future;
    future = _refreshPluginStatus(record, refresh: refresh, host: host)
        .whenComplete(() {
          if (identical(_statusRefreshes[key], future)) {
            _statusRefreshes.remove(key);
          }
        });
    _statusRefreshes[key] = future;
    return future;
  }

  Future<PluginStatusPanel?> _refreshPluginStatus(
    InstalledPluginRecord record, {
    required bool refresh,
    required String? host,
  }) async {
    final key = _scopeKey(record.id, host);
    final isRemote = host != null && host.isNotEmpty;
    _loadingStatuses.add(key);
    _statusErrors.remove(key);
    _notify();
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(record.id);
      final current = _find(record.id);
      if (current == null || _disposed) return _statuses[key];
      final process = _processForScope(current, host);
      if (process == null) return _statuses[key];
      final panel = await process.getStatus(refresh: refresh);
      if (_disposed) return panel;
      if (panel != null) _statuses[key] = panel;
      return panel ?? _statuses[key];
    } on Object catch (error) {
      if (!_isMethodUnsupported(error) && !_disposed) {
        _statusErrors[key] = _sanitizeMessage(
          error is PluginInstallException ? error.message : '$error',
        );
      }
      return _statuses[key];
    } finally {
      _loadingStatuses.remove(key);
      _notify();
    }
  }

  @override
  Future<PluginActionResult> runPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async {
    final isRemote = host != null && host.isNotEmpty;
    if (!isRemote) await ready;
    if (_disposed) {
      return const PluginActionResult(
        ok: false,
        message: LocalizedText.plain('Cancelled.'),
      );
    }
    final record = _find(id);
    if (record == null) {
      return PluginActionResult(
        ok: false,
        message: LocalizedText.plain('Plugin "$id" is not installed.'),
      );
    }
    final canonicalId = record.id;
    final key = _scopeKey(canonicalId, host);
    try {
      if (!isRemote) await _ensureLocalRuntimeIfNeeded(canonicalId);
      if (_disposed) {
        return const PluginActionResult(
          ok: false,
          message: LocalizedText.plain('Cancelled.'),
        );
      }
      final current = _find(canonicalId);
      if (current == null) {
        return PluginActionResult(
          ok: false,
          message: LocalizedText.plain('Plugin "$id" is not installed.'),
        );
      }
      final process = _processForScope(current, host);
      if (process == null) {
        return const PluginActionResult(
          ok: false,
          message: LocalizedText.plain(
            'Remote plugins are not configured on this host.',
          ),
        );
      }
      final result = await process.runAction(
        actionId,
        params: params,
        cancel: cancel,
      );
      if (result.openUrl case final rawUrl? when rawUrl.isNotEmpty) {
        final uri = Uri.tryParse(rawUrl);
        if (uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty) {
          unawaited(_onOpenUrl(uri).catchError((Object _) => false));
        }
      }
      final followUps = <Future<void>>[
        if (result.refreshStatus)
          refreshPluginStatus(
            canonicalId,
            refresh: true,
            host: host,
          ).then((_) {}, onError: (Object _) {}),
        if (result.refreshModels)
          (host != null && host.isNotEmpty
                  ? _refreshRemotePluginModels(current, host)
                  : refreshPluginModels(canonicalId))
              .catchError((Object _) {}),
        if (result.refreshQuota)
          refreshPluginQuota(
            canonicalId,
            force: true,
            host: host,
          ).then((_) {}, onError: (Object _) {}),
      ];
      if (followUps.isNotEmpty) {
        await Future.wait(followUps);
      }
      return result;
    } on RpcCancelled {
      return const PluginActionResult(
        ok: false,
        message: LocalizedText.plain('Cancelled.'),
      );
    } on PluginInstallException catch (error) {
      return PluginActionResult(
        ok: false,
        message: LocalizedText.plain(_sanitizeMessage(error.message)),
      );
    } on Object catch (error) {
      return PluginActionResult(
        ok: false,
        message: LocalizedText.plain(_sanitizeMessage('$error')),
      );
    } finally {
      final map = _actionProgress[key];
      if (map != null && map.remove(actionId) != null) {
        if (map.isEmpty) _actionProgress.remove(key);
        _notify();
      }
    }
  }

  static (String? host, String? path) _resolveScope(String? cwd) {
    if (cwd == null || cwd.isEmpty) return (null, cwd);
    final host = RemoteLocation.hostOf(cwd);
    if (host == null) return (null, cwd);
    // All plugins run locally on desktop even for remote SSH/WSL projects;
    // do not route cwd-derived model/auxiliary/lifecycle calls to a remote
    // process or forward a raw `ssh://` URI as a local directory.
    return (null, null);
  }

  @override
  Future<String?> auxiliaryPrompt(
    String id, {
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
  }) async {
    final (host, scopedCwd) = _resolveScope(cwd);
    if (host == null) await ready;
    if (_disposed) return null;
    final record = _find(id);
    if (record == null || !record.enabled) return null;
    try {
      if (host == null) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return null;
      final current = _find(record.id);
      if (current == null || !current.enabled) return null;
      final process = _processForScope(current, host);
      if (process == null) return null;
      final res = await process.auxiliaryPrompt(
        prompt: prompt,
        systemPrompt: systemPrompt,
        model: model,
        effort: effort,
        maxTokens: maxTokens,
        cwd: scopedCwd,
        cancel: cancel,
      );
      return res?.text;
    } on RpcCancelled {
      rethrow;
    } on Object catch (error) {
      if (_isMethodUnsupported(error)) return null;
      return null;
    }
  }

  @override
  Future<void> forgetSession(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) async {
    final (host, scopedCwd) = _resolveScope(cwd);
    if (host == null) await ready;
    if (_disposed) return;
    final record = _find(id);
    if (record == null) return;
    try {
      if (host == null) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return;
      final current = _find(record.id);
      if (current == null) return;
      final process = _processForScope(current, host);
      if (process == null) return;
      await process.forgetSession(
        sessionId: sessionId,
        remoteSessionId: remoteSessionId,
        cwd: scopedCwd,
      );
    } on Object {
      // Best-effort cleanup.
    }
  }

  @override
  Future<Map<String, Object?>?> restoreSwarm(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) async {
    final (host, scopedCwd) = _resolveScope(cwd);
    if (host == null) await ready;
    if (_disposed) return null;
    final record = _find(id);
    if (record == null) return null;
    try {
      if (host == null) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return null;
      final current = _find(record.id);
      if (current == null) return null;
      final process = _processForScope(current, host);
      if (process == null) return null;
      return await process.restoreSwarm(
        sessionId: sessionId,
        remoteSessionId: remoteSessionId,
        cwd: scopedCwd,
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<List<Map<String, Object?>>> readSwarmTranscript(
    String id, {
    required String conversationId,
    String? cwd,
  }) async {
    final (host, scopedCwd) = _resolveScope(cwd);
    if (host == null) await ready;
    if (_disposed) return const [];
    final record = _find(id);
    if (record == null) return const [];
    try {
      if (host == null) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return const [];
      final current = _find(record.id);
      if (current == null) return const [];
      final process = _processForScope(current, host);
      if (process == null) return const [];
      return await process.readSwarmTranscript(
        conversationId: conversationId,
        cwd: scopedCwd,
      );
    } on Object {
      return const [];
    }
  }

  @override
  Future<void> warmPlugin(String id, {String? cwd}) async {
    final (host, scopedCwd) = _resolveScope(cwd);
    if (host == null) await ready;
    if (_disposed) return;
    final record = _find(id);
    if (record == null || !record.enabled) return;
    try {
      if (host == null) await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return;
      final current = _find(record.id);
      if (current == null || !current.enabled) return;
      final process = _processForScope(current, host);
      if (process == null) return;
      await process.warm(cwd: scopedCwd);
    } on Object {
      // Best-effort warmup.
    }
  }

  @override
  Future<Map<String, Object?>?> exportLocalCredentials(String id) async {
    await ready;
    if (_disposed) return null;
    final record = _find(id);
    if (record == null) return null;
    try {
      await _ensureLocalRuntimeIfNeeded(record.id);
      if (_disposed) return null;
      final current = _find(record.id);
      if (current == null) return null;
      return await _processFor(current).exportLocalCredentials();
    } on Object {
      return null;
    }
  }

  @override
  Future<void> disposeAll() async {
    final processes = [..._processes.values, ..._remoteProcesses.values];
    _processes.clear();
    _remoteProcesses.clear();
    await Future.wait([for (final proc in processes) proc.stop()]);
    try {
      await remoteBridge?.dispose();
    } on Object {
      // Best-effort remote bridge shutdown.
    }
    await _cacheWrite;
    await _quotaCacheWrite;
  }

  // --- Internals -------------------------------------------------------------

  static String _scopeKey(String id, String? host) =>
      host == null || host.isEmpty ? id : '$host\x00$id';

  String _canonicalId(String id) => _find(id)?.id ?? id;

  static bool _matchesScope(String key, String canonicalId) =>
      key == canonicalId || key.endsWith('\x00$canonicalId');

  bool _clearModelState(String canonicalId, {bool includeCache = false}) {
    bool match(String key) => _matchesScope(key, canonicalId);
    _loadedModels.removeWhere(match);
    _modelLoadErrors.removeWhere((k, _) => match(k));
    if (!includeCache) return false;
    final removedLocalCache =
        _cachedModels.containsKey(canonicalId) ||
        _cachedEfforts.containsKey(canonicalId) ||
        _cachedContexts.containsKey(canonicalId) ||
        _cachedFast.containsKey(canonicalId);
    _cachedModels.removeWhere((k, _) => match(k));
    _cachedEfforts.removeWhere((k, _) => match(k));
    _cachedContexts.removeWhere((k, _) => match(k));
    _cachedFast.removeWhere((k, _) => match(k));
    _loadingModels.removeWhere(match);
    return removedLocalCache;
  }

  void _clearScopedState(String canonicalId) {
    bool matches(String key) => _matchesScope(key, canonicalId);
    _quotas.removeWhere((k, _) => matches(k));
    _quotaErrors.removeWhere((k, _) => matches(k));
    _loadingQuotas.removeWhere(matches);
    _accounts.removeWhere((k, _) => matches(k));
    _accountsErrors.removeWhere((k, _) => matches(k));
    _loadingAccounts.removeWhere(matches);
    _statuses.removeWhere((k, _) => matches(k));
    _statusErrors.removeWhere((k, _) => matches(k));
    _loadingStatuses.removeWhere(matches);
    _actionProgress.removeWhere((k, _) => matches(k));
    clearPluginTaskState(canonicalId);
  }

  Future<void> _ensureLocalRuntimeIfNeeded(String pluginId) async {
    await ready;
    if (_channelFactoryFor?.call(pluginId) != null) return;
    await _ensureRuntime();
  }

  static final _unsupportedMethodPattern = RegExp(
    r'no such method|method not (?:found|supported)|not implemented',
    caseSensitive: false,
  );

  static bool _isMethodUnsupported(Object error) =>
      error is RemoteException &&
      _unsupportedMethodPattern.hasMatch(error.message);

  Future<BunInstall> _ensureRuntime({
    void Function(double progress)? onProgress,
  }) async {
    try {
      return await bun.ensureInstalled(onProgress: onProgress);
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

  static final _bunWordPattern = RegExp(
    r'(?:^|[^a-z0-9])(?:bunx?(?:$|[^a-z0-9])|--ignore-scripts(?:$|[^a-z0-9-]))',
    caseSensitive: false,
  );

  static String _sanitizeMessage(String raw) {
    final trimmed = raw
        .replaceFirst(RegExp(r'^Bad state:\s*'), '')
        .replaceFirst(RegExp(r'^Unsupported operation:\s*'), '')
        .trim();
    if (_bunWordPattern.hasMatch(trimmed)) {
      return 'Could not prepare the plugin runtime.';
    }
    return trimmed.isEmpty ? 'Could not complete the operation.' : trimmed;
  }

  Future<Map<String, String>> _safeEnvironment() async {
    try {
      return await _environment();
    } on Object {
      return Platform.environment;
    }
  }

  InstalledPluginRecord? _find(String id) {
    for (final record in _installed) {
      if (record.id == id) return record;
    }
    for (final record in _installed) {
      if (record.manifest.legacyKernelIds.contains(id)) return record;
    }
    return null;
  }

  CatalogEntry? _findCatalog(String id) {
    for (final entry in _catalog) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  void _upsertRecord(InstalledPluginRecord record) {
    final index = _installed.indexWhere((item) => item.id == record.id);
    if (index >= 0) {
      _installed[index] = record;
    } else {
      _installed.add(record);
    }
    _enabledPluginsCache = null;
    invalidatePluginIconCache(_installer.installDirFor(record));
  }

  Future<void> _loadInstalled() async {
    final loaded = <InstalledPluginRecord>[];
    var loadedGeneration = 0;
    try {
      if (await _installedFile.exists()) {
        final decoded = jsonDecode(await _installedFile.readAsString());
        if (decoded is Map && decoded['registryGeneration'] is int) {
          final storedApi = decoded['registryHostApi'];
          final gen = decoded['registryGeneration'] as int;
          if (gen > 0 && (storedApi == null || storedApi == _hostApi)) {
            loadedGeneration = gen;
          }
        }
        final list = switch (decoded) {
          final List items => items,
          {'plugins': final List items} => items,
          _ => const <Object?>[],
        };
        for (final item in list) {
          if (item is! Map) continue;
          try {
            loaded.add(InstalledPluginRecord.fromJson(item));
          } on FormatException {
            // Skip malformed entries rather than breaking startup.
          }
        }
      }
    } on Object {
      // Missing or unreadable installed.json starts empty.
    }
    _installed
      ..clear()
      ..addAll(loaded);
    _lastRegistryGeneration = loadedGeneration;
    _enabledPluginsCache = null;
  }

  Future<void> _saveInstalled() async {
    await Directory(kernelsDirPath).create(recursive: true);
    final payload = {
      'version': 1,
      if (_lastRegistryGeneration > 0) ...{
        'registryHostApi': _hostApi,
        'registryGeneration': _lastRegistryGeneration,
      },
      'plugins': [for (final record in _installed) record.toJson()],
    };
    await writeFileAtomically(
      _installedFile,
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
  }

  Future<void> _loadModelsCache() async {
    _cachedModels.clear();
    _cachedEfforts.clear();
    _cachedContexts.clear();
    _cachedFast.clear();
    _loadedModels.clear();
    try {
      if (!await _modelsCacheFile.exists()) return;
      final decoded = jsonDecode(await _modelsCacheFile.readAsString());
      if (decoded is! Map) return;
      final plugins = decoded['plugins'];
      if (plugins is! Map) return;
      for (final MapEntry(:key, :value) in plugins.entries) {
        if (key is! String || key.contains('\x00') || value is! Map) continue;
        final rawModels = value['models'];
        final models = <KernelOption>[
          if (rawModels is List)
            for (final item in rawModels)
              ?PluginEventCodec.decodeOption(
                item,
                defaultIcon: Icons.hub_outlined,
              ),
        ];
        final efforts = <String, List<KernelOption>>{};
        final rawEfforts = value['efforts'];
        if (rawEfforts is Map) {
          for (final MapEntry(key: modelKey, value: list)
              in rawEfforts.entries) {
            if (modelKey is! String || list is! List) continue;
            final opts = [
              for (final item in list)
                ?PluginEventCodec.decodeOption(
                  item,
                  defaultIcon: Icons.speed_rounded,
                ),
            ];
            if (opts.isNotEmpty) {
              efforts[modelKey] = List.unmodifiable(opts);
            }
          }
        }
        final contexts = <String, List<KernelOption>>{};
        final rawContexts = value['contexts'];
        if (rawContexts is Map) {
          for (final MapEntry(key: modelKey, value: list)
              in rawContexts.entries) {
            if (modelKey is! String || list is! List) continue;
            final opts = [
              for (final item in list)
                ?PluginEventCodec.decodeOption(
                  item,
                  defaultIcon: Icons.notes_rounded,
                ),
            ];
            if (opts.isNotEmpty) {
              contexts[modelKey] = List.unmodifiable(opts);
            }
          }
        }
        final fast = <String, List<KernelOption>>{};
        final rawFast = value['fast'];
        if (rawFast is Map) {
          for (final MapEntry(key: modelKey, value: list) in rawFast.entries) {
            if (modelKey is! String || list is! List) continue;
            final opts = [
              for (final item in list)
                ?PluginEventCodec.decodeOption(
                  item,
                  defaultIcon: Icons.bolt_rounded,
                ),
            ];
            fast[modelKey] = List.unmodifiable(opts);
          }
        }
        if (models.isNotEmpty) {
          _cachedModels[key] = List.unmodifiable(models);
        }
        if (efforts.isNotEmpty) {
          _cachedEfforts[key] = Map.unmodifiable(efforts);
        }
        if (contexts.isNotEmpty) {
          _cachedContexts[key] = Map.unmodifiable(contexts);
        }
        if (fast.isNotEmpty) {
          _cachedFast[key] = Map.unmodifiable(fast);
        }
      }
    } on Object {
      // Missing or corrupt cache is ignored and rebuilt lazily.
    }
  }

  void _scheduleSaveModelsCache() {
    _cacheWrite = _cacheWrite.then((_) => _saveModelsCacheNow());
  }

  Future<void> _saveModelsCacheNow() async {
    try {
      final ids = {
        for (final key in _cachedModels.keys)
          if (!key.contains('\x00')) key,
        for (final key in _cachedEfforts.keys)
          if (!key.contains('\x00')) key,
        for (final key in _cachedContexts.keys)
          if (!key.contains('\x00')) key,
        for (final key in _cachedFast.keys)
          if (!key.contains('\x00')) key,
      };
      final plugins = <String, Object?>{
        for (final id in ids)
          id: {
            if (_cachedModels[id] case final models? when models.isNotEmpty)
              'models': [for (final m in models) _encodeOption(m)],
            if (_cachedEfforts[id] case final efforts? when efforts.isNotEmpty)
              'efforts': {
                for (final MapEntry(:key, :value) in efforts.entries)
                  key: [for (final o in value) _encodeOption(o)],
              },
            if (_cachedContexts[id] case final contexts?
                when contexts.isNotEmpty)
              'contexts': {
                for (final MapEntry(:key, :value) in contexts.entries)
                  key: [for (final o in value) _encodeOption(o)],
              },
            if (_cachedFast[id] case final fast? when fast.isNotEmpty)
              'fast': {
                for (final MapEntry(:key, :value) in fast.entries)
                  key: [for (final o in value) _encodeOption(o)],
              },
          },
      };
      await Directory(kernelsDirPath).create(recursive: true);
      final payload = {'version': 1, 'plugins': plugins};
      await writeFileAtomically(
        _modelsCacheFile,
        '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
      );
    } on Object {
      // Best-effort cache persistence.
    }
  }

  static Map<String, Object?> _encodeOption(KernelOption option) => {
    'id': option.id,
    'label': option.label,
    if (option.description.isNotEmpty) 'description': option.description,
    if (option.caution) 'caution': true,
    if (option.group case final group?)
      'group': {
        'id': group.id,
        'label': group.label,
        if (group.warning != null) 'warning': group.warning,
      },
  };

  static bool _effortMapsEqual(
    Map<String, List<KernelOption>>? a,
    Map<String, List<KernelOption>> b,
  ) {
    if (a == null || a.length != b.length) return false;
    for (final MapEntry(:key, :value) in b.entries) {
      if (!a.containsKey(key) || !listEquals(a[key], value)) return false;
    }
    return true;
  }

  Future<void> _loadQuotaCache() async {
    _quotas.clear();
    try {
      if (!await _quotaCacheFile.exists()) return;
      final decoded = jsonDecode(await _quotaCacheFile.readAsString());
      if (decoded is! Map) return;
      final plugins = decoded['plugins'];
      if (plugins is! Map) return;
      for (final MapEntry(:key, :value) in plugins.entries) {
        if (key is! String) continue;
        final snapshot = PluginQuotaSnapshot.tryFromJson(value);
        if (snapshot != null) _quotas[key] = snapshot;
      }
    } on Object {
      // Missing or corrupt cache is ignored and rebuilt lazily.
    }
  }

  void _scheduleSaveQuotaCache() {
    _quotaCacheWrite = _quotaCacheWrite.then((_) => _saveQuotaCacheNow());
  }

  Future<void> _saveQuotaCacheNow() async {
    try {
      final plugins = <String, Object?>{
        for (final MapEntry(:key, :value) in _quotas.entries)
          if (!key.contains('\x00')) key: value.toJson(),
      };
      await Directory(kernelsDirPath).create(recursive: true);
      final payload = {'version': 1, 'plugins': plugins};
      await writeFileAtomically(
        _quotaCacheFile,
        '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
      );
    } on Object {
      // Best-effort cache persistence.
    }
  }

  PluginProcess? _processForScope(InstalledPluginRecord record, String? host) {
    if (host == null || host.isEmpty) return _processFor(record);
    if (remoteBridge == null) return null;
    return _remoteProcessFor(host, record);
  }

  PluginProcess _processFor(InstalledPluginRecord record) {
    return _processes.putIfAbsent(record.id, () {
      final dir = _installer.installDirFor(record);
      final factoryOverride = _channelFactoryFor?.call(record.id);
      return PluginProcess(
        pluginId: record.id,
        pluginDir: dir,
        entryPath: record.manifest.entry,
        channelFactory: factoryOverride,
        resolveBun: factoryOverride == null
            ? () async => (await _ensureRuntime()).executable
            : null,
        resolveRuntime: factoryOverride == null
            ? () async {
                final paths = await _assets.ensureExtracted();
                if (paths == null) {
                  throw StateError(
                    'Plugin host runtime assets are missing from this build.',
                  );
                }
                return paths;
              }
            : null,
        dataDir: _dataDir,
        pluginDataDir: _installer.dataDirFor(record.id),
        logsDir: _logsDir,
        readConfig: () => configOf(record.id),
        readSecrets: () => secretsOf(record.id),
        readLocale: _readLocale,
        readEnvironment: _environment,
        readProxyEnvironment: _proxyEnvironment,
        onOpenUrl: _onOpenUrl,
        onGetSecret: (key) =>
            _secrets.read(KernelPluginManager.kvSecretKeyOf(record.id, key)),
        onSetSecret: (key, value) => _secrets.write(
          KernelPluginManager.kvSecretKeyOf(record.id, key),
          value,
        ),
        onDeleteSecret: (key) =>
            _secrets.delete(KernelPluginManager.kvSecretKeyOf(record.id, key)),
        onPromptInput: (request) =>
            promptInputHandler?.call(request) ?? Future.value(null),
        onPromptForm: (request) =>
            promptFormHandler?.call(request) ?? Future.value(null),
        onModelProxy: ({required bool prompt}) =>
            resolveModelProxy(record.id, prompt: prompt, isRemote: false),
        onActionProgress: (progress) =>
            _recordActionProgress(record.id, null, progress),
        onQuotaUpdated: (snapshot) =>
            _recordQuotaUpdated(record.id, null, snapshot),
        onAccountsUpdated: (snapshot) =>
            _recordAccountsUpdated(record.id, null, snapshot),
        onStatusUpdated: (panel) =>
            _recordStatusUpdated(record.id, null, panel),
        onModelsUpdated: (result) => recordPluginModels(
          record.id,
          result.models,
          efforts: result.allEffortsByModel,
          contexts: result.allContextsByModel,
          fast: result.allFastByModel,
        ),
        onCapabilities: (caps) {
          _liveCapabilities[record.id] = caps;
        },
      );
    });
  }

  PluginProcess _remoteProcessFor(String host, InstalledPluginRecord record) {
    final bridge = remoteBridge;
    if (bridge == null) {
      throw StateError('Remote plugins are not configured on this host.');
    }
    return _remoteProcesses.putIfAbsent((host, record.id), () {
      return PluginProcess(
        pluginId: record.id,
        pluginDir: '',
        entryPath: record.manifest.entry,
        remoteLauncher: () => bridge.openChannel(host, record.id),
        pluginDataDir: _installer.dataDirFor(record.id),
        logsDir: _logsDir,
        readConfig: () => configOf(record.id),
        readSecrets: () => secretsOf(record.id),
        readLocale: _readLocale,
        onOpenUrl: _onOpenUrl,
        onGetSecret: (key) =>
            _secrets.read(KernelPluginManager.kvSecretKeyOf(record.id, key)),
        onSetSecret: (key, value) => _secrets.write(
          KernelPluginManager.kvSecretKeyOf(record.id, key),
          value,
        ),
        onDeleteSecret: (key) =>
            _secrets.delete(KernelPluginManager.kvSecretKeyOf(record.id, key)),
        onPromptInput: (request) =>
            promptInputHandler?.call(request) ?? Future.value(null),
        onPromptForm: (request) =>
            promptFormHandler?.call(request) ?? Future.value(null),
        onModelProxy: ({required bool prompt}) =>
            resolveModelProxy(record.id, prompt: prompt, isRemote: true),
        onDownloadAsset: (request) => bridge.downloadAsset(host, request),
        onForwardLoopback: (port) => bridge.forwardLoopback(host, port),
        onCloseLoopback: bridge.closeLoopback,
        onReadLocalCredentials: () => exportLocalCredentials(record.id),
        onActionProgress: (progress) =>
            _recordActionProgress(record.id, host, progress),
        onQuotaUpdated: (snapshot) =>
            _recordQuotaUpdated(record.id, host, snapshot),
        onAccountsUpdated: (snapshot) =>
            _recordAccountsUpdated(record.id, host, snapshot),
        onStatusUpdated: (panel) =>
            _recordStatusUpdated(record.id, host, panel),
        onModelsUpdated: (result) => recordPluginModels(
          record.id,
          result.models,
          efforts: result.allEffortsByModel,
          contexts: result.allContextsByModel,
          fast: result.allFastByModel,
          host: host,
        ),
        onCapabilities: (caps) {
          _liveCapabilities[record.id] = caps;
        },
      );
    });
  }

  Future<void> _refreshRemotePluginModels(
    InstalledPluginRecord record,
    String host,
  ) async {
    if (_disposed) return;
    final process = _processForScope(record, host);
    if (process == null) return;
    try {
      await process.ensureStarted();
      if (_disposed) return;
      final rpcResult = await process.getModels(
        refresh: true,
        timeout: modelRefreshTimeout,
      );
      if (_disposed || rpcResult == null) return;
      final key = _scopeKey(record.id, host);
      final efforts = rpcResult.allEffortsByModel;
      final contexts = rpcResult.allContextsByModel;
      final fast = rpcResult.allFastByModel;
      if (rpcResult.models.isNotEmpty ||
          efforts.isNotEmpty ||
          contexts.isNotEmpty ||
          fast.isNotEmpty) {
        recordPluginModels(
          record.id,
          rpcResult.models,
          efforts: efforts,
          contexts: contexts,
          fast: fast,
          host: host,
        );
      } else {
        _loadedModels.add(key);
        _modelLoadErrors.remove(key);
        _notify();
      }
    } on Object {
      // Best-effort follow-up after remote plugin action.
    }
  }

  void _recordActionProgress(
    String pluginId,
    String? host,
    PluginActionProgress progress,
  ) {
    if (_disposed) return;
    final key = _scopeKey(pluginId, host);
    final map = _actionProgress.putIfAbsent(key, () => {});
    map[progress.actionId] = progress;
    _notify();
  }

  void _recordQuotaUpdated(
    String pluginId,
    String? host,
    PluginQuotaSnapshot? snapshot,
  ) {
    if (_disposed) return;
    final key = _scopeKey(pluginId, host);
    if (snapshot == null) {
      _quotas.remove(key);
    } else {
      _quotas[key] = snapshot;
    }
    _quotaErrors.remove(key);
    if (host == null || host.isEmpty) _scheduleSaveQuotaCache();
    _notifyQuota();
  }

  void _recordAccountsUpdated(
    String pluginId,
    String? host,
    PluginAccountsSnapshot? snapshot,
  ) {
    if (_disposed) return;
    final key = _scopeKey(pluginId, host);
    if (snapshot == null) {
      _accounts.remove(key);
    } else {
      _accounts[key] = snapshot;
    }
    _accountsErrors.remove(key);
    _notifyQuota();
    _notify();
  }

  void _recordStatusUpdated(
    String pluginId,
    String? host,
    PluginStatusPanel panel,
  ) {
    if (_disposed) return;
    final key = _scopeKey(pluginId, host);
    _statuses[key] = panel;
    _statusErrors.remove(key);
    _notify();
  }

  Future<void> _stopAndDropProcess(String id, {String? reason}) async {
    final toStop = <PluginProcess>[];
    if (_processes.remove(id) case final local?) {
      toStop.add(local);
    }
    final remoteKeys = [
      for (final key in _remoteProcesses.keys)
        if (key.$2 == id) key,
    ];
    for (final key in remoteKeys) {
      if (_remoteProcesses.remove(key) case final remote?) {
        toStop.add(remote);
      }
    }
    if (toStop.isNotEmpty) {
      await Future.wait([for (final proc in toStop) proc.stop(reason: reason)]);
    }
  }

  String? _configuredBinaryPath({required String? id}) {
    if (id == null) return null;
    final cfg = configOf(id);
    final raw = cfg['binaryPath'] ?? cfg['command'];
    return raw is String && raw.trim().isNotEmpty ? raw.trim() : null;
  }

  static List<String> _binarySearchDirs(Map<String, String> env, String home) {
    final isWindows = Platform.isWindows;
    final separator = isWindows ? ';' : ':';
    final pathValue = env['PATH'] ?? env['Path'] ?? '';
    return [
      for (final dir in pathValue.split(separator))
        if (dir.trim().isNotEmpty) dir.trim(),
      if (isWindows) ...[
        if (env['APPDATA'] case final appData? when appData.isNotEmpty)
          p.join(appData, 'npm'),
        if (home.isNotEmpty) ...[
          p.join(home, '.bun', 'bin'),
          p.join(home, '.local', 'bin'),
          p.join(home, '.cargo', 'bin'),
        ],
      ] else ...[
        if (home.isNotEmpty) ...[
          '$home/.local/bin',
          '$home/.bun/bin',
          '$home/.npm-global/bin',
          '$home/.cargo/bin',
        ],
        '/opt/homebrew/bin',
        '/usr/local/bin',
      ],
    ];
  }

  static String? _findBinary(
    String binary, {
    required List<String> alternates,
    required String? configuredPath,
    required String home,
    required List<String> searchDirs,
  }) {
    final names = [binary, ...alternates];
    final extensions = Platform.isWindows
        ? const ['', '.exe', '.cmd', '.bat']
        : const [''];
    if (configuredPath != null) {
      final isExplicitPath =
          configuredPath.contains('/') ||
          configuredPath.contains('\\') ||
          configuredPath.startsWith('~');
      if (isExplicitPath) {
        final expanded = home.isEmpty
            ? configuredPath
            : expandDataDirectory(configuredPath, home);
        return File(expanded).existsSync() ? expanded : null;
      }
      // Treat non-path command names (e.g. `my-acp`) as PATH lookups too.
      names.insert(0, configuredPath);
    }
    for (final name in names) {
      for (final dir in searchDirs) {
        for (final ext in extensions) {
          final candidate = p.join(dir, '$name$ext');
          if (File(candidate).existsSync()) return candidate;
        }
      }
    }
    return null;
  }
}

class _QuotaNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}
