import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart'
    show
        Colors,
        Divider,
        Icons,
        LinearProgressIndicator,
        SelectableText,
        TextSelection;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import '../base/smooth_scroll.dart';
import '../chat/panels/limit_reset_panel.dart' show resetTime;
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_modern_ui.dart' show IdeModernUI;
import '../ide/ide_spinning.dart';
import '../ide/ide_switch.dart';
import '../kernel/agent_kernel.dart' show KernelCapability;
import '../kernel/kernel_types.dart' show KernelHealthStatus;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../kernel/plugins/plugin_icon.dart';
import '../l10n/l10n.dart';
import '../models/codex/codex_quota_format.dart' show quotaResets;
import '../models/plugin_quota_windows.dart' show isPluginQuotaEmpty;
import '../settings/pages/model_dialogs.dart' show ModelCheckbox;
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsButtons, SettingsColors, SettingsText;
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/editor_launcher.dart' show openExternal;
import '../workspace/window_controls.dart';
import '../workspace/workspace_page_header.dart' show WorkspaceWidthBuilder;
import 'customizations.dart';

/// Builds a list row for an existing Claude Code extension inside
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

/// Split-view manager for agent plugins, installed Claude Code extensions, and
/// the official plugin catalog, hosted inside `PluginsView` on local hosts.
class AgentPluginsPane extends StatefulWidget {
  const AgentPluginsPane({
    super.key,
    this.manager,
    this.query = '',
    this.extensions = const [],
    this.showExtensionsEmptyHint = false,
    this.selectedPluginId,
    this.selectionToken = 0,
    this.onInstallRequested,
    this.onCreateWithChat,
    this.showInstallChip,
    this.listHeaderBuilder,
    this.extensionRowBuilder,
    this.extensionDetailBuilder,
    this.listWidth,
    this.onListWidthChanged,
    this.pickFile,
    this.pickDirectory,
    this.openUrl,
  });

  /// Active plugin manager; defaults to [KernelPluginManager.current] when
  /// omitted. Null (or web) renders a desktop-only fallback alongside any
  /// provided [extensions].
  final KernelPluginManager? manager;

  /// Current search text used to filter installed plugins, extensions, and
  /// available catalog entries.
  final String query;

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

  /// Optional callback when the pane's own install button is tapped. When
  /// omitted, opens the built-in install modal directly.
  final VoidCallback? onInstallRequested;

  /// Optional callback that starts a new chat to build a custom plugin, shown
  /// in the welcoming empty detail view when provided.
  final VoidCallback? onCreateWithChat;

  /// Whether to display an "Install plugin" chip inside the Installed section
  /// header. Defaults to `true` when [listHeaderBuilder] is omitted.
  final bool? showInstallChip;

  /// Optional header rendered at the top of the left list pane (e.g.
  /// `CustomizeView`'s search bar and category chips).
  final Widget Function(double sideInset)? listHeaderBuilder;

  /// Optional custom row builder for [extensions] so callers like
  /// `CustomizeView` can reuse their exact row and context menu.
  final ExtensionRowBuilder? extensionRowBuilder;

  /// Optional custom detail builder for [extensions] so callers like
  /// `CustomizeView` can reuse their exact read-only editor.
  final ExtensionDetailBuilder? extensionDetailBuilder;

  /// Optional persisted width for the left list pane in split layout.
  final double? listWidth;

  /// Called when the user drags or double-taps the split-view sash.
  final ValueChanged<double?>? onListWidthChanged;

  /// Single-file picker override for tests; defaults to
  /// [WindowControls.pickOpenFiles].
  final Future<String?> Function()? pickFile;

  /// Directory picker override for tests; defaults to
  /// [WindowControls.pickDirectory].
  final Future<String?> Function()? pickDirectory;

  /// External URL launcher override for tests; defaults to [openExternal].
  final Future<void> Function(String url)? openUrl;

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

String _extensionIdentity(Customization item) =>
    '${item.kind.name}\u0000${item.scope.name}\u0000${item.path}\u0000${item.name}';

class AgentPluginsPaneState extends State<AgentPluginsPane> {
  static const _narrowBreakpoint = 720.0;
  static const _defaultList = 360.0;
  static const _minList = 280.0;
  static const _maxList = 520.0;
  static const _minDetail = 380.0;
  static const _sashWidth = 5.0;

  final _listScroll = SmoothScrollController();
  final Map<String, ({String? stage, double? progress})> _catalogInstalling =
      {};
  final Map<String, String> _catalogErrors = {};
  final Set<String> _busyIds = {};
  final Set<String> _togglingIds = {};
  final Map<String, String> _toggleErrors = {};

  KernelPluginManager? _attachedManager;
  bool _wasInitialized = false;
  bool _installModalOpen = false;
  bool _userDismissed = false;
  _PluginSelection? _selection;
  String? _pendingPluginId;
  late double? _listWidth = widget.listWidth;
  ({double x, double width})? _dragStart;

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
    if (widget.listWidth != oldWidget.listWidth && _dragStart == null) {
      _listWidth = widget.listWidth;
    }
    if (managerChanged ||
        widget.selectedPluginId != oldWidget.selectedPluginId ||
        widget.selectionToken != oldWidget.selectionToken) {
      if (widget.selectedPluginId case final id? when id.isNotEmpty) {
        _applySelectedPluginId(id);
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
    KernelPluginManager.currentChanges.removeListener(_onCurrentManagerChanged);
    _attachedManager?.removeListener(_onManagerChanged);
    _listScroll.dispose();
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
    _catalogInstalling.clear();
    _catalogErrors.clear();
    _busyIds.clear();
    _togglingIds.clear();
    _toggleErrors.clear();
    _userDismissed = false;
    if (_selection is _InstalledSelection || _selection is _CatalogSelection) {
      _selection = null;
    }
    if (next == null) return true;
    next.addListener(_onManagerChanged);
    _wasInitialized = next.initialized;
    if (next.initialized ||
        next.installed.isNotEmpty ||
        next.catalog.isNotEmpty) {
      _probeClis(next);
    }
    return true;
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
    if (!_wasInitialized && manager.initialized) {
      _wasInitialized = true;
      _probeClis(manager);
    }
    var changed = false;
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
        if (manager.installed.any((record) => record.id == id)) {
          _selection = _InstalledSelection(id);
          changed = true;
        } else if (!manager.catalog.any((entry) => entry.id == id)) {
          _selection = null;
          changed = true;
        }
      case _InstalledSelection(:final id):
        if (!manager.installed.any((record) => record.id == id)) {
          _selection = null;
          _toggleErrors.remove(id);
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
    if (manager.catalog.any((entry) => entry.id == id)) {
      return _CatalogSelection(id);
    }
    return null;
  }

  void _applySelectedPluginId(String id) {
    final manager = _attachedManager;
    if (manager == null) return;
    _userDismissed = false;
    if (_resolvePluginSelection(manager, id) case final resolved?) {
      _selection = resolved;
      _pendingPluginId = null;
    } else if (!manager.initialized) {
      _pendingPluginId = id;
    }
  }

  void _select(_PluginSelection? next) {
    setState(() {
      _pendingPluginId = null;
      _userDismissed = next == null;
      _selection = next;
    });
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
        _userDismissed = false;
        _selection = _InstalledSelection(id);
      });
      _probeClis(manager);
    }
  }

  Future<void> _installCatalogEntry(
    KernelPluginManager manager,
    CatalogEntry entry,
  ) async {
    if (_busyIds.contains(entry.id) ||
        _catalogInstalling.containsKey(entry.id)) {
      return;
    }
    _busyIds.add(entry.id);
    try {
      final l10n = context.l10n;
      final PluginSource source;
      try {
        source = entry.bundled
            ? BundledPluginSource(entry.id)
            : PluginSource.parse(entry.source);
      } on FormatException catch (error) {
        if (mounted) {
          setState(() {
            _catalogErrors[entry.id] = _formatError(l10n, error.message);
          });
        }
        return;
      }
      if (!source.isOfficial) {
        await openInstallModal(initialSource: entry.source);
        return;
      }
      if (!mounted) return;
      setState(() {
        _catalogErrors.remove(entry.id);
        _catalogInstalling[entry.id] = (stage: null, progress: null);
      });
      try {
        final record = await manager.install(
          source,
          onProgress: (stage, progress) {
            if (!mounted) return;
            setState(() {
              _catalogInstalling[entry.id] = (stage: stage, progress: progress);
            });
          },
        );
        if (mounted) {
          setState(() {
            if (_selection case _CatalogSelection(:final id)
                when id == entry.id) {
              _selection = _InstalledSelection(record.id);
            }
          });
          _probeClis(manager);
        }
      } on Object catch (error) {
        if (mounted) {
          setState(() {
            _catalogErrors[entry.id] = _formatError(context.l10n, error);
          });
        }
      }
    } finally {
      _busyIds.remove(entry.id);
      if (mounted) {
        setState(() => _catalogInstalling.remove(entry.id));
      }
    }
  }

  Future<void> _toggleEnabled(
    KernelPluginManager manager,
    String id,
    bool enabled,
  ) async {
    if (_togglingIds.contains(id)) return;
    setState(() {
      _togglingIds.add(id);
      _toggleErrors.remove(id);
    });
    try {
      await manager.setEnabled(id, enabled);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _toggleErrors[id] = _formatError(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _togglingIds.remove(id));
    }
  }

  double _maxListFor(double room) =>
      math.min(_maxList, math.max(_minList, room - _minDetail - _sashWidth));

  double _widthOfList(double room) =>
      (_listWidth ?? _defaultList).clamp(_minList, _maxListFor(room));

  void _endDrag() {
    if (!mounted || _dragStart == null) return;
    setState(() => _dragStart = null);
  }

  Widget _sash(double room, {required bool dragging}) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    child: GestureDetector(
      key: const ValueKey('customize-sash'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) => setState(
        () => _dragStart = (
          x: details.globalPosition.dx,
          width: _widthOfList(room),
        ),
      ),
      onHorizontalDragUpdate: (details) {
        final start = _dragStart;
        if (start == null) return;
        final next = (start.width + (details.globalPosition.dx - start.x))
            .clamp(_minList, _maxListFor(room));
        setState(() => _listWidth = next);
        widget.onListWidthChanged?.call(next);
      },
      onHorizontalDragEnd: (_) => _endDrag(),
      onHorizontalDragCancel: _endDrag,
      onDoubleTap: () {
        setState(() => _listWidth = null);
        widget.onListWidthChanged?.call(null);
      },
      child: Container(
        width: _sashWidth,
        alignment: Alignment.centerLeft,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: dragging ? IdeModernUI.gap : 1,
          color: dragging ? IdeModernUI.sashHover : AppColors.partBorder,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final manager = _attachedManager;
    if (manager == null) {
      return _buildLayout(context, null);
    }
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) => _buildLayout(context, manager),
    );
  }

  _PluginSelection? _effectiveSelection(
    KernelPluginManager? manager, {
    required bool wide,
  }) {
    if (_selection case final current?) return current;
    if (!wide || _userDismissed || _pendingPluginId != null) return null;
    final first = manager?.installed.firstOrNull;
    return first == null ? null : _InstalledSelection(first.id);
  }

  Widget _buildLayout(BuildContext context, KernelPluginManager? manager) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth;
        final wide = room >= _narrowBreakpoint;
        final selection = _effectiveSelection(manager, wide: wide);
        final detail = _buildDetail(
          context,
          manager,
          selection: selection,
          split: wide,
        );
        if (!wide) {
          if (detail != null) return detail;
          return _buildListPane(
            context,
            manager,
            selection: selection,
            split: false,
          );
        }
        final width = _widthOfList(room);
        final dragging = _dragStart != null;
        return Stack(
          fit: StackFit.expand,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: width,
                  child: _buildListPane(
                    context,
                    manager,
                    selection: selection,
                    split: true,
                  ),
                ),
                _sash(room, dragging: dragging),
                Expanded(child: detail ?? _buildEmptyDetail(context, manager)),
              ],
            ),
            if (dragging)
              Positioned.fill(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _endDrag(),
                  child: const MouseRegion(
                    cursor: SystemMouseCursors.resizeColumn,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildListPane(
    BuildContext context,
    KernelPluginManager? manager, {
    required _PluginSelection? selection,
    required bool split,
  }) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final query = widget.query.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final installedAll = manager?.installed ?? const <InstalledPluginRecord>[];
    final installedIds = {for (final record in installedAll) record.id};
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

    final showInstallChip =
        widget.showInstallChip ?? (widget.listHeaderBuilder == null);
    final showExtensionsEmpty =
        !searching &&
        widget.showExtensionsEmptyHint &&
        extensions.isEmpty &&
        installedAll.isEmpty;
    final showExtensions = extensions.isNotEmpty || showExtensionsEmpty;
    final showAvailable =
        manager != null &&
        (available.isNotEmpty ||
            (!searching && (!manager.initialized || manager.catalog.isEmpty)));
    final hasAnySearchHit =
        installed.isNotEmpty || extensions.isNotEmpty || available.isNotEmpty;

    Widget buildColumn(double side) {
      final header = widget.listHeaderBuilder?.call(side);
      var firstSection = true;
      double sectionGap() {
        final gap = firstSection ? (header == null ? 16.0 : 10.0) : 20.0;
        firstSection = false;
        return gap;
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?header,
          Expanded(
            child: ScrollEdgeFade(
              fadeLength: 28,
              child: ListView(
                controller: _listScroll,
                padding: EdgeInsets.fromLTRB(side, 0, side, 32),
                children: [
                  if (manager == null) ...[
                    SizedBox(height: sectionGap()),
                    _GroupCard(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          child: Text(
                            l10n.pluginsUnsupported,
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (searching && !hasAnySearchHit) ...[
                    SizedBox(height: sectionGap()),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        l10n.pluginsNoMatches,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ] else ...[
                    if (manager != null &&
                        (installed.isNotEmpty || !searching)) ...[
                      SizedBox(height: sectionGap()),
                      _SectionHeader(
                        title: l10n.pluginsSectionInstalled,
                        count: installed.length,
                        trailing: showInstallChip
                            ? _PillButton(
                                label: l10n.pluginsInstallButton,
                                icon: Icons.add_rounded,
                                outlined: true,
                                onTap: _requestInstall,
                              )
                            : null,
                      ),
                      const SizedBox(height: 8),
                      if (installed.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            l10n.pluginsEmptyInstalled,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 12.5,
                            ),
                          ),
                        )
                      else
                        _GroupCard(
                          children: [
                            for (final record in installed)
                              _InstalledListRow(
                                key: ValueKey('installed-row:${record.id}'),
                                record: record,
                                iconBuilder: buildPluginIcon(
                                  record.manifest.icon,
                                  packageDir: manager.installDirOf(record.id),
                                ),
                                cliProbe: manager.cliProbes[record.id],
                                selected:
                                    selection is _InstalledSelection &&
                                    selection.id == record.id,
                                toggling: _togglingIds.contains(record.id),
                                onSelect: () =>
                                    _select(_InstalledSelection(record.id)),
                                onToggle: (enabled) => unawaited(
                                  _toggleEnabled(manager, record.id, enabled),
                                ),
                              ),
                          ],
                        ),
                    ],
                    if (showExtensions) ...[
                      SizedBox(height: sectionGap()),
                      _SectionHeader(
                        title: l10n.pluginsSectionExtensions,
                        count: extensions.length,
                      ),
                      const SizedBox(height: 8),
                      if (extensions.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: SelectableText(
                            l10n.customizeEmptyPlugins,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 12.5,
                            ),
                          ),
                        )
                      else
                        _GroupCard(
                          children: [
                            for (final item in extensions)
                              _buildExtensionRow(context, item, selection),
                          ],
                        ),
                    ],
                    if (showAvailable) ...[
                      SizedBox(height: sectionGap()),
                      _SectionHeader(
                        title: l10n.pluginsSectionAvailable,
                        count: available.length,
                      ),
                      const SizedBox(height: 8),
                      if (manager.catalog.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            manager.initialized
                                ? l10n.pluginsCatalogEmpty
                                : l10n.pluginsCatalogLoading,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 12.5,
                            ),
                          ),
                        )
                      else
                        _GroupCard(
                          children: [
                            for (final entry in available)
                              _CatalogListRow(
                                key: ValueKey('catalog-row:${entry.id}'),
                                entry: entry,
                                iconBuilder: manager.catalogIconOf(entry),
                                cliProbe: manager.cliProbes[entry.id],
                                selected:
                                    selection is _CatalogSelection &&
                                    selection.id == entry.id,
                                installing: _catalogInstalling[entry.id],
                                error: _catalogErrors[entry.id],
                                onSelect: () =>
                                    _select(_CatalogSelection(entry.id)),
                                onInstall: () => unawaited(
                                  _installCatalogEntry(manager, entry),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      );
    }

    if (split) return buildColumn(16);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => buildColumn(side),
    );
  }

  Widget _buildExtensionRow(
    BuildContext context,
    Customization item,
    _PluginSelection? selection,
  ) {
    final identity = _extensionIdentity(item);
    final selected =
        selection is _ExtensionSelection && selection.identity == identity;
    void onSelect() => _select(_ExtensionSelection(identity));
    if (widget.extensionRowBuilder case final builder?) {
      return builder(context, item, selected: selected, onSelect: onSelect);
    }
    return _FallbackExtensionRow(
      item: item,
      selected: selected,
      onSelect: onSelect,
    );
  }

  Widget? _buildDetail(
    BuildContext context,
    KernelPluginManager? manager, {
    required _PluginSelection? selection,
    required bool split,
  }) {
    if (selection == null) return null;
    switch (selection) {
      case _InstalledSelection(:final id):
        if (manager == null) return null;
        final record = manager.installed
            .where((item) => item.id == id)
            .firstOrNull;
        if (record == null) return null;
        return _InstalledPluginDetail(
          key: ValueKey('installed-detail:$id'),
          manager: manager,
          record: record,
          cliProbe: manager.cliProbes[id],
          split: split,
          toggling: _togglingIds.contains(id),
          externalError: _toggleErrors[id],
          onBack: () => _select(null),
          onToggleEnabled: (enabled) => _toggleEnabled(manager, id, enabled),
          onClearExternalError: () {
            if (_toggleErrors.containsKey(id)) {
              setState(() => _toggleErrors.remove(id));
            }
          },
          pickDirectory: _pickDirectory,
          pickFile: _pickFile,
          openUrl: _openUrl,
        );
      case _CatalogSelection(:final id):
        if (manager == null) return null;
        final entry = manager.catalog
            .where((item) => item.id == id)
            .firstOrNull;
        if (entry == null) return null;
        return _CatalogPluginDetail(
          key: ValueKey('catalog-detail:$id'),
          entry: entry,
          iconBuilder: manager.catalogIconOf(entry),
          cliProbe: manager.cliProbes[id],
          split: split,
          installing: _catalogInstalling[id],
          error: _catalogErrors[id],
          onBack: () => _select(null),
          onInstall: () => unawaited(_installCatalogEntry(manager, entry)),
          openUrl: _openUrl,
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
            split: split,
            onBack: () => _select(null),
          );
        }
        return _FallbackExtensionDetail(
          item: item,
          split: split,
          onBack: () => _select(null),
        );
    }
  }

  Widget _buildEmptyDetail(BuildContext context, KernelPluginManager? manager) {
    final l10n = context.l10n;
    if (manager == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Codicons.extensions, size: 28, color: AppColors.textFaint),
                const SizedBox(height: 10),
                Text(
                  l10n.pluginsUnsupported,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.bubbleFill,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.partBorder, width: 0.5),
                ),
                child: Icon(
                  Codicons.extensions,
                  size: 22,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                l10n.pluginsEmptyWelcomeTitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.pluginsEmptyWelcomeBody,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  IdeButton(
                    label: l10n.pluginsInstallButton,
                    icon: Codicons.add,
                    onPressed: _requestInstall,
                  ),
                  if (widget.onCreateWithChat case final create?)
                    IdeButton(
                      label: l10n.pluginsCreateWithChat,
                      icon: Codicons.sparkle,
                      secondary: true,
                      onPressed: create,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.count,
    this.trailing,
  });

  final String title;
  final int count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 26),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '$count',
              style: TextStyle(color: AppColors.textFaint, fontSize: 12),
            ),
          ],
        ),
        ?trailing,
      ],
    ),
  );
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: themeColors['editorWidget.background'],
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.partBorder),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0) Divider(height: 1, color: AppColors.partBorder),
          child,
        ],
      ],
    ),
  );
}

class _InstalledListRow extends StatelessWidget {
  const _InstalledListRow({
    super.key,
    required this.record,
    required this.iconBuilder,
    required this.cliProbe,
    required this.selected,
    required this.toggling,
    required this.onSelect,
    required this.onToggle,
  });

  final InstalledPluginRecord record;
  final Widget Function(double size, Color color)? iconBuilder;
  final PluginCliProbe? cliProbe;
  final bool selected;
  final bool toggling;
  final VoidCallback onSelect;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final manifest = record.manifest;
    final label = manifest.labelFor(locale);
    final parsedSource = _tryParseSource(record.source);
    final versionText = _formatVersion(record.version);
    final dimmed = !record.enabled;

    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          selected: selected,
          borderRadius: BorderRadius.zero,
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          fallbackColor: selected
              ? themeColors['list.inactiveSelectionBackground']
              : hovered
              ? AppColors.hover
              : Colors.transparent,
          child: Row(
            children: [
              _PluginIconBox(
                builder: iconBuilder,
                hovered: hovered,
                size: 28,
                iconSize: 18,
                fallbackIconSize: 14,
                borderRadius: 7,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: dimmed
                                  ? AppColors.textMuted
                                  : AppColors.textPrimary,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        if (versionText != null) ...[
                          const SizedBox(width: 5),
                          Text(
                            versionText,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 5,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (parsedSource != null)
                          _Badge(
                            label: _sourceLabel(
                              l10n,
                              parsedSource,
                              isLinked: record.isLinked,
                            ),
                            compact: true,
                          ),
                        if (manifest.cli case final cli? when cliProbe != null)
                          _CliStatusDot(cli: cli, probe: cliProbe!),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IdeSwitch(
                value: record.enabled,
                enabled: !toggling,
                semanticLabel: l10n.pluginsToggleSemantic(label),
                onChanged: onToggle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CatalogListRow extends StatelessWidget {
  const _CatalogListRow({
    super.key,
    required this.entry,
    required this.iconBuilder,
    required this.cliProbe,
    required this.selected,
    required this.installing,
    required this.error,
    required this.onSelect,
    required this.onInstall,
  });

  final CatalogEntry entry;
  final Widget Function(double size, Color color)? iconBuilder;
  final PluginCliProbe? cliProbe;
  final bool selected;
  final ({String? stage, double? progress})? installing;
  final String? error;
  final VoidCallback onSelect;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final label = entry.labelFor(locale);
    final description = entry.descriptionFor(locale);
    final protocol = entry.protocol?.trim();
    final isAcp = protocol != null && protocol.toLowerCase() == 'acp';
    final active = installing;
    final stageLabel = active == null
        ? null
        : _localizeStage(l10n, active.stage, fallback: l10n.pluginsInstalling);

    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          selected: selected,
          borderRadius: BorderRadius.zero,
          padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
          fallbackColor: selected
              ? themeColors['list.inactiveSelectionBackground']
              : hovered
              ? AppColors.hover
              : Colors.transparent,
          child: Row(
            children: [
              _PluginIconBox(
                builder: iconBuilder,
                hovered: hovered,
                size: 28,
                iconSize: 18,
                fallbackIconSize: 14,
                borderRadius: 7,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 5,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13,
                          ),
                        ),
                        if (protocol != null && protocol.isNotEmpty)
                          isAcp
                              ? _Badge(
                                  label: l10n.pluginsProtocolAcp,
                                  compact: true,
                                )
                              : IdeHover(
                                  message: protocol,
                                  child: _Badge(
                                    label: l10n.pluginsProtocolNative,
                                    compact: true,
                                  ),
                                ),
                        if (entry.cli case final cli?
                            when cliProbe?.available == true)
                          _CliStatusDot(cli: cli, probe: cliProbe!),
                      ],
                    ),
                    if (description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    if (active != null && active.progress != null) ...[
                      const SizedBox(height: 4),
                      _ProgressBar(value: active.progress!.clamp(0.0, 1.0)),
                    ],
                    if (error case final err?) ...[
                      const SizedBox(height: 2),
                      Text(
                        err,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: themeColors['errorForeground'],
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (active != null)
                IdeHover(
                  message: stageLabel!,
                  child: _PillButton(
                    label: stageLabel,
                    spinning: true,
                    outlined: true,
                    maxWidth: 80,
                    onTap: null,
                  ),
                )
              else
                _PillButton(
                  label: l10n.pluginsInstall,
                  outlined: true,
                  onTap: onInstall,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FallbackExtensionRow extends StatelessWidget {
  const _FallbackExtensionRow({
    required this.item,
    required this.selected,
    required this.onSelect,
  });

  final Customization item;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          selected: selected,
          borderRadius: BorderRadius.zero,
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          fallbackColor: selected
              ? themeColors['list.inactiveSelectionBackground']
              : hovered
              ? AppColors.hover
              : Colors.transparent,
          child: Row(
            children: [
              _PluginIconBox(
                hovered: hovered,
                size: 28,
                iconSize: 14,
                borderRadius: 7,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13,
                          ),
                        ),
                        if (item.enabled case final enabled?)
                          Text(
                            enabled
                                ? l10n.customizeEnabled
                                : l10n.customizeDisabled,
                            style: TextStyle(
                              color: enabled
                                  ? AppColors.added
                                  : AppColors.textFaint,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                    if (item.description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FallbackExtensionDetail extends StatelessWidget {
  const _FallbackExtensionDetail({
    required this.item,
    required this.split,
    required this.onBack,
  });

  final Customization item;
  final bool split;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _DetailScrollFrame(
      split: split,
      title: item.name,
      onBack: onBack,
      children: [
        _DetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.name,
                      style: SettingsText.title.copyWith(fontSize: 16),
                    ),
                  ),
                  if (item.enabled case final enabled?)
                    _Badge(
                      label: enabled
                          ? l10n.customizeEnabled
                          : l10n.customizeDisabled,
                      tone: enabled ? _BadgeTone.success : _BadgeTone.neutral,
                    ),
                ],
              ),
              if (item.description.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(item.description, style: SettingsText.description),
              ],
              if (item.path.isNotEmpty) ...[
                const SizedBox(height: 8),
                SelectableText(item.path, style: SettingsText.path),
              ],
              if (item.detail case final detail? when detail.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.code,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.partBorder),
                  ),
                  child: SelectableText(detail, style: SettingsText.path),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _InstalledPluginDetail extends StatefulWidget {
  const _InstalledPluginDetail({
    super.key,
    required this.manager,
    required this.record,
    required this.cliProbe,
    required this.split,
    required this.toggling,
    required this.externalError,
    required this.onBack,
    required this.onToggleEnabled,
    required this.onClearExternalError,
    required this.pickDirectory,
    required this.pickFile,
    required this.openUrl,
  });

  final KernelPluginManager manager;
  final InstalledPluginRecord record;
  final PluginCliProbe? cliProbe;
  final bool split;
  final bool toggling;
  final String? externalError;
  final VoidCallback onBack;
  final Future<void> Function(bool enabled) onToggleEnabled;
  final VoidCallback onClearExternalError;
  final Future<String?> Function() pickDirectory;
  final Future<String?> Function() pickFile;
  final Future<void> Function(String url) openUrl;

  @override
  State<_InstalledPluginDetail> createState() => _InstalledPluginDetailState();
}

class _InstalledPluginDetailState extends State<_InstalledPluginDetail> {
  int _configLoadGen = 0;

  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, bool> _boolDraft = {};
  final Map<String, String?> _enumDraft = {};
  final Set<String> _storedSecrets = {};
  final Set<String> _clearedSecrets = {};
  final Set<String> _revealedSecrets = {};

  bool _savingConfig = false;
  bool _configSaved = false;
  String? _configError;
  Timer? _savedTimer;

  String? _busyLabel;
  double? _busyProgress;
  String? _error;
  PluginHealthCheck? _health;

  int _statusRefreshGen = 0;
  String? _runningActionId;
  Completer<void>? _actionCancel;
  ({bool ok, bool isInfo, String message})? _actionBanner;

  bool get _busy => _busyLabel != null;

  bool get _supportsStatusPanel => widget.record.manifest.capabilities.contains(
    KernelCapability.statusPanel,
  );

  bool get _supportsQuota =>
      widget.record.manifest.capabilities.contains(KernelCapability.quota);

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
      _disposeControllers();
      _configError = null;
      _configSaved = false;
      _loadConfig();
    }
    if (idChanged) {
      _cancelRunningActionSilently();
      _actionBanner = null;
      _statusRefreshGen++;
      _scheduleStatusRefresh();
    } else if (!oldWidget.record.enabled && widget.record.enabled) {
      _scheduleStatusRefresh();
    }
  }

  @override
  void dispose() {
    _cancelRunningActionSilently();
    _savedTimer?.cancel();
    _disposeControllers();
    super.dispose();
  }

  void _cancelRunningActionSilently() {
    final cancel = _actionCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
    }
    _actionCancel = null;
    _runningActionId = null;
  }

  void _scheduleStatusRefresh({bool force = false}) {
    if (!widget.record.enabled && !force) return;
    final wantsStatus = _supportsStatusPanel;
    final wantsQuota = _supportsQuota;
    if (!wantsStatus && !wantsQuota) return;
    final gen = ++_statusRefreshGen;
    final pluginId = widget.record.id;
    final manager = widget.manager;
    // Defer out of initState/didUpdateWidget because refreshPluginStatus and
    // refreshPluginQuota notify listeners synchronously on start.
    scheduleMicrotask(() {
      if (!mounted ||
          gen != _statusRefreshGen ||
          widget.record.id != pluginId ||
          !identical(widget.manager, manager)) {
        return;
      }
      if (wantsStatus) {
        unawaited(
          manager.refreshPluginStatus(pluginId, refresh: force).catchError((
            Object error,
          ) {
            debugPrint('Plugin status refresh failed for $pluginId: $error');
            return null;
          }),
        );
      } else if (wantsQuota) {
        unawaited(
          manager.refreshPluginQuota(pluginId, force: force).catchError((
            Object error,
          ) {
            debugPrint('Plugin quota refresh failed for $pluginId: $error');
            return null;
          }),
        );
      }
    });
  }

  Future<void> _runPluginAction(PluginActionSpec action) async {
    if (_busy || _runningActionId != null || action.disabled) return;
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
    final pluginId = widget.record.id;
    final manager = widget.manager;
    final cancel = Completer<void>();
    setState(() {
      _runningActionId = action.id;
      _actionCancel = cancel;
      _actionBanner = null;
    });
    try {
      final result = await manager.runPluginAction(
        pluginId,
        action.id,
        cancel: cancel.future,
      );
      if (!mounted ||
          widget.record.id != pluginId ||
          !identical(widget.manager, manager)) {
        return;
      }
      if (cancel.isCompleted) {
        setState(() {
          _actionBanner = (
            ok: false,
            isInfo: true,
            message: context.l10n.pluginsActionCancelled,
          );
        });
        return;
      }
      final rawMsg = result.message?.resolve(_localeTag(context)).trim();
      final msg = (rawMsg != null && rawMsg.isNotEmpty)
          ? _sanitizeText(context.l10n, rawMsg)
          : (result.ok ? null : context.l10n.pluginsActionFailed);
      setState(() {
        _actionBanner = msg == null
            ? null
            : (ok: result.ok, isInfo: false, message: msg);
      });
    } on Object catch (error) {
      if (!mounted ||
          widget.record.id != pluginId ||
          !identical(widget.manager, manager)) {
        return;
      }
      setState(() {
        _actionBanner = cancel.isCompleted
            ? (
                ok: false,
                isInfo: true,
                message: context.l10n.pluginsActionCancelled,
              )
            : (
                ok: false,
                isInfo: false,
                message: _formatError(context.l10n, error),
              );
      });
    } finally {
      if (mounted && identical(_actionCancel, cancel)) {
        setState(() {
          _runningActionId = null;
          _actionCancel = null;
        });
      }
    }
  }

  void _cancelRunningAction() {
    final cancel = _actionCancel;
    if (cancel != null && !cancel.isCompleted) {
      cancel.complete();
      setState(() {});
    }
  }

  void _disposeControllers() {
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    _textControllers.clear();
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
    _disposeControllers();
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
            _textControllers[field.key] = TextEditingController();
          } else {
            _textControllers[field.key] = TextEditingController(
              text: value == null ? '' : '$value',
            );
          }
        case PluginConfigFieldType.number:
          _textControllers[field.key] = TextEditingController(
            text: value == null ? '' : '$value',
          );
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
    if (_savingConfig) return;
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final record = widget.record;
    final payload = <String, Object?>{};
    final writtenSecrets = <String>{};
    final clearedSecrets = <String>{};

    for (final field in record.manifest.configSchema) {
      switch (field.type) {
        case PluginConfigFieldType.string:
          final text = _textControllers[field.key]?.text ?? '';
          if (field.secret) {
            if (text.isNotEmpty) {
              payload[field.key] = text;
              writtenSecrets.add(field.key);
            } else if (_clearedSecrets.contains(field.key)) {
              payload[field.key] = null;
              clearedSecrets.add(field.key);
            }
          } else {
            final trimmed = text.trim();
            payload[field.key] = trimmed.isEmpty ? null : trimmed;
          }
        case PluginConfigFieldType.number:
          final trimmed = (_textControllers[field.key]?.text ?? '').trim();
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
      _configSaved = false;
    });
    try {
      await widget.manager.updateConfig(record.id, payload);
      if (!mounted) return;
      for (final key in writtenSecrets) {
        _textControllers[key]?.clear();
        _storedSecrets.add(key);
        _revealedSecrets.remove(key);
      }
      for (final key in clearedSecrets) {
        _storedSecrets.remove(key);
      }
      _clearedSecrets.clear();
      _savedTimer?.cancel();
      setState(() {
        _savingConfig = false;
        _configSaved = true;
      });
      _savedTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _configSaved = false);
      });
      unawaited(
        widget.manager.probeClis().catchError((Object error) {
          debugPrint('Plugin CLI probe failed: $error');
        }),
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _savingConfig = false;
          _configError = _formatError(context.l10n, error);
        });
      }
    }
  }

  Future<void> _checkStatus() async {
    if (_busy) return;
    final l10n = context.l10n;
    widget.onClearExternalError();
    setState(() {
      _error = null;
      _busyLabel = l10n.pluginsActionCheckingStatus;
      _busyProgress = null;
    });
    try {
      final result = await widget.manager.checkHealth(widget.record.id);
      if (mounted) {
        setState(() => _health = result);
        if (_supportsStatusPanel || _supportsQuota) {
          _scheduleStatusRefresh(force: true);
        }
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = _formatError(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _reload() async {
    if (_busy) return;
    final l10n = context.l10n;
    widget.onClearExternalError();
    setState(() {
      _error = null;
      _busyLabel = l10n.pluginsActionReloading;
      _busyProgress = null;
    });
    try {
      await widget.manager.reload(widget.record.id);
      if (mounted) {
        _loadConfig();
        setState(() {});
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = _formatError(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _update() async {
    if (_busy) return;
    final l10n = context.l10n;
    widget.onClearExternalError();
    setState(() {
      _error = null;
      _busyLabel = l10n.pluginsActionUpdating;
      _busyProgress = null;
    });
    try {
      await widget.manager.update(
        widget.record.id,
        onProgress: (stage, progress) {
          if (!mounted) return;
          setState(() {
            _busyLabel = _localizeStage(
              context.l10n,
              stage,
              fallback: context.l10n.pluginsActionUpdating,
            );
            _busyProgress = progress;
          });
        },
      );
      if (mounted) {
        _loadConfig();
        setState(() {});
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = _formatError(context.l10n, error));
    } finally {
      if (mounted) {
        setState(() {
          _busyLabel = null;
          _busyProgress = null;
        });
      }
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
    final l10n = context.l10n;
    final deleteData = await showIdeModal<bool>(
      context,
      builder: (context) => _UninstallPluginDialog(record: widget.record),
    );
    if (deleteData == null || !mounted) return;
    widget.onClearExternalError();
    setState(() {
      _error = null;
      _busyLabel = l10n.pluginsActionUninstalling;
      _busyProgress = null;
    });
    try {
      await widget.manager.uninstall(widget.record.id, deleteData: deleteData);
    } on Object catch (error) {
      if (mounted) setState(() => _error = _formatError(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _pickFieldPath(
    PluginConfigField field, {
    required bool isFile,
  }) async {
    final picked = await (isFile ? widget.pickFile() : widget.pickDirectory());
    if (picked == null || !mounted || _savingConfig) return;
    final controller = _textControllers[field.key];
    if (controller == null) return;
    controller
      ..text = picked
      ..selection = TextSelection.collapsed(offset: picked.length);
    setState(() => _configSaved = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final record = widget.record;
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
      packageDir: widget.manager.installDirOf(record.id),
    );
    final versionText = _formatVersion(record.version);
    final health = _health;
    final displayError = _error ?? widget.externalError;

    final installCommand =
        manifest.cli?.installCommand ?? health?.installCommand;
    final loginHint = manifest.cli?.loginHintFor(locale) ?? health?.loginHint;
    final homepage = manifest.cli?.homepage ?? manifest.homepage;
    final showCliSection =
        manifest.cli != null ||
        (installCommand != null && installCommand.isNotEmpty) ||
        (loginHint != null && loginHint.isNotEmpty);

    final statusPanel = widget.manager.statusOf(record.id);
    final loadingStatus = widget.manager.isLoadingStatus(record.id);
    final statusError = widget.manager.statusError(record.id);
    final showStatusSection =
        _supportsStatusPanel ||
        _supportsQuota ||
        (statusPanel != null && !statusPanel.isEmpty) ||
        loadingStatus ||
        (statusError != null && statusError.isNotEmpty) ||
        manifest.actions.isNotEmpty ||
        _runningActionId != null ||
        _actionBanner != null;

    return _DetailScrollFrame(
      split: widget.split,
      title: label,
      onBack: widget.onBack,
      children: [
        _DetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PluginIconBox(
                    builder: iconBuilder,
                    hovered: false,
                    size: 44,
                    iconSize: 28,
                    fallbackIconSize: 20,
                    borderRadius: 10,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              label,
                              style: SettingsText.title.copyWith(fontSize: 16),
                            ),
                            if (versionText != null)
                              Text(
                                versionText,
                                style: SettingsText.description.copyWith(
                                  color: SettingsColors.textTertiary,
                                ),
                              ),
                            if (parsedSource != null)
                              _Badge(
                                label: _sourceLabel(
                                  l10n,
                                  parsedSource,
                                  isLinked: record.isLinked,
                                ),
                              ),
                            if (health != null) _HealthBadge(health: health),
                          ],
                        ),
                        if (description.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(description, style: SettingsText.description),
                        ],
                        if (!showCliSection &&
                            homepage != null &&
                            _isHttpUrl(homepage)) ...[
                          const SizedBox(height: 6),
                          _HomepageLink(url: homepage, openUrl: widget.openUrl),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: IdeSwitch(
                      value: record.enabled,
                      enabled: !_busy && !widget.toggling,
                      semanticLabel: l10n.pluginsToggleSemantic(label),
                      onChanged: (value) =>
                          unawaited(widget.onToggleEnabled(value)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  IdeButton(
                    label: l10n.pluginsActionCheckStatus,
                    icon: Codicons.pulse,
                    secondary: true,
                    onPressed: _busy ? null : () => unawaited(_checkStatus()),
                  ),
                  IdeButton(
                    label: l10n.pluginsActionReload,
                    icon: Codicons.refresh,
                    secondary: true,
                    onPressed: _busy ? null : () => unawaited(_reload()),
                  ),
                  if (canUpdate)
                    IdeButton(
                      label: l10n.pluginsActionUpdate,
                      icon: Codicons.cloudDownload,
                      secondary: true,
                      onPressed: _busy ? null : () => unawaited(_update()),
                    ),
                  IdeButton(
                    label: l10n.pluginsActionLogs,
                    icon: Codicons.output,
                    secondary: true,
                    onPressed: () => unawaited(_viewLogs()),
                  ),
                  IdeButton(
                    label: l10n.pluginsActionUninstall,
                    icon: Codicons.trash,
                    secondary: true,
                    onPressed: _busy ? null : () => unawaited(_uninstall()),
                  ),
                ],
              ),
              if (_busyLabel case final label? when label.isNotEmpty) ...[
                const SizedBox(height: 12),
                _BusyStatusLine(label: label, progress: _busyProgress),
              ],
              if (displayError case final error?) ...[
                const SizedBox(height: 12),
                _Banner(message: error, tone: _BannerTone.error),
              ],
              if (health != null &&
                  ((health.message?.isNotEmpty ?? false) ||
                      (health.detail?.isNotEmpty ?? false) ||
                      (health.version?.isNotEmpty ?? false))) ...[
                const SizedBox(height: 12),
                _HealthDetailBanner(health: health),
              ],
            ],
          ),
        ),
        if (showStatusSection) ...[
          const SizedBox(height: 20),
          ListenableBuilder(
            listenable: widget.manager.quotaChanges,
            builder: (context, _) => _PluginStatusSection(
              pluginId: record.id,
              locale: locale,
              panel: widget.manager.statusOf(record.id),
              quota: widget.manager.quotaOf(record.id),
              supportsStatusPanel: _supportsStatusPanel,
              supportsQuota: _supportsQuota,
              loadingStatus: widget.manager.isLoadingStatus(record.id),
              loadingQuota: widget.manager.isLoadingQuota(record.id),
              statusError: widget.manager.statusError(record.id),
              quotaError: widget.manager.quotaError(record.id),
              manifestActions: manifest.actions,
              runningActionId: _runningActionId,
              cancellingAction: _actionCancel?.isCompleted == true,
              actionProgress: _runningActionId == null
                  ? null
                  : widget.manager.actionProgressOf(
                      record.id,
                      _runningActionId!,
                    ),
              actionBanner: _actionBanner,
              disableActions: _busy || !record.enabled,
              onRefresh: _supportsStatusPanel || _supportsQuota
                  ? () => _scheduleStatusRefresh(force: true)
                  : null,
              onRunAction: (action) => unawaited(_runPluginAction(action)),
              onCancelAction: _cancelRunningAction,
              onDismissBanner: () => setState(() => _actionBanner = null),
            ),
          ),
        ],
        if (showCliSection) ...[
          const SizedBox(height: 20),
          _CliSetupSection(
            cli: manifest.cli,
            probe: widget.cliProbe,
            health: health,
            installCommand: installCommand,
            loginHint: loginHint,
            homepage: homepage,
            openUrl: widget.openUrl,
          ),
        ],
        if (manifest.configSchema.isNotEmpty) ...[
          const SizedBox(height: 20),
          _buildConfigSection(context, manifest.configSchema, locale),
        ],
        if (manifest.skillsDir != null || manifest.mcpServers.isNotEmpty) ...[
          const SizedBox(height: 20),
          _IncludedResourcesSection(
            skillsDir: manifest.skillsDir,
            mcpServerNames: manifest.mcpServers.keys.toList(),
          ),
        ],
        if (manifest.capabilities.isNotEmpty) ...[
          const SizedBox(height: 20),
          _CapabilitiesSection(capabilities: manifest.capabilities),
        ],
      ],
    );
  }

  Widget _buildConfigSection(
    BuildContext context,
    List<PluginConfigField> schema,
    String locale,
  ) {
    final l10n = context.l10n;
    final distinctGroups = <String>{
      for (final field in schema)
        if (field.groupFor(locale)?.trim() case final g? when g.isNotEmpty) g,
    };
    final grouped = distinctGroups.length >= 2;
    final fieldWidgets = <Widget>[];
    if (grouped) {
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
        if (index > 0) {
          fieldWidgets.add(const SizedBox(height: 4));
          fieldWidgets.add(Divider(height: 1, color: AppColors.partBorder));
          fieldWidgets.add(const SizedBox(height: 12));
        }
        fieldWidgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              entry.key,
              style: SettingsText.heading.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
        for (final field in entry.value) {
          fieldWidgets.add(_buildConfigField(context, field, locale));
          fieldWidgets.add(const SizedBox(height: 12));
        }
        index++;
      }
    } else {
      for (final field in schema) {
        fieldWidgets.add(_buildConfigField(context, field, locale));
        fieldWidgets.add(const SizedBox(height: 12));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.pluginsConfigHeading,
          style: TextStyle(
            color: AppColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        _DetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...fieldWidgets,
              if (_configError case final error?) ...[
                _Banner(message: error, tone: _BannerTone.error),
                const SizedBox(height: 10),
              ],
              Row(
                children: [
                  IdeButton(
                    label: l10n.commonSave,
                    spinning: _savingConfig,
                    onPressed: _savingConfig
                        ? null
                        : () => unawaited(_saveConfig()),
                  ),
                  if (_configSaved) ...[
                    const SizedBox(width: 8),
                    Icon(Codicons.check, size: 13, color: AppColors.added),
                    const SizedBox(width: 4),
                    Text(
                      l10n.pluginsConfigSaved,
                      style: SettingsText.description.copyWith(
                        color: AppColors.added,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildConfigField(
    BuildContext context,
    PluginConfigField field,
    String locale,
  ) {
    final l10n = context.l10n;
    final fieldTitle = field.titleFor(locale);
    final fieldDescription = field.descriptionFor(locale);
    final fieldPlaceholder = field.placeholderFor(locale);
    final title = field.required ? '$fieldTitle *' : fieldTitle;

    switch (field.type) {
      case PluginConfigFieldType.boolean:
        final value = _boolDraft[field.key] ?? (field.defaultValue == true);
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: SettingsText.label),
                  if (fieldDescription case final description?)
                    Text(description, style: SettingsText.description),
                ],
              ),
            ),
            const SizedBox(width: 12),
            IdeSwitch(
              value: value,
              semanticLabel: fieldTitle,
              onChanged: (next) => setState(() {
                _boolDraft[field.key] = next;
                _configSaved = false;
              }),
            ),
          ],
        );
      case PluginConfigFieldType.enumeration:
        final selected = _enumDraft[field.key];
        final shown = selected != null
            ? field.enumLabelFor(selected, locale)
            : l10n.pluginsConfigSelectPlaceholder;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: SettingsText.label),
            if (fieldDescription case final description?) ...[
              const SizedBox(height: 1),
              Text(description, style: SettingsText.description),
            ],
            const SizedBox(height: 4),
            SettingsDropdown(
              current: shown,
              semanticLabel: '$fieldTitle: $shown',
              entries: () => [
                for (final option in field.enumValues)
                  IdeMenuAction(
                    field.enumLabelFor(option, locale),
                    checked: option == selected,
                    onSelected: () => setState(() {
                      _enumDraft[field.key] = option;
                      _configSaved = false;
                    }),
                  ),
              ],
            ),
          ],
        );
      case PluginConfigFieldType.string:
        final controller = _textControllers.putIfAbsent(
          field.key,
          TextEditingController.new,
        );
        final isSecret = field.secret;
        final stored = _storedSecrets.contains(field.key);
        final cleared = _clearedSecrets.contains(field.key);
        final revealed = _revealedSecrets.contains(field.key);
        final placeholder = isSecret && stored && !cleared
            ? l10n.pluginsSecretSavedPlaceholder
            : isSecret && cleared
            ? l10n.pluginsSecretClearedHint
            : fieldPlaceholder ??
                  (field.defaultValue == null ? null : '${field.defaultValue}');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: SettingsText.label),
            if (fieldDescription case final description?) ...[
              const SizedBox(height: 1),
              Text(description, style: SettingsText.description),
            ],
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: IdeInputBox(
                    controller: controller,
                    placeholder: placeholder,
                    semanticsLabel: fieldTitle,
                    obscureText: isSecret && !revealed,
                    onChanged: (value) => setState(() {
                      _configSaved = false;
                      if (value.isNotEmpty) {
                        _clearedSecrets.remove(field.key);
                      }
                    }),
                    toggles: [
                      if (isSecret)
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
                if (isSecret && stored && !cleared && controller.text.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: IdeButton(
                      label: l10n.pluginsSecretClear,
                      secondary: true,
                      onPressed: () => setState(() {
                        _clearedSecrets.add(field.key);
                        _configSaved = false;
                      }),
                    ),
                  ),
                if (!isSecret &&
                    (field.pathKind == 'directory' || field.pathKind == 'file'))
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: IdeActionButton(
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
                  ),
              ],
            ),
          ],
        );
      case PluginConfigFieldType.number:
        final controller = _textControllers.putIfAbsent(
          field.key,
          TextEditingController.new,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: SettingsText.label),
            if (fieldDescription case final description?) ...[
              const SizedBox(height: 1),
              Text(description, style: SettingsText.description),
            ],
            const SizedBox(height: 4),
            SizedBox(
              width: 180,
              child: IdeInputBox(
                controller: controller,
                placeholder:
                    fieldPlaceholder ??
                    (field.defaultValue == null
                        ? null
                        : '${field.defaultValue}'),
                semanticsLabel: fieldTitle,
                onChanged: (_) => setState(() {
                  _configSaved = false;
                  _configError = null;
                }),
              ),
            ),
          ],
        );
    }
  }
}

class _CatalogPluginDetail extends StatelessWidget {
  const _CatalogPluginDetail({
    super.key,
    required this.entry,
    required this.iconBuilder,
    required this.cliProbe,
    required this.split,
    required this.installing,
    required this.error,
    required this.onBack,
    required this.onInstall,
    required this.openUrl,
  });

  final CatalogEntry entry;
  final Widget Function(double size, Color color)? iconBuilder;
  final PluginCliProbe? cliProbe;
  final bool split;
  final ({String? stage, double? progress})? installing;
  final String? error;
  final VoidCallback onBack;
  final VoidCallback onInstall;
  final Future<void> Function(String url) openUrl;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = _localeTag(context);
    final label = entry.labelFor(locale);
    final description = entry.descriptionFor(locale);
    final protocol = entry.protocol?.trim();
    final isAcp = protocol != null && protocol.toLowerCase() == 'acp';
    final cli = entry.cli;
    final loginHint = cli?.loginHintFor(locale);
    final showCliSection =
        cli != null &&
        ((cli.installCommand?.isNotEmpty ?? false) ||
            (loginHint?.isNotEmpty ?? false) ||
            (cli.homepage != null && _isHttpUrl(cli.homepage!)));
    final active = installing;

    return _DetailScrollFrame(
      split: split,
      title: label,
      onBack: onBack,
      children: [
        _DetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PluginIconBox(
                    builder: iconBuilder,
                    hovered: false,
                    size: 44,
                    iconSize: 28,
                    fallbackIconSize: 20,
                    borderRadius: 10,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              label,
                              style: SettingsText.title.copyWith(fontSize: 16),
                            ),
                            if (protocol != null && protocol.isNotEmpty)
                              isAcp
                                  ? _Badge(label: l10n.pluginsProtocolAcp)
                                  : IdeHover(
                                      message: protocol,
                                      child: _Badge(
                                        label: l10n.pluginsProtocolNative,
                                      ),
                                    ),
                            if (cli != null && cliProbe != null)
                              _CliBadge(cli: cli, probe: cliProbe!),
                          ],
                        ),
                        if (description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(description, style: SettingsText.description),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: IdeButton(
                  label: active != null
                      ? l10n.pluginsInstalling
                      : l10n.pluginsInstall,
                  icon: active != null ? null : Codicons.cloudDownload,
                  spinning: active != null,
                  onPressed: active != null ? null : onInstall,
                ),
              ),
              if (active != null) ...[
                const SizedBox(height: 12),
                _BusyStatusLine(
                  label: _localizeStage(
                    l10n,
                    active.stage,
                    fallback: l10n.pluginsInstalling,
                  ),
                  progress: active.progress,
                ),
              ],
              if (error case final err?) ...[
                const SizedBox(height: 12),
                _Banner(message: err, tone: _BannerTone.error),
              ],
            ],
          ),
        ),
        if (showCliSection) ...[
          const SizedBox(height: 20),
          _CliSetupSection(
            cli: cli,
            probe: cliProbe,
            installCommand: cli.installCommand,
            loginHint: loginHint,
            homepage: cli.homepage,
            openUrl: openUrl,
          ),
        ],
        if (entry.capabilities.isNotEmpty) ...[
          const SizedBox(height: 20),
          _CapabilitiesSection(capabilities: entry.capabilities),
        ],
      ],
    );
  }
}

class _DetailScrollFrame extends StatelessWidget {
  const _DetailScrollFrame({
    required this.split,
    required this.title,
    required this.onBack,
    required this.children,
  });

  final bool split;
  final String title;
  final VoidCallback onBack;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget buildBody(double side) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!split)
          Padding(
            padding: EdgeInsets.fromLTRB(math.max(12, side - 4), 10, side, 6),
            child: SizedBox(
              height: 30,
              child: Row(
                children: [
                  SidebarIconButton(
                    icon: Codicons.arrowLeft,
                    tooltip: l10n.customizeBack,
                    onTap: onBack,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: ScrollEdgeFade(
            fadeLength: 28,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(side, split ? 20 : 8, side, 40),
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    if (split) return buildBody(24);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => buildBody(side),
    );
  }
}

class _DetailCard extends StatelessWidget {
  const _DetailCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: themeColors['editorWidget.background'],
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.partBorder),
    ),
    child: child,
  );
}

class _CliSetupSection extends StatefulWidget {
  const _CliSetupSection({
    this.cli,
    this.probe,
    this.health,
    this.installCommand,
    this.loginHint,
    this.homepage,
    required this.openUrl,
  });

  final PluginCliSpec? cli;
  final PluginCliProbe? probe;
  final PluginHealthCheck? health;
  final String? installCommand;
  final String? loginHint;
  final String? homepage;
  final Future<void> Function(String url) openUrl;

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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final probe = widget.probe;
    final cli = widget.cli;
    final health = widget.health;
    final installCommand = widget.installCommand?.trim();
    final loginHint = widget.loginHint?.trim();
    final homepage = widget.homepage?.trim();
    final hasHomepage = homepage != null && _isHttpUrl(homepage);
    final versionText = _formatVersion(health?.version);
    final hasExecutable = probe != null && probe.available;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              l10n.pluginsCliSectionHeading,
              style: TextStyle(
                color: AppColors.text,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (cli != null && probe != null)
              _CliBadge(cli: cli, probe: probe)
            else if (health?.isReady == true)
              _Badge(
                label: l10n.pluginsCliReady,
                icon: Codicons.check,
                tone: _BadgeTone.success,
              ),
            if (versionText != null)
              Text(
                versionText,
                style: SettingsText.description.copyWith(
                  color: SettingsColors.textTertiary,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _DetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hasExecutable && probe.executable != null) ...[
                SelectableText(
                  l10n.pluginsCliExecutable(probe.executable!),
                  style: SettingsText.path,
                ),
                if ((installCommand?.isNotEmpty ?? false) ||
                    (loginHint?.isNotEmpty ?? false) ||
                    hasHomepage)
                  const SizedBox(height: 10),
              ],
              if (installCommand != null && installCommand.isNotEmpty) ...[
                Text(
                  l10n.pluginsCliInstallLabel,
                  style: SettingsText.headingDescription,
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: AppColors.code,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.partBorder),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          installCommand,
                          style: SettingsText.path,
                        ),
                      ),
                      const SizedBox(width: 6),
                      IdeActionButton(
                        icon: _copied ? Codicons.check : Codicons.copy,
                        tooltip: _copied ? l10n.pluginsCopied : l10n.commonCopy,
                        onPressed: () => unawaited(_copy(installCommand)),
                      ),
                    ],
                  ),
                ),
                if ((loginHint?.isNotEmpty ?? false) || hasHomepage)
                  const SizedBox(height: 10),
              ],
              if (loginHint != null && loginHint.isNotEmpty) ...[
                Text(
                  l10n.pluginsCliLoginHintLabel,
                  style: SettingsText.headingDescription,
                ),
                const SizedBox(height: 2),
                SelectableText(loginHint, style: SettingsText.description),
                if (hasHomepage) const SizedBox(height: 10),
              ],
              if (hasHomepage)
                _HomepageLink(url: homepage, openUrl: widget.openUrl),
              if (!hasExecutable &&
                  (installCommand?.isEmpty ?? true) &&
                  (loginHint?.isEmpty ?? true) &&
                  !hasHomepage &&
                  cli != null)
                Text(cli.binary, style: SettingsText.path),
            ],
          ),
        ),
      ],
    );
  }
}

class _HomepageLink extends StatelessWidget {
  const _HomepageLink({required this.url, required this.openUrl});

  final String url;
  final Future<void> Function(String url) openUrl;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final linkColor = themeColors['textLink.foreground'];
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
                l10n.pluginsCliOpenHomepage,
                style: TextStyle(
                  color: hovered
                      ? themeColors['textLink.activeForeground']
                      : linkColor,
                  fontSize: 12,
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

class _CapabilitiesSection extends StatelessWidget {
  const _CapabilitiesSection({required this.capabilities});

  final Set<KernelCapability> capabilities;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final sorted = capabilities.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.pluginsCapabilitiesHeading,
          style: TextStyle(
            color: AppColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final cap in sorted)
              _Badge(label: _capabilityLabel(l10n, cap)),
          ],
        ),
      ],
    );
  }
}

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
        width: 520,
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
                Wrap(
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
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.code,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.partBorder),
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
      maxWidth: 440,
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

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.label,
    required this.onTap,
    this.icon,
    this.spinning = false,
    this.outlined = false,
    this.maxWidth,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool spinning;
  final bool outlined;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    Widget text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: enabled ? AppColors.text : AppColors.textMuted,
        fontSize: 12,
      ),
    );
    if (maxWidth case final width?) {
      text = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: text,
      );
    }
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: outlined ? OpticalControlTier.glass : OpticalControlTier.chip,
            hovered: enabled && hovered,
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            borderRadius: BorderRadius.circular(12),
            fallbackDecoration: BoxDecoration(
              color: enabled && hovered ? AppColors.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: enabled ? AppColors.borderStrong : AppColors.partBorder,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (spinning) ...[
                  IdeSpinning(
                    Icon(
                      Codicons.loading,
                      size: 11,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 4),
                ] else if (icon case final icon?) ...[
                  Icon(
                    icon,
                    size: 13,
                    color: enabled ? AppColors.text : AppColors.textMuted,
                  ),
                  const SizedBox(width: 3),
                ],
                Flexible(child: text),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PluginIconBox extends StatelessWidget {
  const _PluginIconBox({
    this.builder,
    required this.hovered,
    required this.size,
    required this.iconSize,
    this.fallbackIconSize,
    this.borderRadius = 7,
  });

  final Widget Function(double size, Color color)? builder;
  final bool hovered;
  final double size;
  final double iconSize;
  final double? fallbackIconSize;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final dark = themeColors.dark;
    final color = style != null && hovered
        ? AppColors.textPrimary
        : AppColors.textMuted;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: style != null ? null : AppColors.bubbleFill,
        gradient: style != null
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: hovered
                    ? [style.glassButtonHoverTop, style.glassButtonHoverBottom]
                    : [style.glassButtonTop, style.glassButtonBottom],
              )
            : null,
        border: Border.all(
          color: style != null
              ? (dark
                    ? (hovered
                          ? const Color(0x1EFFFFFF)
                          : const Color(0x10FFFFFF))
                    : (hovered
                          ? const Color(0x1C000000)
                          : const Color(0x10000000)))
              : AppColors.partBorder,
          width: 0.5,
        ),
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: builder != null
          ? builder!(iconSize, SettingsColors.textPrimary)
          : Icon(
              Codicons.package,
              size: fallbackIconSize ?? iconSize,
              color: color,
            ),
    );
  }
}

enum _BadgeTone { neutral, success, warning, error, accent }

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    this.icon,
    this.tone = _BadgeTone.neutral,
    this.compact = false,
  });

  final String label;
  final IconData? icon;
  final _BadgeTone tone;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Color foreground;
    final Color background;
    final Color border;
    switch (tone) {
      case _BadgeTone.neutral:
        foreground = SettingsColors.textSecondary;
        background = SettingsColors.hover;
        border = AppColors.partBorder;
      case _BadgeTone.success:
        foreground = AppColors.added;
        background = AppColors.added.withValues(alpha: 0.12);
        border = AppColors.added.withValues(alpha: 0.35);
      case _BadgeTone.warning:
        foreground = AppColors.caution;
        background = AppColors.caution.withValues(alpha: 0.12);
        border = AppColors.caution.withValues(alpha: 0.35);
      case _BadgeTone.error:
        foreground = themeColors['errorForeground'];
        background = foreground.withValues(alpha: 0.12);
        border = foreground.withValues(alpha: 0.35);
      case _BadgeTone.accent:
        foreground = AppColors.accent;
        background = AppColors.accent.withValues(alpha: 0.12);
        border = AppColors.accent.withValues(alpha: 0.35);
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 6,
        vertical: compact ? 1 : 1.5,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon case final icon?) ...[
            Icon(icon, size: compact ? 10 : 11, color: foreground),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: compact ? 10.5 : 11,
              height: 1.25,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _CliStatusDot extends StatelessWidget {
  const _CliStatusDot({required this.cli, required this.probe});

  final PluginCliSpec cli;
  final PluginCliProbe probe;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final available = probe.available;
    final color = available ? AppColors.added : AppColors.caution;
    final label = available ? l10n.pluginsCliReady : l10n.pluginsCliNotFound;
    final tooltip = available
        ? (probe.executable ?? cli.binary)
        : (cli.installCommand ?? cli.binary);
    return IdeHover(
      message: tooltip,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: color, fontSize: 11)),
        ],
      ),
    );
  }
}

class _CliBadge extends StatelessWidget {
  const _CliBadge({required this.cli, required this.probe});

  final PluginCliSpec cli;
  final PluginCliProbe probe;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (probe.available) {
      return IdeHover(
        message: probe.executable ?? cli.binary,
        child: _Badge(
          label: l10n.pluginsCliReady,
          icon: Codicons.check,
          tone: _BadgeTone.success,
        ),
      );
    }
    return IdeHover(
      message: cli.installCommand ?? cli.binary,
      child: _Badge(
        label: l10n.pluginsCliNotFound,
        icon: Codicons.warning,
        tone: _BadgeTone.warning,
      ),
    );
  }
}

class _HealthBadge extends StatelessWidget {
  const _HealthBadge({required this.health});

  final PluginHealthCheck health;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (label, icon, tone) = switch (health.status) {
      KernelHealthStatus.ready => (
        l10n.pluginsHealthReady,
        Codicons.pass,
        _BadgeTone.success,
      ),
      KernelHealthStatus.starting => (
        l10n.pluginsHealthStarting,
        Codicons.sync,
        _BadgeTone.neutral,
      ),
      KernelHealthStatus.idle => (
        l10n.pluginsHealthIdle,
        Codicons.info,
        _BadgeTone.neutral,
      ),
      KernelHealthStatus.failed => (
        l10n.pluginsHealthFailed,
        Codicons.error,
        _BadgeTone.error,
      ),
    };
    return _Badge(label: label, icon: icon, tone: tone);
  }
}

class _HealthDetailBanner extends StatelessWidget {
  const _HealthDetailBanner({required this.health});

  final PluginHealthCheck health;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tone = switch (health.status) {
      KernelHealthStatus.ready => _BannerTone.success,
      KernelHealthStatus.failed => _BannerTone.error,
      KernelHealthStatus.starting ||
      KernelHealthStatus.idle => _BannerTone.info,
    };
    final parts = [
      if (health.message case final msg? when msg.isNotEmpty)
        _sanitizeText(l10n, msg),
      ?_formatVersion(health.version),
      if (health.detail case final detail? when detail.isNotEmpty)
        _sanitizeText(l10n, detail),
    ];
    return _Banner(message: parts.join('\n'), tone: tone);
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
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
                if (title case final heading? when heading.isNotEmpty) ...[
                  Text(
                    heading,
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
      minHeight: 2,
      color: themeColors['progressBar.background'],
      backgroundColor: SettingsColors.stroke,
    ),
  );
}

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

class _PluginStatusSection extends StatelessWidget {
  const _PluginStatusSection({
    required this.pluginId,
    required this.locale,
    required this.panel,
    required this.quota,
    required this.supportsStatusPanel,
    required this.supportsQuota,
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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final now = DateTime.now();
    final cards = panel?.cards ?? const <PluginStatusCard>[];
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.pluginsStatusHeading,
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (loading) ...[
              IdeSpinning(
                Icon(
                  Codicons.loading,
                  size: 13,
                  color: SettingsColors.textSecondary,
                ),
              ),
              const SizedBox(width: 4),
            ],
            if (onRefresh case final refresh?)
              IdeActionButton(
                icon: Codicons.refresh,
                tooltip: l10n.commonRefresh,
                iconSize: 14,
                onPressed: loading || disableActions || runningActionId != null
                    ? null
                    : refresh,
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (runningActionId != null) ...[
          _DetailCard(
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
          const SizedBox(height: 10),
        ],
        if (actionBanner case final banner?) ...[
          _Banner(
            message: banner.message,
            tone: banner.isInfo
                ? _BannerTone.info
                : (banner.ok ? _BannerTone.success : _BannerTone.error),
            onDismiss: onDismissBanner,
          ),
          const SizedBox(height: 10),
        ],
        if (effectiveError != null) ...[
          _Banner(message: effectiveError, tone: _BannerTone.error),
          const SizedBox(height: 10),
        ],
        if (showSetupBanner) ...[
          _Banner(
            message: _sanitizeText(l10n, setupMessage),
            tone: _setupStageBannerTone(panel?.setupStage),
          ),
          const SizedBox(height: 10),
        ],
        for (final (i, card) in cards.indexed) ...[
          if (i > 0) const SizedBox(height: 10),
          _PluginStatusCardView(
            key: ValueKey('status-card:$pluginId:${card.id}:$i'),
            card: card,
            locale: locale,
            now: now,
            runningActionId: runningActionId,
            disableActions: disableActions || runningActionId != null,
            onRunAction: onRunAction,
          ),
        ],
        if (showStandaloneQuota) ...[
          if (cards.isNotEmpty) const SizedBox(height: 10),
          _DetailCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, group) in quota!.groups.indexed) ...[
                  if (i > 0) const SizedBox(height: 8),
                  _PluginQuotaGroupView(group: group, locale: locale, now: now),
                ],
                if (quota!.updatedAtDateTime case final updated?) ...[
                  const SizedBox(height: 6),
                  Text(
                    l10n.modelsQuotaLastUpdated(
                      resetTime(updated.toLocal(), l10n, now: now),
                    ),
                    style: SettingsText.description.copyWith(
                      fontSize: 11.5,
                      color: SettingsColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (extraActions.isNotEmpty) ...[
          if (cards.isNotEmpty || showStandaloneQuota)
            const SizedBox(height: 10),
          _DetailCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.pluginsActionsHeading, style: SettingsText.label),
                const SizedBox(height: 8),
                Wrap(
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
              ],
            ),
          ),
        ],
        if (!hasBody && loading)
          _DetailCard(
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
          )
        else if (!hasBody && supportsStatusPanel)
          _DetailCard(
            child: Text(
              l10n.pluginsStatusEmpty,
              style: SettingsText.description,
            ),
          ),
      ],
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
  });

  final PluginStatusCard card;
  final String locale;
  final DateTime now;
  final String? runningActionId;
  final bool disableActions;
  final ValueChanged<PluginActionSpec> onRunAction;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final title = _sanitizeText(l10n, card.title.resolve(locale).trim());
    final subtitle = card.subtitle?.resolve(locale).trim();
    final progress = card.progress;
    final banner = card.banner;

    return _DetailCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (title.isNotEmpty)
                Text(
                  title,
                  style: SettingsText.label.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (card.badge case final badge?)
                _Badge(
                  label: badge.label.resolve(locale),
                  tone: _badgeToneOf(badge.tone),
                  compact: true,
                ),
            ],
          ),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              _sanitizeText(l10n, subtitle),
              style: SettingsText.description,
            ),
          ],
          if (banner != null) ...[
            const SizedBox(height: 10),
            _Banner(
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
          ],
          if (progress != null) ...[
            const SizedBox(height: 10),
            if (progress.label?.resolve(locale).trim() case final label?
                when label.isNotEmpty)
              _BusyStatusLine(
                label: _sanitizeText(l10n, label),
                progress: progress.value,
              )
            else
              _ProgressBar(value: progress.value?.clamp(0.0, 1.0)),
          ],
          if (card.quotaGroups.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final (i, group) in card.quotaGroups.indexed) ...[
              if (i > 0) const SizedBox(height: 8),
              _PluginQuotaGroupView(group: group, locale: locale, now: now),
            ],
          ],
          if (card.rows.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final (i, row) in card.rows.indexed) ...[
              if (i > 0) const SizedBox(height: 6),
              _PluginStatusRowView(
                row: row,
                locale: locale,
                runningActionId: runningActionId,
                disableActions: disableActions,
                onRunAction: onRunAction,
              ),
            ],
          ],
          if (card.actions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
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
          ],
        ],
      ),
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
    final valueWidget = SelectableText(
      value,
      style: row.monospace
          ? SettingsText.path
          : SettingsText.description.copyWith(
              color: SettingsColors.textPrimary,
            ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 340;
        final labelWidget = Text(
          label,
          style: SettingsText.description.copyWith(
            color: SettingsColors.textSecondary,
          ),
        );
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
            if (row.copyValue case final copyText?
                when copyText.isNotEmpty) ...[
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
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelWidget,
              const SizedBox(height: 2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: valueWidget),
                  trailing,
                ],
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 96, maxWidth: 150),
              child: labelWidget,
            ),
            const SizedBox(width: 12),
            Expanded(child: valueWidget),
            trailing,
          ],
        );
      },
    );
  }
}

class _PluginQuotaGroupView extends StatelessWidget {
  const _PluginQuotaGroupView({
    required this.group,
    required this.locale,
    required this.now,
  });

  final PluginQuotaGroup group;
  final String locale;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final headingText = group.name.resolve(locale);
    Widget heading = Text(
      headingText,
      style: SettingsText.description.copyWith(
        color: SettingsColors.textPrimary,
        fontWeight: FontWeight.w500,
      ),
    );
    final detail = group.description?.resolve(locale).trim();
    if (detail != null && detail.isNotEmpty) {
      heading = IdeHover(message: detail, child: heading);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading,
        const SizedBox(height: 2),
        for (final bucket in group.buckets)
          _PluginQuotaBucketLine(bucket: bucket, locale: locale, now: now),
      ],
    );
  }
}

class _PluginQuotaBucketLine extends StatelessWidget {
  const _PluginQuotaBucketLine({
    required this.bucket,
    required this.locale,
    required this.now,
  });

  final PluginQuotaBucket bucket;
  final String locale;
  final DateTime now;

  String _windowLabel(AppLocalizations l10n) {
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
    final bar = Container(
      width: 108,
      height: 4,
      alignment: AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        color: AppColors.textFaint.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(2),
      ),
      child: FractionallySizedBox(
        widthFactor: used / 100,
        child: Container(
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
    Widget line = Padding(
      padding: const EdgeInsets.only(top: 3),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 300) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _windowLabel(l10n),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description,
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    bar,
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsText.description,
                      ),
                    ),
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  _windowLabel(l10n),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description,
                ),
              ),
              bar,
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description,
                ),
              ),
            ],
          );
        },
      ),
    );
    final desc = bucket.description?.resolve(locale).trim();
    if (desc != null && desc.isNotEmpty) {
      line = IdeHover(message: desc, child: line);
    }
    return line;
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
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: danger.withValues(
                  alpha: !disabled && hovered ? 0.16 : 0.08,
                ),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: danger.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (spinning) ...[
                    IdeSpinning(Icon(Codicons.sync, size: 15, color: danger)),
                    const SizedBox(width: 4),
                  ] else if (icon != null) ...[
                    Icon(icon, size: 15, color: danger),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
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

class _IncludedResourcesSection extends StatelessWidget {
  const _IncludedResourcesSection({
    required this.skillsDir,
    required this.mcpServerNames,
  });

  final String? skillsDir;
  final List<String> mcpServerNames;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.pluginsBundledHeading,
          style: TextStyle(
            color: AppColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (skillsDir case final dir? when dir.isNotEmpty)
              IdeHover(
                message: dir,
                child: _Badge(
                  label: l10n.pluginsBundledSkills,
                  icon: Codicons.zap,
                ),
              ),
            if (mcpServerNames.isNotEmpty)
              IdeHover(
                message: mcpServerNames.join(', '),
                child: _Badge(
                  label: l10n.pluginsBundledMcpServers(mcpServerNames.length),
                  icon: Codicons.server,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
