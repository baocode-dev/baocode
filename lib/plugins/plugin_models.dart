// Platform-independent models and controller contract describing discovered
// BaoCode runtime plugins, their origins (built-in vs installed vs overriding
// built-in), host health, and schema-driven configuration metadata.

import 'package:flutter/foundation.dart';

/// Where an active runtime plugin is loaded from.
enum PluginOrigin {
  /// Shipped inside the BaoCode application bundle (`Contents/Resources/plugins`
  /// or `data/plugins`). Cannot be deleted from disk, but can be disabled or
  /// configured.
  builtin,

  /// Installed into the user's `<data>/plugins/<id>` directory with an ID that
  /// does not shadow any built-in plugin.
  installed,

  /// Installed into `<data>/plugins/<id>` (or an extra search directory),
  /// shadowing a built-in plugin of the same ID. Removing the override
  /// restores the built-in version.
  overridingBuiltin,
}

/// Lifecycle state of the resident Bun plugin host as surfaced in the UI.
enum PluginHostStatus {
  /// Zero plugins enabled or host has not yet been started (zero-overhead idle).
  idle,

  /// Discovering manifests or starting the Bun host process.
  starting,

  /// Resident Bun host process is alive and serving registered capabilities.
  running,

  /// Host crashed or is reloading and waiting to restart.
  restarting,

  /// Startup, Bun resolution, or reload failed with an actionable error.
  error,
}

/// Snapshot of one discovered runtime plugin (`plugin.json`) for UI display
/// and schema-based configuration editing.
class ManagedPlugin {
  const ManagedPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.main,
    required this.rootDir,
    required this.manifestPath,
    required this.enabled,
    required this.origin,
    this.description,
    this.icon,
    this.kernels = const [],
    this.modelProviders = const [],
    this.modelInterceptors = const [],
    this.configSchema = const {},
    this.defaultConfig = const {},
    this.effectiveConfig = const {},
    this.userConfigOverrides = const {},
  });

  final String id;
  final String name;
  final String version;
  final String main;
  final String rootDir;
  final String manifestPath;
  final String? description;
  final String? icon;
  final bool enabled;
  final PluginOrigin origin;

  final List<String> kernels;
  final List<String> modelProviders;
  final List<String> modelInterceptors;

  final Map<String, Object?> configSchema;
  final Map<String, Object?> defaultConfig;
  final Map<String, Object?> effectiveConfig;
  final Map<String, Object?> userConfigOverrides;

  /// Whether this plugin folder can be removed from `<data>/plugins`.
  bool get canUninstall => origin != PluginOrigin.builtin;

  /// Whether this plugin declares any configurable fields via `configSchema`
  /// or `defaultConfig`.
  bool get hasConfigurableFields {
    final props = configSchema['properties'];
    if (props is Map && props.isNotEmpty) return true;
    return defaultConfig.isNotEmpty;
  }

  /// Whether the user has saved any overrides in `plugins.config.<id>`.
  bool get hasUserOverrides => userConfigOverrides.isNotEmpty;

  ManagedPlugin copyWith({
    bool? enabled,
    PluginOrigin? origin,
    Map<String, Object?>? effectiveConfig,
    Map<String, Object?>? userConfigOverrides,
  }) => ManagedPlugin(
    id: id,
    name: name,
    version: version,
    main: main,
    rootDir: rootDir,
    manifestPath: manifestPath,
    description: description,
    icon: icon,
    enabled: enabled ?? this.enabled,
    origin: origin ?? this.origin,
    kernels: kernels,
    modelProviders: modelProviders,
    modelInterceptors: modelInterceptors,
    configSchema: configSchema,
    defaultConfig: defaultConfig,
    effectiveConfig: effectiveConfig ?? this.effectiveConfig,
    userConfigOverrides: userConfigOverrides ?? this.userConfigOverrides,
  );
}

/// UI-facing controller contract for inspecting, toggling, configuring,
/// installing, and reloading runtime plugins.
abstract interface class PluginController {
  /// Fires whenever discovered plugins, host status, errors, or settings change.
  Listenable get changes;

  /// Whether runtime plugin management is supported on this platform.
  bool get supported;

  /// Current resident Bun host status.
  PluginHostStatus get status;

  /// Whether a discovery or host reload operation is currently in progress.
  bool get isReloading;

  /// Last host startup or reload error message, if any.
  String? get lastError;

  /// Manifest parse errors keyed by manifest path.
  Map<String, String> get manifestErrors;

  /// User plugins directory on disk (`<data>/plugins`), or null when unavailable.
  String? get userPluginsDir;

  /// Bundled plugins directory inside the app bundle, or null when unavailable.
  String? get bundledPluginsDir;

  /// Current discovered runtime plugins (built-in and user-installed).
  List<ManagedPlugin> get managedPlugins;

  /// Configured official plugin repository index URL (`plugins.registryUrl`),
  /// or null when using the pre-launch default state.
  String? get registryUrl;

  /// Refreshes plugin discovery (and reloads the running host if active).
  Future<void> refresh();

  /// Enables or disables [pluginId], persisting to `plugins.disabled`.
  Future<void> setPluginEnabled(String pluginId, bool enabled);

  /// Updates a single configuration field `plugins.config.<pluginId>.<key>`
  /// (passing `null` or matching the default value removes the override).
  Future<void> setPluginConfigField(String pluginId, String key, Object? value);

  /// Clears all user configuration overrides for [pluginId].
  Future<void> resetPluginConfig(String pluginId);

  /// Installs a plugin directory containing `plugin.json` into `<data>/plugins`.
  Future<ManagedPlugin> installFromDirectory(String sourcePath);

  /// Removes an installed user plugin (or built-in override) from `<data>/plugins`.
  Future<void> uninstallPlugin(String pluginId);

  /// Saves or clears `plugins.registryUrl` in user settings.
  Future<void> setRegistryUrl(String? url);
}
