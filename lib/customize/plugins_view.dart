import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart'
    show Colors, Divider, Icons, SelectableText;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../base/smooth_scroll.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_modern_ui.dart' show IdeModernUI;
import '../ide/ide_switch.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../remote/remote_location.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsColors, SettingsText;
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/editor_launcher.dart';
import '../workspace/islands.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_page_header.dart';
import 'agent_plugins_pane.dart';
import 'customization_store.dart';
import 'customizations.dart';

/// Optional callback invoked when the user toggles a Claude Code extension's
/// enabled state.
typedef ExtensionToggleCallback = Future<void> Function(
  Customization item,
  bool enabled,
);

/// Full-page plugins manager shown inside the workbench in place of the
/// conversations (matching `CustomizeView` and `StashView`).
///
/// On local hosts (`host == null`), embeds [AgentPluginsPane] alongside
/// Claude Code extensions read from [store] and offers header actions to
/// search, build a plugin in chat, or install one from GitHub, npm, or a local
/// folder. On remote SSH hosts (`host != null`), hides local install/create
/// controls and displays the remote host's Claude Code extensions instead.
class PluginsView extends StatefulWidget {
  const PluginsView({
    super.key,
    required this.store,
    required this.onClose,
    this.manager,
    this.projects = const [],
    this.project,
    this.pluginId,
    this.host,
    this.showTitleBar = true,
    this.leading,
    this.titleBarInset = 12,
    this.island,
    this.onOpenFile,
    this.onCreateWithChat,
    this.onToggleExtension,
    this.pickFile,
    this.pickDirectory,
    this.openUrl,
  });

  /// Customizations store for reading Claude Code extensions on this machine or
  /// on [host].
  final CustomizationStore store;

  /// Optional plugin manager override for tests; defaults to
  /// [KernelPluginManager.current].
  final KernelPluginManager? manager;

  /// Projects belonging to the displayed host.
  final List<Project> projects;

  /// Active project whose `.claude` settings are inspected alongside user
  /// extensions; null for user scope alone.
  final Project? project;

  /// Optional plugin id to pre-select on local hosts.
  final String? pluginId;

  /// Remote host label when inspecting an SSH host; null for this computer.
  final String? host;

  /// Closes the plugins page and returns to the conversations.
  final VoidCallback onClose;

  /// Whether to render the standalone window title bar (false when hosted under
  /// the workbench's shared top bar).
  final bool showTitleBar;

  /// Optional leading widget placed right of [titleBarInset] in the standalone
  /// title bar (e.g. the sidebar toggle).
  final Widget? leading;

  /// Left inset in the standalone title bar to clear native traffic lights.
  final double titleBarInset;

  /// When provided, renders the page body on an [Island] of this color.
  final Color? island;

  /// Opens a local editable file in the IDE; none when null.
  final ValueChanged<String>? onOpenFile;

  /// Opens a new local chat pre-filled to build a custom plugin; hidden when
  /// null or when [host] is non-null.
  final VoidCallback? onCreateWithChat;

  /// Optional toggle handler for Claude Code extensions. When omitted,
  /// extensions render their read-only enabled/disabled status.
  final ExtensionToggleCallback? onToggleExtension;

  /// Single-file picker override for tests, forwarded to [AgentPluginsPane].
  final Future<String?> Function()? pickFile;

  /// Directory picker override for tests, forwarded to [AgentPluginsPane].
  final Future<String?> Function()? pickDirectory;

  /// External URL launcher override for tests, forwarded to [AgentPluginsPane].
  final Future<void> Function(String url)? openUrl;

  /// Opens a folder in the OS file manager; replaceable under test.
  @visibleForTesting
  static Future<bool> Function(Editor editor, String path) launch =
      openInEditor;

  @override
  State<PluginsView> createState() => PluginsViewState();
}

String _extIdentity(Customization item) =>
    '${item.kind.name}\u0000${item.scope.name}\u0000${item.path}\u0000${item.name}';

class PluginsViewState extends State<PluginsView> {
  static const _headerCompactBreakpoint = 820.0;
  static const _narrowBreakpoint = 720.0;
  static const _defaultList = 360.0;
  static const _minList = 280.0;
  static const _maxList = 520.0;
  static const _minDetail = 380.0;
  static const _sashWidth = 5.0;

  final TextEditingController _query = TextEditingController();
  late final SearchQueryDebouncer _search;
  final GlobalKey<AgentPluginsPaneState> _paneKey = GlobalKey();
  final SmoothScrollController _remoteScroll = SmoothScrollController();

  late String? _selectedPluginId = widget.pluginId;
  int _selectionNonce = 0;
  List<Customization> _extensions = const [];
  Object? _error;
  int _generation = 0;
  String? _remoteSelectedId;
  double? _listWidth;
  ({double x, double width})? _dragStart;
  final Set<String> _togglingExtensions = {};

  bool get _isRemote => widget.host != null;

  KernelPluginManager? get _effectiveManager =>
      kIsWeb ? null : (widget.manager ?? KernelPluginManager.current);

  String? get _projectPath => switch (widget.project) {
    final project? => RemoteLocation.pathOf(project.path),
    null => null,
  };

  @override
  void initState() {
    super.initState();
    _search = SearchQueryDebouncer(
      _query,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    KernelPluginManager.currentChanges.addListener(_onManagerChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(PluginsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final storeChanged = !identical(oldWidget.store, widget.store);
    final hostChanged = oldWidget.host != widget.host;
    final projectChanged = oldWidget.project?.path != widget.project?.path;
    if (storeChanged || hostChanged || projectChanged) {
      if (storeChanged || hostChanged) {
        _extensions = const [];
        _error = null;
        _remoteSelectedId = null;
      }
      unawaited(_load());
    }
    if (widget.pluginId != oldWidget.pluginId &&
        widget.pluginId != null &&
        widget.pluginId!.isNotEmpty) {
      _selectedPluginId = widget.pluginId;
      _selectionNonce++;
    }
  }

  @override
  void dispose() {
    KernelPluginManager.currentChanges.removeListener(_onManagerChanged);
    _search.dispose();
    _query.dispose();
    _remoteScroll.dispose();
    super.dispose();
  }

  void _onManagerChanged() {
    if (widget.manager == null && mounted) setState(() {});
  }

  /// Focuses [pluginId] on local hosts (or clears the pending deep-link target
  /// when null).
  void selectPlugin(String? pluginId) {
    if (!mounted) return;
    setState(() {
      _selectedPluginId = (pluginId == null || pluginId.isEmpty)
          ? null
          : pluginId;
      if (_selectedPluginId != null) _selectionNonce++;
    });
  }

  /// Reloads Claude Code extensions and re-probes local plugin CLIs.
  Future<void> refresh() async {
    if (!_isRemote) {
      final manager = _effectiveManager;
      if (manager != null) {
        unawaited(
          manager.probeClis().catchError((Object error) {
            debugPrint('Plugin CLI probe failed: $error');
          }),
        );
      }
    }
    await _load();
  }

  Future<void> _load() async {
    if (!widget.store.supported) {
      if (mounted) {
        setState(() {
          _extensions = const [];
          _error = null;
        });
      }
      return;
    }
    final generation = ++_generation;
    try {
      final items = await widget.store.list(
        CustomizationKind.plugins,
        project: _projectPath,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _extensions = items;
        _error = null;
        if (_remoteSelectedId case final selected?) {
          final exists = items.any((item) => _extIdentity(item) == selected);
          if (!exists) _remoteSelectedId = null;
        }
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _extensions = const [];
        _error = error;
      });
    }
  }

  Future<void> _toggleExtension(Customization item, bool enabled) async {
    final handler = widget.onToggleExtension;
    if (handler == null) return;
    final id = _extIdentity(item);
    if (_togglingExtensions.contains(id)) return;
    setState(() => _togglingExtensions.add(id));
    try {
      await handler(item, enabled);
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _togglingExtensions.remove(id));
    }
  }

  List<SidebarMenuItem> _extensionMenu(
    Customization item, {
    bool opened = false,
    VoidCallback? onOpen,
  }) {
    final l10n = context.l10n;
    final local = widget.store.isLocal && !_isRemote;
    return [
      if (!opened && onOpen != null)
        SidebarMenuItem(
          l10n.customizeEdit,
          icon: Icons.visibility_outlined,
          onSelected: onOpen,
        ),
      if (widget.onOpenFile case final open? when item.editable && local)
        SidebarMenuItem(
          l10n.workspaceOpenIn(Editor.fastIde.localizedPlatformLabel(l10n)),
          icon: Editor.fastIde.icon,
          onSelected: () => open(item.path),
        ),
      if (local && item.path.isNotEmpty)
        SidebarMenuItem(
          l10n.revealInFileManager,
          icon: Editor.folder.icon,
          onSelected: () => unawaited(
            PluginsView.launch(Editor.folder, p.dirname(item.path)),
          ),
        ),
      if (item.path.isNotEmpty)
        SidebarMenuItem(
          l10n.workspaceCopyPath,
          icon: Icons.content_copy_rounded,
          onSelected: () =>
              unawaited(Clipboard.setData(ClipboardData(text: item.path))),
        ),
    ];
  }

  void _openInstallModal() {
    final state = _paneKey.currentState;
    if (state != null) unawaited(state.openInstallModal());
  }

  double _maxListFor(double room) =>
      math.min(_maxList, math.max(_minList, room - _minDetail - _sashWidth));

  double _widthOfList(double room) =>
      (_listWidth ?? _defaultList).clamp(_minList, _maxListFor(room));

  void _endDrag() {
    if (!mounted || _dragStart == null) return;
    setState(() => _dragStart = null);
  }

  Widget _onIsland(Widget child) => switch (widget.island) {
    final color? => Island(color: color, child: child),
    null => child,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitleBar) _buildTitleBar(l10n),
        Expanded(
          child: _onIsland(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(l10n),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Text(
                      l10n.customizeLoadFailed('$error'),
                      style: TextStyle(
                        color: themeColors['errorForeground'],
                        fontSize: 12,
                      ),
                    ),
                  ),
                Expanded(
                  child: _isRemote ? _buildRemoteBody(l10n) : _buildLocalBody(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTitleBar(AppLocalizations l10n) {
    return TitleBarDoubleClick(
      child: SizedBox(
        height: AppMetrics.titleBarHeight,
        child: Row(
          children: [
            SizedBox(width: widget.titleBarInset),
            if (widget.leading case final leading?) ...[
              leading,
              const SizedBox(width: 10),
            ],
            Text(
              l10n.sidebarPlugins,
              style: TextStyle(
                color: AppColors.textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (widget.host case final host?) ...[
              const SizedBox(width: 10),
              Icon(Codicons.remote, size: 13, color: AppColors.textFaint),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12.5),
                ),
              ),
            ] else
              const Spacer(),
            SidebarIconButton(
              icon: Codicons.close,
              tooltip: l10n.pluginsClose,
              onTap: widget.onClose,
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations l10n) {
    final canManageLocal = !_isRemote && _effectiveManager != null;
    final createWithChat = canManageLocal ? widget.onCreateWithChat : null;

    Widget buildTitle() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Codicons.extensions, size: 17, color: AppColors.textPrimary),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            l10n.sidebarPlugins,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.2,
            ),
          ),
        ),
        if (widget.host case final host?) ...[
          const SizedBox(width: 10),
          Flexible(child: _RemoteHostBadge(host: host)),
        ],
      ],
    );

    final actions = <Widget>[
      if (createWithChat != null)
        _HeaderChip(
          label: l10n.pluginsCreateWithChat,
          icon: Codicons.sparkle,
          outlined: true,
          onTap: createWithChat,
        ),
      if (canManageLocal)
        _HeaderChip(
          label: l10n.pluginsInstallButton,
          icon: Codicons.add,
          primary: true,
          onTap: _openInstallModal,
        ),
    ];

    final searchField = WorkspaceSearchField(
      controller: _query,
      placeholder: l10n.pluginsSearchPlaceholder,
      onSubmit: _search.flush,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _headerCompactBreakpoint;
        final side = compact ? 16.0 : 20.0;
        return Container(
          padding: EdgeInsets.fromLTRB(side, 12, side, 12),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.partBorder)),
          ),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        buildTitle(),
                        if (actions.isNotEmpty)
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: actions,
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    searchField,
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: buildTitle(),
                      ),
                    ),
                    const SizedBox(width: 16),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: searchField,
                    ),
                    for (final chip in actions) ...[
                      const SizedBox(width: 8),
                      chip,
                    ],
                  ],
                ),
        );
      },
    );
  }

  Widget _buildLocalBody() => AgentPluginsPane(
    key: _paneKey,
    manager: widget.manager,
    query: _search.text,
    extensions: _extensions,
    showExtensionsEmptyHint: false,
    showInstallChip: false,
    selectedPluginId: _selectedPluginId,
    selectionToken: _selectionNonce,
    onCreateWithChat: widget.onCreateWithChat,
    listWidth: _listWidth,
    onListWidthChanged: (width) => setState(() => _listWidth = width),
    extensionRowBuilder:
        (context, item, {required selected, required onSelect}) =>
            _ExtensionRow(
              item: item,
              selected: selected,
              toggling: _togglingExtensions.contains(_extIdentity(item)),
              onSelect: onSelect,
              onToggle: widget.onToggleExtension != null && item.enabled != null
                  ? (enabled) => unawaited(_toggleExtension(item, enabled))
                  : null,
              menu: () => _extensionMenu(item, onOpen: onSelect),
            ),
    extensionDetailBuilder:
        (context, item, {required split, required onBack}) => _ExtensionDetail(
          key: ValueKey(_extIdentity(item)),
          item: item,
          store: widget.store,
          split: split,
          toggling: _togglingExtensions.contains(_extIdentity(item)),
          onBack: onBack,
          onToggle: widget.onToggleExtension != null && item.enabled != null
              ? (enabled) => unawaited(_toggleExtension(item, enabled))
              : null,
          menu: () => _extensionMenu(item, opened: true),
        ),
    pickFile: widget.pickFile,
    pickDirectory: widget.pickDirectory,
    openUrl: widget.openUrl,
  );

  Widget _buildRemoteBody(AppLocalizations l10n) {
    final query = _search.text.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final filtered = [
      for (final item in _extensions)
        if (!searching ||
            item.name.toLowerCase().contains(query) ||
            item.description.toLowerCase().contains(query))
          item,
    ];
    final selectedItem = _remoteSelectedId == null
        ? null
        : _extensions
              .where((item) => _extIdentity(item) == _remoteSelectedId)
              .firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.bubbleFill,
            border: Border(bottom: BorderSide(color: AppColors.partBorder)),
          ),
          child: Row(
            children: [
              Icon(Codicons.info, size: 13.5, color: AppColors.textMuted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.pluginsRemoteOnlyNote,
                  style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final room = constraints.maxWidth;
              final wide = room >= _narrowBreakpoint;
              final effective =
                  selectedItem ?? (wide ? filtered.firstOrNull : null);
              Widget buildList(double side) => ScrollEdgeFade(
                fadeLength: 28,
                child: ListView(
                  controller: _remoteScroll,
                  padding: EdgeInsets.fromLTRB(side, 16, side, 32),
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            l10n.pluginsSectionExtensions,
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
                          '${filtered.length}',
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          searching
                              ? l10n.pluginsNoMatches
                              : l10n.customizeEmptyPlugins,
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12.5,
                          ),
                        ),
                      )
                    else
                      Container(
                        decoration: BoxDecoration(
                          color: themeColors['editorWidget.background'],
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppColors.partBorder),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (i, item) in filtered.indexed) ...[
                              if (i > 0)
                                Divider(height: 1, color: AppColors.partBorder),
                              _ExtensionRow(
                                item: item,
                                selected:
                                    effective != null &&
                                    _extIdentity(effective) ==
                                        _extIdentity(item),
                                toggling: _togglingExtensions.contains(
                                  _extIdentity(item),
                                ),
                                onSelect: () => setState(
                                  () => _remoteSelectedId = _extIdentity(item),
                                ),
                                onToggle:
                                    widget.onToggleExtension != null &&
                                        item.enabled != null
                                    ? (enabled) => unawaited(
                                        _toggleExtension(item, enabled),
                                      )
                                    : null,
                                menu: () => _extensionMenu(
                                  item,
                                  onOpen: () => setState(
                                    () =>
                                        _remoteSelectedId = _extIdentity(item),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              );

              Widget buildDetail(Customization item, {required bool split}) =>
                  _ExtensionDetail(
                    key: ValueKey(_extIdentity(item)),
                    item: item,
                    store: widget.store,
                    split: split,
                    toggling: _togglingExtensions.contains(_extIdentity(item)),
                    onBack: () => setState(() => _remoteSelectedId = null),
                    onToggle:
                        widget.onToggleExtension != null && item.enabled != null
                        ? (enabled) =>
                              unawaited(_toggleExtension(item, enabled))
                        : null,
                    menu: () => _extensionMenu(item, opened: true),
                  );

              if (!wide) {
                if (effective != null) {
                  return buildDetail(effective, split: false);
                }
                return WorkspaceWidthBuilder(
                  builder: (context, side, _) => buildList(side),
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
                      SizedBox(width: width, child: buildList(16)),
                      _buildSash(room, dragging: dragging),
                      Expanded(
                        child: effective != null
                            ? buildDetail(effective, split: true)
                            : Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Codicons.remote,
                                        size: 26,
                                        color: AppColors.textFaint,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        searching
                                            ? l10n.pluginsNoMatches
                                            : l10n.customizeEmptyPlugins,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: AppColors.textFaint,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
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
          ),
        ),
      ],
    );
  }

  Widget _buildSash(double room, {required bool dragging}) => MouseRegion(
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
        setState(
          () =>
              _listWidth = (start.width + (details.globalPosition.dx - start.x))
                  .clamp(_minList, _maxListFor(room)),
        );
      },
      onHorizontalDragEnd: (_) => _endDrag(),
      onHorizontalDragCancel: _endDrag,
      onDoubleTap: () => setState(() => _listWidth = null),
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
}

class _RemoteHostBadge extends StatelessWidget {
  const _RemoteHostBadge({required this.host});

  final String host;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: AppColors.bubbleFill,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: AppColors.partBorder),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Codicons.remote, size: 12, color: AppColors.textMuted),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            host,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
}

class _HeaderChip extends StatelessWidget {
  const _HeaderChip({
    required this.label,
    required this.icon,
    required this.onTap,
    this.outlined = false,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool outlined;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accent;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final foreground = primary
              ? accent
              : (ThemeSurfaceStyle.current != null && hovered
                    ? AppColors.textPrimary
                    : AppColors.text);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: OpticalControlSurface(
              tier: primary
                  ? OpticalControlTier.chip
                  : (outlined
                        ? OpticalControlTier.glass
                        : OpticalControlTier.chip),
              hovered: hovered,
              selected: primary,
              semanticTint: primary ? accent : null,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              borderRadius: BorderRadius.circular(16),
              fallbackDecoration: BoxDecoration(
                color: primary
                    ? accent.withValues(alpha: hovered ? 0.2 : 0.12)
                    : (hovered ? AppColors.hover : Colors.transparent),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: primary
                      ? accent.withValues(alpha: hovered ? 0.55 : 0.38)
                      : AppColors.borderStrong,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13.5, color: foreground),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: foreground,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ExtensionRow extends StatelessWidget {
  const _ExtensionRow({
    required this.item,
    required this.selected,
    required this.toggling,
    required this.onSelect,
    required this.menu,
    this.onToggle,
  });

  final Customization item;
  final bool selected;
  final bool toggling;
  final VoidCallback onSelect;
  final List<SidebarMenuItem> Function() menu;
  final ValueChanged<bool>? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final dimmed = item.enabled == false;
    final items = menu();
    final content = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => OpticalControlSurface(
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
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.bubbleFill,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: AppColors.partBorder, width: 0.5),
              ),
              child: Icon(
                Codicons.package,
                size: 14,
                color: AppColors.textMuted,
              ),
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
                          color: dimmed
                              ? AppColors.textMuted
                              : AppColors.textPrimary,
                          fontSize: 13,
                        ),
                      ),
                      if (item.enabled case final enabled?
                          when onToggle == null)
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
                        color: dimmed
                            ? AppColors.textFaint
                            : AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onToggle case final toggle?) ...[
              const SizedBox(width: 8),
              IdeSwitch(
                value: item.enabled == true,
                enabled: !toggling,
                semanticLabel: l10n.pluginsToggleSemantic(item.name),
                onChanged: toggle,
              ),
            ],
          ],
        ),
      ),
    );

    if (items.isEmpty) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect,
        child: content,
      );
    }
    return SidebarMenu(
      items: menu,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menuState) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect,
        onSecondaryTapUp: (details) => menuState.open(details.globalPosition),
        child: content,
      ),
    );
  }
}

class _ExtensionDetail extends StatefulWidget {
  const _ExtensionDetail({
    super.key,
    required this.item,
    required this.store,
    required this.split,
    required this.toggling,
    required this.onBack,
    required this.menu,
    this.onToggle,
  });

  final Customization item;
  final CustomizationStore store;
  final bool split;
  final bool toggling;
  final VoidCallback onBack;
  final List<SidebarMenuItem> Function() menu;
  final ValueChanged<bool>? onToggle;

  @override
  State<_ExtensionDetail> createState() => _ExtensionDetailState();
}

class _ExtensionDetailState extends State<_ExtensionDetail> {
  String? _loadedBody;
  Object? _loadError;

  @override
  void initState() {
    super.initState();
    _maybeRead();
  }

  void _maybeRead() {
    if (widget.item.detail != null || widget.item.path.isEmpty) return;
    unawaited(
      widget.store
          .read(widget.item.path)
          .then((text) {
            if (mounted) setState(() => _loadedBody = text);
          })
          .catchError((Object error) {
            if (mounted) setState(() => _loadError = error);
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final item = widget.item;
    final body = item.detail ?? _loadedBody;
    final menuItems = widget.menu();

    Widget buildContent(double side) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.split)
          Padding(
            padding: EdgeInsets.fromLTRB(math.max(12, side - 4), 10, side, 6),
            child: SizedBox(
              height: 30,
              child: Row(
                children: [
                  SidebarIconButton(
                    icon: Codicons.arrowLeft,
                    tooltip: l10n.customizeBack,
                    onTap: widget.onBack,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.name,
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
              padding: EdgeInsets.fromLTRB(
                side,
                widget.split ? 20 : 8,
                side,
                40,
              ),
              child: Align(
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: themeColors['editorWidget.background'],
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.partBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppColors.bubbleFill,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: AppColors.partBorder,
                                  width: 0.5,
                                ),
                              ),
                              child: Icon(
                                Codicons.package,
                                size: 20,
                                color: AppColors.textMuted,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        item.name,
                                        style: SettingsText.title.copyWith(
                                          fontSize: 16,
                                        ),
                                      ),
                                      if (item.enabled case final enabled?
                                          when widget.onToggle == null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color:
                                                (enabled
                                                        ? AppColors.added
                                                        : SettingsColors.hover)
                                                    .withValues(
                                                      alpha: enabled
                                                          ? 0.12
                                                          : 1.0,
                                                    ),
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            border: Border.all(
                                              color: enabled
                                                  ? AppColors.added.withValues(
                                                      alpha: 0.35,
                                                    )
                                                  : AppColors.partBorder,
                                            ),
                                          ),
                                          child: Text(
                                            enabled
                                                ? l10n.customizeEnabled
                                                : l10n.customizeDisabled,
                                            style: TextStyle(
                                              color: enabled
                                                  ? AppColors.added
                                                  : SettingsColors
                                                        .textSecondary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (item.description.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      item.description,
                                      style: SettingsText.description,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (widget.onToggle case final toggle?) ...[
                              const SizedBox(width: 12),
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: IdeSwitch(
                                  value: item.enabled == true,
                                  enabled: !widget.toggling,
                                  semanticLabel: l10n.pluginsToggleSemantic(
                                    item.name,
                                  ),
                                  onChanged: toggle,
                                ),
                              ),
                            ],
                            if (menuItems.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              SidebarMenu(
                                items: widget.menu,
                                placement: (
                                  side: FloatingSide.bottom,
                                  align: FloatingAlign.end,
                                ),
                                builder: (context, menuState) =>
                                    IdeActionButton(
                                      icon: Icons.more_horiz_rounded,
                                      tooltip: l10n.sidebarMoreActions,
                                      onPressed: menuState.open,
                                    ),
                              ),
                            ],
                          ],
                        ),
                        if (item.path.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          SelectableText(item.path, style: SettingsText.path),
                        ],
                        if (_loadError case final error?) ...[
                          const SizedBox(height: 10),
                          Text(
                            l10n.customizeLoadFailed('$error'),
                            style: TextStyle(
                              color: themeColors['errorForeground'],
                              fontSize: 12,
                            ),
                          ),
                        ],
                        if (body != null && body.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppColors.code,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.partBorder),
                            ),
                            child: SelectableText(
                              body,
                              style: SettingsText.path,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    if (widget.split) return buildContent(24);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => buildContent(side),
    );
  }
}
