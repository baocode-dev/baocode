import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart'
    show
        Colors,
        LinearProgressIndicator,
        Material,
        MaterialType,
        SelectableText;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../base/smooth_scroll.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/panels/limit_reset_panel.dart' show resetTime;
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../forge/forge_accounts.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_spinning.dart';
import '../ide/ide_switch.dart';
import '../kernel/agent_kernel.dart' show KernelCapability;
import '../kernel/kernel_types.dart' show KernelHealthStatus;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../kernel/plugins/plugin_icon.dart';
import '../l10n/l10n.dart';
import '../models/codex/codex_quota_format.dart' show quotaResets;
import '../models/plugin_quota_windows.dart' show isPluginQuotaEmpty;
import '../models/model_provider.dart' show builtinProviderId;
import '../models/model_providers.dart' show ModelProviders;
import '../settings/pages/model_dialogs.dart' show ModelCheckbox;
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart'
    show
        SettingsButtons,
        SettingsCard,
        SettingsColors,
        SettingsFolding,
        SettingsGroup,
        SettingsRow,
        SettingsSegmented,
        SettingsSwitchRow,
        SettingsText,
        SettingsTextField;
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart'
    show SpecularScale, ThemeSurfaceStyle;
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/editor_launcher.dart' show openExternal;
import '../workspace/window_controls.dart';
import '../workspace/workspace_page_header.dart' show WorkspaceWidthBuilder;
import 'customizations.dart';
import 'plugin_comments_section.dart';
import 'plugin_model_proxy_ui.dart';
import 'plugin_readme_section.dart';

const _communityPluginsSubmitUrl =
    'https://github.com/baocode-dev/baocode/tree/main/site/community-plugins';

String? _currentOperatingSystem() => switch (defaultTargetPlatform) {
  TargetPlatform.macOS => 'macos',
  TargetPlatform.windows => 'windows',
  TargetPlatform.linux => 'linux',
  _ => null,
};

bool _isOfficialCatalogId(KernelPluginManager manager, String id) =>
    manager.catalog.any((entry) => entry.id == id);

CatalogEntry? _findCatalogEntry(KernelPluginManager manager, String id) {
  for (final entry in manager.catalog) {
    if (entry.id == id) return entry;
  }
  for (final entry in manager.communityCatalog) {
    if (entry.id == id) return entry;
  }
  return null;
}

CatalogEntry? _communityEntryForInstalled(
  KernelPluginManager manager,
  InstalledPluginRecord record,
) {
  if (record.isLinked || record.source.startsWith('bundled:')) return null;
  if (_isOfficialCatalogId(manager, record.id)) return null;
  for (final entry in manager.communityCatalog) {
    if (entry.id == record.id &&
        PluginUpdateInfo.isSameGitHubPackage(record.source, entry.source)) {
      return entry;
    }
  }
  return null;
}

String _formatUpdateTarget(PluginUpdateInfo update) {
  final version = _formatVersion(update.latestVersion);
  if (version != null) return version;
  final ref = update.latestRef?.trim() ?? '';
  if (ref.isEmpty) return '';
  return ref.length > 7 ? ref.substring(0, 7) : ref;
}

/// Responsive grid delegate used across plugins and Claude Code extensions.
SliverGridDelegateWithMaxCrossAxisExtent pluginGridDelegate() =>
    const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 380,
      mainAxisExtent: 68,
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
    );

/// Filter tabs shown in the plugins browse header.
enum PluginFilterTab { all, enabled, available }

/// Builds the pinned browse header rendered above the plugins grid.
typedef PluginBrowseHeaderBuilder = Widget Function(BuildContext context);

/// Builds a grid card for an existing Claude Code extension inside
/// [AgentPluginsPane].
typedef ExtensionRowBuilder = Widget Function(
  BuildContext context,
  Customization item, {
  required bool selected,
  required VoidCallback onSelect,
});

/// Builds the detail view for an existing Claude Code extension inside
/// [AgentPluginsPane].
typedef ExtensionDetailBuilder = Widget Function(
  BuildContext context,
  Customization item, {
  required bool split,
  required VoidCallback onBack,
});

/// Browse-grid + detail manager for agent plugins, installed Claude Code
/// extensions, and the official plugin catalog, hosted inside `PluginsView` on
/// local hosts.
class AgentPluginsPane extends StatefulWidget {
  const AgentPluginsPane({
    super.key,
    this.manager,
    this.query = '',
    this.filter = PluginFilterTab.all,
    this.onClearSearch,
    this.extensions = const [],
    this.showExtensionsEmptyHint = false,
    this.selectedPluginId,
    this.selectionToken = 0,
    this.onInstallRequested,
    this.onCreateWithChat,
    this.browseHeaderBuilder,
    this.extensionRowBuilder,
    this.extensionDetailBuilder,
    this.pickFile,
    this.pickDirectory,
    this.openUrl,
    this.commentsService,
    this.forgeAccounts,
  });

  /// Active plugin manager; defaults to [KernelPluginManager.current] when
  /// omitted. Null (or web) renders a desktop-only fallback alongside any
  /// provided [extensions].
  final KernelPluginManager? manager;

  /// Current search text used to filter installed plugins, extensions, and
  /// available catalog entries.
  final String query;

  /// Active filter tab for the browse grid (ignored while [query] is non-empty).
  final PluginFilterTab filter;

  /// Optional callback invoked from the empty search state's "Clear search" link.
  final VoidCallback? onClearSearch;

  /// Existing Claude Code extensions from `CustomizationStore`.
  final List<Customization> extensions;

  /// Whether to display the muted empty-extensions hint when there are no
  /// extensions and no installed plugins (and not searching).
  final bool showExtensionsEmptyHint;

  /// Optional plugin id to pre-select (for deep links such as
  /// "Configure plugin…" from the model picker).
  final String? selectedPluginId;

  /// Incrementing nonce that re-triggers [selectedPluginId] selection even
  /// when the id matches the previous value.
  final int selectionToken;

  /// Optional callback when an install button is tapped. When omitted, opens
  /// the built-in install modal directly.
  final VoidCallback? onInstallRequested;

  /// Optional callback that starts a new chat to build a custom plugin, shown
  /// in the empty welcome state when provided.
  final VoidCallback? onCreateWithChat;

  /// Optional pinned header rendered above the browse grid (hidden when a
  /// plugin detail view is open).
  final PluginBrowseHeaderBuilder? browseHeaderBuilder;

  /// Optional custom card builder for [extensions].
  final ExtensionRowBuilder? extensionRowBuilder;

  /// Optional custom detail builder for [extensions].
  final ExtensionDetailBuilder? extensionDetailBuilder;

  /// Single-file picker override for tests.
  final Future<String?> Function()? pickFile;

  /// Directory picker override for tests.
  final Future<String?> Function()? pickDirectory;

  /// External URL launcher override for tests.
  final Future<void> Function(String url)? openUrl;

  /// Optional GitHub comments service override (primarily for tests).
  final PluginCommentsService? commentsService;

  /// Optional [ForgeAccounts] override for the comments section (defaults to
  /// [ForgeAccounts.current]).
  final ForgeAccounts? forgeAccounts;

  static Future<String?> _defaultPickFile() async {
    final paths = await WindowControls.pickOpenFiles(multiple: false);
    return paths.isEmpty ? null : paths.single;
  }

  static Future<void> _defaultOpenUrl(String url) async {
    await openExternal(url);
  }

  @override
  State<AgentPluginsPane> createState() => AgentPluginsPaneState();
}

sealed class _PluginSelection {
  const _PluginSelection();
}

final class _InstalledSelection extends _PluginSelection {
  const _InstalledSelection(this.id);
  final String id;
}

final class _CatalogSelection extends _PluginSelection {
  const _CatalogSelection(this.id);
  final String id;
}

final class _ExtensionSelection extends _PluginSelection {
  const _ExtensionSelection(this.identity);
  final String identity;
}

typedef _ToastData = ({
  String message,
  String? actionLabel,
  VoidCallback? onAction,
});

String _extensionIdentity(Customization item) =>
    '${item.kind.name}\u0000${item.scope.name}\u0000${item.path}\u0000${item.name}';

class AgentPluginsPaneState extends State<AgentPluginsPane> {
  final _browseScroll = SmoothScrollController();

  /// Snapshot of enabled plugin ids while staying on the browse grid so
  /// turning a card off never yanks it out from under the pointer.
  Set<String> _pinnedEnabledIds = {};

  KernelPluginManager? _attachedManager;
  bool _wasInitialized = false;
  bool _installModalOpen = false;
  _PluginSelection? _selection;
  String? _pendingPluginId;

  _ToastData? _toast;
  Timer? _toastTimer;

  /// Whether a detail view is currently open instead of the browse grid.
  bool get isDetailOpen => _selection != null;

  KernelPluginManager? get _effectiveManager =>
      kIsWeb ? null : (widget.manager ?? KernelPluginManager.current);

  Future<String?> Function() get _pickDirectory =>
      widget.pickDirectory ?? WindowControls.pickDirectory;

  Future<String?> Function() get _pickFile =>
      widget.pickFile ?? AgentPluginsPane._defaultPickFile;

  Future<void> Function(String url) get _openUrl =>
      widget.openUrl ?? AgentPluginsPane._defaultOpenUrl;

  @override
  void initState() {
    super.initState();
    KernelPluginManager.currentChanges.addListener(_onCurrentManagerChanged);
    _syncManager();
    if (widget.selectedPluginId case final id? when id.isNotEmpty) {
      _applySelectedPluginId(id);
    }
  }

  @override
  void didUpdateWidget(AgentPluginsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final managerChanged = _syncManager();
    if (widget.filter != oldWidget.filter ||
        (oldWidget.query.trim().isNotEmpty && widget.query.trim().isEmpty)) {
      _syncPinnedEnabled();
    }
    if (managerChanged ||
        widget.selectedPluginId != oldWidget.selectedPluginId ||
        widget.selectionToken != oldWidget.selectionToken) {
      if (widget.selectedPluginId case final id? when id.isNotEmpty) {
        _applySelectedPluginId(id);
      } else if (oldWidget.selectedPluginId != widget.selectedPluginId &&
          widget.selectedPluginId == null) {
        _selection = null;
        _pendingPluginId = null;
      }
    }
    if (_selection case _ExtensionSelection(:final identity)) {
      final stillPresent = widget.extensions.any(
        (item) => _extensionIdentity(item) == identity,
      );
      if (!stillPresent) _selection = null;
    }
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _browseScroll.dispose();
    KernelPluginManager.currentChanges.removeListener(_onCurrentManagerChanged);
    _attachedManager?.removeListener(_onManagerChanged);
    super.dispose();
  }

  void _onCurrentManagerChanged() {
    if (widget.manager != null || !mounted) return;
    if (_syncManager()) {
      if (widget.selectedPluginId case final id? when id.isNotEmpty) {
        _applySelectedPluginId(id);
      }
      setState(() {});
    }
  }

  bool _syncManager() {
    final next = _effectiveManager;
    if (identical(_attachedManager, next)) return false;
    _attachedManager?.removeListener(_onManagerChanged);
    _attachedManager = next;
    _wasInitialized = false;
    if (_selection is _InstalledSelection || _selection is _CatalogSelection) {
      _selection = null;
    }
    if (next == null) {
      _pinnedEnabledIds = {};
      return true;
    }
    next.addListener(_onManagerChanged);
    _wasInitialized = next.initialized;
    _syncPinnedEnabled();
    unawaited(
      next.refreshCommunityCatalog().catchError((Object error) {
        debugPrint('Community plugin catalog refresh failed: $error');
      }),
    );
    if (next.initialized ||
        next.installed.isNotEmpty ||
        next.catalog.isNotEmpty) {
      _probeClis(next);
    }
    return true;
  }

  void _syncPinnedEnabled() {
    final manager = _attachedManager;
    if (manager == null) {
      _pinnedEnabledIds = {};
      return;
    }
    _pinnedEnabledIds = {
      for (final record in manager.installed)
        if (record.enabled) record.id,
    };
  }

  void _probeClis(KernelPluginManager manager) {
    unawaited(
      manager.probeClis().catchError((Object error) {
        debugPrint('Plugin CLI probe failed: $error');
      }),
    );
  }

  void _onManagerChanged() {
    final manager = _attachedManager;
    if (manager == null || !mounted) return;
    var changed = false;
    if (!_wasInitialized && manager.initialized) {
      _wasInitialized = true;
      _syncPinnedEnabled();
      _probeClis(manager);
      changed = true;
    }
    if (_pendingPluginId case final pending?) {
      if (_resolvePluginSelection(manager, pending) case final resolved?) {
        _selection = resolved;
        _pendingPluginId = null;
        changed = true;
      } else if (manager.initialized) {
        _pendingPluginId = null;
      }
    }
    switch (_selection) {
      case _CatalogSelection(:final id):
        final installedRecord = manager.installed
            .where((record) => record.id == id)
            .firstOrNull;
        final catalogEntry = _findCatalogEntry(manager, id);
        if (installedRecord != null) {
          final isCommunityEntry = catalogEntry?.isCommunity ?? false;
          if (!isCommunityEntry ||
              _communityEntryForInstalled(manager, installedRecord) != null) {
            _selection = _InstalledSelection(id);
            changed = true;
          }
        } else if (catalogEntry == null) {
          _selection = null;
          changed = true;
        }
      case _InstalledSelection(:final id):
        if (!manager.installed.any((record) => record.id == id)) {
          _selection = null;
          _syncPinnedEnabled();
          changed = true;
        }
      case _ExtensionSelection() || null:
        break;
    }
    if (changed && mounted) setState(() {});
  }

  _PluginSelection? _resolvePluginSelection(
    KernelPluginManager manager,
    String id,
  ) {
    if (manager.installed.any((record) => record.id == id)) {
      return _InstalledSelection(id);
    }
    if (_findCatalogEntry(manager, id) != null) {
      return _CatalogSelection(id);
    }
    return null;
  }

  void _applySelectedPluginId(String id) {
    final manager = _attachedManager;
    if (manager == null) return;
    if (_resolvePluginSelection(manager, id) case final resolved?) {
      _selection = resolved;
      _pendingPluginId = null;
    } else if (!manager.initialized) {
      _pendingPluginId = id;
    }
  }

  void _select(_PluginSelection? next) {
    if (next == null) {
      _syncPinnedEnabled();
    }
    setState(() {
      _pendingPluginId = null;
      _selection = next;
    });
  }

  void _showToast(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() {
      _toast = (message: message, actionLabel: actionLabel, onAction: onAction);
    });
    _toastTimer = Timer(
      duration ?? Duration(milliseconds: actionLabel != null ? 4200 : 2400),
      () {
        if (mounted) setState(() => _toast = null);
      },
    );
  }

  void _dismissToast() {
    _toastTimer?.cancel();
    if (_toast != null && mounted) setState(() => _toast = null);
  }

  void _requestInstall() {
    if (widget.onInstallRequested case final callback?) {
      callback();
      return;
    }
    unawaited(openInstallModal());
  }

  /// Opens the "Install Plugin" modal for installing from GitHub, npm, or a
  /// local folder.
  Future<void> openInstallModal({String? initialSource}) async {
    final manager = _attachedManager;
    if (manager == null || !mounted || _installModalOpen) return;
    _installModalOpen = true;
    final InstalledPluginRecord? installed;
    try {
      installed = await showIdeModal<InstalledPluginRecord>(
        context,
        barrierDismissible: false,
        builder: (context) => _InstallPluginDialog(
          manager: manager,
          initialSource: initialSource,
          pickDirectory: _pickDirectory,
        ),
      );
    } finally {
      _installModalOpen = false;
    }
    if (installed != null && mounted) {
      final id = installed.id;
      setState(() {
        _pendingPluginId = null;
        _selection = _InstalledSelection(id);
      });
      _probeClis(manager);
    }
  }

  Future<void> _installCatalogEntry(
    KernelPluginManager manager,
    CatalogEntry entry,
  ) async {
    if (manager.catalogInstallOf(entry.id) != null) return;
    final l10n = context.l10n;
    final PluginSource source;
    try {
      source = entry.bundled && !entry.isCommunity
          ? BundledPluginSource(entry.id)
          : PluginSource.parse(entry.source);
    } on FormatException catch (error) {
      manager.setCatalogInstallError(entry.id, error.message);
      if (mounted && _selection == null) {
        _showToast(_formatError(l10n, error.message));
      }
      return;
    }
    if (entry.isCommunity || !source.isOfficial) {
      await openInstallModal(initialSource: entry.source);
      return;
    }
    final record = await manager.startCatalogInstall(entry.id, source);
    if (!mounted) return;
    if (record != null) {
      final locale = _localeTag(context);
      final current = _selection;
      final wasViewing = current is _CatalogSelection && current.id == entry.id;
      if (wasViewing) {
        setState(() => _selection = _InstalledSelection(record.id));
      }
      _showToast(context.l10n.pluginsToastInstalled(entry.labelFor(locale)));
    } else if (manager.catalogInstallErrorOf(entry.id) case final error?) {
      if (_selection == null) {
        _showToast(_formatError(context.l10n, error));
      }
    }
  }

  Future<void> _toggleEnabled(
    KernelPluginManager manager,
    String id,
    bool enabled, {
    bool fromDetail = false,
  }) async {
    if (manager.isTogglingPlugin(id) || manager.pluginBusyOf(id) != null) {
      return;
    }
    final ok = await manager.startSetEnabled(id, enabled);
    if (!mounted) return;
    if (ok) {
      if (enabled) {
        _pinnedEnabledIds.add(id);
        if (!fromDetail) {
          final record = manager.installed
              .where((item) => item.id == id)
              .firstOrNull;
          final probe = manager.cliProbes[id];
          final binary = record?.manifest.cli?.binary;
          if (record != null &&
              binary != null &&
              binary.isNotEmpty &&
              probe != null &&
              !probe.available) {
            final label = record.manifest.labelFor(_localeTag(context));
            final l10n = context.l10n;
            _showToast(
              l10n.pluginsEnabledMissingCliToast(label, binary),
              actionLabel: l10n.pluginsToastConfigure,
              onAction: () {
                _dismissToast();
                if (mounted) _select(_InstalledSelection(id));
              },
            );
          }
        }
      }
    } else if (manager.pluginErrorOf(id) case final error?) {
      if (!fromDetail) {
        _showToast(_formatError(context.l10n, error));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = _attachedManager;
    final content = manager == null
        ? _buildLayout(context, null)
        : ListenableBuilder(
            listenable: manager,
            builder: (context, _) => _buildLayout(context, manager),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (_toast case final toast?)
          Positioned(
            left: 16,
            right: 16,
            bottom: 22,
            child: IgnorePointer(
              ignoring: false,
              child: Center(
                child: _PluginToastPill(
                  message: toast.message,
                  actionLabel: toast.actionLabel,
                  onAction: toast.onAction,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLayout(BuildContext context, KernelPluginManager? manager) {
    final detail = _buildDetail(context, manager, selection: _selection);
    if (detail != null) return detail;
    return _buildBrowsePane(context, manager);
  }

  Widget _buildBrowsePane(BuildContext context, KernelPluginManager? manager) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final query = widget.query.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final installedAll = manager?.installed ?? const <InstalledPluginRecord>[];
    final installedById = {
      for (final record in installedAll) record.id: record,
    };
    final installedIds = installedById.keys.toSet();
    final installed = [
      for (final record in installedAll)
        if (!searching ||
            record.id.toLowerCase().contains(query) ||
            record.manifest.label.toLowerCase().contains(query) ||
            record.manifest.labelFor(locale).toLowerCase().contains(query) ||
            record.manifest.description.toLowerCase().contains(query) ||
            record.manifest
                .descriptionFor(locale)
                .toLowerCase()
                .contains(query) ||
            record.source.toLowerCase().contains(query))
          record,
    ];
    final extensions = [
      for (final item in widget.extensions)
        if (!searching ||
            item.name.toLowerCase().contains(query) ||
            item.description.toLowerCase().contains(query))
          item,
    ];
    final catalogUninstalled = [
      for (final entry in manager?.catalog ?? const <CatalogEntry>[])
        if (!installedIds.contains(entry.id)) entry,
    ];
    final available = [
      for (final entry in catalogUninstalled)
        if (!searching ||
            entry.id.toLowerCase().contains(query) ||
            entry.label.toLowerCase().contains(query) ||
            entry.labelFor(locale).toLowerCase().contains(query) ||
            entry.description.toLowerCase().contains(query) ||
            entry.descriptionFor(locale).toLowerCase().contains(query) ||
            (entry.protocol ?? '').toLowerCase().contains(query) ||
            (entry.cli?.binary ?? '').toLowerCase().contains(query))
          entry,
    ];
    final currentOs = _currentOperatingSystem();
    final communityAllMatching = [
      for (final entry in manager?.communityCatalog ?? const <CatalogEntry>[])
        if ((currentOs == null || entry.supportsPlatform(currentOs)) &&
            (!searching ||
                entry.id.toLowerCase().contains(query) ||
                entry.label.toLowerCase().contains(query) ||
                entry.labelFor(locale).toLowerCase().contains(query) ||
                entry.description.toLowerCase().contains(query) ||
                entry.descriptionFor(locale).toLowerCase().contains(query) ||
                (entry.author ?? '').toLowerCase().contains(query) ||
                (entry.repository ?? '').toLowerCase().contains(query) ||
                entry.tags.any((tag) => tag.toLowerCase().contains(query))))
          entry,
    ];
    final communityUninstalledMatching = [
      for (final entry in communityAllMatching)
        if (!installedById.containsKey(entry.id)) entry,
    ];

    final header = widget.browseHeaderBuilder?.call(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        Expanded(
          child: WorkspaceWidthBuilder(
            builder: (context, side, _) {
              final slivers = <Widget>[];
              var firstSection = true;

              void addSection({
                required String title,
                required int count,
                required List<Widget> cards,
                Widget? empty,
                Widget? headingTrailing,
              }) {
                final topGap = firstSection
                    ? (header == null ? 16.0 : 8.0)
                    : 24.0;
                firstSection = false;
                slivers.add(
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(side + 4, topGap, side, 10),
                    sliver: SliverToBoxAdapter(
                      child: PluginSectionHeading(
                        title: title,
                        count: count,
                        trailing: headingTrailing,
                      ),
                    ),
                  ),
                );
                if (cards.isEmpty && empty != null) {
                  slivers.add(
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: side + 4),
                      sliver: SliverToBoxAdapter(child: empty),
                    ),
                  );
                } else if (cards.isNotEmpty) {
                  slivers.add(
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: side),
                      sliver: SliverGrid(
                        gridDelegate: pluginGridDelegate(),
                        delegate: SliverChildListDelegate(cards),
                      ),
                    ),
                  );
                }
              }

              Widget installedCard(InstalledPluginRecord record) {
                final label = record.manifest.labelFor(locale);
                final description = record.manifest.descriptionFor(locale);
                final busyState = manager!.pluginBusyOf(record.id);
                final busy =
                    manager.isTogglingPlugin(record.id) || busyState != null;
                final update = manager.availableUpdates[record.id];
                final updating = busyState?.kind == PluginBusyKind.updating;
                final switchControl = IdeSwitch(
                  value: record.enabled,
                  enabled: !busy,
                  height: 18,
                  semanticLabel: l10n.pluginsToggleSemantic(label),
                  onChanged: (enabled) =>
                      unawaited(_toggleEnabled(manager, record.id, enabled)),
                );
                return PluginGridCard(
                  key: ValueKey('installed-row:${record.id}'),
                  title: label,
                  description: description,
                  iconBuilder: buildPluginIcon(
                    record.manifest.icon,
                    packageDir: manager.installDirOf(record.id),
                  ),
                  onTap: () => _select(_InstalledSelection(record.id)),
                  trailing: update == null
                      ? switchControl
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IdeActionButton(
                              icon: Codicons.arrowUp,
                              tooltip: l10n.pluginsUpdateAvailableTooltip(
                                _formatUpdateTarget(update),
                              ),
                              color: AppColors.accent,
                              spinning: updating,
                              onPressed: busy
                                  ? null
                                  : () => unawaited(
                                      manager.startPluginUpdate(record.id).then(
                                        (updated) {
                                          if (!mounted ||
                                              updated != null ||
                                              _selection != null) {
                                            return;
                                          }
                                          final err = manager.pluginErrorOf(
                                            record.id,
                                          );
                                          if (err != null) {
                                            _showToast(_formatError(l10n, err));
                                          }
                                        },
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 6),
                            switchControl,
                          ],
                        ),
                );
              }

              Widget submitPluginLink() => HoverBuilder(
                cursor: SystemMouseCursors.click,
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(_openUrl(_communityPluginsSubmitUrl)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        l10n.pluginsSubmitPlugin,
                        style: SettingsText.description.copyWith(
                          color: hovered
                              ? SettingsColors.textPrimary
                              : SettingsColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        Codicons.linkExternal,
                        size: 11.5,
                        color: hovered
                            ? SettingsColors.textPrimary
                            : SettingsColors.textSecondary,
                      ),
                    ],
                  ),
                ),
              );

              Widget catalogCard(CatalogEntry entry) {
                final label = entry.labelFor(locale);
                final description = entry.descriptionFor(locale);
                final installedRecord = installedById[entry.id];
                final installing = manager?.catalogInstallOf(entry.id);
                return PluginGridCard(
                  key: ValueKey('catalog-row:${entry.id}'),
                  title: label,
                  description: description,
                  iconBuilder: manager?.catalogIconOf(entry),
                  onTap: () {
                    if (installedRecord != null &&
                        entry.isCommunity &&
                        _communityEntryForInstalled(
                              manager!,
                              installedRecord,
                            ) !=
                            null) {
                      _select(_InstalledSelection(entry.id));
                    } else {
                      _select(_CatalogSelection(entry.id));
                    }
                  },
                  trailing: installedRecord == null
                      ? _CatalogAddControl(
                          label: label,
                          installingStage: installing == null
                              ? null
                              : _localizeStage(
                                  l10n,
                                  installing.stage,
                                  fallback: l10n.pluginsInstalling,
                                ),
                          onInstall: () =>
                              unawaited(_installCatalogEntry(manager!, entry)),
                        )
                      : Icon(
                          Codicons.chevronRight,
                          size: 14,
                          color: SettingsColors.textTertiary,
                        ),
                  absorbTrailingTap: installedRecord == null,
                );
              }

              Widget extensionCard(Customization item) {
                final identity = _extensionIdentity(item);
                void onSelect() => _select(_ExtensionSelection(identity));
                if (widget.extensionRowBuilder case final builder?) {
                  return builder(
                    context,
                    item,
                    selected: false,
                    onSelect: onSelect,
                  );
                }
                return PluginGridCard(
                  title: item.name,
                  description: item.description,
                  onTap: onSelect,
                );
              }

              if (manager == null) {
                slivers.add(
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(side, 16, side, 0),
                    sliver: SliverToBoxAdapter(
                      child: SettingsCard(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            child: Text(
                              l10n.pluginsUnsupported,
                              style: SettingsText.description,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
                firstSection = false;
                if (extensions.isNotEmpty) {
                  addSection(
                    title: l10n.pluginsSectionExtensions,
                    count: extensions.length,
                    cards: [for (final item in extensions) extensionCard(item)],
                  );
                }
              } else if (searching) {
                final hasHit =
                    installed.isNotEmpty ||
                    extensions.isNotEmpty ||
                    available.isNotEmpty ||
                    communityAllMatching.isNotEmpty;
                if (!hasHit) {
                  slivers.add(
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _CenteredEmptyState(
                        message: l10n.pluginsNoMatches,
                        actionLabel: widget.onClearSearch != null
                            ? l10n.pluginsClearSearch
                            : null,
                        onAction: widget.onClearSearch,
                      ),
                    ),
                  );
                } else {
                  if (installed.isNotEmpty) {
                    addSection(
                      title: l10n.pluginsSectionInstalled,
                      count: installed.length,
                      cards: [for (final r in installed) installedCard(r)],
                    );
                  }
                  if (extensions.isNotEmpty) {
                    addSection(
                      title: l10n.pluginsSectionExtensions,
                      count: extensions.length,
                      cards: [for (final e in extensions) extensionCard(e)],
                    );
                  }
                  if (available.isNotEmpty) {
                    addSection(
                      title: l10n.pluginsSectionAvailable,
                      count: available.length,
                      cards: [for (final e in available) catalogCard(e)],
                    );
                  }
                  if (communityAllMatching.isNotEmpty) {
                    addSection(
                      title: l10n.pluginsSectionCommunity,
                      count: communityAllMatching.length,
                      headingTrailing: submitPluginLink(),
                      cards: [
                        for (final e in communityAllMatching) catalogCard(e),
                      ],
                    );
                  }
                }
              } else {
                switch (widget.filter) {
                  case PluginFilterTab.all:
                    final completelyEmpty =
                        manager.initialized &&
                        installedAll.isEmpty &&
                        available.isEmpty &&
                        communityAllMatching.isEmpty &&
                        extensions.isEmpty;
                    if (completelyEmpty) {
                      slivers.add(
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _buildEmptyWelcome(context),
                        ),
                      );
                    } else {
                      final activeGroup = [
                        for (final r in installed)
                          if (_pinnedEnabledIds.contains(r.id) || r.enabled) r,
                      ];
                      final inactiveGroup = [
                        for (final r in installed)
                          if (!_pinnedEnabledIds.contains(r.id) && !r.enabled)
                            r,
                      ];
                      if (activeGroup.isNotEmpty) {
                        addSection(
                          title: l10n.pluginsSectionEnabled,
                          count: activeGroup.length,
                          cards: [
                            for (final r in activeGroup) installedCard(r),
                          ],
                        );
                      }
                      if (inactiveGroup.isNotEmpty || installedAll.isEmpty) {
                        addSection(
                          title: l10n.pluginsSectionInstalled,
                          count: inactiveGroup.length,
                          cards: [
                            for (final r in inactiveGroup) installedCard(r),
                          ],
                          empty: Text(
                            l10n.pluginsEmptyInstalled,
                            style: SettingsText.description.copyWith(
                              color: SettingsColors.textTertiary,
                            ),
                          ),
                        );
                      }
                      if (extensions.isNotEmpty ||
                          (widget.showExtensionsEmptyHint &&
                              installedAll.isEmpty)) {
                        addSection(
                          title: l10n.pluginsSectionExtensions,
                          count: extensions.length,
                          cards: [for (final e in extensions) extensionCard(e)],
                          empty: Text(
                            l10n.customizeEmptyPlugins,
                            style: SettingsText.description.copyWith(
                              color: SettingsColors.textTertiary,
                            ),
                          ),
                        );
                      }
                      if (available.isNotEmpty ||
                          !manager.initialized ||
                          manager.catalog.isEmpty) {
                        addSection(
                          title: l10n.pluginsSectionAvailable,
                          count: available.length,
                          cards: [for (final e in available) catalogCard(e)],
                          empty: Text(
                            manager.initialized
                                ? l10n.pluginsCatalogEmpty
                                : l10n.pluginsCatalogLoading,
                            style: SettingsText.description.copyWith(
                              color: SettingsColors.textTertiary,
                            ),
                          ),
                        );
                      }
                      if (communityAllMatching.isNotEmpty) {
                        addSection(
                          title: l10n.pluginsSectionCommunity,
                          count: communityAllMatching.length,
                          headingTrailing: submitPluginLink(),
                          cards: [
                            for (final e in communityAllMatching)
                              catalogCard(e),
                          ],
                        );
                      }
                    }
                  case PluginFilterTab.enabled:
                    final enabled = [
                      for (final r in installed)
                        if (r.enabled) r,
                    ];
                    final enabledExtensions = [
                      for (final e in extensions)
                        if (e.enabled == true) e,
                    ];
                    if (enabled.isEmpty && enabledExtensions.isEmpty) {
                      slivers.add(
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _CenteredEmptyState(
                            message: l10n.pluginsEmptyEnabled,
                          ),
                        ),
                      );
                    } else {
                      if (enabled.isNotEmpty) {
                        addSection(
                          title: l10n.pluginsSectionEnabled,
                          count: enabled.length,
                          cards: [for (final r in enabled) installedCard(r)],
                        );
                      }
                      if (enabledExtensions.isNotEmpty) {
                        addSection(
                          title: l10n.pluginsSectionExtensions,
                          count: enabledExtensions.length,
                          cards: [
                            for (final e in enabledExtensions) extensionCard(e),
                          ],
                        );
                      }
                    }
                  case PluginFilterTab.available:
                    final showCommunityLoading =
                        manager.communityCatalogLoading &&
                        communityUninstalledMatching.isEmpty;
                    if (available.isEmpty &&
                        communityUninstalledMatching.isEmpty &&
                        !showCommunityLoading) {
                      slivers.add(
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _CenteredEmptyState(
                            message: manager.initialized
                                ? l10n.pluginsCatalogEmpty
                                : l10n.pluginsCatalogLoading,
                          ),
                        ),
                      );
                    } else {
                      if (available.isNotEmpty ||
                          (!manager.initialized &&
                              communityUninstalledMatching.isEmpty)) {
                        addSection(
                          title: l10n.pluginsSectionAvailable,
                          count: available.length,
                          cards: [for (final e in available) catalogCard(e)],
                          empty: !manager.initialized
                              ? Text(
                                  l10n.pluginsCatalogLoading,
                                  style: SettingsText.description.copyWith(
                                    color: SettingsColors.textTertiary,
                                  ),
                                )
                              : null,
                        );
                      }
                      if (communityUninstalledMatching.isNotEmpty ||
                          showCommunityLoading) {
                        addSection(
                          title: l10n.pluginsSectionCommunity,
                          count: communityUninstalledMatching.length,
                          headingTrailing: submitPluginLink(),
                          cards: [
                            for (final e in communityUninstalledMatching)
                              catalogCard(e),
                          ],
                          empty: showCommunityLoading
                              ? Text(
                                  l10n.pluginsCommunityLoading,
                                  style: SettingsText.description.copyWith(
                                    color: SettingsColors.textTertiary,
                                  ),
                                )
                              : null,
                        );
                      }
                    }
                }
              }

              slivers.add(
                const SliverToBoxAdapter(child: SizedBox(height: 64)),
              );

              return ScrollEdgeFade(
                fadeLength: 24,
                repaint: _browseScroll,
                child: CustomScrollView(
                  controller: _browseScroll,
                  slivers: slivers,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyWelcome(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Codicons.extensions,
                size: 32,
                color: SettingsColors.iconTertiary,
              ),
              const SizedBox(height: 14),
              Text(
                l10n.pluginsEmptyWelcomeTitle,
                textAlign: TextAlign.center,
                style: SettingsText.title.copyWith(fontSize: 16),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.pluginsEmptyWelcomeBody,
                textAlign: TextAlign.center,
                style: SettingsText.description,
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  PluginPillButton(
                    label: l10n.pluginsInstallButton,
                    icon: Codicons.add,
                    primary: true,
                    onTap: _requestInstall,
                  ),
                  if (widget.onCreateWithChat case final create?)
                    PluginPillButton(
                      label: l10n.pluginsCreateWithChat,
                      icon: Codicons.sparkle,
                      onTap: create,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _buildDetail(
    BuildContext context,
    KernelPluginManager? manager, {
    required _PluginSelection? selection,
  }) {
    if (selection == null) return null;
    switch (selection) {
      case _InstalledSelection(:final id):
        if (manager == null) return null;
        final record = manager.installed
            .where((item) => item.id == id)
            .firstOrNull;
        if (record == null) return null;
        final communityEntry = _communityEntryForInstalled(manager, record);
        return _InstalledPluginDetail(
          key: ValueKey('installed-detail:$id'),
          manager: manager,
          record: record,
          communityEntry: communityEntry,
          cliProbe: manager.cliProbes[id],
          onBack: () => _select(null),
          onToggleEnabled: (enabled) =>
              _toggleEnabled(manager, id, enabled, fromDetail: true),
          onUninstalled: (label) =>
              _showToast(context.l10n.pluginsToastUninstalled(label)),
          pickDirectory: _pickDirectory,
          pickFile: _pickFile,
          openUrl: _openUrl,
          commentsService: widget.commentsService,
          forgeAccounts: widget.forgeAccounts,
        );
      case _CatalogSelection(:final id):
        if (manager == null) return null;
        final entry = _findCatalogEntry(manager, id);
        if (entry == null) return null;
        final catalogErr = manager.catalogInstallErrorOf(id);
        final locale = _localeTag(context);
        return _CatalogPluginDetail(
          key: ValueKey('catalog-detail:$id'),
          entry: entry,
          iconBuilder: manager.catalogIconOf(entry),
          cliProbe: manager.cliProbes[id],
          installing: manager.catalogInstallOf(id),
          error: catalogErr == null
              ? null
              : _formatError(context.l10n, catalogErr),
          loadReadme: entry.isCommunity
              ? () => manager.loadPluginReadme(entry, locale)
              : null,
          onBack: () => _select(null),
          onInstall: () => unawaited(_installCatalogEntry(manager, entry)),
          openUrl: _openUrl,
          commentsService: widget.commentsService,
          forgeAccounts: widget.forgeAccounts,
        );
      case _ExtensionSelection(:final identity):
        final item = widget.extensions
            .where((ext) => _extensionIdentity(ext) == identity)
            .firstOrNull;
        if (item == null) return null;
        if (widget.extensionDetailBuilder case final builder?) {
          return builder(
            context,
            item,
            split: false,
            onBack: () => _select(null),
          );
        }
        return _FallbackExtensionDetail(
          item: item,
          onBack: () => _select(null),
        );
    }
  }
}

// =============================================================================
// Shared UI primitives (reused by PluginsView for remote/extension views)
// =============================================================================

/// Quiet section heading with a tabular item count.
class PluginSectionHeading extends StatelessWidget {
  const PluginSectionHeading({
    super.key,
    required this.title,
    required this.count,
    this.trailing,
  });

  final String title;
  final int count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final titleGroup = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SettingsText.heading,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$count',
          style: SettingsText.description.copyWith(
            color: SettingsColors.textQuaternary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
    if (trailing == null) return titleGroup;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: titleGroup,
          ),
        ),
        const SizedBox(width: 8),
        trailing!,
      ],
    );
  }
}

/// Bare plugin icon without any background box or border.
class PluginBareIcon extends StatelessWidget {
  const PluginBareIcon({
    super.key,
    this.builder,
    required this.size,
    this.fallbackIcon = Codicons.package,
    this.fallbackSize,
  });

  final Widget Function(double size, Color color)? builder;
  final double size;
  final IconData fallbackIcon;
  final double? fallbackSize;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Center(
      child: builder != null
          ? builder!(size, SettingsColors.textPrimary)
          : Icon(
              fallbackIcon,
              size: fallbackSize ?? (size * 0.78),
              color: SettingsColors.iconTertiary,
            ),
    ),
  );
}

/// Borderless 68px single-row horizontal card for the plugins grid.
class PluginGridCard extends StatefulWidget {
  const PluginGridCard({
    super.key,
    required this.title,
    this.description = '',
    this.descriptionColor,
    this.muted = false,
    this.iconBuilder,
    this.fallbackIcon = Codicons.package,
    this.trailing,
    this.absorbTrailingTap = true,
    required this.onTap,
  });

  final String title;
  final String description;
  final Color? descriptionColor;
  final bool muted;
  final Widget Function(double size, Color color)? iconBuilder;
  final IconData fallbackIcon;
  final Widget? trailing;

  /// When true, absorbs taps on [trailing] so interactive controls (switches,
  /// '+' install buttons) never trigger [onTap]. Set false for passive
  /// affordances such as a chevron.
  final bool absorbTrailingTap;
  final VoidCallback onTap;

  @override
  State<PluginGridCard> createState() => _PluginGridCardState();
}

class _PluginGridCardState extends State<PluginGridCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final optical = ThemeSurfaceStyle.current != null;
    final active = _pressed || _hovered;
    final bg = active
        ? Color.alphaBlend(SettingsColors.hover, SettingsColors.card)
        : SettingsColors.card;
    final card = Semantics(
      button: true,
      label: widget.description.isEmpty
          ? widget.title
          : '${widget.title}. ${widget.description}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            height: 68,
            padding: const EdgeInsets.fromLTRB(16, 0, 14, 0),
            decoration: optical
                ? null
                : BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(12),
                    border: switch (themeColors.get('contrastBorder')) {
                      final border? => Border.all(color: border),
                      null => null,
                    },
                  ),
            child: Row(
              children: [
                Opacity(
                  opacity: widget.muted ? 0.56 : 1,
                  child: PluginBareIcon(
                    builder: widget.iconBuilder,
                    size: 28,
                    fallbackIcon: widget.fallbackIcon,
                    fallbackSize: 22,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Opacity(
                        opacity: widget.muted ? 0.56 : 1,
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsText.label.copyWith(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                          ),
                        ),
                      ),
                      if (widget.description.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          widget.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsText.description.copyWith(
                            color:
                                widget.descriptionColor ??
                                SettingsColors.textTertiary,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.trailing case final trailing?) ...[
                  const SizedBox(width: 10),
                  if (widget.absorbTrailingTap)
                    // Absorb tap gestures so toggling a switch or clicking '+'
                    // never opens the detail view underneath.
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: trailing,
                    )
                  else
                    trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return OpticalHoverRim.card(
      scale: SpecularScale.compact,
      borderRadius: BorderRadius.circular(12),
      frosted: true,
      showInnerTopHighlight: true,
      enabled: true,
      hovered: active,
      child: card,
    );
  }
}

/// Compact 32px pill button (tonal borderless or solid accent primary).
class PluginPillButton extends StatelessWidget {
  const PluginPillButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.leading,
    this.trailingIcon,
    this.primary = false,
    this.compact = false,
    this.spinning = false,
    this.iconOnly = false,
    this.tooltip,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final Widget? leading;
  final IconData? trailingIcon;
  final bool primary;
  final bool compact;
  final bool spinning;
  final bool iconOnly;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final colors = themeColors;
    Widget button = Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) {
          final Color bg;
          final Color fg;
          if (primary) {
            bg = enabled && hovered
                ? colors['button.hoverBackground']
                : colors['button.background'];
            fg = colors['button.foreground'];
          } else {
            bg = enabled && hovered
                ? Color.alphaBlend(SettingsColors.hover, SettingsColors.card)
                : SettingsColors.card;
            fg = SettingsColors.textPrimary;
          }
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Opacity(
              opacity: enabled || spinning ? 1 : 0.45,
              child: OpticalControlSurface(
                tier: primary
                    ? OpticalControlTier.primary
                    : OpticalControlTier.chip,
                hovered: enabled && hovered,
                selected: primary,
                height: compact ? 28 : 32,
                padding: EdgeInsets.symmetric(
                  horizontal: iconOnly
                      ? (compact ? 7 : 9)
                      : (compact ? 11 : 13),
                ),
                borderRadius: BorderRadius.circular(16),
                fallbackDecoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (spinning) ...[
                      IdeSpinning(
                        Icon(
                          Codicons.loading,
                          size: compact ? 12.5 : 13.5,
                          color: fg,
                        ),
                      ),
                      if (!iconOnly) const SizedBox(width: 6),
                    ] else if (leading case final leading?) ...[
                      IconTheme.merge(
                        data: IconThemeData(color: fg),
                        child: leading,
                      ),
                      if (!iconOnly) const SizedBox(width: 5),
                    ] else if (icon case final icon?) ...[
                      Icon(icon, size: compact ? 13 : 14, color: fg),
                      if (!iconOnly) const SizedBox(width: 5),
                    ],
                    if (!iconOnly)
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: compact ? 12 : 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    if (trailingIcon case final trailingIcon?
                        when !iconOnly) ...[
                      const SizedBox(width: 4),
                      Icon(trailingIcon, size: 12, color: fg),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (tooltip case final tip? when tip.isNotEmpty) {
      button = IdeHover(message: tip, child: button);
    }
    return button;
  }
}

class _CatalogAddControl extends StatelessWidget {
  const _CatalogAddControl({
    required this.label,
    required this.installingStage,
    required this.onInstall,
  });

  final String label;
  final String? installingStage;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (installingStage case final stage?) {
      return IdeHover(
        message: stage,
        child: Semantics(
          label: stage,
          child: SizedBox.square(
            dimension: 30,
            child: Center(
              child: IdeSpinning(
                Icon(
                  Codicons.loading,
                  size: 15,
                  color: SettingsColors.textSecondary,
                ),
              ),
            ),
          ),
        ),
      );
    }
    final semantic = l10n.pluginsInstallSemantic(label);
    return IdeHover(
      message: semantic,
      child: Semantics(
        button: true,
        label: semantic,
        excludeSemantics: true,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onInstall,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hovered ? SettingsColors.hover : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Codicons.add,
                size: 17,
                color: hovered
                    ? SettingsColors.textPrimary
                    : SettingsColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CenteredEmptyState extends StatelessWidget {
  const _CenteredEmptyState({
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 64),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: SettingsText.label.copyWith(
              color: SettingsColors.textTertiary,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 12),
            HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onAction,
                child: Text(
                  actionLabel!,
                  style: SettingsText.description.copyWith(
                    color: AppColors.accent,
                    fontWeight: FontWeight.w500,
                    decoration: hovered
                        ? TextDecoration.underline
                        : TextDecoration.none,
                    decorationColor: AppColors.accent,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _PluginToastPill extends StatelessWidget {
  const _PluginToastPill({
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return OpticalDialogSurface.wrap(
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      borderRadius: BorderRadius.circular(999),
      showTopHighlight: false,
      showTopAura: false,
      shadows: ThemeSurfaceStyle.current?.elev2Shadows,
      fallbackDecoration: BoxDecoration(
        color: colors['menu.background'],
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors['menu.border']),
        boxShadow: [
          BoxShadow(
            color: colors['widget.shadow'],
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors['menu.foreground'],
                  fontSize: 12.5,
                ),
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(width: 10),
              HoverBuilder(
                cursor: SystemMouseCursors.click,
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onAction,
                  child: Text(
                    actionLabel!,
                    style: TextStyle(
                      color: AppColors.accent,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      decoration: hovered
                          ? TextDecoration.underline
                          : TextDecoration.none,
                      decorationColor: AppColors.accent,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Centered single-column detail frame with a sticky back bar that fades in
/// a compact title and trailing action once the hero scrolls out of view.
class PluginDetailFrame extends StatefulWidget {
  const PluginDetailFrame({
    super.key,
    required this.title,
    required this.onBack,
    this.children = const [],
    this.body,
    this.backLabel,
    this.showMiniIcon = true,
    this.showMini = false,
    this.iconBuilder,
    this.fallbackIcon = Codicons.package,
    this.trailing,
    this.miniTrailing,
  });

  final String title;
  final VoidCallback onBack;
  final String? backLabel;
  final bool showMiniIcon;

  /// External mini-title state when [body] owns its own scrollable widget.
  final bool showMini;

  final Widget Function(double size, Color color)? iconBuilder;
  final IconData fallbackIcon;

  /// Always-visible actions pinned to the right of the sticky back bar.
  final Widget? trailing;

  /// Actions that fade into the sticky bar once the hero scrolls out of view
  /// (ignored when [trailing] is provided).
  final Widget? miniTrailing;
  final List<Widget> children;

  /// Custom body replacing the default centered [ListView] (for editors that
  /// manage their own scrolling). Receives the computed horizontal inset.
  final Widget Function(BuildContext context, double side)? body;

  @override
  State<PluginDetailFrame> createState() => _PluginDetailFrameState();
}

class _PluginDetailFrameState extends State<PluginDetailFrame> {
  final _scroll = SmoothScrollController();
  bool _showMini = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final showMini = _scroll.offset > 76;
    if (showMini != _showMini && mounted) {
      setState(() => _showMini = showMini);
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return false;
    }
    if (FloatingRegistry.isPopoverOpen) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    widget.onBack();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return WorkspaceWidthBuilder(
      builder: (context, side, _) {
        final isShowMini = widget.body != null ? widget.showMini : _showMini;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 52,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: side),
                child: Row(
                  children: [
                    Transform.translate(
                      offset: const Offset(-6, 0),
                      child: Semantics(
                        container: true,
                        button: true,
                        label: l10n.customizeBack,
                        excludeSemantics: true,
                        child: HoverBuilder(
                          cursor: SystemMouseCursors.click,
                          builder: (context, hovered) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onBack,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 120),
                              height: 28,
                              padding: const EdgeInsets.fromLTRB(4, 0, 10, 0),
                              decoration: BoxDecoration(
                                color: hovered
                                    ? SettingsColors.hover
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Codicons.chevronLeft,
                                    size: 15,
                                    color: hovered
                                        ? SettingsColors.textPrimary
                                        : SettingsColors.textSecondary,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    widget.backLabel ?? l10n.sidebarPlugins,
                                    style: SettingsText.label.copyWith(
                                      color: hovered
                                          ? SettingsColors.textPrimary
                                          : SettingsColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (widget.trailing == null || isShowMini)
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 140),
                            child: isShowMini
                                ? Row(
                                    key: const ValueKey('detail-mini-title'),
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (widget.showMiniIcon) ...[
                                        PluginBareIcon(
                                          builder: widget.iconBuilder,
                                          size: 18,
                                          fallbackIcon: widget.fallbackIcon,
                                          fallbackSize: 14,
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                      Flexible(
                                        child: Text(
                                          widget.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: SettingsText.label.copyWith(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    if (widget.trailing case final trailing?)
                      Expanded(
                        flex: isShowMini ? 2 : 1,
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: trailing,
                          ),
                        ),
                      )
                    else if (widget.miniTrailing case final trailing?)
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 140),
                        child: isShowMini
                            ? KeyedSubtree(
                                key: const ValueKey('detail-mini-trailing'),
                                child: trailing,
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: switch (widget.body) {
                final body? => body(context, side),
                null => ScrollEdgeFade(
                  fadeLength: 24,
                  repaint: _scroll,
                  child: ListView(
                    controller: _scroll,
                    padding: EdgeInsets.fromLTRB(side, 6, side, 88),
                    children: widget.children,
                  ),
                ),
              },
            ),
          ],
        );
      },
    );
  }
}

/// Borderless detail hero row aligned to [SettingsGroup]'s 8px horizontal inset.
class PluginDetailHero extends StatelessWidget {
  const PluginDetailHero({
    super.key,
    required this.title,
    this.description = '',
    this.subtitle,
    this.iconBuilder,
    this.fallbackIcon = Codicons.package,
    this.trailing = const [],
  });

  final String title;
  final String description;
  final Widget? subtitle;
  final Widget Function(double size, Color color)? iconBuilder;
  final IconData fallbackIcon;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 28),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        PluginBareIcon(
          builder: iconBuilder,
          size: 44,
          fallbackIcon: fallbackIcon,
          fallbackSize: 28,
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: SettingsText.title.copyWith(
                  fontSize: 20,
                  letterSpacing: -0.4,
                  height: 1.25,
                ),
              ),
              if (subtitle case final subtitle?) ...[
                const SizedBox(height: 3),
                subtitle,
              ] else if (description.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  description,
                  style: SettingsText.description.copyWith(fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        if (trailing.isNotEmpty) ...[
          const SizedBox(width: 14),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, child) in trailing.indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                child,
              ],
            ],
          ),
        ],
      ],
    ),
  );
}

// =============================================================================
// Detail Views
// =============================================================================

class _FallbackExtensionDetail extends StatelessWidget {
  const _FallbackExtensionDetail({required this.item, required this.onBack});

  final Customization item;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PluginDetailFrame(
      title: item.name,
      onBack: onBack,
      children: [
        PluginDetailHero(title: item.name, description: item.description),
        if (item.path.isNotEmpty || (item.detail?.isNotEmpty ?? false))
          SettingsCard(
            children: [
              if (item.path.isNotEmpty)
                SettingsRow(
                  label: l10n.pluginsMoreInfoHeading,
                  below: [SelectableText(item.path, style: SettingsText.path)],
                ),
              if (item.detail case final detail? when detail.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.code,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: SettingsColors.divider),
                    ),
                    child: SelectableText(detail, style: SettingsText.path),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

const _advancedConfigKeys = <String>{
  'extraArgs',
  'useLegacyAcpFlag',
  'disableKeyring',
  'settingsFile',
  'sessionDir',
  'dataDir',
  'tokenFile',
  'sessionAuth',
};

class _InstalledPluginDetail extends StatefulWidget {
  const _InstalledPluginDetail({
    super.key,
    required this.manager,
    required this.record,
    this.communityEntry,
    required this.cliProbe,
    required this.onBack,
    required this.onToggleEnabled,
    required this.onUninstalled,
    required this.pickDirectory,
    required this.pickFile,
    required this.openUrl,
    this.commentsService,
    this.forgeAccounts,
  });

  final KernelPluginManager manager;
  final InstalledPluginRecord record;
  final CatalogEntry? communityEntry;
  final PluginCliProbe? cliProbe;
  final VoidCallback onBack;
  final Future<void> Function(bool enabled) onToggleEnabled;
  final ValueChanged<String> onUninstalled;
  final Future<String?> Function() pickDirectory;
  final Future<String?> Function() pickFile;
  final Future<void> Function(String url) openUrl;
  final PluginCommentsService? commentsService;
  final ForgeAccounts? forgeAccounts;

  @override
  State<_InstalledPluginDetail> createState() => _InstalledPluginDetailState();
}

class _InstalledPluginDetailState extends State<_InstalledPluginDetail> {
  int _configLoadGen = 0;

  final Map<String, String> _textDraft = {};
  final Map<String, TextEditingController> _secretControllers = {};
  final Map<String, FocusNode> _secretFocusNodes = {};
  final Map<String, bool> _boolDraft = {};
  final Map<String, String?> _enumDraft = {};
  final Set<String> _storedSecrets = {};
  final Set<String> _clearedSecrets = {};
  final Set<String> _revealedSecrets = {};

  bool _savingConfig = false;
  bool _pendingSave = false;
  bool _configSaved = false;
  String? _configError;
  Timer? _savedTimer;

  bool _cliGuideOpen = false;
  bool _advancedOpen = false;
  bool _aboutOpen = false;

  int _statusRefreshGen = 0;

  bool get _busy => widget.manager.pluginBusyOf(widget.record.id) != null;

  bool get _supportsStatusPanel => widget.record.manifest.capabilities.contains(
    KernelCapability.statusPanel,
  );

  bool get _supportsQuota =>
      widget.record.manifest.capabilities.contains(KernelCapability.quota);

  bool get _supportsAccounts =>
      widget.record.manifest.capabilities.contains(KernelCapability.accounts) ||
      widget.record.manifest.accounts != null;

  @override
  void initState() {
    super.initState();
    _loadConfig();
    _scheduleStatusRefresh();
  }

  @override
  void didUpdateWidget(_InstalledPluginDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final idChanged =
        oldWidget.record.id != widget.record.id ||
        !identical(oldWidget.manager, widget.manager);
    if (idChanged ||
        !_sameSchema(
          oldWidget.record.manifest.configSchema,
          widget.record.manifest.configSchema,
        )) {
      _disposeSecrets();
      _configError = null;
      _configSaved = false;
      _loadConfig();
    }
    if (idChanged) {
      _cliGuideOpen = false;
      _advancedOpen = false;
      _aboutOpen = false;
      _statusRefreshGen++;
      _scheduleStatusRefresh();
    } else if (!oldWidget.record.enabled && widget.record.enabled) {
      _scheduleStatusRefresh();
    }
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    _disposeSecrets();
    super.dispose();
  }

  void _disposeSecrets() {
    for (final c in _secretControllers.values) {
      c.dispose();
    }
    _secretControllers.clear();
    for (final f in _secretFocusNodes.values) {
      f.dispose();
    }
    _secretFocusNodes.clear();
  }

  void _scheduleStatusRefresh({bool force = false}) {
    if (!widget.record.enabled && !force) return;
    final wantsStatus = _supportsStatusPanel;
    final wantsQuota = _supportsQuota;
    final wantsAccounts = _supportsAccounts;
    if (!wantsStatus && !wantsQuota && !wantsAccounts) return;
    final gen = ++_statusRefreshGen;
    final pluginId = widget.record.id;
    final manager = widget.manager;
    scheduleMicrotask(() {
      if (!mounted ||
          gen != _statusRefreshGen ||
          widget.record.id != pluginId ||
          !identical(widget.manager, manager)) {
        return;
      }
      final actionInFlight = manager.runningActionOf(pluginId) != null;
      if (wantsStatus) {
        if (force || !actionInFlight || manager.statusOf(pluginId) == null) {
          unawaited(
            manager.refreshPluginStatus(pluginId, refresh: force).catchError((
              Object error,
            ) {
              debugPrint('Plugin status refresh failed for $pluginId: $error');
              return null;
            }),
          );
        }
      } else if (wantsQuota) {
        if (force || !actionInFlight || manager.quotaOf(pluginId) == null) {
          unawaited(
            manager.refreshPluginQuota(pluginId, force: force).catchError((
              Object error,
            ) {
              debugPrint('Plugin quota refresh failed for $pluginId: $error');
              return null;
            }),
          );
        }
      }
      if (wantsAccounts) {
        if (force || !actionInFlight || manager.accountsOf(pluginId) == null) {
          unawaited(
            manager.refreshPluginAccounts(pluginId, refresh: force).catchError((
              Object error,
            ) {
              debugPrint(
                'Plugin accounts refresh failed for $pluginId: $error',
              );
              return null;
            }),
          );
        }
      }
    });
  }

  Future<void> _runAccountAction({
    required String action,
    String? accountId,
    bool? enabled,
    String? label,
    List<String>? order,
    String? strategy,
  }) async {
    await widget.manager.startPluginAccountAction(
      widget.record.id,
      action: action,
      accountId: accountId,
      enabled: enabled,
      label: label,
      order: order,
      strategy: strategy,
    );
  }

  Future<void> _renameAccount(PluginAccountInfo account) async {
    final nextLabel = await showIdeModal<String>(
      context,
      builder: (_) => _RenameAccountModal(initialLabel: account.label),
    );
    if (!mounted || nextLabel == null || nextLabel.isEmpty) return;
    if (nextLabel == account.label) return;
    await _runAccountAction(
      action: 'rename',
      accountId: account.id,
      label: nextLabel,
    );
  }

  Future<void> _removeAccount(PluginAccountInfo account) async {
    final l10n = context.l10n;
    final confirmed = await showIdeModal<bool>(
      context,
      builder: (context) => IdeModal(
        title: l10n.pluginsActionConfirmTitle(l10n.commonDelete),
        maxWidth: 420,
        actions: [
          IdeButton(
            label: l10n.commonCancel,
            secondary: true,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          IdeButton(
            label: l10n.commonDelete,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
        child: Text(
          l10n.pluginsAccountRemoveConfirm(account.label),
          style: SettingsText.description,
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runAccountAction(action: 'remove', accountId: account.id);
  }

  Future<void> _moveAccount(
    List<PluginAccountInfo> list,
    int fromIndex,
    int toIndex,
  ) async {
    if (fromIndex < 0 ||
        toIndex < 0 ||
        fromIndex >= list.length ||
        toIndex >= list.length ||
        fromIndex == toIndex) {
      return;
    }
    final next = [for (final a in list) a.id];
    final moved = next.removeAt(fromIndex);
    next.insert(toIndex, moved);
    await _runAccountAction(action: 'reorder', order: next);
  }

  Future<void> _runPluginAction(PluginActionSpec action) async {
    final manager = widget.manager;
    final pluginId = widget.record.id;
    if (_busy || manager.runningActionOf(pluginId) != null || action.disabled) {
      return;
    }
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final label = action.label.resolve(locale);
    if (action.confirm case final confirm? when confirm.isNotEmpty) {
      final body = confirm.resolve(locale).trim();
      if (body.isNotEmpty) {
        final confirmed = await showIdeModal<bool>(
          context,
          builder: (context) => IdeModal(
            title: l10n.pluginsActionConfirmTitle(label),
            maxWidth: 420,
            actions: [
              IdeButton(
                label: l10n.commonCancel,
                secondary: true,
                onPressed: () => Navigator.of(context).pop(false),
              ),
              IdeButton(
                label: label,
                onPressed: () => Navigator.of(context).pop(true),
              ),
            ],
            child: Text(body, style: SettingsText.description),
          ),
        );
        if (confirmed != true || !mounted) return;
      }
    }
    await manager.startPluginAction(pluginId, action.id);
  }

  void _cancelRunningAction() {
    widget.manager.cancelPluginAction(widget.record.id);
  }

  static bool _sameSchema(
    List<PluginConfigField> a,
    List<PluginConfigField> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].type != b[i].type ||
          a[i].secret != b[i].secret) {
        return false;
      }
    }
    return true;
  }

  void _loadConfig() {
    final record = widget.record;
    final config = widget.manager.configOf(record.id);
    _disposeSecrets();
    _textDraft.clear();
    _boolDraft.clear();
    _enumDraft.clear();
    _clearedSecrets.clear();
    _revealedSecrets.clear();
    _configError = null;

    for (final field in record.manifest.configSchema) {
      final value = config[field.key];
      switch (field.type) {
        case PluginConfigFieldType.string:
          if (field.secret) {
            _secretControllers[field.key] = TextEditingController();
            final node = FocusNode();
            node.addListener(() {
              if (!node.hasFocus && mounted) {
                final text = _secretControllers[field.key]?.text ?? '';
                if (text.isNotEmpty) unawaited(_saveConfig());
              }
            });
            _secretFocusNodes[field.key] = node;
          } else {
            _textDraft[field.key] = value == null ? '' : '$value';
          }
        case PluginConfigFieldType.number:
          _textDraft[field.key] = value == null ? '' : '$value';
        case PluginConfigFieldType.boolean:
          _boolDraft[field.key] = value is bool
              ? value
              : field.defaultValue == true;
        case PluginConfigFieldType.enumeration:
          final candidate = value is String
              ? value
              : field.defaultValue is String
              ? field.defaultValue as String
              : null;
          _enumDraft[field.key] =
              candidate != null && field.enumValues.contains(candidate)
              ? candidate
              : null;
      }
    }

    final gen = ++_configLoadGen;
    if (record.manifest.secretKeys.isNotEmpty) {
      unawaited(
        widget.manager
            .secretsOf(record.id)
            .then((secrets) {
              if (!mounted || gen != _configLoadGen) return;
              setState(() {
                _storedSecrets
                  ..clear()
                  ..addAll(secrets.keys);
              });
            })
            .catchError((Object error) {
              debugPrint('Reading secrets for ${record.id} failed: $error');
            }),
      );
    } else {
      _storedSecrets.clear();
    }
  }

  Future<void> _saveConfig() async {
    if (_savingConfig) {
      _pendingSave = true;
      return;
    }
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final record = widget.record;
    final payload = <String, Object?>{};
    final writtenSecrets = <String>{};
    final clearedSecrets = <String>{};

    for (final field in record.manifest.configSchema) {
      switch (field.type) {
        case PluginConfigFieldType.string:
          if (field.secret) {
            final text = _secretControllers[field.key]?.text ?? '';
            if (text.isNotEmpty) {
              payload[field.key] = text;
              writtenSecrets.add(field.key);
            } else if (_clearedSecrets.contains(field.key)) {
              payload[field.key] = null;
              clearedSecrets.add(field.key);
            }
          } else {
            final trimmed = (_textDraft[field.key] ?? '').trim();
            payload[field.key] = trimmed.isEmpty ? null : trimmed;
          }
        case PluginConfigFieldType.number:
          final trimmed = (_textDraft[field.key] ?? '').trim();
          if (trimmed.isEmpty) {
            payload[field.key] = null;
          } else {
            final parsed = num.tryParse(trimmed);
            if (parsed == null || !parsed.isFinite) {
              setState(() {
                _configError = l10n.pluginsConfigInvalidNumber(
                  field.titleFor(locale),
                );
              });
              return;
            }
            payload[field.key] = parsed;
          }
        case PluginConfigFieldType.boolean:
          payload[field.key] =
              _boolDraft[field.key] ?? (field.defaultValue == true);
        case PluginConfigFieldType.enumeration:
          payload[field.key] = _enumDraft[field.key];
      }
    }

    setState(() {
      _savingConfig = true;
      _configError = null;
    });
    try {
      await widget.manager.updateConfig(record.id, payload);
      if (!mounted) return;
      for (final key in writtenSecrets) {
        _secretControllers[key]?.clear();
        _storedSecrets.add(key);
        _revealedSecrets.remove(key);
      }
      for (final key in clearedSecrets) {
        _storedSecrets.remove(key);
      }
      _clearedSecrets.clear();
      _savedTimer?.cancel();
      setState(() => _configSaved = true);
      _savedTimer = Timer(const Duration(milliseconds: 1800), () {
        if (mounted) setState(() => _configSaved = false);
      });
      unawaited(
        widget.manager.probeClis().catchError((Object error) {
          debugPrint('Plugin CLI probe failed: $error');
        }),
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() => _configError = _formatError(context.l10n, error));
      }
    } finally {
      if (mounted) {
        setState(() => _savingConfig = false);
        if (_pendingSave) {
          _pendingSave = false;
          unawaited(_saveConfig());
        }
      }
    }
  }

  Future<void> _recheckCli() =>
      widget.manager.startRecheckCli(widget.record.id);

  Future<void> _checkStatus() async {
    final pluginId = widget.record.id;
    final result = await widget.manager.startPluginCheckHealth(pluginId);
    if (mounted &&
        widget.record.id == pluginId &&
        result != null &&
        (_supportsStatusPanel || _supportsQuota)) {
      _scheduleStatusRefresh(force: true);
    }
  }

  Future<void> _reload() async {
    final pluginId = widget.record.id;
    final ok = await widget.manager.startPluginReload(pluginId);
    if (mounted && widget.record.id == pluginId && ok) {
      _loadConfig();
      setState(() {});
    }
  }

  Future<void> _update() async {
    final pluginId = widget.record.id;
    final updated = await widget.manager.startPluginUpdate(pluginId);
    if (mounted && widget.record.id == pluginId && updated != null) {
      _loadConfig();
      setState(() {});
    }
  }

  Future<void> _viewLogs() => showIdeModal<void>(
    context,
    builder: (context) => _PluginLogsDialog(
      manager: widget.manager,
      pluginId: widget.record.id,
      pluginLabel: widget.record.manifest.labelFor(_localeTag(context)),
    ),
  );

  Future<void> _uninstall() async {
    if (_busy) return;
    final label = widget.record.manifest.labelFor(_localeTag(context));
    final deleteData = await showIdeModal<bool>(
      context,
      builder: (context) => _UninstallPluginDialog(record: widget.record),
    );
    if (deleteData == null || !mounted) return;
    final ok = await widget.manager.startPluginUninstall(
      widget.record.id,
      deleteData: deleteData,
    );
    if (ok) widget.onUninstalled(label);
  }

  String? _resolveBusyLabel(AppLocalizations l10n, PluginBusyState? busy) =>
      switch (busy?.kind) {
        null => null,
        PluginBusyKind.checkingHealth => l10n.pluginsActionCheckingStatus,
        PluginBusyKind.reloading => l10n.pluginsActionReloading,
        PluginBusyKind.uninstalling => l10n.pluginsActionUninstalling,
        PluginBusyKind.updating => _localizeStage(
          l10n,
          busy!.stage,
          fallback: l10n.pluginsActionUpdating,
        ),
      };

  ({bool ok, bool isInfo, String message})? _resolveActionBanner(
    AppLocalizations l10n,
    String locale,
    PluginActionOutcome? outcome,
  ) {
    if (outcome == null) return null;
    if (outcome.cancelled) {
      return (ok: false, isInfo: true, message: l10n.pluginsActionCancelled);
    }
    if (outcome.error case final err?) {
      return (ok: false, isInfo: false, message: _formatError(l10n, err));
    }
    final rawMsg = outcome.message?.resolve(locale).trim();
    final msg = (rawMsg != null && rawMsg.isNotEmpty)
        ? _sanitizeText(l10n, rawMsg)
        : (outcome.ok ? null : l10n.pluginsActionFailed);
    if (msg == null) return null;
    return (ok: outcome.ok, isInfo: outcome.isInfo, message: msg);
  }

  Future<void> _pickFieldPath(
    PluginConfigField field, {
    required bool isFile,
  }) async {
    final picked = await (isFile ? widget.pickFile() : widget.pickDirectory());
    if (picked == null || !mounted || _savingConfig) return;
    setState(() {
      _textDraft[field.key] = picked;
      _configError = null;
    });
    unawaited(_saveConfig());
  }

  List<SidebarMenuItem> _overflowMenu(
    AppLocalizations l10n, {
    required bool canUpdate,
    required String? homepage,
  }) => [
    SidebarMenuItem(
      l10n.pluginsActionCheckStatus,
      icon: Codicons.pulse,
      onSelected: () => unawaited(_checkStatus()),
    ),
    SidebarMenuItem(
      l10n.pluginsActionReload,
      icon: Codicons.refresh,
      onSelected: () => unawaited(_reload()),
    ),
    if (canUpdate)
      SidebarMenuItem(
        l10n.pluginsActionUpdate,
        icon: Codicons.cloudDownload,
        onSelected: () => unawaited(_update()),
      ),
    SidebarMenuItem(
      l10n.pluginsActionLogs,
      icon: Codicons.output,
      onSelected: () => unawaited(_viewLogs()),
    ),
    if (homepage != null && _isHttpUrl(homepage)) ...[
      const SidebarMenuItem.divider(),
      SidebarMenuItem(
        l10n.pluginsCliOpenHomepage,
        icon: Codicons.linkExternal,
        onSelected: () => unawaited(widget.openUrl(homepage)),
      ),
    ],
    const SidebarMenuItem.divider(),
    SidebarMenuItem(
      l10n.pluginsActionUninstall,
      icon: Codicons.trash,
      destructive: true,
      onSelected: () => unawaited(_uninstall()),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final record = widget.record;
    final manager = widget.manager;
    final manifest = record.manifest;
    final label = manifest.labelFor(locale);
    final description = manifest.descriptionFor(locale);
    final parsedSource = _tryParseSource(record.source);
    final canUpdate =
        parsedSource is GitHubPluginSource ||
        parsedSource is NpmPluginSource ||
        parsedSource is BundledPluginSource;
    final iconBuilder = buildPluginIcon(
      manifest.icon,
      packageDir: manager.installDirOf(record.id),
    );
    final versionText = _formatVersion(record.version);
    final sourceText = parsedSource == null
        ? null
        : _sourceLabel(l10n, parsedSource, isLinked: record.isLinked);
    final busyState = manager.pluginBusyOf(record.id);
    final busy = busyState != null;
    final busyLabel = _resolveBusyLabel(l10n, busyState);
    final busyProgress = busyState?.progress;
    final toggling = manager.isTogglingPlugin(record.id);
    final health = manager.pluginHealthOf(record.id);
    final rawError = manager.pluginErrorOf(record.id);
    final displayError = rawError == null ? null : _formatError(l10n, rawError);
    final recheckingCli = manager.isRecheckingCli(record.id);
    final cliBinary = manifest.cli?.binary ?? '';
    final recheckMessage =
        manager.cliRecheckMissingOf(record.id) &&
            !(widget.cliProbe?.available ?? false)
        ? (cliBinary.isNotEmpty
              ? l10n.pluginsCliMissingTitle(cliBinary)
              : l10n.pluginsCliNotFound)
        : null;
    final runningAction = manager.runningActionOf(record.id);
    final runningActionId = runningAction?.trackingId;
    final actionBanner = _resolveActionBanner(
      l10n,
      locale,
      manager.actionOutcomeOf(record.id),
    );

    final installCommand =
        manifest.cli?.installCommand ?? health?.installCommand;
    final loginHint = manifest.cli?.loginHintFor(locale) ?? health?.loginHint;
    final homepage = manifest.cli?.homepage ?? manifest.homepage;
    final showCliSection =
        manifest.cli != null ||
        (installCommand != null && installCommand.isNotEmpty) ||
        (loginHint != null && loginHint.isNotEmpty);

    final statusPanel = manager.statusOf(record.id);
    final accountsSnapshot = manager.accountsOf(record.id);
    final loadingStatus = manager.isLoadingStatus(record.id);
    final statusError = manager.statusError(record.id);
    final showAccountsSection = _supportsAccounts || accountsSnapshot != null;
    final showStatusSection =
        _supportsStatusPanel ||
        _supportsQuota ||
        (statusPanel != null && !statusPanel.isEmpty) ||
        loadingStatus ||
        (statusError != null && statusError.isNotEmpty) ||
        manifest.actions.isNotEmpty ||
        runningActionId != null ||
        actionBanner != null;

    final statusListenable = Listenable.merge([manager, manager.quotaChanges]);

    final sections = <Widget>[
      if (showStatusSection)
        ListenableBuilder(
          listenable: statusListenable,
          builder: (context, _) {
            final liveAccounts = manager.accountsOf(record.id);
            final hideAccountCards =
                showAccountsSection && liveAccounts != null;
            final liveRunning = manager.runningActionOf(record.id);
            final liveRunningId = liveRunning?.trackingId;
            final liveBanner = _resolveActionBanner(
              l10n,
              locale,
              manager.actionOutcomeOf(record.id),
            );
            final liveBusy = manager.pluginBusyOf(record.id) != null;
            return _PluginStatusSection(
              pluginId: record.id,
              locale: locale,
              panel: manager.statusOf(record.id),
              quota: manager.quotaOf(record.id),
              supportsStatusPanel: _supportsStatusPanel,
              supportsQuota: _supportsQuota && !hideAccountCards,
              hideAccountCards: hideAccountCards,
              loadingStatus: manager.isLoadingStatus(record.id),
              loadingQuota: manager.isLoadingQuota(record.id),
              statusError: manager.statusError(record.id),
              quotaError: manager.quotaError(record.id),
              manifestActions: manifest.actions,
              runningActionId: liveRunningId,
              cancellingAction: liveRunning?.cancelling ?? false,
              actionProgress: liveRunning == null
                  ? null
                  : manager.actionProgressOf(
                      record.id,
                      liveRunning.progressActionId,
                    ),
              actionBanner: liveBanner,
              disableActions: liveBusy || !record.enabled,
              onRefresh:
                  _supportsStatusPanel || _supportsQuota || _supportsAccounts
                  ? () => _scheduleStatusRefresh(force: true)
                  : null,
              onRunAction: (action) => unawaited(_runPluginAction(action)),
              onCancelAction: _cancelRunningAction,
              onDismissBanner: () => manager.clearActionOutcome(record.id),
            );
          },
        ),
      if (showAccountsSection)
        ListenableBuilder(
          listenable: statusListenable,
          builder: (context, _) {
            final liveRunningId = manager
                .runningActionOf(record.id)
                ?.trackingId;
            final liveBusy = manager.pluginBusyOf(record.id) != null;
            return _PluginAccountsSection(
              pluginId: record.id,
              locale: locale,
              manifest: manifest.accounts,
              snapshot: manager.accountsOf(record.id),
              loading: manager.isLoadingAccounts(record.id),
              error: manager.accountsError(record.id),
              runningActionId: liveRunningId,
              disabled: liveBusy || !record.enabled,
              onAdd: () => unawaited(_runAccountAction(action: 'add')),
              onActivate: (id) => unawaited(
                _runAccountAction(action: 'activate', accountId: id),
              ),
              onToggleEnabled: (id, value) => unawaited(
                _runAccountAction(
                  action: 'setEnabled',
                  accountId: id,
                  enabled: value,
                ),
              ),
              onRename: (account) => unawaited(_renameAccount(account)),
              onRemove: (account) => unawaited(_removeAccount(account)),
              onMove: (list, from, to) =>
                  unawaited(_moveAccount(list, from, to)),
              onRefreshQuota: (accountId) => unawaited(
                _runAccountAction(action: 'refreshQuota', accountId: accountId),
              ),
              onSelectBalance: (strategy) => unawaited(
                _runAccountAction(action: 'setBalance', strategy: strategy),
              ),
            );
          },
        ),
      if (showCliSection)
        _CliSetupSection(
          cli: manifest.cli,
          probe: widget.cliProbe,
          health: health,
          installCommand: installCommand,
          loginHint: loginHint,
          rechecking: recheckingCli,
          recheckMessage: recheckMessage,
          onRecheck: manifest.cli != null
              ? () => unawaited(_recheckCli())
              : null,
          guideOpen: _cliGuideOpen,
          onToggleGuide: () => setState(() => _cliGuideOpen = !_cliGuideOpen),
        ),
      if (manifest.usesAppModels)
        ListenableBuilder(
          listenable: Listenable.merge([manager, ModelProviders.current]),
          builder: (context, _) {
            final l10n = context.l10n;
            final eligible = [
              for (final provider in ModelProviders.current.providers)
                if (provider.enabled &&
                    provider.id != builtinProviderId &&
                    provider.connected)
                  PluginModelProxyProviderOption.fromProvider(l10n, provider),
            ];
            final allowed = manager.modelProxyAllowedProvidersOf(record.id);
            return PluginModelProxySection(
              providers: eligible,
              allowedProviderIds: allowed,
              onToggleProvider: (providerId, value) {
                final next = Set.of(allowed);
                if (value) {
                  next.add(providerId);
                } else {
                  next.remove(providerId);
                }
                unawaited(manager.setModelProxyProviders(record.id, next));
              },
              onRevokeAll: () =>
                  unawaited(manager.revokeModelProxyAccess(record.id)),
            );
          },
        ),
      if (manifest.configSchema.isNotEmpty)
        ..._buildConfigSections(context, manifest.configSchema, locale),
    ];

    final hasMoreInfo =
        versionText != null ||
        sourceText != null ||
        (homepage != null && _isHttpUrl(homepage)) ||
        manifest.skillsDir != null ||
        manifest.mcpServers.isNotEmpty ||
        manifest.capabilities.isNotEmpty;

    return PluginDetailFrame(
      title: label,
      iconBuilder: iconBuilder,
      onBack: widget.onBack,
      miniTrailing: IdeSwitch(
        value: record.enabled,
        enabled: !busy && !toggling,
        height: 18,
        semanticLabel: l10n.pluginsToggleSemantic(label),
        onChanged: (value) => unawaited(widget.onToggleEnabled(value)),
      ),
      children: [
        PluginDetailHero(
          title: label,
          description: description,
          iconBuilder: iconBuilder,
          trailing: [
            IdeSwitch(
              value: record.enabled,
              enabled: !busy && !toggling,
              height: 22,
              semanticLabel: l10n.pluginsToggleSemantic(label),
              onChanged: (value) => unawaited(widget.onToggleEnabled(value)),
            ),
            SidebarMenu(
              width: 180,
              placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
              items: () =>
                  _overflowMenu(l10n, canUpdate: canUpdate, homepage: homepage),
              builder: (context, menuState) => IdeActionButton(
                icon: Codicons.ellipsis,
                tooltip: l10n.sidebarMoreActions,
                onPressed: menuState.open,
              ),
            ),
          ],
        ),
        if (busyLabel != null && busyLabel.isNotEmpty) ...[
          _TonalStrip(
            child: _BusyStatusLine(label: busyLabel, progress: busyProgress),
          ),
          const SizedBox(height: 16),
        ],
        if (manager.availableUpdates[record.id] case final update?
            when busyState?.kind != PluginBusyKind.updating) ...[
          _PluginUpdateBanner(
            update: update,
            fallbackCurrentVersion: record.version,
            disabled: busy,
            onUpdate: () => unawaited(_update()),
          ),
          const SizedBox(height: 16),
        ],
        if (displayError case final error?) ...[
          _Banner(
            message: error,
            tone: _BannerTone.error,
            onDismiss: () => manager.clearPluginError(record.id),
          ),
          const SizedBox(height: 16),
        ],
        if (health != null) ...[
          _HealthStrip(
            health: health,
            onDismiss: () => manager.clearPluginHealth(record.id),
          ),
          const SizedBox(height: 16),
        ],
        for (final (i, section) in sections.indexed) ...[
          if (i > 0) const SizedBox(height: 20),
          section,
        ],
        PluginReadmeSection(
          loadKey:
              'installed:${record.id}:$locale:${record.resolvedRef ?? record.version}:${widget.communityEntry?.commit ?? ''}',
          padding: EdgeInsets.only(top: sections.isEmpty ? 0 : 20),
          loadReadme: () async {
            final local = await manager.loadInstalledPluginReadme(record.id);
            if (local != null && local.trim().isNotEmpty) return local;
            if (widget.communityEntry case final entry?) {
              return manager.loadPluginReadme(entry, locale);
            }
            return null;
          },
        ),
        if (widget.communityEntry?.feedbackIssue case final feedbackIssue?) ...[
          const SizedBox(height: 20),
          PluginCommentsSection(
            feedbackIssue: feedbackIssue,
            pluginAuthor: widget.communityEntry?.author,
            openUrl: widget.openUrl,
            accounts: widget.forgeAccounts,
            service: widget.commentsService,
          ),
        ],
        if (hasMoreInfo) ...[
          const SizedBox(height: 18),
          _MoreInfoSection(
            open: _aboutOpen,
            onToggle: () => setState(() => _aboutOpen = !_aboutOpen),
            version: record.version,
            source: sourceText,
            homepage: homepage != null && _isHttpUrl(homepage)
                ? homepage
                : null,
            skillsDir: manifest.skillsDir,
            mcpServerNames: manifest.mcpServers.keys.toList(),
            capabilities: manifest.capabilities,
            openUrl: widget.openUrl,
          ),
        ],
      ],
    );
  }

  List<Widget> _buildConfigSections(
    BuildContext context,
    List<PluginConfigField> schema,
    String locale,
  ) {
    final l10n = context.l10n;
    final distinctGroups = <String>{
      for (final field in schema)
        if (field.groupFor(locale)?.trim() case final g? when g.isNotEmpty) g,
    };
    final result = <Widget>[];
    if (distinctGroups.length >= 2) {
      final buckets = <String, List<PluginConfigField>>{};
      for (final field in schema) {
        final raw = field.groupFor(locale)?.trim();
        final groupName = (raw != null && raw.isNotEmpty)
            ? raw
            : l10n.pluginsConfigOtherGroup;
        (buckets[groupName] ??= []).add(field);
      }
      var index = 0;
      for (final entry in buckets.entries) {
        result.add(
          _ConfigGroupBlock(
            title: entry.key,
            showSaved: index == 0 && _configSaved,
            error: index == buckets.length - 1 ? _configError : null,
            rows: [
              for (final field in entry.value)
                _buildConfigRow(context, field, locale),
            ],
          ),
        );
        index++;
      }
      return result;
    }

    final shouldSplit = schema.length >= 6;
    final primary = shouldSplit
        ? [
            for (final f in schema)
              if (!_advancedConfigKeys.contains(f.key)) f,
          ]
        : schema;
    final advanced = shouldSplit
        ? [
            for (final f in schema)
              if (_advancedConfigKeys.contains(f.key)) f,
          ]
        : const <PluginConfigField>[];

    result.add(
      _ConfigGroupBlock(
        title: l10n.pluginsConfigHeading,
        showSaved: _configSaved,
        error: advanced.isEmpty ? _configError : null,
        rows: [
          for (final field in primary) _buildConfigRow(context, field, locale),
        ],
      ),
    );
    if (advanced.isNotEmpty) {
      result.add(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsFolding(
              title: l10n.pluginsAdvancedHeading,
              summary: l10n.pluginsAdvancedCount(advanced.length),
              open: _advancedOpen || _configError != null,
              onToggle: () => setState(() => _advancedOpen = !_advancedOpen),
              children: [
                for (final field in advanced)
                  _buildConfigRow(context, field, locale),
              ],
            ),
            if (_configError case final err?) ...[
              const SizedBox(height: 8),
              _Banner(message: err, tone: _BannerTone.error),
            ],
          ],
        ),
      );
    }
    return result;
  }

  Widget _buildConfigRow(
    BuildContext context,
    PluginConfigField field,
    String locale,
  ) {
    final l10n = context.l10n;
    final fieldTitle = field.titleFor(locale);
    final fieldDescription = field.descriptionFor(locale);
    final fieldPlaceholder = field.placeholderFor(locale);
    final title = field.required ? '$fieldTitle *' : fieldTitle;
    final hasInlineCode =
        fieldDescription != null && fieldDescription.contains('`');

    switch (field.type) {
      case PluginConfigFieldType.boolean:
        final value = _boolDraft[field.key] ?? (field.defaultValue == true);
        if (!hasInlineCode) {
          return SettingsSwitchRow(
            label: title,
            description: fieldDescription,
            value: value,
            onChanged: (next) {
              setState(() => _boolDraft[field.key] = next);
              unawaited(_saveConfig());
            },
          );
        }
        return SettingsRow(
          label: title,
          below: [
            _InlineCodeText(fieldDescription, style: SettingsText.description),
          ],
          onTap: () {
            setState(() => _boolDraft[field.key] = !value);
            unawaited(_saveConfig());
          },
          trailing: IdeSwitch(
            value: value,
            semanticLabel: fieldTitle,
            onChanged: (next) {
              setState(() => _boolDraft[field.key] = next);
              unawaited(_saveConfig());
            },
          ),
        );

      case PluginConfigFieldType.enumeration:
        final selected = _enumDraft[field.key];
        final labels = {
          for (final option in field.enumValues)
            option: field.enumLabelFor(option, locale),
        };
        final canSegment =
            selected != null &&
            field.enumValues.length >= 2 &&
            field.enumValues.length <= 3 &&
            labels.values.every((text) => text.runes.length <= 6);
        final dangerHint =
            field.key == 'sandboxMode' && selected == 'danger-full-access'
            ? l10n.pluginsSandboxDangerHint
            : null;
        final below = <Widget>[
          if (hasInlineCode)
            _InlineCodeText(fieldDescription, style: SettingsText.description),
          if (dangerHint != null)
            Text(
              dangerHint,
              style: SettingsText.description.copyWith(
                color: AppColors.caution,
                fontSize: 11.5,
              ),
            ),
        ];
        final Widget control;
        if (canSegment) {
          control = SettingsSegmented<String>(
            value: selected,
            options: [
              for (final option in field.enumValues)
                (value: option, label: labels[option]!),
            ],
            onChanged: (next) {
              setState(() => _enumDraft[field.key] = next);
              unawaited(_saveConfig());
            },
          );
        } else {
          final shown = selected != null
              ? labels[selected]!
              : l10n.pluginsConfigSelectPlaceholder;
          control = SettingsDropdown(
            current: shown,
            semanticLabel: '$fieldTitle: $shown',
            entries: () => [
              for (final option in field.enumValues)
                IdeMenuAction(
                  labels[option]!,
                  checked: option == selected,
                  onSelected: () {
                    setState(() => _enumDraft[field.key] = option);
                    unawaited(_saveConfig());
                  },
                ),
            ],
          );
        }
        return SettingsRow(
          label: title,
          description: hasInlineCode ? null : fieldDescription,
          below: below,
          trailing: control,
        );

      case PluginConfigFieldType.string:
        if (field.secret) {
          final controller = _secretControllers.putIfAbsent(
            field.key,
            TextEditingController.new,
          );
          final focusNode = _secretFocusNodes.putIfAbsent(
            field.key,
            FocusNode.new,
          );
          final stored = _storedSecrets.contains(field.key);
          final cleared = _clearedSecrets.contains(field.key);
          final revealed = _revealedSecrets.contains(field.key);
          final placeholder = stored && !cleared
              ? l10n.pluginsSecretSavedPlaceholder
              : cleared
              ? l10n.pluginsSecretClearedHint
              : fieldPlaceholder ??
                    (field.defaultValue == null
                        ? null
                        : '${field.defaultValue}');
          return SettingsRow(
            label: title,
            description: hasInlineCode ? null : fieldDescription,
            below: [
              if (hasInlineCode)
                _InlineCodeText(
                  fieldDescription,
                  style: SettingsText.description,
                ),
            ],
            trailing: Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 240,
                  child: IdeInputBox(
                    controller: controller,
                    focusNode: focusNode,
                    placeholder: placeholder,
                    semanticsLabel: fieldTitle,
                    fontSize: 12,
                    obscureText: !revealed,
                    onChanged: (value) {
                      if (value.isNotEmpty) {
                        setState(() => _clearedSecrets.remove(field.key));
                      }
                    },
                    onSubmitted: (_) {
                      if (controller.text.isNotEmpty) {
                        unawaited(_saveConfig());
                      }
                    },
                    toggles: [
                      IdeInputToggle(
                        icon: revealed ? Codicons.eyeClosed : Codicons.eye,
                        tooltip: revealed
                            ? l10n.modelsApiKeyHide
                            : l10n.modelsApiKeyShow,
                        checked: false,
                        onChanged: (_) => setState(() {
                          if (revealed) {
                            _revealedSecrets.remove(field.key);
                          } else {
                            _revealedSecrets.add(field.key);
                          }
                        }),
                      ),
                    ],
                  ),
                ),
                if (stored && !cleared && controller.text.isEmpty)
                  IdeButton(
                    label: l10n.pluginsSecretClear,
                    secondary: true,
                    onPressed: () {
                      setState(() => _clearedSecrets.add(field.key));
                      unawaited(_saveConfig());
                    },
                  ),
              ],
            ),
          );
        }

        final isPath =
            field.pathKind == 'directory' || field.pathKind == 'file';
        final hint =
            fieldPlaceholder ??
            (isPath
                ? l10n.pluginsDefaultPathHint
                : field.defaultValue == null
                ? null
                : '${field.defaultValue}');
        final input = SettingsTextField(
          value: _textDraft[field.key] ?? '',
          semanticLabel: fieldTitle,
          hint: hint,
          width: isPath ? 212 : 240,
          onSubmitted: (typed) {
            setState(() {
              _textDraft[field.key] = typed;
              _configError = null;
            });
            unawaited(_saveConfig());
          },
        );
        return SettingsRow(
          label: title,
          description: hasInlineCode ? null : fieldDescription,
          below: [
            if (hasInlineCode)
              _InlineCodeText(
                fieldDescription,
                style: SettingsText.description,
              ),
          ],
          trailing: isPath
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    input,
                    const SizedBox(width: 4),
                    IdeActionButton(
                      icon: field.pathKind == 'file'
                          ? Codicons.file
                          : Codicons.folder,
                      tooltip: field.pathKind == 'file'
                          ? l10n.pluginsConfigBrowseFile
                          : l10n.pluginsInstallBrowseFolder,
                      onPressed: () => unawaited(
                        _pickFieldPath(field, isFile: field.pathKind == 'file'),
                      ),
                    ),
                  ],
                )
              : input,
        );

      case PluginConfigFieldType.number:
        return SettingsRow(
          label: title,
          description: hasInlineCode ? null : fieldDescription,
          below: [
            if (hasInlineCode)
              _InlineCodeText(
                fieldDescription,
                style: SettingsText.description,
              ),
          ],
          trailing: SettingsTextField(
            value: _textDraft[field.key] ?? '',
            semanticLabel: fieldTitle,
            width: 180,
            hint:
                fieldPlaceholder ??
                (field.defaultValue == null ? null : '${field.defaultValue}'),
            onSubmitted: (typed) {
              setState(() {
                _textDraft[field.key] = typed;
                _configError = null;
              });
              unawaited(_saveConfig());
            },
          ),
        );
    }
  }
}

class _ConfigGroupBlock extends StatelessWidget {
  const _ConfigGroupBlock({
    required this.title,
    required this.rows,
    this.showSaved = false,
    this.error,
  });

  final String title;
  final List<Widget> rows;
  final bool showSaved;
  final String? error;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 4, 8),
        child: Row(
          children: [
            Text(title, style: SettingsText.heading),
            const SizedBox(width: 8),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: showSaved ? 1 : 0,
              child: Text(
                context.l10n.pluginsConfigSaved,
                style: SettingsText.description.copyWith(
                  color: AppColors.added,
                  fontSize: 11.5,
                ),
              ),
            ),
          ],
        ),
      ),
      SettingsCard(children: rows),
      if (error case final err?) ...[
        const SizedBox(height: 8),
        _Banner(message: err, tone: _BannerTone.error),
      ],
    ],
  );
}

class _CatalogPluginDetail extends StatelessWidget {
  const _CatalogPluginDetail({
    super.key,
    required this.entry,
    required this.iconBuilder,
    required this.cliProbe,
    required this.installing,
    required this.error,
    required this.onBack,
    required this.onInstall,
    required this.openUrl,
    this.loadReadme,
    this.commentsService,
    this.forgeAccounts,
  });

  final CatalogEntry entry;
  final Widget Function(double size, Color color)? iconBuilder;
  final PluginCliProbe? cliProbe;
  final PluginInstallState? installing;
  final String? error;
  final VoidCallback onBack;
  final VoidCallback onInstall;
  final Future<void> Function(String url) openUrl;
  final Future<String?> Function()? loadReadme;
  final PluginCommentsService? commentsService;
  final ForgeAccounts? forgeAccounts;

  @override
  Widget build(BuildContext context) {
    final locale = _localeTag(context);
    final label = entry.labelFor(locale);
    final description = entry.descriptionFor(locale);
    final cli = entry.cli;
    final loginHint = cli?.loginHintFor(locale);
    final homepage = cli?.homepage;
    final showCliSection =
        cli != null &&
        ((cli.installCommand?.isNotEmpty ?? false) ||
            (loginHint?.isNotEmpty ?? false));
    final active = installing;

    return _CatalogDetailStateful(
      entry: entry,
      label: label,
      description: description,
      iconBuilder: iconBuilder,
      cli: cli,
      cliProbe: cliProbe,
      loginHint: loginHint,
      homepage: homepage != null && _isHttpUrl(homepage) ? homepage : null,
      showCliSection: showCliSection,
      installing: active,
      error: error,
      onBack: onBack,
      onInstall: onInstall,
      openUrl: openUrl,
      loadReadme: loadReadme,
      commentsService: commentsService,
      forgeAccounts: forgeAccounts,
    );
  }
}

class _CatalogDetailStateful extends StatefulWidget {
  const _CatalogDetailStateful({
    required this.entry,
    required this.label,
    required this.description,
    required this.iconBuilder,
    required this.cli,
    required this.cliProbe,
    required this.loginHint,
    required this.homepage,
    required this.showCliSection,
    required this.installing,
    required this.error,
    required this.onBack,
    required this.onInstall,
    required this.openUrl,
    this.loadReadme,
    this.commentsService,
    this.forgeAccounts,
  });

  final CatalogEntry entry;
  final String label;
  final String description;
  final Widget Function(double size, Color color)? iconBuilder;
  final PluginCliSpec? cli;
  final PluginCliProbe? cliProbe;
  final String? loginHint;
  final String? homepage;
  final bool showCliSection;
  final PluginInstallState? installing;
  final String? error;
  final VoidCallback onBack;
  final VoidCallback onInstall;
  final Future<void> Function(String url) openUrl;
  final Future<String?> Function()? loadReadme;
  final PluginCommentsService? commentsService;
  final ForgeAccounts? forgeAccounts;

  @override
  State<_CatalogDetailStateful> createState() => _CatalogDetailStatefulState();
}

class _CatalogDetailStatefulState extends State<_CatalogDetailStateful> {
  bool _cliGuideOpen = false;
  bool _aboutOpen = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final active = widget.installing;
    final installButton = PluginPillButton(
      label: active != null ? l10n.pluginsInstalling : l10n.pluginsInstall,
      primary: true,
      spinning: active != null,
      onTap: active != null ? null : widget.onInstall,
    );
    final parsedSource = _tryParseSource(widget.entry.source);
    final sourceText = widget.entry.bundled
        ? l10n.pluginsSourceOfficial
        : parsedSource == null
        ? null
        : _sourceLabel(l10n, parsedSource, isLinked: false);
    final hasMoreInfo =
        widget.homepage != null ||
        sourceText != null ||
        widget.entry.capabilities.isNotEmpty;

    return PluginDetailFrame(
      title: widget.label,
      iconBuilder: widget.iconBuilder,
      onBack: widget.onBack,
      miniTrailing: installButton,
      children: [
        PluginDetailHero(
          title: widget.label,
          description: widget.description,
          iconBuilder: widget.iconBuilder,
          trailing: [installButton],
        ),
        if (widget.entry.isCommunity) ...[
          _CommunityMetaRow(entry: widget.entry, openUrl: widget.openUrl),
          const SizedBox(height: 16),
        ],
        if (active != null) ...[
          _TonalStrip(
            child: _BusyStatusLine(
              label: _localizeStage(
                l10n,
                active.stage,
                fallback: l10n.pluginsInstalling,
              ),
              progress: active.progress,
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (widget.error case final err?) ...[
          _Banner(message: err, tone: _BannerTone.error),
          const SizedBox(height: 16),
        ],
        if (widget.loadReadme case final loadReadme?)
          PluginReadmeSection(
            loadKey:
                'catalog:${widget.entry.id}:${_localeTag(context)}:${widget.entry.commit ?? ''}',
            padding: const EdgeInsets.only(bottom: 20),
            loadReadme: loadReadme,
          ),
        if (widget.showCliSection)
          _CliSetupSection(
            cli: widget.cli,
            probe: widget.cliProbe,
            installCommand: widget.cli?.installCommand,
            loginHint: widget.loginHint,
            guideOpen: _cliGuideOpen,
            onToggleGuide: () => setState(() => _cliGuideOpen = !_cliGuideOpen),
          ),
        if (widget.entry.feedbackIssue case final feedbackIssue?) ...[
          SizedBox(height: widget.showCliSection ? 20 : 0),
          PluginCommentsSection(
            feedbackIssue: feedbackIssue,
            pluginAuthor: widget.entry.author,
            openUrl: widget.openUrl,
            accounts: widget.forgeAccounts,
            service: widget.commentsService,
          ),
        ],
        if (hasMoreInfo) ...[
          SizedBox(
            height: widget.showCliSection || widget.entry.feedbackIssue != null
                ? 18
                : 0,
          ),
          _MoreInfoSection(
            open: _aboutOpen,
            onToggle: () => setState(() => _aboutOpen = !_aboutOpen),
            source: sourceText,
            homepage: widget.homepage,
            capabilities: widget.entry.capabilities,
            openUrl: widget.openUrl,
          ),
        ],
      ],
    );
  }
}

class _PluginUpdateBanner extends StatelessWidget {
  const _PluginUpdateBanner({
    required this.update,
    required this.fallbackCurrentVersion,
    required this.disabled,
    required this.onUpdate,
  });

  final PluginUpdateInfo update;
  final String fallbackCurrentVersion;
  final bool disabled;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current =
        _formatVersion(update.currentVersion ?? fallbackCurrentVersion) ??
        fallbackCurrentVersion;
    final latest = _formatUpdateTarget(update);
    return _TonalStrip(
      child: Row(
        children: [
          Icon(Codicons.arrowUp, size: 14, color: AppColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.pluginsUpdateBannerTitle,
                  style: SettingsText.label.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (latest.isNotEmpty)
                  Text(
                    l10n.pluginsUpdateBannerVersion(current, latest),
                    style: SettingsText.description.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          PluginPillButton(
            label: l10n.pluginsUpdateNow,
            icon: Codicons.arrowUp,
            primary: true,
            compact: true,
            onTap: disabled ? null : onUpdate,
          ),
        ],
      ),
    );
  }
}

class _CommunityMetaRow extends StatelessWidget {
  const _CommunityMetaRow({required this.entry, required this.openUrl});

  final CatalogEntry entry;
  final Future<void> Function(String url) openUrl;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final items = <Widget>[];
    final author = entry.author?.trim();
    if (author != null && author.isNotEmpty) {
      final authorUrl = entry.authorUrl;
      final canOpen = authorUrl != null && _isHttpUrl(authorUrl);
      items.add(
        _MetaItem(
          icon: Codicons.account,
          label: '@$author',
          onTap: canOpen ? () => unawaited(openUrl(authorUrl)) : null,
        ),
      );
    }
    final version = _formatVersion(entry.version);
    if (version != null) {
      items.add(_MetaItem(icon: Codicons.versions, label: version));
    }
    final repo = entry.repository;
    if (repo != null && _isHttpUrl(repo)) {
      items.add(
        _MetaItem(
          icon: Codicons.repo,
          label: l10n.pluginsMetaSource,
          trailingIcon: Codicons.linkExternal,
          onTap: () => unawaited(openUrl(repo)),
        ),
      );
    }
    if (entry.platforms.isNotEmpty) {
      items.add(
        _MetaItem(
          icon: Codicons.deviceDesktop,
          label: entry.platforms.join(', '),
        ),
      );
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Wrap(spacing: 14, runSpacing: 6, children: items),
    );
  }
}

class _MetaItem extends StatelessWidget {
  const _MetaItem({
    required this.icon,
    required this.label,
    this.trailingIcon,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final IconData? trailingIcon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final callback = onTap;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12.5, color: SettingsColors.textTertiary),
        const SizedBox(width: 4),
        Text(
          label,
          style: SettingsText.description.copyWith(
            color: callback != null
                ? SettingsColors.textSecondary
                : SettingsColors.textTertiary,
            fontSize: 12,
          ),
        ),
        if (trailingIcon case final trailing?) ...[
          const SizedBox(width: 3),
          Icon(trailing, size: 11, color: SettingsColors.textTertiary),
        ],
      ],
    );
    if (callback == null) return row;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: callback,
        child: row,
      ),
    );
  }
}

class _CliSetupSection extends StatefulWidget {
  const _CliSetupSection({
    this.cli,
    this.probe,
    this.health,
    this.installCommand,
    this.loginHint,
    this.rechecking = false,
    this.recheckMessage,
    this.onRecheck,
    required this.guideOpen,
    required this.onToggleGuide,
  });

  final PluginCliSpec? cli;
  final PluginCliProbe? probe;
  final PluginHealthCheck? health;
  final String? installCommand;
  final String? loginHint;
  final bool rechecking;
  final String? recheckMessage;
  final VoidCallback? onRecheck;
  final bool guideOpen;
  final VoidCallback onToggleGuide;

  @override
  State<_CliSetupSection> createState() => _CliSetupSectionState();
}

class _CliSetupSectionState extends State<_CliSetupSection> {
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String command) async {
    await Clipboard.setData(ClipboardData(text: command));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Widget _commandWell(AppLocalizations l10n, String command) => Container(
    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
    decoration: BoxDecoration(
      color: AppColors.code,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: SettingsColors.divider),
    ),
    child: Row(
      children: [
        Text(
          r'$ ',
          style: SettingsText.path.copyWith(
            color: SettingsColors.textQuaternary,
          ),
        ),
        Expanded(child: SelectableText(command, style: SettingsText.path)),
        const SizedBox(width: 6),
        IdeActionButton(
          icon: _copied ? Codicons.check : Codicons.copy,
          tooltip: _copied ? l10n.pluginsCopied : l10n.commonCopy,
          onPressed: () => unawaited(_copy(command)),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final probe = widget.probe;
    final cli = widget.cli;
    final installCommand = widget.installCommand?.trim();
    final loginHint = widget.loginHint?.trim();
    final hasCmd = installCommand != null && installCommand.isNotEmpty;
    final hasHint = loginHint != null && loginHint.isNotEmpty;
    final isReady =
        (probe != null && probe.available) || widget.health?.isReady == true;
    final versionText = _formatVersion(widget.health?.version);

    if (isReady) {
      final pathParts = [
        if (probe?.executable case final exec? when exec.isNotEmpty) exec,
        ?versionText,
      ].join(' · ');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsGroup(
            title: l10n.pluginsCliToolHeading,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Codicons.check,
                                size: 14,
                                color: AppColors.added,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                l10n.pluginsCliReady,
                                style: SettingsText.label.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                          if (pathParts.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            SelectableText(
                              pathParts,
                              style: SettingsText.path.copyWith(
                                color: SettingsColors.textTertiary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (widget.onRecheck case final recheck?) ...[
                      const SizedBox(width: 12),
                      IdeButton(
                        label: l10n.pluginsCliRecheck,
                        secondary: true,
                        spinning: widget.rechecking,
                        onPressed: widget.rechecking ? null : recheck,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (hasCmd || hasHint) ...[
            const SizedBox(height: 6),
            SettingsFolding(
              title: l10n.pluginsCliSetupGuide,
              summary: hasCmd ? installCommand : cli?.binary,
              open: widget.guideOpen,
              onToggle: widget.onToggleGuide,
              children: [
                if (hasCmd)
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: _commandWell(l10n, installCommand),
                  ),
                if (hasHint)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: _InlineCodeText(
                      loginHint,
                      style: SettingsText.description,
                    ),
                  ),
              ],
            ),
          ],
        ],
      );
    }

    final binary = cli?.binary;
    final missingTitle = binary != null && binary.isNotEmpty
        ? l10n.pluginsCliMissingTitle(binary)
        : l10n.pluginsCliSectionHeading;

    return SettingsGroup(
      title: l10n.pluginsCliPrerequisites,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (probe != null && !probe.available) ...[
                          Icon(
                            Codicons.warning,
                            size: 14,
                            color: AppColors.caution,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            widget.recheckMessage ?? missingTitle,
                            style: SettingsText.label.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (hasHint) ...[
                      const SizedBox(height: 2),
                      _InlineCodeText(
                        loginHint,
                        style: SettingsText.description,
                      ),
                    ],
                  ],
                ),
              ),
              if (widget.onRecheck case final recheck?) ...[
                const SizedBox(width: 12),
                IdeButton(
                  label: l10n.pluginsCliRecheck,
                  secondary: true,
                  spinning: widget.rechecking,
                  onPressed: widget.rechecking ? null : recheck,
                ),
              ],
            ],
          ),
        ),
        if (hasCmd)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.pluginsCliInstallLabel,
                  style: SettingsText.description,
                ),
                const SizedBox(height: 8),
                _commandWell(l10n, installCommand),
              ],
            ),
          ),
      ],
    );
  }
}

class _MoreInfoSection extends StatelessWidget {
  const _MoreInfoSection({
    required this.open,
    required this.onToggle,
    required this.openUrl,
    this.version,
    this.source,
    this.homepage,
    this.skillsDir,
    this.mcpServerNames = const [],
    this.capabilities = const {},
  });

  final bool open;
  final VoidCallback onToggle;
  final Future<void> Function(String url) openUrl;
  final String? version;
  final String? source;
  final String? homepage;
  final String? skillsDir;
  final List<String> mcpServerNames;
  final Set<KernelCapability> capabilities;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final formattedVersion = _formatVersion(version);
    final summary = [?formattedVersion, ?source].join(' · ');
    final sortedCaps = capabilities.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final capLine = [for (final cap in sortedCaps) _capabilityLabel(l10n, cap)]
        .join(' · ');
    final bundledParts = [
      if (skillsDir case final dir? when dir.isNotEmpty)
        l10n.pluginsBundledSkills,
      if (mcpServerNames.isNotEmpty)
        l10n.pluginsBundledMcpServers(mcpServerNames.length),
    ].join(' · ');

    final rows = <Widget>[
      if (formattedVersion != null)
        SettingsRow(
          label: l10n.pluginsInfoVersion,
          trailing: Text(
            formattedVersion,
            style: SettingsText.path.copyWith(
              color: SettingsColors.textSecondary,
            ),
          ),
        ),
      if (source != null)
        SettingsRow(
          label: l10n.pluginsInfoSource,
          trailing: Text(source!, style: SettingsText.description),
        ),
      if (homepage case final url?)
        SettingsRow(
          label: l10n.pluginsInfoHomepage,
          trailing: _HomepageLink(url: url, openUrl: openUrl),
        ),
      if (bundledParts.isNotEmpty)
        SettingsRow(
          label: l10n.pluginsBundledHeading,
          trailing: Text(bundledParts, style: SettingsText.description),
        ),
      if (capLine.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final capWidget = SelectableText(
                capLine,
                textAlign: constraints.maxWidth < 480
                    ? TextAlign.start
                    : TextAlign.end,
                style: SettingsText.description.copyWith(height: 1.65),
              );
              if (constraints.maxWidth < 480) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.pluginsCapabilitiesHeading,
                      style: SettingsText.label,
                    ),
                    const SizedBox(height: 4),
                    capWidget,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.pluginsCapabilitiesHeading,
                    style: SettingsText.label,
                  ),
                  const SizedBox(width: 24),
                  Expanded(child: capWidget),
                ],
              );
            },
          ),
        ),
    ];

    return SettingsFolding(
      title: l10n.pluginsMoreInfoHeading,
      summary: summary.isEmpty ? null : summary,
      open: open,
      onToggle: onToggle,
      children: rows,
    );
  }
}

class _HomepageLink extends StatelessWidget {
  const _HomepageLink({required this.url, required this.openUrl});

  final String url;
  final Future<void> Function(String url) openUrl;

  @override
  Widget build(BuildContext context) {
    final linkColor = themeColors['textLink.foreground'];
    final display = url
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceFirst(RegExp(r'/$'), '');
    return IdeHover(
      message: url,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(openUrl(url)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                display,
                style: SettingsText.description.copyWith(
                  color: hovered
                      ? themeColors['textLink.activeForeground']
                      : linkColor,
                  decoration: hovered
                      ? TextDecoration.underline
                      : TextDecoration.none,
                  decorationColor: linkColor,
                ),
              ),
              const SizedBox(width: 4),
              Icon(Codicons.linkExternal, size: 12, color: linkColor),
            ],
          ),
        ),
      ),
    );
  }
}

/// Renders plain text cleanly, formatting `` `backtick` `` spans as subtle
/// inline monospace chips.
class _InlineCodeText extends StatelessWidget {
  const _InlineCodeText(this.text, {required this.style});

  final String text;
  final TextStyle style;

  static final _pattern = RegExp(r'`([^`]+)`');

  @override
  Widget build(BuildContext context) {
    if (!text.contains('`')) {
      return SelectableText(text, style: style);
    }
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _pattern.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final code = match.group(1)!;
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: SettingsColors.hover,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              code,
              style: AppFonts.uiCodeStyle(11.2)
                  .copyWith(color: SettingsColors.textPrimary, height: 1.3),
            ),
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }
}

class _TonalStrip extends StatelessWidget {
  const _TonalStrip({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => OpticalHoverRim.card(
    borderRadius: BorderRadius.circular(10),
    frosted: true,
    showInnerTopHighlight: true,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    fallbackDecoration: BoxDecoration(
      color: SettingsColors.card,
      borderRadius: BorderRadius.circular(10),
    ),
    child: child,
  );
}

class _HealthStrip extends StatelessWidget {
  const _HealthStrip({required this.health, required this.onDismiss});

  final PluginHealthCheck health;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (String statusLabel, _BannerTone tone) = switch (health.status) {
      KernelHealthStatus.ready => (
        l10n.pluginsHealthReady,
        _BannerTone.success,
      ),
      KernelHealthStatus.starting => (
        l10n.pluginsHealthStarting,
        _BannerTone.info,
      ),
      KernelHealthStatus.idle => (l10n.pluginsHealthIdle, _BannerTone.info),
      KernelHealthStatus.failed => (
        l10n.pluginsHealthFailed,
        _BannerTone.error,
      ),
    };
    final parts = [
      if (health.message case final msg? when msg.isNotEmpty)
        _sanitizeText(l10n, msg),
      ?_formatVersion(health.version),
      if (health.detail case final detail? when detail.isNotEmpty)
        _sanitizeText(l10n, detail),
    ];
    return _Banner(
      title: statusLabel,
      message: parts.isEmpty ? statusLabel : parts.join('\n'),
      tone: tone,
      onDismiss: onDismiss,
    );
  }
}

// =============================================================================
// Modals (Install, Logs, Uninstall)
// =============================================================================

class _InstallPluginDialog extends StatefulWidget {
  const _InstallPluginDialog({
    required this.manager,
    required this.pickDirectory,
    this.initialSource,
  });

  final KernelPluginManager manager;
  final Future<String?> Function() pickDirectory;
  final String? initialSource;

  @override
  State<_InstallPluginDialog> createState() => _InstallPluginDialogState();
}

class _InstallPluginDialogState extends State<_InstallPluginDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialSource ?? '',
  );
  PluginSource? _parsed;
  String? _parseError;
  bool _linkLocal = true;
  bool _trusted = false;
  bool _installing = false;
  String? _stage;
  double? _progress;
  String? _installError;

  bool get _canInstall =>
      !_installing && _parsed != null && (_parsed!.isOfficial || _trusted);

  @override
  void initState() {
    super.initState();
    if (_controller.text.isNotEmpty) {
      _parseInput(_controller.text);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _parseInput(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _parsed = null;
      _parseError = null;
      _trusted = false;
      return;
    }
    try {
      final next = PluginSource.parse(trimmed);
      if (next.canonical != _parsed?.canonical) {
        _trusted = false;
      }
      _parsed = next;
      _parseError = null;
    } on FormatException catch (error) {
      _parsed = null;
      _parseError = error.message;
      _trusted = false;
    }
  }

  void _onChanged(String value) {
    setState(() {
      _installError = null;
      _parseInput(value);
    });
  }

  Future<void> _browseFolder() async {
    final picked = await widget.pickDirectory();
    if (picked == null || !mounted || _installing) return;
    _controller
      ..text = picked
      ..selection = TextSelection.collapsed(offset: picked.length);
    _onChanged(picked);
  }

  void _maybeInstall() {
    if (_canInstall) unawaited(_install());
  }

  Future<void> _install() async {
    if (_installing) return;
    final parsed = _parsed;
    if (parsed == null || (!_trusted && !parsed.isOfficial)) return;
    final effective = parsed is LocalPluginSource
        ? parsed.copyWith(link: _linkLocal)
        : parsed;
    setState(() {
      _installing = true;
      _installError = null;
      _stage = null;
      _progress = null;
    });
    try {
      final record = await widget.manager.install(
        effective,
        onProgress: (stage, progress) {
          if (!mounted) return;
          setState(() {
            _stage = stage;
            _progress = progress;
          });
        },
      );
      if (mounted) Navigator.of(context).pop(record);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _installing = false;
          _installError = _formatError(context.l10n, error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parsed = _parsed;
    final requiresTrust = parsed != null && !parsed.isOfficial;

    return PopScope(
      canPop: !_installing,
      child: IdeModal(
        title: l10n.pluginsInstallDialogTitle,
        width: 500,
        closeEnabled: !_installing,
        handleEscape: !_installing,
        actions: [
          IdeButton(
            label: l10n.commonCancel,
            secondary: true,
            onPressed: _installing ? null : () => Navigator.of(context).pop(),
          ),
          IdeButton(
            label: requiresTrust
                ? l10n.pluginsInstallTrustAndInstall
                : l10n.pluginsInstall,
            secondary: !_canInstall && !_installing,
            spinning: _installing,
            onPressed: _canInstall ? _maybeInstall : null,
          ),
        ],
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.pluginsInstallSourceLabel, style: SettingsText.label),
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: IgnorePointer(
                      ignoring: _installing,
                      child: FocusScope(
                        canRequestFocus: !_installing,
                        child: Opacity(
                          opacity: _installing ? 0.6 : 1,
                          child: IdeInputBox(
                            controller: _controller,
                            autofocus: true,
                            placeholder: l10n.pluginsInstallSourcePlaceholder,
                            semanticsLabel: l10n.pluginsInstallSourceLabel,
                            validation: _parseError == null
                                ? null
                                : IdeInputValidation(_parseError!),
                            onChanged: _onChanged,
                            onSubmitted: (_) => _maybeInstall(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: IdeActionButton(
                      icon: Codicons.folder,
                      tooltip: l10n.pluginsInstallBrowseFolder,
                      onPressed: _installing
                          ? null
                          : () => unawaited(_browseFolder()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l10n.pluginsInstallSourceHint,
                style: SettingsText.headingDescription,
              ),
              if (parsed != null) ...[
                const SizedBox(height: 12),
                _TonalStrip(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _Badge(
                        label: _sourceLabel(
                          l10n,
                          parsed,
                          isLinked: parsed is LocalPluginSource && _linkLocal,
                        ),
                      ),
                      Text(
                        l10n.pluginsInstallSourceSummary(parsed.displayLabel),
                        style: SettingsText.description,
                      ),
                    ],
                  ),
                ),
              ],
              if (parsed is LocalPluginSource) ...[
                const SizedBox(height: 12),
                MouseRegion(
                  cursor: _installing
                      ? MouseCursor.defer
                      : SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _installing
                        ? null
                        : () => setState(() => _linkLocal = !_linkLocal),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.pluginsInstallLinkLocal,
                            style: SettingsText.label,
                          ),
                        ),
                        const SizedBox(width: 12),
                        IdeSwitch(
                          value: _linkLocal,
                          enabled: !_installing,
                          semanticLabel: l10n.pluginsInstallLinkLocal,
                          onChanged: (value) =>
                              setState(() => _linkLocal = value),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (requiresTrust) ...[
                const SizedBox(height: 12),
                _Banner(
                  message: l10n.pluginsInstallUntrustedWarning,
                  tone: _BannerTone.warning,
                ),
                const SizedBox(height: 10),
                _CheckboxRow(
                  checked: _trusted,
                  label: l10n.pluginsInstallTrustCheckbox,
                  onChanged: _installing
                      ? null
                      : (value) => setState(() => _trusted = value),
                ),
              ],
              if (_installing) ...[
                const SizedBox(height: 12),
                _BusyStatusLine(
                  label: _localizeStage(
                    l10n,
                    _stage,
                    fallback: l10n.pluginsInstalling,
                  ),
                  progress: _progress,
                ),
              ],
              if (_installError case final error?) ...[
                const SizedBox(height: 12),
                _Banner(message: error, tone: _BannerTone.error),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PluginLogsDialog extends StatefulWidget {
  const _PluginLogsDialog({
    required this.manager,
    required this.pluginId,
    required this.pluginLabel,
  });

  final KernelPluginManager manager;
  final String pluginId;
  final String pluginLabel;

  @override
  State<_PluginLogsDialog> createState() => _PluginLogsDialogState();
}

class _PluginLogsDialogState extends State<_PluginLogsDialog> {
  String _logs = '';
  bool _loading = true;
  String? _error;
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final text = await widget.manager.readLogs(widget.pluginId);
      if (mounted) {
        setState(() {
          _logs = text;
          _loading = false;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = _formatError(context.l10n, error);
          _loading = false;
        });
      }
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _logs));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final height = MediaQuery.sizeOf(context).height * 0.7;
    return IdeModal(
      title: l10n.pluginsLogsTitle(widget.pluginLabel),
      width: 640,
      maxHeight: height,
      footerLeading: SettingsButtons(
        children: [
          IdeButton(
            label: l10n.commonRefresh,
            icon: Codicons.refresh,
            secondary: true,
            spinning: _loading,
            onPressed: _loading ? null : () => unawaited(_load()),
          ),
          IdeButton(
            label: _copied ? l10n.pluginsCopied : l10n.commonCopy,
            icon: _copied ? Codicons.check : Codicons.copy,
            secondary: true,
            onPressed: _logs.isEmpty ? null : () => unawaited(_copy()),
          ),
        ],
      ),
      actions: [
        IdeButton(
          label: l10n.commonClose,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 160),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.code,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: SettingsColors.divider),
        ),
        child: _loading && _logs.isEmpty
            ? Center(
                child: IdeSpinning(
                  Icon(
                    Codicons.loading,
                    size: 16,
                    color: SettingsColors.textSecondary,
                  ),
                ),
              )
            : _error != null
            ? SelectableText(
                _error!,
                style: SettingsText.description.copyWith(
                  color: themeColors['errorForeground'],
                ),
              )
            : _logs.trim().isEmpty
            ? Text(l10n.pluginsLogsEmpty, style: SettingsText.description)
            : SingleChildScrollView(
                child: SelectableText(_logs, style: SettingsText.path),
              ),
      ),
    );
  }
}

class _UninstallPluginDialog extends StatefulWidget {
  const _UninstallPluginDialog({required this.record});

  final InstalledPluginRecord record;

  @override
  State<_UninstallPluginDialog> createState() => _UninstallPluginDialogState();
}

class _UninstallPluginDialogState extends State<_UninstallPluginDialog> {
  bool _deleteData = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final label = widget.record.manifest.labelFor(_localeTag(context));
    return IdeModal(
      title: l10n.pluginsUninstallTitle(label),
      maxWidth: 420,
      actions: [
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        IdeButton(
          label: l10n.pluginsActionUninstall,
          onPressed: () => Navigator.of(context).pop(_deleteData),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.record.isLinked
                ? l10n.pluginsUninstallLinkedBody(label)
                : l10n.pluginsUninstallBody(label),
            style: SettingsText.description,
          ),
          const SizedBox(height: 12),
          _CheckboxRow(
            checked: _deleteData,
            label: l10n.pluginsUninstallDeleteData,
            onChanged: (value) => setState(() => _deleteData = value),
          ),
        ],
      ),
    );
  }
}

class _CheckboxRow extends StatelessWidget {
  const _CheckboxRow({
    required this.checked,
    required this.label,
    required this.onChanged,
  });

  final bool checked;
  final String label;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final callback = onChanged;
    return MouseRegion(
      cursor: callback == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: callback == null ? null : () => callback(!checked),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ModelCheckbox(
              checked: checked,
              onChanged: callback,
              semanticLabel: label,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: SettingsText.label)),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// Status & Quota Panel (rendered natively with SettingsCard)
// =============================================================================

enum _BadgeTone { neutral, success, warning, error, accent }

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    this.tone = _BadgeTone.neutral,
    this.compact = false,
  });

  final String label;
  final _BadgeTone tone;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (Color foreground, Color background) = switch (tone) {
      _BadgeTone.neutral => (
        SettingsColors.textSecondary,
        SettingsColors.hover,
      ),
      _BadgeTone.success => (
        AppColors.added,
        AppColors.added.withValues(alpha: 0.12),
      ),
      _BadgeTone.warning => (
        AppColors.caution,
        AppColors.caution.withValues(alpha: 0.12),
      ),
      _BadgeTone.error => (
        themeColors['errorForeground'],
        themeColors['errorForeground'].withValues(alpha: 0.12),
      ),
      _BadgeTone.accent => (
        AppColors.accent,
        AppColors.accent.withValues(alpha: 0.12),
      ),
    };
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 7,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: foreground,
          fontSize: compact ? 10.5 : 11,
          height: 1.25,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _BusyStatusLine extends StatelessWidget {
  const _BusyStatusLine({required this.label, required this.progress});

  final String label;
  final double? progress;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          IdeSpinning(
            Icon(
              Codicons.loading,
              size: 13,
              color: SettingsColors.textSecondary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: SettingsText.description)),
        ],
      ),
      const SizedBox(height: 6),
      _ProgressBar(value: progress?.clamp(0.0, 1.0)),
    ],
  );
}

enum _BannerTone { info, success, warning, error }

class _Banner extends StatelessWidget {
  const _Banner({
    required this.message,
    required this.tone,
    this.title,
    this.actions = const [],
    this.onDismiss,
  });

  final String? title;
  final String message;
  final _BannerTone tone;
  final List<Widget> actions;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final (Color accent, IconData icon) = switch (tone) {
      _BannerTone.info => (AppColors.accent, Codicons.info),
      _BannerTone.success => (AppColors.added, Codicons.pass),
      _BannerTone.warning => (AppColors.caution, Codicons.warning),
      _BannerTone.error => (themeColors['errorForeground'], Codicons.error),
    };
    final showTitle =
        title != null && title!.isNotEmpty && title!.trim() != message.trim();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(icon, size: 14, color: accent),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showTitle) ...[
                  Text(
                    title!,
                    style: SettingsText.description.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tone == _BannerTone.error
                          ? accent
                          : SettingsColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                SelectableText(
                  message,
                  style: SettingsText.description.copyWith(
                    color: tone == _BannerTone.error
                        ? accent
                        : SettingsColors.textPrimary,
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 6, children: actions),
                ],
              ],
            ),
          ),
          if (onDismiss case final dismiss?) ...[
            const SizedBox(width: 4),
            IdeActionButton(
              icon: Codicons.close,
              tooltip: context.l10n.commonClose,
              iconSize: 13,
              onPressed: dismiss,
            ),
          ],
        ],
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});

  final double? value;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: LinearProgressIndicator(
      value: value,
      minHeight: 3,
      color: themeColors['progressBar.background'],
      backgroundColor: SettingsColors.stroke,
    ),
  );
}

class _PluginStatusSection extends StatelessWidget {
  const _PluginStatusSection({
    required this.pluginId,
    required this.locale,
    required this.panel,
    required this.quota,
    required this.supportsStatusPanel,
    required this.supportsQuota,
    this.hideAccountCards = false,
    required this.loadingStatus,
    required this.loadingQuota,
    required this.statusError,
    required this.quotaError,
    required this.manifestActions,
    required this.runningActionId,
    required this.cancellingAction,
    required this.actionProgress,
    required this.actionBanner,
    required this.disableActions,
    required this.onRefresh,
    required this.onRunAction,
    required this.onCancelAction,
    required this.onDismissBanner,
  });

  final String pluginId;
  final String locale;
  final PluginStatusPanel? panel;
  final PluginQuotaSnapshot? quota;
  final bool supportsStatusPanel;
  final bool supportsQuota;
  final bool hideAccountCards;
  final bool loadingStatus;
  final bool loadingQuota;
  final String? statusError;
  final String? quotaError;
  final List<PluginActionSpec> manifestActions;
  final String? runningActionId;
  final bool cancellingAction;
  final PluginActionProgress? actionProgress;
  final ({bool ok, bool isInfo, String message})? actionBanner;
  final bool disableActions;
  final VoidCallback? onRefresh;
  final ValueChanged<PluginActionSpec> onRunAction;
  final VoidCallback onCancelAction;
  final VoidCallback onDismissBanner;

  static bool _cardOwnsAction(PluginStatusCard card, String actionId) =>
      card.actions.any((a) => a.id == actionId) ||
      (card.banner?.actions.any((a) => a.id == actionId) ?? false) ||
      card.rows.any((r) => r.action?.id == actionId);

  PluginActionSpec? _findAction(String id, List<PluginStatusCard> cards) {
    for (final card in cards) {
      for (final action in card.actions) {
        if (action.id == id) return action;
      }
      if (card.banner case final banner?) {
        for (final action in banner.actions) {
          if (action.id == id) return action;
        }
      }
      for (final row in card.rows) {
        if (row.action case final action? when action.id == id) return action;
      }
    }
    for (final action in manifestActions) {
      if (action.id == id) return action;
    }
    return null;
  }

  Widget _refreshControl(AppLocalizations l10n, bool loading) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (onRefresh case final refresh?)
        IdeActionButton(
          icon: Codicons.refresh,
          tooltip: l10n.commonRefresh,
          iconSize: 14,
          spinning: loading,
          onPressed: loading || disableActions || runningActionId != null
              ? null
              : refresh,
        )
      else if (loading)
        IdeSpinning(
          Icon(Codicons.loading, size: 13, color: SettingsColors.textSecondary),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();
    final allCards = panel?.cards ?? const <PluginStatusCard>[];
    final cards = hideAccountCards
        ? [
            for (final card in allCards)
              if (card.id != 'account' && card.id != 'quota') card,
          ]
        : allCards;
    final cardActionIds = <String>{
      for (final card in cards) ...[
        for (final action in card.actions) action.id,
        for (final action in card.banner?.actions ?? const <PluginActionSpec>[])
          action.id,
        for (final row in card.rows) ?row.action?.id,
      ],
    };
    final extraActions = [
      for (final action in manifestActions)
        if (!cardActionIds.contains(action.id)) action,
    ];
    final hasCardQuota = cards.any((card) => card.quotaGroups.isNotEmpty);
    final showStandaloneQuota =
        !hasCardQuota && supportsQuota && !isPluginQuotaEmpty(quota);
    final setupMessage = panel?.setupMessage?.resolve(locale).trim();
    final showSetupBanner =
        cards.isEmpty && setupMessage != null && setupMessage.isNotEmpty;
    final loading = loadingStatus || (loadingQuota && !supportsStatusPanel);
    final effectiveError = statusError?.trim().isNotEmpty == true
        ? _sanitizeText(l10n, statusError!.trim())
        : (!supportsStatusPanel && quotaError?.trim().isNotEmpty == true
              ? _sanitizeText(l10n, quotaError!.trim())
              : null);
    final runningAction = runningActionId == null
        ? null
        : _findAction(runningActionId!, cards);
    final progressMsg = actionProgress?.message?.resolve(locale).trim();
    final busyMsg = runningAction?.busyLabel?.resolve(locale).trim();
    final runningLabel = (progressMsg != null && progressMsg.isNotEmpty)
        ? _sanitizeText(l10n, progressMsg)
        : (busyMsg != null && busyMsg.isNotEmpty)
        ? busyMsg
        : l10n.pluginsActionRunning;

    final hasBody =
        cards.isNotEmpty ||
        showSetupBanner ||
        showStandaloneQuota ||
        extraActions.isNotEmpty ||
        runningActionId != null ||
        actionBanner != null ||
        effectiveError != null;

    if (!hasBody && !loading && !supportsStatusPanel) {
      return const SizedBox.shrink();
    }

    final refreshWidget = _refreshControl(l10n, loading);
    final attachRefreshToFirstCard = cards.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!attachRefreshToFirstCard) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.pluginsStatusHeading,
                    style: SettingsText.heading,
                  ),
                ),
                refreshWidget,
              ],
            ),
          ),
        ],
        if (runningActionId != null) ...[
          _TonalStrip(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: _BusyStatusLine(
                    label: runningLabel,
                    progress: actionProgress?.progress,
                  ),
                ),
                const SizedBox(width: 12),
                IdeButton(
                  label: l10n.commonCancel,
                  secondary: true,
                  onPressed: cancellingAction ? null : onCancelAction,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (actionBanner case final banner?) ...[
          _Banner(
            message: banner.message,
            tone: banner.isInfo
                ? _BannerTone.info
                : (banner.ok ? _BannerTone.success : _BannerTone.error),
            onDismiss: onDismissBanner,
          ),
          const SizedBox(height: 12),
        ],
        if (effectiveError != null) ...[
          _Banner(message: effectiveError, tone: _BannerTone.error),
          const SizedBox(height: 12),
        ],
        if (showSetupBanner) ...[
          _Banner(
            message: _sanitizeText(l10n, setupMessage),
            tone: _setupStageBannerTone(panel?.setupStage),
          ),
          const SizedBox(height: 12),
        ],
        for (final (i, card) in cards.indexed) ...[
          if (i > 0) const SizedBox(height: 18),
          _PluginStatusCardView(
            key: ValueKey('status-card:$pluginId:${card.id}:$i'),
            card: card,
            locale: locale,
            now: now,
            headerTrailing: i == 0 ? refreshWidget : null,
            runningActionId: runningActionId,
            disableActions: disableActions || runningActionId != null,
            hideProgress:
                runningActionId != null &&
                _cardOwnsAction(card, runningActionId!),
            onRunAction: onRunAction,
          ),
        ],
        if (showStandaloneQuota) ...[
          if (cards.isNotEmpty) const SizedBox(height: 18),
          SettingsCard(
            children: [
              if (quota!.groups.isNotEmpty)
                _PluginQuotaGroupsView(
                  groups: quota!.groups,
                  locale: locale,
                  now: now,
                ),
              if (quota!.updatedAtDateTime case final updated?)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Text(
                    l10n.modelsQuotaLastUpdated(
                      resetTime(updated.toLocal(), l10n, now: now),
                    ),
                    style: SettingsText.description.copyWith(
                      fontSize: 11.5,
                      color: SettingsColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (extraActions.isNotEmpty) ...[
          if (cards.isNotEmpty || showStandaloneQuota)
            const SizedBox(height: 18),
          SettingsGroup(
            title: l10n.pluginsActionsHeading,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final action in extraActions)
                      _PluginActionButton(
                        action: action,
                        locale: locale,
                        spinning: action.id == runningActionId,
                        disabled:
                            disableActions ||
                            runningActionId != null ||
                            action.disabled,
                        onPressed: () => onRunAction(action),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
        if (!hasBody && loading)
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    IdeSpinning(
                      Icon(
                        Codicons.loading,
                        size: 13,
                        color: SettingsColors.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.pluginsStatusLoading,
                      style: SettingsText.description,
                    ),
                  ],
                ),
              ),
            ],
          )
        else if (!hasBody && supportsStatusPanel)
          SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Text(
                  l10n.pluginsStatusEmpty,
                  style: SettingsText.description,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _PluginAccountsSection extends StatelessWidget {
  const _PluginAccountsSection({
    required this.pluginId,
    required this.locale,
    required this.manifest,
    required this.snapshot,
    required this.loading,
    required this.error,
    required this.runningActionId,
    required this.disabled,
    required this.onAdd,
    required this.onActivate,
    required this.onToggleEnabled,
    required this.onRename,
    required this.onRemove,
    required this.onMove,
    required this.onRefreshQuota,
    required this.onSelectBalance,
  });

  final String pluginId;
  final String locale;
  final PluginAccountsManifest? manifest;
  final PluginAccountsSnapshot? snapshot;
  final bool loading;
  final String? error;
  final String? runningActionId;
  final bool disabled;
  final VoidCallback onAdd;
  final ValueChanged<String> onActivate;
  final void Function(String accountId, bool enabled) onToggleEnabled;
  final ValueChanged<PluginAccountInfo> onRename;
  final ValueChanged<PluginAccountInfo> onRemove;
  final void Function(List<PluginAccountInfo> list, int from, int to) onMove;
  final ValueChanged<String?> onRefreshQuota;
  final ValueChanged<String> onSelectBalance;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();
    final snap = snapshot;
    final accounts = snap?.accounts ?? const <PluginAccountInfo>[];
    final activeId = snap?.activeAccount?.id;
    final canToggle = snap?.canToggle ?? manifest?.canToggle ?? true;
    final canActivate = snap?.canActivate ?? manifest?.canActivate ?? true;
    final canRename = snap?.canRename ?? manifest?.canRename ?? false;
    final canReorder = snap?.canReorder ?? manifest?.canReorder ?? false;
    final balanceOptions = snap != null
        ? snap.effectiveBalanceOptions(manifest)
        : (manifest?.resolvedBalanceOptions ??
              const <PluginAccountBalanceOption>[]);
    final currentStrategy =
        snap?.balanceStrategy ?? manifest?.defaultStrategy ?? 'manual';
    PluginAccountBalanceOption? selectedOption;
    for (final opt in balanceOptions) {
      if (opt.id == currentStrategy) {
        selectedOption = opt;
        break;
      }
    }
    selectedOption ??= balanceOptions.isNotEmpty ? balanceOptions.first : null;
    final busy = disabled || runningActionId != null;

    return SettingsGroup(
      title: l10n.modelsAccounts,
      children: [
        if (error != null && error!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: _Banner(
              message: _sanitizeText(l10n, error!.trim()),
              tone: _BannerTone.error,
            ),
          ),
        if (accounts.isEmpty)
          SettingsRow(
            label: loading
                ? l10n.pluginsStatusLoading
                : l10n.modelsAccountsNone,
          )
        else
          for (final (index, account) in accounts.indexed)
            _PluginAccountRow(
              key: ValueKey('plugin-account:$pluginId:${account.id}'),
              account: account,
              locale: locale,
              now: now,
              isActive: account.id == activeId,
              canActivate: canActivate,
              canToggle: canToggle,
              canRename: canRename,
              canMoveUp: canReorder && index > 0,
              canMoveDown: canReorder && index + 1 < accounts.length,
              busy: busy,
              refreshing:
                  runningActionId == 'account:refreshQuota:${account.id}',
              onActivate: () => onActivate(account.id),
              onToggleEnabled: (value) => onToggleEnabled(account.id, value),
              onRefreshQuota: () => onRefreshQuota(account.id),
              onRename: () => onRename(account),
              onMoveUp: () => onMove(accounts, index, index - 1),
              onMoveDown: () => onMove(accounts, index, index + 1),
              onRemove: () => onRemove(account),
            ),
        if (balanceOptions.length > 1 && selectedOption != null)
          SettingsRow(
            label: l10n.modelsBalance,
            description: selectedOption.description?.resolve(locale),
            trailing: SettingsDropdown(
              current: selectedOption.label.resolve(locale),
              semanticLabel: l10n.modelsChoiceLabel(
                l10n.modelsBalance,
                selectedOption.label.resolve(locale),
              ),
              entries: () => [
                for (final option in balanceOptions)
                  IdeMenuAction(
                    option.label.resolve(locale),
                    checked: option.id == currentStrategy,
                    enabled: !busy,
                    onSelected: () {
                      if (option.id != currentStrategy) {
                        onSelectBalance(option.id);
                      }
                    },
                  ),
              ],
            ),
          ),
        SettingsRow(
          label: l10n.modelsAddAccount,
          trailing: SettingsButtons(
            children: [
              if (accounts.isNotEmpty)
                IdeButton(
                  label: l10n.modelsRefreshQuota,
                  icon: Codicons.refresh,
                  secondary: true,
                  spinning: runningActionId == 'account:refreshQuota',
                  onPressed: busy ? null : () => onRefreshQuota(null),
                ),
              IdeButton(
                label: l10n.modelsAddAccount,
                icon: Codicons.add,
                onPressed: busy ? null : onAdd,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PluginAccountRow extends StatelessWidget {
  const _PluginAccountRow({
    super.key,
    required this.account,
    required this.locale,
    required this.now,
    required this.isActive,
    required this.canActivate,
    required this.canToggle,
    required this.canRename,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.busy,
    required this.refreshing,
    required this.onActivate,
    required this.onToggleEnabled,
    required this.onRefreshQuota,
    required this.onRename,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRemove,
  });

  final PluginAccountInfo account;
  final String locale;
  final DateTime now;
  final bool isActive;
  final bool canActivate;
  final bool canToggle;
  final bool canRename;
  final bool canMoveUp;
  final bool canMoveDown;
  final bool busy;
  final bool refreshing;
  final VoidCallback onActivate;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onRefreshQuota;
  final VoidCallback onRename;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final email = account.email?.trim();
    final showEmail =
        email != null && email.isNotEmpty && email != account.label;
    final limitedUntil = account.limitedUntilDateTime;
    final isLimited = limitedUntil != null && limitedUntil.isAfter(now);
    final menuItems = <SidebarMenuItem>[
      if (canRename)
        SidebarMenuItem(
          l10n.commonRename,
          icon: Codicons.edit,
          onSelected: onRename,
        ),
      if (canMoveUp)
        SidebarMenuItem(
          l10n.pluginsAccountMoveUp,
          icon: Codicons.arrowUp,
          onSelected: onMoveUp,
        ),
      if (canMoveDown)
        SidebarMenuItem(
          l10n.pluginsAccountMoveDown,
          icon: Codicons.arrowDown,
          onSelected: onMoveDown,
        ),
      if (canRename || canMoveUp || canMoveDown)
        const SidebarMenuItem.divider(),
      SidebarMenuItem(
        l10n.commonDelete,
        icon: Codicons.trash,
        destructive: true,
        onSelected: onRemove,
      ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      account.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SettingsText.label.copyWith(
                        fontWeight: isActive ? FontWeight.w600 : null,
                        color: account.enabled
                            ? null
                            : SettingsColors.textSecondary,
                      ),
                    ),
                    if (isActive)
                      _Badge(
                        label: l10n.pluginsAccountActive,
                        tone: _BadgeTone.accent,
                        compact: true,
                      ),
                    if (account.plan case final plan? when plan.isNotEmpty)
                      _Badge(
                        label: plan,
                        tone: _BadgeTone.neutral,
                        compact: true,
                      ),
                    if (isLimited)
                      _Badge(
                        label: l10n.modelsAccountLimited,
                        tone: _BadgeTone.warning,
                        compact: true,
                      ),
                    if (showEmail)
                      Text(
                        email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsText.description.copyWith(
                          fontSize: 11.5,
                          color: SettingsColors.textTertiary,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (canActivate && !isActive && account.enabled) ...[
                    IdeButton(
                      label: l10n.pluginsAccountUse,
                      secondary: true,
                      onPressed: busy ? null : onActivate,
                    ),
                    const SizedBox(width: 6),
                  ],
                  IdeActionButton(
                    icon: Codicons.refresh,
                    spinning: refreshing,
                    tooltip: l10n.modelsAccountRefreshQuota(account.label),
                    iconSize: 14,
                    onPressed: busy ? null : onRefreshQuota,
                  ),
                  if (canToggle) ...[
                    const SizedBox(width: 6),
                    IdeSwitch(
                      value: account.enabled,
                      enabled: !busy,
                      height: 18,
                      semanticLabel: l10n.modelsAccountEnable(account.label),
                      onChanged: onToggleEnabled,
                    ),
                  ],
                  const SizedBox(width: 4),
                  SidebarMenu(
                    width: 160,
                    placement: (
                      side: FloatingSide.bottom,
                      align: FloatingAlign.end,
                    ),
                    items: () => menuItems,
                    builder: (context, menuState) => IdeActionButton(
                      icon: Codicons.ellipsis,
                      tooltip: l10n.modelsMore,
                      iconSize: 14,
                      checked: menuState.isOpen,
                      onPressed: busy ? null : menuState.open,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (account.quotaGroups.isNotEmpty) ...[
            const SizedBox(height: 8),
            _PluginQuotaGroupsView(
              groups: account.quotaGroups,
              locale: locale,
              now: now,
              padding: EdgeInsets.zero,
            ),
          ] else if (account.error == null) ...[
            const SizedBox(height: 4),
            Text(
              l10n.modelsAccountQuotaUnknown,
              style: SettingsText.description.copyWith(fontSize: 11.5),
            ),
          ],
          if (account.error case final err? when err.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            SelectableText(
              _sanitizeText(l10n, err.trim()),
              maxLines: 2,
              style: SettingsText.description.copyWith(
                fontSize: 11.5,
                color: themeColors['errorForeground'],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RenameAccountModal extends StatefulWidget {
  const _RenameAccountModal({required this.initialLabel});

  final String initialLabel;

  @override
  State<_RenameAccountModal> createState() => _RenameAccountModalState();
}

class _RenameAccountModalState extends State<_RenameAccountModal> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialLabel,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IdeModal(
      title: l10n.pluginsAccountRenameTitle,
      maxWidth: 400,
      actions: [
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        IdeButton(
          label: l10n.commonSave,
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        ),
      ],
      child: IdeInputBox(
        controller: _controller,
        autofocus: true,
        placeholder: l10n.pluginsAccountRenamePlaceholder,
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
    );
  }
}

class _PluginStatusCardView extends StatelessWidget {
  const _PluginStatusCardView({
    super.key,
    required this.card,
    required this.locale,
    required this.now,
    required this.runningActionId,
    required this.disableActions,
    required this.onRunAction,
    this.hideProgress = false,
    this.headerTrailing,
  });

  final PluginStatusCard card;
  final String locale;
  final DateTime now;
  final String? runningActionId;
  final bool disableActions;
  final bool hideProgress;
  final ValueChanged<PluginActionSpec> onRunAction;
  final Widget? headerTrailing;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final title = _sanitizeText(l10n, card.title.resolve(locale).trim());
    final subtitle = card.subtitle?.resolve(locale).trim();
    final progress = card.progress;
    final banner = card.banner;

    final cardChildren = <Widget>[
      if (banner != null)
        Padding(
          padding: const EdgeInsets.all(12),
          child: _Banner(
            title: banner.title?.resolve(locale).trim(),
            message: _sanitizeText(l10n, banner.message.resolve(locale)),
            tone: _bannerToneOf(banner.tone),
            actions: [
              for (final action in banner.actions)
                _PluginActionButton(
                  action: action,
                  locale: locale,
                  spinning: action.id == runningActionId,
                  disabled: disableActions || action.disabled,
                  onPressed: () => onRunAction(action),
                ),
            ],
          ),
        ),
      if (progress != null && !hideProgress)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: switch (progress.label?.resolve(locale).trim()) {
            final label? when label.isNotEmpty => _BusyStatusLine(
              label: _sanitizeText(l10n, label),
              progress: progress.value,
            ),
            _ => _ProgressBar(value: progress.value?.clamp(0.0, 1.0)),
          },
        ),
      if (card.quotaGroups.isNotEmpty)
        _PluginQuotaGroupsView(
          groups: card.quotaGroups,
          locale: locale,
          now: now,
        ),
      for (final row in card.rows)
        _PluginStatusRowView(
          row: row,
          locale: locale,
          runningActionId: runningActionId,
          disableActions: disableActions,
          onRunAction: onRunAction,
        ),
      if (card.actions.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final action in card.actions)
                _PluginActionButton(
                  action: action,
                  locale: locale,
                  spinning: action.id == runningActionId,
                  disabled: disableActions || action.disabled,
                  onPressed: () => onRunAction(action),
                ),
            ],
          ),
        ),
    ];

    final hasHeading =
        title.isNotEmpty || card.badge != null || headerTrailing != null;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasHeading || hasSubtitle)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasHeading)
                  Row(
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (title.isNotEmpty)
                              Text(title, style: SettingsText.heading),
                            if (card.badge case final badge?)
                              _Badge(
                                label: badge.label.resolve(locale),
                                tone: _badgeToneOf(badge.tone),
                                compact: true,
                              ),
                          ],
                        ),
                      ),
                      ?headerTrailing,
                    ],
                  ),
                if (hasSubtitle) ...[
                  const SizedBox(height: 2),
                  Text(
                    _sanitizeText(l10n, subtitle),
                    style: SettingsText.headingDescription,
                  ),
                ],
              ],
            ),
          ),
        if (cardChildren.isNotEmpty) SettingsCard(children: cardChildren),
      ],
    );
  }
}

class _PluginStatusRowView extends StatefulWidget {
  const _PluginStatusRowView({
    required this.row,
    required this.locale,
    required this.runningActionId,
    required this.disableActions,
    required this.onRunAction,
  });

  final PluginStatusRow row;
  final String locale;
  final String? runningActionId;
  final bool disableActions;
  final ValueChanged<PluginActionSpec> onRunAction;

  @override
  State<_PluginStatusRowView> createState() => _PluginStatusRowViewState();
}

class _PluginStatusRowViewState extends State<_PluginStatusRowView> {
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final row = widget.row;
    final label = row.label.resolve(widget.locale);
    final value = row.value.resolve(widget.locale);
    final valueStyle = row.monospace
        ? SettingsText.path.copyWith(color: SettingsColors.textSecondary)
        : SettingsText.description.copyWith(color: SettingsColors.textPrimary);
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (row.badge case final badge?) ...[
          const SizedBox(width: 6),
          _Badge(
            label: badge.label.resolve(widget.locale),
            tone: _badgeToneOf(badge.tone),
            compact: true,
          ),
        ],
        if (row.copyValue case final copyText? when copyText.isNotEmpty) ...[
          const SizedBox(width: 4),
          IdeActionButton(
            icon: _copied ? Codicons.check : Codicons.copy,
            tooltip: _copied ? l10n.pluginsCopied : l10n.commonCopy,
            iconSize: 13,
            onPressed: () => unawaited(_copy(copyText)),
          ),
        ],
        if (row.action case final action?) ...[
          const SizedBox(width: 6),
          _PluginActionButton(
            action: action,
            locale: widget.locale,
            spinning: action.id == widget.runningActionId,
            disabled: widget.disableActions || action.disabled,
            onPressed: () => widget.onRunAction(action),
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 360) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: SettingsText.label),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(child: SelectableText(value, style: valueStyle)),
                    trailing,
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 100, maxWidth: 180),
                child: Text(label, style: SettingsText.label),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: SelectableText(
                    value,
                    textAlign: TextAlign.end,
                    style: valueStyle,
                  ),
                ),
              ),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

class _PluginQuotaGroupsView extends StatelessWidget {
  const _PluginQuotaGroupsView({
    required this.groups,
    required this.locale,
    required this.now,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
  });

  final List<PluginQuotaGroup> groups;
  final String locale;
  final DateTime now;
  final EdgeInsetsGeometry padding;

  static const _twoColumnMinWidth = 520.0;
  static const _columnGap = 20.0;
  static const _rowGap = 10.0;

  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final twoCol = constraints.maxWidth >= _twoColumnMinWidth;
          if (groups.length == 1) {
            return _PluginQuotaGroupRow(
              group: groups.first,
              locale: locale,
              now: now,
              padding: EdgeInsets.zero,
              twoColumnBuckets: twoCol && groups.first.buckets.length >= 2,
            );
          }
          if (!twoCol) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, group) in groups.indexed) ...[
                  if (i > 0) const SizedBox(height: _rowGap),
                  _PluginQuotaGroupRow(
                    group: group,
                    locale: locale,
                    now: now,
                    padding: EdgeInsets.zero,
                  ),
                ],
              ],
            );
          }
          final rows = <Widget>[];
          for (var i = 0; i < groups.length; i += 2) {
            if (i > 0) rows.add(const SizedBox(height: _rowGap));
            final left = groups[i];
            if (i + 1 < groups.length) {
              final right = groups[i + 1];
              rows.add(
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _PluginQuotaGroupRow(
                        group: left,
                        locale: locale,
                        now: now,
                        padding: EdgeInsets.zero,
                        separateHeader: true,
                      ),
                    ),
                    const SizedBox(width: _columnGap),
                    Expanded(
                      child: _PluginQuotaGroupRow(
                        group: right,
                        locale: locale,
                        now: now,
                        padding: EdgeInsets.zero,
                        separateHeader: true,
                      ),
                    ),
                  ],
                ),
              );
            } else if (left.buckets.length >= 2) {
              rows.add(
                _PluginQuotaGroupRow(
                  group: left,
                  locale: locale,
                  now: now,
                  padding: EdgeInsets.zero,
                  twoColumnBuckets: true,
                  separateHeader: true,
                ),
              );
            } else {
              rows.add(
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _PluginQuotaGroupRow(
                        group: left,
                        locale: locale,
                        now: now,
                        padding: EdgeInsets.zero,
                        separateHeader: true,
                      ),
                    ),
                    const SizedBox(width: _columnGap),
                    const Expanded(child: SizedBox.shrink()),
                  ],
                ),
              );
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          );
        },
      ),
    );
  }
}

class _PluginQuotaGroupRow extends StatelessWidget {
  const _PluginQuotaGroupRow({
    required this.group,
    required this.locale,
    required this.now,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    this.twoColumnBuckets = false,
    this.separateHeader = false,
  });

  final PluginQuotaGroup group;
  final String locale;
  final DateTime now;
  final EdgeInsetsGeometry padding;
  final bool twoColumnBuckets;
  final bool separateHeader;

  String _windowLabel(AppLocalizations l10n, PluginQuotaBucket bucket) {
    final named = bucket.name.resolve(locale).trim();
    if (named.isNotEmpty && named != bucket.window) return named;
    return switch (bucket.window.toLowerCase().trim()) {
      '5h' || 'five_hour' => l10n.modelsQuotaHours(5),
      'weekly' || '7d' => l10n.modelsQuotaWeek,
      'daily' || '24h' || '1d' => l10n.modelsQuotaDays(1),
      final other when other.isNotEmpty => other,
      _ => named,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final headingText = group.name.resolve(locale);
    final inlineSingle = !separateHeader && group.buckets.length == 1;
    final headingStyle = SettingsText.label.copyWith(
      fontSize: 12,
      height: 16 / 12,
      fontWeight: FontWeight.w500,
    );
    final windowStyle = SettingsText.description.copyWith(
      fontSize: 11.5,
      height: 15 / 11.5,
      color: SettingsColors.textTertiary,
    );
    final detailStyle = SettingsText.description.copyWith(
      fontSize: 11.5,
      height: 15 / 11.5,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget buildBucket(PluginQuotaBucket bucket, {required bool inlineTitle}) {
      final reset = bucket.resetDateTime;
      final over = reset != null && !reset.isAfter(now);
      final used = over ? 0.0 : (bucket.usedFraction * 100).clamp(0.0, 100.0);
      final color = used >= 90
          ? themeColors['errorForeground']
          : used >= 70
          ? AppColors.caution
          : AppColors.added;
      final rawReset = bucket.resetTime?.trim();
      final detail = [
        l10n.modelsQuotaUsed(used.round()),
        if (reset != null && !over)
          quotaResets(l10n, reset, now)
        else if (reset == null && rawReset != null && rawReset.isNotEmpty)
          l10n.pluginsQuotaResets(rawReset),
      ].join(' · ');
      final window = _windowLabel(l10n, bucket);
      final header = inlineTitle
          ? Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 2,
              children: [
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(headingText, style: headingStyle),
                    if (window.isNotEmpty && window != headingText)
                      Text(window, style: windowStyle),
                  ],
                ),
                Text(detail, style: detailStyle),
              ],
            )
          : Row(
              children: [
                if (window.isNotEmpty) Text(window, style: windowStyle),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: detailStyle,
                  ),
                ),
              ],
            );
      Widget block = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: 4),
          Container(
            height: 4,
            alignment: AlignmentDirectional.centerStart,
            decoration: BoxDecoration(
              color: SettingsColors.stroke,
              borderRadius: BorderRadius.circular(999),
            ),
            child: FractionallySizedBox(
              widthFactor: used / 100,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
        ],
      );
      final desc = bucket.description?.resolve(locale).trim();
      if (desc != null && desc.isNotEmpty) {
        block = IdeHover(message: desc, child: block);
      }
      return block;
    }

    final bucketWidgets = <Widget>[];
    if (twoColumnBuckets && group.buckets.length >= 2) {
      for (var i = 0; i < group.buckets.length; i += 2) {
        if (i > 0) bucketWidgets.add(const SizedBox(height: 6));
        final left = buildBucket(group.buckets[i], inlineTitle: false);
        final right = i + 1 < group.buckets.length
            ? buildBucket(group.buckets[i + 1], inlineTitle: false)
            : const SizedBox.shrink();
        bucketWidgets.add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: left),
              const SizedBox(width: _PluginQuotaGroupsView._columnGap),
              Expanded(child: right),
            ],
          ),
        );
      }
    } else {
      for (final (i, bucket) in group.buckets.indexed) {
        if (i > 0) bucketWidgets.add(const SizedBox(height: 6));
        bucketWidgets.add(buildBucket(bucket, inlineTitle: inlineSingle));
      }
    }

    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!inlineSingle) ...[
          Text(
            headingText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: headingStyle,
          ),
          const SizedBox(height: 5),
        ],
        ...bucketWidgets,
      ],
    );
    final detail = group.description?.resolve(locale).trim();
    if (detail != null && detail.isNotEmpty) {
      content = IdeHover(message: detail, child: content);
    }
    return Padding(padding: padding, child: content);
  }
}

class _PluginActionButton extends StatelessWidget {
  const _PluginActionButton({
    required this.action,
    required this.locale,
    required this.spinning,
    required this.disabled,
    required this.onPressed,
  });

  final PluginActionSpec action;
  final String locale;
  final bool spinning;
  final bool disabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final busyText = spinning ? action.busyLabel?.resolve(locale).trim() : null;
    final label = (busyText != null && busyText.isNotEmpty)
        ? busyText
        : action.label.resolve(locale);
    final icon = _codiconByName(action.icon);
    final handler = disabled ? null : onPressed;

    if (action.style != PluginActionStyle.danger) {
      return IdeButton(
        label: label,
        icon: icon,
        secondary: action.style != PluginActionStyle.primary,
        spinning: spinning,
        radius: 7,
        onPressed: handler,
      );
    }

    final danger = themeColors['errorForeground'];
    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      excludeSemantics: true,
      child: HoverBuilder(
        cursor: disabled ? MouseCursor.defer : SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: handler,
          child: Opacity(
            opacity: disabled ? 0.45 : 1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: !disabled && hovered
                    ? danger.withValues(alpha: 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (spinning) ...[
                    IdeSpinning(Icon(Codicons.sync, size: 14, color: danger)),
                    const SizedBox(width: 4),
                  ] else if (icon != null) ...[
                    Icon(icon, size: 14, color: danger),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      fontWeight: FontWeight.w500,
                      color: danger,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// Formatting & localization helpers
// =============================================================================

final _leadingDigit = RegExp(r'^\d');
final _runtimeBrandToken = RegExp(
  r'(?:^|[^a-z0-9])(?:bunx?(?:$|[^a-z0-9])|--ignore-scripts(?:$|[^a-z0-9-]))',
  caseSensitive: false,
);

String? _formatVersion(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  return _leadingDigit.hasMatch(trimmed) ? 'v$trimmed' : trimmed;
}

bool _isHttpUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

String _sanitizeText(AppLocalizations l10n, String text) =>
    _runtimeBrandToken.hasMatch(text) ? l10n.pluginsRuntimeError : text;

String _formatError(AppLocalizations l10n, Object error) {
  final raw = '$error'.trim();
  if (raw.isEmpty) return l10n.pluginsErrorGeneric;
  return _sanitizeText(l10n, raw);
}

String _localizeStage(
  AppLocalizations l10n,
  String? stage, {
  required String fallback,
}) {
  final normalized = stage?.trim().toLowerCase() ?? '';
  if (normalized.isEmpty) return fallback;
  return switch (normalized) {
    'runtime' => l10n.pluginsStageRuntime,
    'fetching' || 'cloning' => l10n.pluginsStageFetching,
    'extracting' || 'copying' => l10n.pluginsStageExtracting,
    'dependencies' => l10n.pluginsStageDependencies,
    'installing' || 'validating' => l10n.pluginsStageInstalling,
    'done' => l10n.pluginsStageDone,
    _ when _runtimeBrandToken.hasMatch(normalized) => l10n.pluginsStageRuntime,
    _ => stage!.trim(),
  };
}

PluginSource? _tryParseSource(String raw) {
  try {
    return PluginSource.parse(raw);
  } on FormatException {
    return null;
  }
}

String _sourceLabel(
  AppLocalizations l10n,
  PluginSource source, {
  required bool isLinked,
}) => switch (source) {
  BundledPluginSource() => l10n.pluginsSourceOfficial,
  GitHubPluginSource() when source.isOfficial => l10n.pluginsSourceOfficial,
  GitHubPluginSource() => l10n.pluginsSourceGitHub,
  NpmPluginSource() => l10n.pluginsSourceNpm,
  LocalPluginSource() =>
    isLinked ? l10n.pluginsSourceLocalLink : l10n.pluginsSourceLocal,
};

String _localeTag(BuildContext context) =>
    Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';

String _capabilityLabel(AppLocalizations l10n, KernelCapability capability) =>
    switch (capability) {
      KernelCapability.model => l10n.pluginsCapModel,
      KernelCapability.mode => l10n.pluginsCapMode,
      KernelCapability.permission => l10n.pluginsCapPermission,
      KernelCapability.effort => l10n.pluginsCapEffort,
      KernelCapability.contextSize => l10n.pluginsCapContextSize,
      KernelCapability.fast => l10n.pluginsCapFast,
      KernelCapability.commands => l10n.pluginsCapCommands,
      KernelCapability.suggestFiles => l10n.pluginsCapSuggestFiles,
      KernelCapability.context => l10n.pluginsCapContext,
      KernelCapability.usage => l10n.pluginsCapUsage,
      KernelCapability.usageLimit => l10n.pluginsCapUsageLimit,
      KernelCapability.backgroundTasks => l10n.pluginsCapBackgroundTasks,
      KernelCapability.queue => l10n.pluginsCapQueue,
      KernelCapability.revertChanges => l10n.pluginsCapRevertChanges,
      KernelCapability.watchEdits => l10n.pluginsCapWatchEdits,
      KernelCapability.rewind => l10n.pluginsCapRewind,
      KernelCapability.fork => l10n.pluginsCapFork,
      KernelCapability.rename => l10n.pluginsCapRename,
      KernelCapability.images => l10n.pluginsCapImages,
      KernelCapability.loadHistory => l10n.pluginsCapLoadHistory,
      KernelCapability.mcp => l10n.pluginsCapMcp,
      KernelCapability.confirmModelSwitch => l10n.pluginsCapConfirmModelSwitch,
      KernelCapability.modelFallback => l10n.pluginsCapModelFallback,
      KernelCapability.startPlans => l10n.pluginsCapStartPlans,
      KernelCapability.catalog => l10n.pluginsCapCatalog,
      KernelCapability.swarm => l10n.pluginsCapSwarm,
      KernelCapability.subagents => l10n.pluginsCapSubagents,
      KernelCapability.quota => l10n.pluginsCapQuota,
      KernelCapability.accounts => l10n.pluginsCapAccounts,
      KernelCapability.auxiliary => l10n.pluginsCapAuxiliary,
      KernelCapability.remote => l10n.pluginsCapRemote,
      KernelCapability.auth => l10n.pluginsCapAuth,
      KernelCapability.actions => l10n.pluginsCapActions,
      KernelCapability.statusPanel => l10n.pluginsCapStatusPanel,
      KernelCapability.skills => l10n.pluginsCapSkills,
      KernelCapability.mcpServers => l10n.pluginsCapMcpServers,
      KernelCapability.claudeStream => l10n.pluginsCapClaudeStream,
    };

IconData? _codiconByName(String? name) => switch (name?.trim().toLowerCase()) {
  'cloud-download' || 'download' => Codicons.cloudDownload,
  'refresh' => Codicons.refresh,
  'sync' => Codicons.sync,
  'account' || 'person' || 'sign-in' => Codicons.account,
  'sign-out' => Codicons.signOut,
  'check' => Codicons.check,
  'pass' => Codicons.pass,
  'close' => Codicons.close,
  'trash' => Codicons.trash,
  'play' => Codicons.play,
  'stop' || 'debug-stop' => Codicons.debugStop,
  'link-external' => Codicons.linkExternal,
  'key' => Codicons.key,
  'settings-gear' || 'settings' => Codicons.settingsGear,
  'plug' => Codicons.plug,
  'info' => Codicons.info,
  'warning' => Codicons.warning,
  'error' => Codicons.error,
  'copy' => Codicons.copy,
  'folder' => Codicons.folder,
  'file' => Codicons.file,
  'terminal' => Codicons.terminal,
  'rocket' => Codicons.rocket,
  'pulse' => Codicons.pulse,
  'output' => Codicons.output,
  'search' => Codicons.search,
  'add' => Codicons.add,
  'lock' => Codicons.lock,
  'unlock' => Codicons.unlock,
  'shield' => Codicons.shield,
  'zap' => Codicons.zap,
  'server' => Codicons.server,
  _ => null,
};

_BadgeTone _badgeToneOf(PluginBadgeTone tone) => switch (tone) {
  PluginBadgeTone.neutral => _BadgeTone.neutral,
  PluginBadgeTone.success => _BadgeTone.success,
  PluginBadgeTone.warning => _BadgeTone.warning,
  PluginBadgeTone.error => _BadgeTone.error,
  PluginBadgeTone.accent => _BadgeTone.accent,
};

_BannerTone _bannerToneOf(PluginBannerTone tone) => switch (tone) {
  PluginBannerTone.info => _BannerTone.info,
  PluginBannerTone.success => _BannerTone.success,
  PluginBannerTone.warning => _BannerTone.warning,
  PluginBannerTone.error => _BannerTone.error,
};

_BannerTone _setupStageBannerTone(PluginSetupStage? stage) => switch (stage) {
  PluginSetupStage.error => _BannerTone.error,
  PluginSetupStage.needsInstall ||
  PluginSetupStage.needsSignIn => _BannerTone.warning,
  PluginSetupStage.ready => _BannerTone.success,
  _ => _BannerTone.info,
};
