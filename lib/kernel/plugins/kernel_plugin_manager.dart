import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../models/secret_store.dart';
import '../../settings/user_settings.dart';
import '../kernel_types.dart';
import 'bun_runtime.dart';
import 'kernel_plugin_manager_stub.dart'
    if (dart.library.io) 'kernel_plugin_manager_io.dart'
    as platform;
import 'plugin_channel.dart';
import 'plugin_icon.dart';
import 'plugin_manifest.dart';
import 'plugin_source.dart';
import 'plugin_status.dart';

export 'bun_runtime.dart';
export 'plugin_channel.dart';
export 'plugin_manifest.dart';
export 'plugin_model_ref.dart';
export 'plugin_process.dart'
    show disposeAllPluginProcesses, reapKernelPluginProcesses;
export 'plugin_source.dart';
export 'plugin_status.dart';

/// Cached PATH lookup result for a plugin's underlying CLI binary.
class PluginCliProbe {
  const PluginCliProbe({
    required this.binary,
    required this.available,
    this.executable,
  });

  final String binary;
  final bool available;
  final String? executable;

  @override
  bool operator ==(Object other) =>
      other is PluginCliProbe &&
      other.binary == binary &&
      other.available == available &&
      other.executable == executable;

  @override
  int get hashCode => Object.hash(binary, available, executable);
}

/// Manages installed agent plugins, their configuration and secrets, cached
/// model lists, and their lazy runtime processes.
abstract class KernelPluginManager extends ChangeNotifier {
  static final _CurrentNotifier _currentChanges = _CurrentNotifier();
  static KernelPluginManager? _current;

  /// Notifies listeners whenever [current] is replaced (e.g. during app startup
  /// or in tests).
  static Listenable get currentChanges => _currentChanges;

  static KernelPluginManager? get current => _current;

  static set current(KernelPluginManager? value) {
    if (identical(_current, value)) return;
    _current = value;
    _currentChanges.notify();
  }

  static const configKeyPrefix = 'kernels.config.';
  static String configKeyOf(String id) => '$configKeyPrefix$id';
  static String secretKeyOf(String id, String field) =>
      'kernel-plugin:$id:$field';
  static String kvSecretKeyOf(String id, String key) =>
      'kernel-plugin:$id:kv:$key';

  static final Listenable _noopListenable = _CurrentNotifier();

  /// Optional bridge wired by `RemotePluginHost` (`lib/remote/`) to run plugins
  /// on remote SSH/WSL hosts.
  RemotePluginBridge? remoteBridge;

  /// Optional UI handler wired by `Workbench` to answer `host/promptInput`
  /// requests from plugins.
  Future<String?> Function(PluginPromptRequest request)? promptInputHandler;

  List<InstalledPluginRecord> get installed;

  /// The catalog's agent kernels, installed from their sources.
  List<CatalogEntry> get catalog;

  /// The catalog's other entries ([CatalogEntryType.tool],
  /// [CatalogEntryType.feature] and [CatalogEntryType.addon]): nothing of
  /// them is installed here.
  List<CatalogEntry> get listings => const [];
  Map<String, PluginCliProbe> get cliProbes;
  bool get initialized;

  /// Completes once any in-flight startup [initialize] (including bundled
  /// plugin synchronization) has finished. Resolves immediately if [initialize]
  /// has not been started or has already completed.
  Future<void> get ready => Future.value();

  BunRuntime get bun;

  /// Finds an installed plugin matching [id] directly or via any of its
  /// declared [KernelPluginManifest.legacyKernelIds].
  InstalledPluginRecord? findByKernelId(String id) {
    for (final record in installed) {
      if (record.id == id) return record;
    }
    for (final record in installed) {
      if (record.manifest.legacyKernelIds.contains(id)) return record;
    }
    return null;
  }

  /// Returns the installed plugin record with [id] (or matching
  /// [KernelPluginManifest.legacyKernelIds]), or null if not installed.
  InstalledPluginRecord? installedById(String id) => findByKernelId(id);

  /// All currently installed and enabled plugins, preserving order.
  List<InstalledPluginRecord> get enabledPlugins => [
    for (final record in installed)
      if (record.enabled) record,
  ];

  /// Cached model options reported by [pluginId] (optionally scoped to remote
  /// [host]).
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      const [];

  /// Cached effort options reported by [pluginId] (optionally scoped to remote
  /// [host]), keyed by model id or `'*'` for the default list shared across
  /// models.
  Map<String, List<KernelOption>> cachedEffortsOf(
    String pluginId, {
    String? host,
  }) => const {};

  /// Cached context-size options reported by [pluginId] (optionally scoped to
  /// remote [host]), keyed by model id or `'*'` for the default list shared
  /// across models.
  Map<String, List<KernelOption>> cachedContextsOf(
    String pluginId, {
    String? host,
  }) => const {};

  /// Cached fast-mode options reported by [pluginId] (optionally scoped to
  /// remote [host]), keyed by model id or `'*'` for the default list shared
  /// across models (explicit empty lists opt individual models out of `'*'`).
  Map<String, List<KernelOption>> cachedFastOf(
    String pluginId, {
    String? host,
  }) => const {};

  /// Whether [refreshPluginModels] is currently running for [pluginId] on
  /// [host] (or locally when omitted).
  bool isLoadingModels(String pluginId, {String? host}) => false;

  /// Last user-facing error from [refreshPluginModels] for [pluginId] on [host]
  /// (or locally when omitted), if any.
  String? modelLoadError(String pluginId, {String? host}) => null;

  /// Whether model metadata has been refreshed for [pluginId] on [host] in this
  /// session (or recorded from a live plugin session).
  bool hasLoadedModels(String pluginId, {String? host}) => false;

  /// Refreshes and persists cached models and effort levels for [pluginId]
  /// without throwing to the caller; concurrent calls for the same plugin and
  /// host are deduplicated.
  Future<void> refreshPluginModels(String pluginId, {String? cwd}) async {}

  /// Updates the cached models and optional effort/context/fast maps for
  /// [pluginId] from a live plugin session (optionally scoped to remote [host]).
  void recordPluginModels(
    String pluginId,
    List<KernelOption> models, {
    Map<String, List<KernelOption>> efforts = const {},
    Map<String, List<KernelOption>> contexts = const {},
    Map<String, List<KernelOption>> fast = const {},
    String? host,
  }) {}

  /// Resolves display label and icon builder for a plugin endpoint [id]
  /// (checking installed plugins first, then the catalog so historical handoff
  /// pills remain recognizable after uninstall).
  ({String label, Widget Function(double size, Color color)? iconBuilder})?
  endpointOf(String id) {
    if (findByKernelId(id) case final record?) {
      return (
        label: record.manifest.label,
        iconBuilder: buildPluginIcon(
          record.manifest.icon,
          packageDir: installDirOf(record.id),
        ),
      );
    }
    for (final entry in catalog) {
      if (entry.id == id || entry.legacyKernelIds.contains(id)) {
        return (label: entry.label, iconBuilder: catalogIconOf(entry));
      }
    }
    return null;
  }

  // --- Wire Protocol v2: quota, status, actions, remote, skills --------------

  /// Last known quota snapshot for [id] (optionally scoped to remote [host]).
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) => null;

  /// Whether [refreshPluginQuota] is currently running for [id]/[host].
  bool isLoadingQuota(String id, {String? host}) => false;

  /// Last user-facing error from [refreshPluginQuota] for [id]/[host], if any.
  String? quotaError(String id, {String? host}) => null;

  /// Notifies listeners whenever quota state changes for any plugin.
  Listenable get quotaChanges => _noopListenable;

  /// Refreshes the quota snapshot for [id] (locally or on remote [host]).
  Future<PluginQuotaSnapshot?> refreshPluginQuota(
    String id, {
    bool force = false,
    String? host,
  }) async => null;

  /// Last known multi-account snapshot for [id] (optionally scoped to [host]).
  PluginAccountsSnapshot? accountsOf(String id, {String? host}) => null;

  /// Whether [refreshPluginAccounts] is currently running for [id]/[host].
  bool isLoadingAccounts(String id, {String? host}) => false;

  /// Last user-facing error from [refreshPluginAccounts] for [id]/[host].
  String? accountsError(String id, {String? host}) => null;

  /// Refreshes the multi-account snapshot for [id] (locally or on [host]).
  Future<PluginAccountsSnapshot?> refreshPluginAccounts(
    String id, {
    bool refresh = false,
    String? host,
  }) async => null;

  /// Executes a multi-account protocol action (`add`, `activate`, `remove`,
  /// `setEnabled`, `rename`, `reorder`, `refreshQuota`, `setBalance`) on [id].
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
  }) async => const PluginAccountActionResult(
    ok: false,
    message: LocalizedText.plain(
      'Plugin multi-account actions are not available.',
    ),
  );

  /// Queries or previews which account [id] selects under its active (or
  /// overridden) load-balancing strategy.
  Future<PluginAccountSelectResult?> selectPluginAccount(
    String id, {
    String? sessionId,
    String? model,
    String? strategy,
    List<String>? exclude,
    bool peek = false,
    String? host,
  }) async => null;

  /// Last known dynamic status panel for [id] (optionally scoped to [host]).
  PluginStatusPanel? statusOf(String id, {String? host}) => null;

  /// Whether [refreshPluginStatus] is currently running for [id]/[host].
  bool isLoadingStatus(String id, {String? host}) => false;

  /// Last user-facing error from [refreshPluginStatus] for [id]/[host], if any.
  String? statusError(String id, {String? host}) => null;

  /// Current progress of an in-flight action [actionId] for [id]/[host].
  PluginActionProgress? actionProgressOf(
    String id,
    String actionId, {
    String? host,
  }) => null;

  /// Refreshes the dynamic status panel for [id] (locally or on [host]).
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async => null;

  /// Executes [actionId] on plugin [id] (locally or on [host]).
  Future<PluginActionResult> runPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
    Future<void>? cancel,
  }) async => const PluginActionResult(
    ok: false,
    message: LocalizedText.plain('Plugin actions are not available.'),
  );

  /// Runs a lightweight auxiliary single-turn prompt on plugin [id].
  Future<String?> auxiliaryPrompt(
    String id, {
    required String prompt,
    String? systemPrompt,
    String? model,
    String? effort,
    int? maxTokens,
    String? cwd,
    Future<void>? cancel,
  }) async => null;

  /// Tells plugin [id] to delete backend state for [sessionId].
  Future<void> forgetSession(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) async {}

  /// Restores a serialized swarm snapshot for [sessionId] from plugin [id].
  Future<Map<String, Object?>?> restoreSwarm(
    String id, {
    required String sessionId,
    String? remoteSessionId,
    String? cwd,
  }) async => null;

  /// Reads serialized swarm worker transcript steps for [conversationId].
  Future<List<Map<String, Object?>>> readSwarmTranscript(
    String id, {
    required String conversationId,
    String? cwd,
  }) async => const [];

  /// Warms plugin [id] ahead of use.
  Future<void> warmPlugin(String id, {String? cwd}) async {}

  /// Exports local credentials from desktop plugin [id] to forward to a remote
  /// host when requested via `host/readLocalCredentials`.
  Future<Map<String, Object?>?> exportLocalCredentials(String id) async => null;

  /// Validated bundled `skills/` directories belonging to currently enabled
  /// plugins on this machine.
  List<({String pluginId, String pluginLabel, String skillsDir})>
  get enabledPluginSkillDirs => const [];

  /// Automatically installs and enables `bundled:antigravity` once for existing
  /// users who already have a legacy Antigravity provider or data directory.
  Future<void> ensureLegacyAntigravityMigrated({
    bool hasLegacyProvider = false,
  }) async {}

  /// Loads `installed.json`, cached models, and `catalog.json` without spawning
  /// any plugin process.
  Future<void> initialize();

  /// Downloads the catalog again from the plugins repository; false where
  /// it could not be had, the last one then kept.
  Future<bool> refreshCatalog() async => false;

  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  });

  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  });

  Future<void> uninstall(String id, {bool deleteData = false});

  Future<void> setEnabled(String id, bool enabled);

  Future<void> reload(String id);

  Map<String, Object?> configOf(String id);

  Future<Map<String, String>> secretsOf(String id);

  Future<void> updateConfig(String id, Map<String, Object?> values);

  Future<PluginHealthCheck> checkHealth(String id);

  Future<void> probeClis();

  Future<String> readLogs(String id);

  String? installDirOf(String id);

  /// Directory containing cached `<id>.<ext>` (and optional `<id>-dark.<ext>`)
  /// icon files extracted for uninstalled official catalog entries; null until
  /// extracted or on web.
  String? get catalogIconDir => null;

  /// Returns an icon builder for [entry], supporting brand icons, installed
  /// plugin files, and cached icons extracted from `bundled.tar.gz`.
  Widget Function(double size, Color color)? catalogIconOf(CatalogEntry entry) {
    final spec = entry.icon;
    if (spec == null) return null;
    if (spec is BrandPluginIcon) return buildPluginIcon(spec);
    if (installDirOf(entry.id) case final installedDir?) {
      if (buildPluginIcon(spec, packageDir: installedDir) case final built?) {
        return built;
      }
    }
    if (spec case FilePluginIcon(
      :final path,
      :final isSvg,
      :final darkRelativePath,
      :final monochrome,
    )) {
      final dir = catalogIconDir;
      if (dir == null) return null;
      String extOf(String value, String fallback) {
        final raw = p.posix
            .extension(value.replaceAll('\\', '/'))
            .toLowerCase();
        return raw.isEmpty ? fallback : raw;
      }

      final fallbackExt = isSvg ? '.svg' : '.png';
      final ext = extOf(path, fallbackExt);
      final darkFile = darkRelativePath == null
          ? null
          : '${entry.id}-dark${extOf(darkRelativePath, ext)}';
      return buildPluginIcon(
        FilePluginIcon(
          '${entry.id}$ext',
          isSvg: isSvg,
          darkRelativePath: darkFile,
          monochrome: monochrome,
        ),
        packageDir: dir,
      );
    }
    return null;
  }

  Future<void> disposeAll();
}

/// Creates a platform-appropriate [KernelPluginManager].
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
}) => platform.createKernelPluginManager(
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

class _CurrentNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}
