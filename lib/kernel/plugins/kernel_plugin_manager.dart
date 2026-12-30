import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../models/secret_store.dart';
import '../../settings/user_settings.dart';
import '../../update/version.dart' show AppVersion;
import '../kernel_types.dart';
import 'bun_runtime.dart';
import 'community_plugins_catalog.dart';
import 'kernel_plugin_manager_stub.dart'
    if (dart.library.io) 'kernel_plugin_manager_io.dart'
    as platform;
import 'plugin_channel.dart';
import 'plugin_icon.dart';
import 'plugin_manifest.dart';
import 'plugin_source.dart';
import 'plugin_status.dart';

export 'bun_runtime.dart';
export 'community_plugins_catalog.dart';
export 'plugin_channel.dart';
export 'plugin_comments.dart';
export 'plugin_manifest.dart';
export 'plugin_model_ref.dart';
export 'plugin_process.dart'
    show disposeAllPluginProcesses, reapKernelPluginProcesses;
export 'plugin_source.dart';
export 'plugin_status.dart';

/// Describes an available update for an installed official or community plugin.
@immutable
class PluginUpdateInfo {
  const PluginUpdateInfo({
    required this.pluginId,
    required this.source,
    required this.isCommunity,
    this.currentVersion,
    this.latestVersion,
    this.currentRef,
    this.latestRef,
    this.releaseUrl,
  });

  final String pluginId;
  final String? currentVersion;
  final String? latestVersion;
  final String? currentRef;
  final String? latestRef;
  final String source;
  final bool isCommunity;
  final Uri? releaseUrl;

  /// Returns whether [candidate] is strictly newer than [current] under semver
  /// rules (supporting `x.y.z` and pre-release suffixes, ignoring `+build`).
  static bool isNewerVersion(String? candidate, String? current) {
    if (candidate == null || current == null) return false;
    final candCore = candidate.trim().split('+').first;
    final currCore = current.trim().split('+').first;
    final cand = AppVersion.tryParse(candCore);
    final curr = AppVersion.tryParse(currCore);
    if (cand == null || curr == null) return false;
    return cand > curr;
  }

  /// Returns whether [sourceA] and [sourceB] refer to the exact same GitHub
  /// repository (`owner/repo`, case-insensitive) and subdirectory.
  static bool isSameGitHubPackage(String sourceA, String sourceB) {
    try {
      final a = PluginSource.parse(sourceA);
      final b = PluginSource.parse(sourceB);
      if (a is! GitHubPluginSource || b is! GitHubPluginSource) return false;
      return a.owner.toLowerCase() == b.owner.toLowerCase() &&
          a.repo.toLowerCase() == b.repo.toLowerCase() &&
          (a.subdir ?? '') == (b.subdir ?? '');
    } on FormatException {
      return false;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PluginUpdateInfo &&
      other.pluginId == pluginId &&
      other.currentVersion == currentVersion &&
      other.latestVersion == latestVersion &&
      other.currentRef == currentRef &&
      other.latestRef == latestRef &&
      other.source == source &&
      other.isCommunity == isCommunity &&
      other.releaseUrl == releaseUrl;

  @override
  int get hashCode => Object.hash(
    pluginId,
    currentVersion,
    latestVersion,
    currentRef,
    latestRef,
    source,
    isCommunity,
    releaseUrl,
  );

  @override
  String toString() =>
      'PluginUpdateInfo($pluginId: $currentVersion -> $latestVersion, '
      'community: $isCommunity)';
}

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

/// Package-level operation currently running for an installed plugin.
enum PluginBusyKind { updating, reloading, checkingHealth, uninstalling }

/// In-flight package-level operation state for an installed plugin.
class PluginBusyState {
  const PluginBusyState({required this.kind, this.stage, this.progress});

  final PluginBusyKind kind;
  final String? stage;
  final double? progress;

  @override
  bool operator ==(Object other) =>
      other is PluginBusyState &&
      other.kind == kind &&
      other.stage == stage &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(kind, stage, progress);
}

/// In-flight catalog installation state for an uninstalled plugin entry.
class PluginInstallState {
  const PluginInstallState({this.stage, this.progress});

  final String? stage;
  final double? progress;

  @override
  bool operator ==(Object other) =>
      other is PluginInstallState &&
      other.stage == stage &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(stage, progress);
}

/// Snapshot of an in-flight plugin or account action tracked on
/// [KernelPluginManager] so navigating away from the plugin UI neither cancels
/// the work nor loses its progress indicator.
class PluginRunningAction {
  const PluginRunningAction({
    required this.trackingId,
    required this.progressActionId,
    this.cancelling = false,
  });

  /// Identifier matching either a [PluginActionSpec.id] or an account action
  /// key (`account:<action>` / `account:<action>:<accountId>`).
  final String trackingId;

  /// Action id used to query [KernelPluginManager.actionProgressOf].
  final String progressActionId;

  /// Whether cancellation has been explicitly requested by the user.
  final bool cancelling;

  @override
  bool operator ==(Object other) =>
      other is PluginRunningAction &&
      other.trackingId == trackingId &&
      other.progressActionId == progressActionId &&
      other.cancelling == cancelling;

  @override
  int get hashCode => Object.hash(trackingId, progressActionId, cancelling);
}

/// Persisted outcome banner from the last completed plugin or account action.
class PluginActionOutcome {
  const PluginActionOutcome({
    required this.ok,
    this.isInfo = false,
    this.cancelled = false,
    this.message,
    this.error,
  });

  const PluginActionOutcome.cancelled()
    : ok = false,
      isInfo = true,
      cancelled = true,
      message = null,
      error = null;

  const PluginActionOutcome.error(Object this.error)
    : ok = false,
      isInfo = false,
      cancelled = false,
      message = null;

  final bool ok;
  final bool isInfo;
  final bool cancelled;
  final LocalizedText? message;
  final Object? error;
}

class _TrackedRunningAction {
  _TrackedRunningAction({
    required this.trackingId,
    required this.progressActionId,
    required this.cancel,
  });

  final String trackingId;
  final String progressActionId;
  final Completer<void> cancel;
  bool cancelling = false;

  PluginRunningAction get snapshot => PluginRunningAction(
    trackingId: trackingId,
    progressActionId: progressActionId,
    cancelling: cancelling,
  );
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

  /// Optional UI handler wired by `Workbench` to answer `host/promptForm`
  /// multi-field form requests from plugins.
  Future<Map<String, Object?>?> Function(PluginPromptFormRequest request)?
  promptFormHandler;

  /// Optional UI handler wired by `Workbench` to ask the user which
  /// configured providers a plugin declaring `usesAppModels` may reach through
  /// BaoCode's local model proxy. Returns approved provider IDs, or `null`
  /// when denied or dismissed.
  Future<Set<String>?> Function(PluginModelProxyConsentRequest request)?
  modelProxyConsentHandler;

  List<InstalledPluginRecord> get installed;
  List<CatalogEntry> get catalog;
  List<CatalogEntry> get communityCatalog => const [];
  String? get communityCatalogIconDir => null;
  bool get communityCatalogLoading => false;
  Map<String, PluginUpdateInfo> get availableUpdates => const {};
  int get availableUpdateCount => availableUpdates.length;
  Map<String, PluginCliProbe> get cliProbes;
  bool get initialized;

  /// Refreshes the community plugin catalog (cached first, then network with
  /// a 15-minute TTL unless [force] is true).
  Future<void> refreshCommunityCatalog({bool force = false}) async {}

  /// Loads localized README markdown for a community [CatalogEntry].
  Future<String?> loadPluginReadme(CatalogEntry entry, String locale) async =>
      null;

  /// Safely loads `README.md` from an installed plugin's root directory.
  Future<String?> loadInstalledPluginReadme(String id) async => null;

  /// Checks for updates across installed community plugins.
  Future<void> checkCommunityUpdates({bool force = false}) async {}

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
    for (final entry in communityCatalog) {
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

  /// Currently authorized provider IDs for [pluginId]'s model proxy access.
  Set<String> modelProxyAllowedProvidersOf(String pluginId) => const {};

  /// Replaces [pluginId]'s allowed model proxy providers (empty set revokes).
  Future<void> setModelProxyProviders(
    String pluginId,
    Set<String> providers,
  ) async {}

  /// Immediately revokes [pluginId]'s model proxy token and clears its grant.
  Future<void> revokeModelProxyAccess(String pluginId) async {}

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
  /// plugin files, cached icons extracted from `bundled.tar.gz`, and cached
  /// community plugin icons under [communityCatalogIconDir].
  Widget Function(double size, Color color)? catalogIconOf(CatalogEntry entry) {
    final spec = entry.icon;
    if (entry.isCommunity) {
      if (findByKernelId(entry.id) case final record?) {
        if (installDirOf(record.id) case final installedDir?) {
          if (buildPluginIcon(record.manifest.icon, packageDir: installedDir)
              case final built?) {
            return built;
          }
        }
      }
      if (spec == null) return null;
      if (spec is BrandPluginIcon) return buildPluginIcon(spec);
      if (spec case FilePluginIcon(
        :final path,
        :final isSvg,
        :final darkRelativePath,
        :final monochrome,
      )) {
        final dir = communityCatalogIconDir;
        if (dir == null) return null;
        final rel = CommunityPluginsCatalog.iconRelativeToIconsDir(path);
        if (rel == null) return null;
        final darkRel = darkRelativePath == null
            ? null
            : CommunityPluginsCatalog.iconRelativeToIconsDir(darkRelativePath);
        try {
          KernelPluginManifest.resolveContainedPath(
            dir,
            rel,
            label: 'community icon',
          );
          if (darkRel != null) {
            KernelPluginManifest.resolveContainedPath(
              dir,
              darkRel,
              label: 'community icon',
            );
          }
        } on FormatException {
          return null;
        }
        return buildPluginIcon(
          FilePluginIcon(
            rel,
            isSvg: isSvg,
            darkRelativePath: darkRel,
            monochrome: monochrome,
          ),
          packageDir: dir,
        );
      }
      return null;
    }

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

  // --- Persistent UI task state (survives view navigation/unmounts) ---------

  bool _baseDisposed = false;
  final Map<String, _TrackedRunningAction> _trackedActions = {};
  final Map<String, PluginActionOutcome> _actionOutcomes = {};
  final Map<String, PluginBusyState> _pluginBusy = {};
  final Map<String, Object> _pluginErrors = {};
  final Map<String, PluginHealthCheck> _pluginHealth = {};
  final Map<String, PluginInstallState> _catalogInstalling = {};
  final Map<String, Object> _catalogInstallErrors = {};
  final Set<String> _togglingPlugins = {};
  final Set<String> _recheckingClis = {};
  final Set<String> _cliRecheckMissing = {};

  String _taskCanonicalId(String id) => findByKernelId(id)?.id ?? id;

  String _taskScopeKey(String id, String? host) {
    final canonical = _taskCanonicalId(id);
    return host == null || host.isEmpty ? canonical : '$host\x00$canonical';
  }

  void _notifyTasksChanged() {
    if (!_baseDisposed) notifyListeners();
  }

  /// Active plugin or account action for [id] (optionally scoped to [host]).
  PluginRunningAction? runningActionOf(String id, {String? host}) =>
      _trackedActions[_taskScopeKey(id, host)]?.snapshot;

  /// Persisted outcome banner from the last completed plugin/account action.
  PluginActionOutcome? actionOutcomeOf(String id, {String? host}) =>
      _actionOutcomes[_taskScopeKey(id, host)];

  /// Dismisses the persisted action outcome banner for [id]/[host].
  void clearActionOutcome(String id, {String? host}) {
    if (_actionOutcomes.remove(_taskScopeKey(id, host)) != null) {
      _notifyTasksChanged();
    }
  }

  /// Explicitly cancels any in-flight plugin/account action for [id]/[host].
  void cancelPluginAction(String id, {String? host}) {
    final entry = _trackedActions[_taskScopeKey(id, host)];
    if (entry == null) return;
    if (!entry.cancel.isCompleted) {
      entry.cancelling = true;
      entry.cancel.complete();
      _notifyTasksChanged();
    }
  }

  /// Runs plugin action [actionId] on [id] while tracking its active status,
  /// cancellation handle, and outcome on this manager so leaving the view
  /// neither aborts the action nor loses its progress/result.
  Future<PluginActionOutcome?> startPluginAction(
    String id,
    String actionId, {
    Map<String, Object?> params = const {},
    String? host,
  }) async {
    final canonicalId = _taskCanonicalId(id);
    final key = _taskScopeKey(canonicalId, host);
    if (_pluginBusy.containsKey(canonicalId) ||
        _trackedActions.containsKey(key)) {
      return null;
    }
    final cancel = Completer<void>();
    final entry = _TrackedRunningAction(
      trackingId: actionId,
      progressActionId: actionId,
      cancel: cancel,
    );
    _trackedActions[key] = entry;
    _actionOutcomes.remove(key);
    _notifyTasksChanged();
    try {
      final result = await runPluginAction(
        canonicalId,
        actionId,
        params: params,
        host: host,
        cancel: cancel.future,
      );
      final PluginActionOutcome? outcome;
      if (cancel.isCompleted) {
        outcome = const PluginActionOutcome.cancelled();
      } else if (result.message != null && result.message!.isNotEmpty) {
        outcome = PluginActionOutcome(ok: result.ok, message: result.message);
      } else if (!result.ok) {
        outcome = const PluginActionOutcome(ok: false);
      } else {
        outcome = null;
      }
      if (identical(_trackedActions[key], entry)) {
        if (outcome == null) {
          _actionOutcomes.remove(key);
        } else {
          _actionOutcomes[key] = outcome;
        }
      }
      return outcome;
    } on Object catch (error) {
      final outcome = cancel.isCompleted
          ? const PluginActionOutcome.cancelled()
          : PluginActionOutcome.error(error);
      if (identical(_trackedActions[key], entry)) {
        _actionOutcomes[key] = outcome;
      }
      return outcome;
    } finally {
      if (identical(_trackedActions[key], entry)) {
        _trackedActions.remove(key);
      }
      _notifyTasksChanged();
    }
  }

  /// Runs a multi-account action on [id] while tracking its active status and
  /// outcome on this manager.
  Future<PluginActionOutcome?> startPluginAccountAction(
    String id, {
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
    Map<String, Object?> params = const {},
    String? host,
    bool recordOutcome = true,
  }) async {
    final canonicalId = _taskCanonicalId(id);
    final key = _taskScopeKey(canonicalId, host);
    if (_pluginBusy.containsKey(canonicalId) ||
        _trackedActions.containsKey(key)) {
      return null;
    }
    final trackingId = accountId == null
        ? 'account:$action'
        : 'account:$action:$accountId';
    final cancel = Completer<void>();
    final entry = _TrackedRunningAction(
      trackingId: trackingId,
      progressActionId: action,
      cancel: cancel,
    );
    _trackedActions[key] = entry;
    if (recordOutcome) _actionOutcomes.remove(key);
    _notifyTasksChanged();
    try {
      final result = await runPluginAccountAction(
        canonicalId,
        action: action,
        accountId: accountId,
        enabled: enabled,
        label: label,
        order: order,
        strategy: strategy,
        params: params,
        host: host,
        cancel: cancel.future,
      );
      final PluginActionOutcome? outcome;
      if (cancel.isCompleted) {
        outcome = const PluginActionOutcome.cancelled();
      } else if (result.message != null && result.message!.isNotEmpty) {
        outcome = PluginActionOutcome(ok: result.ok, message: result.message);
      } else if (!result.ok) {
        outcome = const PluginActionOutcome(ok: false);
      } else {
        outcome = null;
      }
      if (recordOutcome && identical(_trackedActions[key], entry)) {
        if (outcome == null) {
          _actionOutcomes.remove(key);
        } else {
          _actionOutcomes[key] = outcome;
        }
      }
      return outcome;
    } on Object catch (error) {
      final outcome = cancel.isCompleted
          ? const PluginActionOutcome.cancelled()
          : PluginActionOutcome.error(error);
      if (recordOutcome && identical(_trackedActions[key], entry)) {
        _actionOutcomes[key] = outcome;
      }
      return outcome;
    } finally {
      if (identical(_trackedActions[key], entry)) {
        _trackedActions.remove(key);
      }
      _notifyTasksChanged();
    }
  }

  /// Active package-level operation (update/reload/checkHealth/uninstall) for [id].
  PluginBusyState? pluginBusyOf(String id) => _pluginBusy[_taskCanonicalId(id)];

  /// Last package-level or toggle error for [id].
  Object? pluginErrorOf(String id) => _pluginErrors[_taskCanonicalId(id)];

  /// Dismisses the persisted package-level error for [id].
  void clearPluginError(String id) {
    if (_pluginErrors.remove(_taskCanonicalId(id)) != null) {
      _notifyTasksChanged();
    }
  }

  /// Last manual health-check result for [id].
  PluginHealthCheck? pluginHealthOf(String id) =>
      _pluginHealth[_taskCanonicalId(id)];

  /// Dismisses the persisted health-check banner for [id].
  void clearPluginHealth(String id) {
    if (_pluginHealth.remove(_taskCanonicalId(id)) != null) {
      _notifyTasksChanged();
    }
  }

  /// Whether [setEnabled] is currently running for [id].
  bool isTogglingPlugin(String id) =>
      _togglingPlugins.contains(_taskCanonicalId(id));

  /// Whether a CLI PATH recheck is currently running for [id].
  bool isRecheckingCli(String id) =>
      _recheckingClis.contains(_taskCanonicalId(id));

  /// Whether the last manual CLI recheck reported [id]'s CLI missing.
  bool cliRecheckMissingOf(String id) =>
      _cliRecheckMissing.contains(_taskCanonicalId(id));

  /// In-flight catalog installation state for catalog entry [entryId].
  PluginInstallState? catalogInstallOf(String entryId) =>
      _catalogInstalling[entryId];

  /// Last catalog installation error for catalog entry [entryId].
  Object? catalogInstallErrorOf(String entryId) =>
      _catalogInstallErrors[entryId];

  /// Records a catalog installation error (e.g. invalid source format).
  void setCatalogInstallError(String entryId, Object error) {
    _catalogInstallErrors[entryId] = error;
    _notifyTasksChanged();
  }

  /// Clears a catalog installation error for [entryId].
  void clearCatalogInstallError(String entryId) {
    if (_catalogInstallErrors.remove(entryId) != null) {
      _notifyTasksChanged();
    }
  }

  /// Installs a catalog entry while persisting progress and errors on this
  /// manager across view navigation.
  Future<InstalledPluginRecord?> startCatalogInstall(
    String entryId,
    PluginSource source,
  ) async {
    if (_catalogInstalling.containsKey(entryId)) return null;
    _catalogInstallErrors.remove(entryId);
    _catalogInstalling[entryId] = const PluginInstallState();
    _notifyTasksChanged();
    try {
      final record = await install(
        source,
        onProgress: (stage, progress) {
          if (!_catalogInstalling.containsKey(entryId)) return;
          _catalogInstalling[entryId] = PluginInstallState(
            stage: stage,
            progress: progress,
          );
          _notifyTasksChanged();
        },
      );
      unawaited(
        probeClis().catchError((Object error) {
          debugPrint('Plugin CLI probe failed: $error');
        }),
      );
      return record;
    } on Object catch (error) {
      _catalogInstallErrors[entryId] = error;
      return null;
    } finally {
      _catalogInstalling.remove(entryId);
      _notifyTasksChanged();
    }
  }

  /// Toggles [id]'s enabled state while tracking progress and errors across
  /// view navigation.
  Future<bool> startSetEnabled(String id, bool enabled) async {
    final canonicalId = _taskCanonicalId(id);
    if (_togglingPlugins.contains(canonicalId)) return false;
    _togglingPlugins.add(canonicalId);
    _pluginErrors.remove(canonicalId);
    _notifyTasksChanged();
    try {
      await setEnabled(canonicalId, enabled);
      return true;
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
      return false;
    } finally {
      _togglingPlugins.remove(canonicalId);
      _notifyTasksChanged();
    }
  }

  /// Runs [update] on [id] while persisting progress and errors across view
  /// navigation.
  Future<InstalledPluginRecord?> startPluginUpdate(String id) async {
    final canonicalId = _taskCanonicalId(id);
    if (_pluginBusy.containsKey(canonicalId) ||
        _trackedActions.containsKey(_taskScopeKey(canonicalId, null))) {
      return null;
    }
    _pluginErrors.remove(canonicalId);
    _pluginHealth.remove(canonicalId);
    _pluginBusy[canonicalId] = const PluginBusyState(
      kind: PluginBusyKind.updating,
    );
    _notifyTasksChanged();
    try {
      return await update(
        canonicalId,
        onProgress: (stage, progress) {
          if (_pluginBusy[canonicalId]?.kind != PluginBusyKind.updating) return;
          _pluginBusy[canonicalId] = PluginBusyState(
            kind: PluginBusyKind.updating,
            stage: stage,
            progress: progress,
          );
          _notifyTasksChanged();
        },
      );
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
      return null;
    } finally {
      if (_pluginBusy[canonicalId]?.kind == PluginBusyKind.updating) {
        _pluginBusy.remove(canonicalId);
      }
      _notifyTasksChanged();
    }
  }

  /// Runs [reload] on [id] while persisting busy state and errors across view
  /// navigation.
  Future<bool> startPluginReload(String id) async {
    final canonicalId = _taskCanonicalId(id);
    if (_pluginBusy.containsKey(canonicalId) ||
        _trackedActions.containsKey(_taskScopeKey(canonicalId, null))) {
      return false;
    }
    _pluginErrors.remove(canonicalId);
    _pluginHealth.remove(canonicalId);
    _pluginBusy[canonicalId] = const PluginBusyState(
      kind: PluginBusyKind.reloading,
    );
    _notifyTasksChanged();
    try {
      await reload(canonicalId);
      return true;
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
      return false;
    } finally {
      if (_pluginBusy[canonicalId]?.kind == PluginBusyKind.reloading) {
        _pluginBusy.remove(canonicalId);
      }
      _notifyTasksChanged();
    }
  }

  /// Runs [checkHealth] on [id] while persisting busy state, health result, and
  /// errors across view navigation.
  Future<PluginHealthCheck?> startPluginCheckHealth(String id) async {
    final canonicalId = _taskCanonicalId(id);
    if (_pluginBusy.containsKey(canonicalId)) return null;
    _pluginErrors.remove(canonicalId);
    _pluginBusy[canonicalId] = const PluginBusyState(
      kind: PluginBusyKind.checkingHealth,
    );
    _notifyTasksChanged();
    try {
      final result = await checkHealth(canonicalId);
      _pluginHealth[canonicalId] = result;
      return result;
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
      return null;
    } finally {
      if (_pluginBusy[canonicalId]?.kind == PluginBusyKind.checkingHealth) {
        _pluginBusy.remove(canonicalId);
      }
      _notifyTasksChanged();
    }
  }

  /// Runs [uninstall] on [id] while persisting busy state and errors across
  /// view navigation.
  Future<bool> startPluginUninstall(
    String id, {
    bool deleteData = false,
  }) async {
    final canonicalId = _taskCanonicalId(id);
    if (_pluginBusy.containsKey(canonicalId)) return false;
    _pluginErrors.remove(canonicalId);
    _pluginBusy[canonicalId] = const PluginBusyState(
      kind: PluginBusyKind.uninstalling,
    );
    _notifyTasksChanged();
    try {
      await uninstall(canonicalId, deleteData: deleteData);
      clearPluginTaskState(canonicalId);
      return true;
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
      return false;
    } finally {
      if (_pluginBusy[canonicalId]?.kind == PluginBusyKind.uninstalling) {
        _pluginBusy.remove(canonicalId);
      }
      _notifyTasksChanged();
    }
  }

  /// Re-probes plugin CLIs and records whether [id]'s CLI is still missing.
  Future<void> startRecheckCli(String id) async {
    final canonicalId = _taskCanonicalId(id);
    if (_recheckingClis.contains(canonicalId)) return;
    _recheckingClis.add(canonicalId);
    _cliRecheckMissing.remove(canonicalId);
    _notifyTasksChanged();
    try {
      await probeClis();
      final probe = cliProbes[canonicalId];
      if (probe != null && probe.available) {
        _cliRecheckMissing.remove(canonicalId);
      } else {
        _cliRecheckMissing.add(canonicalId);
      }
    } on Object catch (error) {
      _pluginErrors[canonicalId] = error;
    } finally {
      _recheckingClis.remove(canonicalId);
      _notifyTasksChanged();
    }
  }

  /// Clears all persisted UI task states associated with [id].
  void clearPluginTaskState(String id) {
    final canonicalId = _taskCanonicalId(id);
    bool matches(String key) =>
        key == canonicalId || key.endsWith('\x00$canonicalId');
    final keys = [
      for (final key in _trackedActions.keys)
        if (matches(key)) key,
    ];
    for (final key in keys) {
      final entry = _trackedActions.remove(key);
      if (entry != null && !entry.cancel.isCompleted) {
        entry.cancel.complete();
      }
    }
    _actionOutcomes.removeWhere((k, _) => matches(k));
    _pluginBusy.remove(canonicalId);
    _pluginErrors.remove(canonicalId);
    _pluginHealth.remove(canonicalId);
    _togglingPlugins.remove(canonicalId);
    _recheckingClis.remove(canonicalId);
    _cliRecheckMissing.remove(canonicalId);
    _notifyTasksChanged();
  }

  @override
  void dispose() {
    _baseDisposed = true;
    super.dispose();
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
