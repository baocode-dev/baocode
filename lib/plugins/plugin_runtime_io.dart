import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../kernel/kernel_registry.dart';
import '../kernel/plugin/plugin_kernel.dart';
import '../models/model_runtime.dart'
    show openPluginLoopbackAuth, setModelPluginBridge;
import '../models/secret_store.dart';
import '../platform/data_dir.dart';
import '../platform/event_log.dart';
import '../remote/remote_plugin_env.dart';
import '../settings/user_settings.dart';
import 'plugin_models.dart';

/// [PluginSecretStore] backed by BaoCode's [SecretStore], strictly namespaced
/// as `plugin:<pluginId>:<key>` so plugins can never read or overwrite host
/// provider credentials (`provider.<id>`) or another plugin's secrets.
class ScopedPluginSecretStore implements PluginSecretStore {
  ScopedPluginSecretStore([SecretStore? store]) : _store = store;

  final SecretStore? _store;

  SecretStore get _effective => _store ?? SecretStore.instance;

  static final _pluginIdPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');

  /// Computes the isolated keychain key `plugin:<pluginId>:<key>`.
  static String scopedKey(String pluginId, String key) {
    if (!_pluginIdPattern.hasMatch(pluginId)) {
      throw ArgumentError.value(pluginId, 'pluginId', 'Invalid plugin id');
    }
    if (key.isEmpty) {
      throw ArgumentError.value(key, 'key', 'Secret key must not be empty');
    }
    return 'plugin:$pluginId:$key';
  }

  @override
  Future<String?> get(String pluginId, String key) =>
      _effective.read(scopedKey(pluginId, key));

  @override
  Future<void> set(String pluginId, String key, String value) =>
      _effective.write(scopedKey(pluginId, key), value);

  @override
  Future<void> delete(String pluginId, String key) =>
      _effective.delete(scopedKey(pluginId, key));
}

/// Persistent per-plugin JSON state store located at
/// `<stateDir>/<pluginId>.json`.
class FilePluginStateStore implements PluginStateStore {
  FilePluginStateStore(this._directory);

  final String Function() _directory;
  final Map<String, Future<void>> _writeChains = {};

  static final _pluginIdPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');

  File _fileFor(String pluginId) {
    if (!_pluginIdPattern.hasMatch(pluginId)) {
      throw ArgumentError.value(pluginId, 'pluginId', 'Invalid plugin id');
    }
    return File(p.join(_directory(), '$pluginId.json'));
  }

  Future<Map<String, Object?>> _readMap(File file) async {
    if (!file.existsSync()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        };
      }
    } on Object {
      // Corrupt or truncated state file: treat as empty.
    }
    return {};
  }

  @override
  Future<Object?> get(String pluginId, String key) async {
    await _writeChains[pluginId];
    final map = await _readMap(_fileFor(pluginId));
    return map[key];
  }

  @override
  Future<void> set(String pluginId, String key, Object? value) {
    final prev = _writeChains[pluginId] ?? Future<void>.value();
    final next = prev.then((_) async {
      final file = _fileFor(pluginId);
      final map = await _readMap(file);
      if (value == null) {
        map.remove(key);
      } else {
        map[key] = value;
      }
      await file.parent.create(recursive: true);
      await writeFileAtomically(file, '${jsonEncode(map)}\n');
    });
    late final Future<void> tracked;
    tracked = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_writeChains[pluginId], tracked)) {
        _writeChains.remove(pluginId);
      }
    });
    _writeChains[pluginId] = tracked;
    return next;
  }

  /// Waits until every in-flight state write across all plugins has been
  /// flushed to disk.
  Future<void> flush() async {
    while (_writeChains.isNotEmpty) {
      final pending = List<Future<void>>.of(_writeChains.values);
      await Future.wait(pending);
    }
  }
}

/// Global BaoCode plugin runtime managing the resident [PluginHost], secret
/// isolation, OAuth loopback callbacks, live settings hot-reload, local
/// installation, and automatic synchronization with [KernelRegistry] and
/// `lib/models/model_runtime.dart`.
class PluginRuntime implements PluginController {
  PluginRuntime({
    String? Function()? bundledPluginsDir,
    String Function()? pluginsDir,
    String Function()? stateDir,
    List<String> extraSearchDirs = const [],
    bool? includeBundledPlugins,
    this._secretStore,
    this._bunRuntime,
    this._hostScriptPath,
    this._openLoopback,
    this._onModelBridgeChanged,
    this._proxyEndpoint,
    this._executionEnvironmentResolver,
    this.syncKernelRegistry = true,
  }) : _bundledPluginsDir =
           bundledPluginsDir ??
           ((includeBundledPlugins ?? pluginsDir == null)
               ? defaultBundledPluginsDir
               : null),
       _pluginsDir = pluginsDir ?? (() => DataDirectory.current.pluginsDir),
       _stateDir =
           stateDir ??
           (() => p.join(DataDirectory.current.stateDir, 'plugins')),
       _extraSearchDirs = List.unmodifiable(extraSearchDirs);

  /// The app-wide singleton mounted by `main.dart`.
  static PluginRuntime instance = PluginRuntime();

  /// Settings keys read from `settings.json` when present.
  static const disabledSettingKey = 'plugins.disabled';
  static const configSettingKey = 'plugins.config';
  static const registryUrlSettingKey = 'plugins.registryUrl';

  /// Optional environment variable overriding the bundled plugins directory.
  static const bundledPluginsEnvVar = 'BAOCODE_BUNDLED_PLUGINS_DIR';

  static final _pluginIdPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');

  /// Locates the bundled `plugins/` directory shipped with BaoCode
  /// (containing default equal-privilege plugins such as `claude-code`,
  /// `antigravity-acp`, and `codex`), or returns `null` if none exists.
  static String? defaultBundledPluginsDir({
    Map<String, String>? environment,
    String? executable,
    String? current,
  }) {
    final env = environment ?? Platform.environment;
    final envOverride = env[bundledPluginsEnvVar]?.trim();
    if (envOverride != null &&
        envOverride.isNotEmpty &&
        Directory(envOverride).existsSync()) {
      return p.normalize(p.absolute(envOverride));
    }

    final exePath = executable ?? Platform.resolvedExecutable;
    final exeDir = p.dirname(exePath);
    final cwd = current ?? Directory.current.path;
    final candidates = <String>[
      // macOS .app bundle: Contents/MacOS/<exe> -> Contents/Resources/plugins
      p.normalize(p.join(exeDir, '..', 'Resources', 'plugins')),
      // Linux / Windows desktop bundle next to executable or data/
      p.normalize(p.join(exeDir, 'data', 'plugins')),
      p.normalize(p.join(exeDir, 'plugins')),
      // Debug / Profile builds launched via `flutter run` have CWD = `/`,
      // while the executable sits under `<repo>/build/...`.
      for (var dir = exeDir, i = 0; i < 10; dir = p.dirname(dir), i++)
        if (p.basename(dir) == 'build')
          p.normalize(p.join(p.dirname(dir), 'plugins')),
      // Source checkout during development / integration runs
      p.normalize(p.join(cwd, 'plugins')),
    ];
    for (final candidate in candidates) {
      if (Directory(candidate).existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  final String? Function()? _bundledPluginsDir;
  final String Function() _pluginsDir;
  final String Function() _stateDir;
  final List<String> _extraSearchDirs;
  final SecretStore? _secretStore;
  final BunRuntime? _bunRuntime;
  final String? _hostScriptPath;
  final LoopbackAuthHandler? _openLoopback;
  final void Function(ModelPluginBridge? bridge)? _onModelBridgeChanged;
  final PluginProxyEndpointResolver? _proxyEndpoint;
  final PluginExecutionEnvironmentResolver? _executionEnvironmentResolver;
  final bool syncKernelRegistry;

  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  PluginHost? _host;
  FilePluginStateStore? _stateStore;
  UserSettings? _attachedSettings;
  Set<String> _disabledIds = const {};
  Map<String, Map<String, Object?>> _pluginConfigs = const {};
  String _lastSettingsSignature = '';
  Set<String> _bundledIds = const {};
  List<ManagedPlugin> _managedPlugins = const [];
  final Map<String, String> _manifestErrors = {};
  String? _lastError;
  bool _isReloading = false;
  bool _started = false;
  StreamSubscription<PluginRegistrySnapshot>? _registrySub;
  StreamSubscription<PluginHostState>? _stateSub;
  Future<void>? _initFlight;
  Future<void> _serialOp = Future<void>.value();
  bool _disposed = false;

  @override
  Listenable get changes => _revision;

  @override
  bool get supported => true;

  /// Whether [start] or [initialize] has been invoked on this runtime.
  bool get isStarted => _started;

  /// The managed [PluginHost], created on [initialize].
  PluginHost? get host => _host;

  /// Whether the Bun plugin host process is currently running.
  bool get isRunning => _host?.isRunning ?? false;

  /// Whether plugin discovery found at least one enabled plugin.
  bool get hasEnabledPlugins => _host?.hasEnabledPlugins ?? false;

  /// Last discovered plugins from disk.
  List<DiscoveredPlugin> get discoveredPlugins =>
      _host?.discoveredPlugins ?? const [];

  @override
  List<ManagedPlugin> get managedPlugins => _managedPlugins;

  @override
  bool get isReloading => _isReloading;

  @override
  String? get lastError => _lastError;

  @override
  Map<String, String> get manifestErrors => Map.unmodifiable(_manifestErrors);

  @override
  String? get userPluginsDir {
    final dir = _pluginsDir().trim();
    return dir.isEmpty ? null : p.normalize(p.absolute(dir));
  }

  @override
  String? get bundledPluginsDir {
    final dir = _bundledPluginsDir?.call()?.trim();
    return dir == null || dir.isEmpty ? null : p.normalize(p.absolute(dir));
  }

  @override
  String? get registryUrl {
    final settings = _effectiveSettings;
    final raw = settings?[registryUrlSettingKey];
    if (raw is String && raw.trim().isNotEmpty) {
      return raw.trim();
    }
    return null;
  }

  @override
  PluginHostStatus get status {
    if (_lastError != null && !isRunning) return PluginHostStatus.error;
    if (_isReloading) return PluginHostStatus.restarting;
    return switch (_host?.state) {
      PluginHostState.running => PluginHostStatus.running,
      PluginHostState.starting => PluginHostStatus.starting,
      PluginHostState.restarting => PluginHostStatus.restarting,
      PluginHostState.failed => PluginHostStatus.error,
      PluginHostState.stopped ||
      PluginHostState.disposed ||
      null => PluginHostStatus.idle,
    };
  }

  UserSettings? get _effectiveSettings {
    if (_attachedSettings != null) return _attachedSettings;
    try {
      return SettingsFiles.instance.settings;
    } on Object {
      return null;
    }
  }

  void _notify() {
    if (!_disposed) {
      _revision.value++;
    }
  }

  void _attachSettings(UserSettings? settings) {
    if (settings == null || identical(_attachedSettings, settings)) return;
    _attachedSettings?.removeListener(_onSettingsFileChanged);
    _attachedSettings = settings;
    _lastSettingsSignature = _computeSettingsSignature(settings);
    settings.addListener(_onSettingsFileChanged);
  }

  static String _computeSettingsSignature(UserSettings? settings) {
    if (settings == null) return '';
    return jsonEncode([
      settings[disabledSettingKey],
      settings[configSettingKey],
      settings[registryUrlSettingKey],
    ]);
  }

  void _onSettingsFileChanged() {
    if (_disposed) return;
    final settings = _attachedSettings;
    if (settings == null) return;
    final nextSig = _computeSettingsSignature(settings);
    if (nextSig == _lastSettingsSignature) return;
    _lastSettingsSignature = nextSig;

    // If only registryUrl changed, notify UI without restarting Bun.
    final nextDisabled = _readDisabledIds(settings);
    final nextConfigs = _readPluginConfigs(settings);
    final runtimeChanged =
        !setEquals(nextDisabled, _disabledIds) ||
        jsonEncode(nextConfigs) != jsonEncode(_pluginConfigs);
    if (!runtimeChanged) {
      _notify();
      return;
    }
    if (_started) {
      unawaited(
        reload(settings: settings).catchError((Object error) {
          appEvent('plugins', 'settings reload failed: $error');
        }),
      );
    } else {
      unawaited(discoverOnly(settings: settings));
    }
  }

  /// Non-blocking startup entry called from `main.dart`. Performs zero
  /// synchronous I/O and never blocks the first frame.
  void start({UserSettings? settings}) {
    if (_disposed) return;
    _started = true;
    _attachSettings(settings);
    unawaited(
      initialize(settings: settings).catchError((Object error) {
        appEvent('plugins', 'startup failed: $error');
        debugPrint('PluginRuntime startup failed: $error');
      }),
    );
  }

  /// Scans plugin manifests on disk without starting Bun (safe for cold UI
  /// inspection when [start] has not been called).
  Future<void> discoverOnly({UserSettings? settings}) {
    if (_disposed) return Future.value();
    _attachSettings(settings);
    return _enqueue(() async {
      final activeSettings = settings ?? _attachedSettings;
      final discovery = _buildDiscoveryConfig(activeSettings);
      _manifestErrors.clear();
      final bundledIds = await _scanBundledIds();
      final found = await PluginScanner.scan(
        discovery,
        onError: (path, error) {
          _manifestErrors[path] = '$error';
        },
      );
      if (_disposed) return;
      _bundledIds = bundledIds;
      _rebuildManagedPlugins(found);
      _notify();
    });
  }

  /// Scans `<data>/plugins` and boots Bun lazily if and only if at least one
  /// enabled plugin exists. When zero enabled plugins exist, returns
  /// immediately without touching [BunRuntime] or spawning any process.
  Future<void> initialize({UserSettings? settings}) {
    if (_disposed) return Future.value();
    _started = true;
    _attachSettings(settings);
    return _initFlight ??= _enqueue(
      () => _initializeInternal(settings: settings ?? _attachedSettings),
    ).whenComplete(() => _initFlight = null);
  }

  Future<void> _initializeInternal({UserSettings? settings}) async {
    final host = _ensureHost(settings: settings);
    _manifestErrors.clear();
    _lastError = null;
    _notify();

    final bundledIds = await _scanBundledIds();
    final found = await host.discover();
    if (_disposed) return;
    _bundledIds = bundledIds;
    _rebuildManagedPlugins(found);
    _notify();

    if (!host.hasEnabledPlugins) {
      _applyModelBridge(null);
      if (syncKernelRegistry) {
        KernelRegistry.setPlugins(const [], disabledIds: _disabledIds);
      }
      _notify();
      return;
    }

    try {
      await host.ensureStarted();
      _lastError = null;
    } on PluginCancelledException {
      if (_disposed) return;
      rethrow;
    } on Object catch (error) {
      _lastError = '$error';
      _notify();
      rethrow;
    }
    if (_disposed) return;
    _syncRegistry(
      PluginRegistrySnapshot(
        modelProviders: host.registeredModelProviders,
        modelInterceptors: host.registeredModelInterceptors,
        kernels: host.registeredKernels,
      ),
    );
    _notify();
  }

  /// Rescans plugins with the latest discovery settings and restarts Bun if
  /// enabled plugins exist.
  Future<void> reload({UserSettings? settings}) {
    if (_disposed) return Future.value();
    _attachSettings(settings);
    return _enqueue(() async {
      final activeSettings = settings ?? _effectiveSettings;
      final host = _host;
      if (host == null) {
        if (_started) {
          await _initializeInternal(settings: activeSettings);
        } else {
          final discovery = _buildDiscoveryConfig(activeSettings);
          _manifestErrors.clear();
          _bundledIds = await _scanBundledIds();
          final found = await PluginScanner.scan(
            discovery,
            onError: (path, error) => _manifestErrors[path] = '$error',
          );
          if (_disposed) return;
          _rebuildManagedPlugins(found);
          _notify();
        }
        return;
      }

      _isReloading = true;
      _lastError = null;
      _manifestErrors.clear();
      _notify();
      try {
        host.updateDiscovery(_buildDiscoveryConfig(activeSettings));
        _bundledIds = await _scanBundledIds();
        await host.reload();
        if (_disposed) return;
        _rebuildManagedPlugins(host.discoveredPlugins);
        if (!host.hasEnabledPlugins) {
          _applyModelBridge(null);
          if (syncKernelRegistry) {
            KernelRegistry.setPlugins(const [], disabledIds: _disabledIds);
          }
        } else {
          _syncRegistry(
            PluginRegistrySnapshot(
              modelProviders: host.registeredModelProviders,
              modelInterceptors: host.registeredModelInterceptors,
              kernels: host.registeredKernels,
            ),
          );
        }
      } on Object catch (error) {
        _lastError = '$error';
        rethrow;
      } finally {
        _isReloading = false;
        _notify();
      }
    });
  }

  @override
  Future<void> refresh() =>
      _started ? reload() : discoverOnly(settings: _effectiveSettings);

  @override
  Future<void> setPluginEnabled(
    String pluginId,
    bool enabled, {
    UserSettings? settings,
  }) async {
    final targetSettings = settings ?? _effectiveSettings;
    final nextDisabled = <String>{..._disabledIds};
    if (enabled) {
      nextDisabled.remove(pluginId);
    } else {
      nextDisabled.add(pluginId);
    }
    if (setEquals(nextDisabled, _disabledIds)) return;

    final sorted = nextDisabled.toList()..sort();
    if (targetSettings != null) {
      await targetSettings.update(
        disabledSettingKey,
        sorted.isEmpty ? null : sorted,
      );
      _lastSettingsSignature = _computeSettingsSignature(targetSettings);
    }
    _disabledIds = Set.unmodifiable(nextDisabled);
    await (_started
        ? reload(settings: targetSettings)
        : discoverOnly(settings: targetSettings));
  }

  @override
  Future<void> setPluginConfigField(
    String pluginId,
    String key,
    Object? value, {
    UserSettings? settings,
  }) async {
    final plugin = _managedPlugins.where((p) => p.id == pluginId).firstOrNull;
    final defaultValue = plugin?.defaultConfig[key];
    final currentPluginOverrides = <String, Object?>{
      ...?_pluginConfigs[pluginId],
    };
    final matchesDefault =
        value == null ||
        (defaultValue != null &&
            jsonEncode(value) == jsonEncode(defaultValue));
    if (matchesDefault) {
      currentPluginOverrides.remove(key);
    } else {
      currentPluginOverrides[key] = value;
    }
    await updatePluginConfig(
      pluginId,
      currentPluginOverrides.isEmpty ? null : currentPluginOverrides,
      settings: settings,
    );
  }

  @override
  Future<void> resetPluginConfig(String pluginId, {UserSettings? settings}) =>
      updatePluginConfig(pluginId, null, settings: settings);

  /// Replaces the user config override map for [pluginId] in `plugins.config`.
  Future<void> updatePluginConfig(
    String pluginId,
    Map<String, Object?>? overrides, {
    UserSettings? settings,
  }) async {
    final targetSettings = settings ?? _effectiveSettings;
    final nextAll = <String, Map<String, Object?>>{
      for (final entry in _pluginConfigs.entries)
        entry.key: Map<String, Object?>.of(entry.value),
    };
    if (overrides == null || overrides.isEmpty) {
      nextAll.remove(pluginId);
    } else {
      nextAll[pluginId] = Map<String, Object?>.of(overrides);
    }
    if (jsonEncode(nextAll) == jsonEncode(_pluginConfigs)) return;

    if (targetSettings != null) {
      await targetSettings.update(
        configSettingKey,
        nextAll.isEmpty ? null : nextAll,
      );
      _lastSettingsSignature = _computeSettingsSignature(targetSettings);
    }
    _pluginConfigs = Map.unmodifiable(nextAll);
    await (_started
        ? reload(settings: targetSettings)
        : discoverOnly(settings: targetSettings));
  }

  @override
  Future<void> setRegistryUrl(String? url, {UserSettings? settings}) async {
    final targetSettings = settings ?? _effectiveSettings;
    if (targetSettings == null) return;
    final cleaned = url?.trim();
    await targetSettings.update(
      registryUrlSettingKey,
      cleaned == null || cleaned.isEmpty ? null : cleaned,
    );
    _lastSettingsSignature = _computeSettingsSignature(targetSettings);
    _notify();
  }

  @override
  Future<ManagedPlugin> installFromDirectory(String sourcePath) async {
    final sourceDir = Directory(p.normalize(p.absolute(sourcePath)));
    if (!sourceDir.existsSync()) {
      throw PluginManifestException(
        'Plugin directory does not exist: ${sourceDir.path}',
      );
    }
    final manifestFile = File(p.join(sourceDir.path, 'plugin.json'));
    if (!manifestFile.existsSync()) {
      throw PluginManifestException(
        'No plugin.json found in ${sourceDir.path}.',
        manifestPath: manifestFile.path,
      );
    }
    final decoded = jsonDecode(await manifestFile.readAsString());
    if (decoded is! Map) {
      throw PluginManifestException(
        'plugin.json root must be a JSON object.',
        manifestPath: manifestFile.path,
      );
    }
    final manifest = PluginManifest.fromJson(
      {for (final entry in decoded.entries) '${entry.key}': entry.value},
      rootDir: sourceDir.path,
      manifestPath: manifestFile.path,
    );
    if (!File(manifest.entryPath).existsSync()) {
      throw PluginManifestException(
        'Entry file "${manifest.main}" does not exist in ${sourceDir.path}.',
        manifestPath: manifestFile.path,
      );
    }

    final destRoot = userPluginsDir;
    if (destRoot == null) {
      throw StateError('User plugins directory is not configured.');
    }
    final destDir = Directory(p.join(destRoot, manifest.id));
    if (!p.equals(sourceDir.path, destDir.path)) {
      if (p.isWithin(sourceDir.path, destDir.path)) {
        throw PluginManifestException(
          'Cannot install a parent directory containing the plugins folder.',
          manifestPath: manifestFile.path,
        );
      }
      final stagingDir = Directory(
        p.join(
          destRoot,
          '.installing-${manifest.id}-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await stagingDir.parent.create(recursive: true);
      try {
        await _copyDirectory(sourceDir, stagingDir);
        if (destDir.existsSync()) {
          await destDir.delete(recursive: true);
        }
        await stagingDir.rename(destDir.path);
      } on Object {
        if (stagingDir.existsSync()) {
          await stagingDir.delete(recursive: true);
        }
        rethrow;
      }
    }

    await refresh();
    return _managedPlugins.firstWhere(
      (item) => item.id == manifest.id,
      orElse: () => throw StateError(
        'Installed plugin "${manifest.id}" was not discovered after reload.',
      ),
    );
  }

  @override
  Future<void> uninstallPlugin(String pluginId) async {
    if (!_pluginIdPattern.hasMatch(pluginId)) {
      throw ArgumentError.value(pluginId, 'pluginId', 'Invalid plugin id');
    }
    final destRoot = userPluginsDir;
    if (destRoot == null) {
      throw StateError('User plugins directory is not configured.');
    }
    final targetDir = Directory(p.normalize(p.join(destRoot, pluginId)));
    if (!p.isWithin(destRoot, targetDir.path)) {
      throw ArgumentError.value(pluginId, 'pluginId', 'Unsafe plugin path');
    }
    final bundled = bundledPluginsDir;
    if (bundled != null && p.equals(p.dirname(targetDir.path), bundled)) {
      throw StateError('Built-in plugins cannot be deleted.');
    }
    if (targetDir.existsSync()) {
      await targetDir.delete(recursive: true);
    }
    await refresh();
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (name == '.git' || name == '.DS_Store' || name == 'node_modules') {
        continue;
      }
      final nextPath = p.join(target.path, name);
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(nextPath));
      } else if (entity is File) {
        await entity.copy(nextPath);
      }
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serialOp = _serialOp.whenComplete(() async {
      try {
        completer.complete(await action());
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// Stops the Bun process, flushes all pending plugin state writes to disk,
  /// and clears all registered plugin capabilities.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    _attachedSettings?.removeListener(_onSettingsFileChanged);
    _attachedSettings = null;

    final registrySub = _registrySub;
    final stateSub = _stateSub;
    final host = _host;
    final stateStore = _stateStore;
    _registrySub = null;
    _stateSub = null;
    _host = null;
    _stateStore = null;

    await Future.wait([
      ?registrySub?.cancel(),
      ?stateSub?.cancel(),
      if (host != null) host.dispose(),
    ]);
    // Flush after host.dispose() so any ctx.state.set() emitted during plugin
    // session/deactivate shutdown finishes atomically before exit/cleanup.
    await stateStore?.flush();

    _applyModelBridge(null);
    if (syncKernelRegistry) {
      KernelRegistry.clearPlugins(clearDisabled: true);
    }
    _revision.dispose();
  }

  PluginDiscoveryConfig _buildDiscoveryConfig(UserSettings? settings) {
    // Ordered lowest -> highest priority:
    // 1. Bundled plugins (equal-privilege default plugins shipped with BaoCode)
    // 2. User plugins (<data>/plugins — overrides same-id bundled plugins)
    // 3. Extra search dirs (highest priority overrides)
    final bundled = _bundledPluginsDir?.call()?.trim();
    final userDir = _pluginsDir().trim();
    final searchDirs = <String>[
      if (bundled != null && bundled.isNotEmpty) bundled,
      if (userDir.isNotEmpty && userDir != bundled) userDir,
      ..._extraSearchDirs,
    ];
    final disabledIds = settings != null
        ? _readDisabledIds(settings)
        : _disabledIds;
    final pluginConfigs = settings != null
        ? _readPluginConfigs(settings)
        : _pluginConfigs;
    _disabledIds = Set.unmodifiable(disabledIds);
    _pluginConfigs = Map.unmodifiable(pluginConfigs);
    return PluginDiscoveryConfig(
      searchDirs: searchDirs,
      disabledIds: _disabledIds,
      pluginConfigs: _pluginConfigs,
    );
  }

  Future<Set<String>> _scanBundledIds() async {
    final bundled = bundledPluginsDir;
    if (bundled == null) return const {};
    final found = await PluginScanner.scan(
      PluginDiscoveryConfig(searchDirs: [bundled]),
    );
    return {for (final item in found) item.id};
  }

  void _rebuildManagedPlugins(List<DiscoveredPlugin> discovered) {
    final bundledDir = bundledPluginsDir;
    final items = <ManagedPlugin>[];
    for (final item in discovered) {
      final manifest = item.manifest;
      final fromBundled =
          bundledDir != null &&
          item.sourceDir != null &&
          p.equals(p.normalize(item.sourceDir!), bundledDir);
      final origin = fromBundled
          ? PluginOrigin.builtin
          : _bundledIds.contains(manifest.id)
          ? PluginOrigin.overridingBuiltin
          : PluginOrigin.installed;
      items.add(
        ManagedPlugin(
          id: manifest.id,
          name: manifest.name,
          version: manifest.version,
          main: manifest.main,
          rootDir: manifest.rootDir,
          manifestPath: manifest.manifestPath,
          description: manifest.description,
          icon: manifest.icon,
          enabled: item.enabled,
          origin: origin,
          kernels: manifest.contributes.kernels,
          modelProviders: manifest.contributes.modelProviders,
          modelInterceptors: manifest.contributes.modelInterceptors,
          configSchema: manifest.configSchema,
          defaultConfig: manifest.defaultConfig,
          effectiveConfig: item.config,
          userConfigOverrides: _pluginConfigs[manifest.id] ?? const {},
        ),
      );
    }
    // Built-in plugins first, then user-installed plugins, alphabetical within each.
    items.sort((a, b) {
      final aBuiltin = a.origin == PluginOrigin.builtin ? 0 : 1;
      final bBuiltin = b.origin == PluginOrigin.builtin ? 0 : 1;
      if (aBuiltin != bBuiltin) return aBuiltin.compareTo(bBuiltin);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    _managedPlugins = List.unmodifiable(items);
  }

  PluginHost _ensureHost({UserSettings? settings}) {
    final discovery = _buildDiscoveryConfig(settings);
    final existing = _host;
    if (existing != null) {
      existing.updateDiscovery(discovery);
      return existing;
    }

    final stateStore = _stateStore = FilePluginStateStore(_stateDir);
    final envResolver =
        _executionEnvironmentResolver ??
        ((String? cwd) => resolvePluginExecutionEnvironment(cwd));
    final host = PluginHost(
      discovery: discovery,
      runtime: _bunRuntime,
      hostScriptPath: _hostScriptPath,
      services: PluginHostServices(
        secrets: ScopedPluginSecretStore(_secretStore),
        state: stateStore,
        openLoopback: _openLoopback ?? openPluginLoopbackAuth,
        onLog: _onPluginLog,
        executionEnvironmentResolver: envResolver,
      ),
      onManifestError: (path, error) {
        _manifestErrors[path] = '$error';
        appEvent('plugins', 'manifest error ($path): $error');
        debugPrint('Plugin manifest error ($path): $error');
        _notify();
      },
    );

    _registrySub = host.registryChanges.listen((snapshot) {
      _syncRegistry(snapshot);
      _notify();
    });
    _stateSub = host.stateChanges.listen((state) {
      appEvent('plugins', 'host state: ${state.name}');
      _notify();
    });
    _host = host;
    return host;
  }

  void _syncRegistry(PluginRegistrySnapshot snapshot) {
    if (_disposed) return;
    final host = _host;
    if (host == null) return;

    if (syncKernelRegistry) {
      KernelRegistry.setPlugins(
        [
          for (final info in snapshot.kernels)
            PluginAgentKernel.descriptorFor(
              info,
              host.kernels,
              proxyEndpoint: _proxyEndpoint,
            ),
        ],
        disabledIds: _disabledIds,
      );
    }

    final hasModels =
        snapshot.modelProviders.isNotEmpty ||
        snapshot.modelInterceptors.isNotEmpty;
    _applyModelBridge(hasModels ? host.models : null);
  }

  void _applyModelBridge(ModelPluginBridge? bridge) {
    final custom = _onModelBridgeChanged;
    if (custom != null) {
      custom(bridge);
      return;
    }
    setModelPluginBridge(bridge);
  }

  static void _onPluginLog(PluginLogEntry entry) {
    final prefix = entry.pluginId == null ? 'host' : entry.pluginId!;
    if (entry.level == 'error' || entry.level == 'warn') {
      appEvent('plugins', '[$prefix:${entry.level}] ${entry.message}');
    }
  }

  static Set<String> _readDisabledIds(UserSettings? settings) {
    final raw = settings?[disabledSettingKey];
    if (raw is! List) return const {};
    return {
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    };
  }

  static Map<String, Map<String, Object?>> _readPluginConfigs(
    UserSettings? settings,
  ) {
    final raw = settings?[configSettingKey];
    if (raw is! Map) return const {};
    final out = <String, Map<String, Object?>>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (entry.key is String && value is Map) {
        out[entry.key as String] = {
          for (final kv in value.entries) '${kv.key}': kv.value,
        };
      }
    }
    return out;
  }
}

void startPluginRuntime({UserSettings? settings}) =>
    PluginRuntime.instance.start(settings: settings);

Future<void> reloadPluginHost() => PluginRuntime.instance.reload();

Future<void> stopPluginHost() => PluginRuntime.instance.dispose();
