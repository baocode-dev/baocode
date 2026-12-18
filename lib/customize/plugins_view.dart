import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart'
    show
        Colors,
        Icons,
        InputBorder,
        InputDecoration,
        OutlineInputBorder,
        SelectableText,
        TextField;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../base/smooth_scroll.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/ide_hover.dart' show IdeActionButton;
import '../ide/ide_switch.dart';
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../l10n/l10n.dart';
import '../remote/remote_location.dart';
import '../settings/pages/settings_widgets.dart'
    show
        SettingsCard,
        SettingsColors,
        SettingsRow,
        SettingsSegmented,
        SettingsText;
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
import '../workspace/workspace_page_header.dart' show SearchQueryDebouncer;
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
/// Claude Code extensions read from [store] using a centered responsive browse
/// grid that drills into a single-column detail view. On remote SSH hosts
/// (`host != null`), hides local install/create controls and displays the
/// remote host's Claude Code extensions instead.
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
  /// extensions render without a toggle control.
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
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final SearchQueryDebouncer _search;
  final GlobalKey<AgentPluginsPaneState> _paneKey = GlobalKey();
  final SmoothScrollController _remoteScroll = SmoothScrollController();

  late String? _selectedPluginId = widget.pluginId;
  late bool _showLocalPlugins =
      widget.pluginId != null && widget.pluginId!.isNotEmpty;
  int _selectionNonce = 0;
  PluginFilterTab _filter = PluginFilterTab.all;
  List<Customization> _extensions = const [];
  Object? _error;
  int _generation = 0;
  String? _remoteSelectedId;
  bool _remoteScrolled = false;
  final Set<String> _togglingExtensions = {};

  bool get _isRemote => widget.host != null;
  bool get _showingLocalPlugins => !_isRemote || _showLocalPlugins;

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
    _remoteScroll.addListener(_onRemoteScroll);
    HardwareKeyboard.instance.addHandler(_handleKey);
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
        if (hostChanged &&
            (widget.pluginId == null || widget.pluginId!.isEmpty)) {
          _showLocalPlugins = false;
        }
      }
      unawaited(_load());
    }
    if (widget.pluginId != oldWidget.pluginId &&
        widget.pluginId != null &&
        widget.pluginId!.isNotEmpty) {
      _selectedPluginId = widget.pluginId;
      _showLocalPlugins = true;
      _selectionNonce++;
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    KernelPluginManager.currentChanges.removeListener(_onManagerChanged);
    _remoteScroll
      ..removeListener(_onRemoteScroll)
      ..dispose();
    _search.dispose();
    _searchFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onRemoteScroll() {
    final next = _remoteScroll.hasClients && _remoteScroll.offset > 8;
    if (next != _remoteScrolled && mounted) {
      setState(() => _remoteScrolled = next);
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.slash) {
      return false;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed ||
        hw.isMetaPressed ||
        hw.isAltPressed ||
        hw.isShiftPressed) {
      return false;
    }
    if (FloatingRegistry.isPopoverOpen) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    final detailOpen = _showingLocalPlugins
        ? (_paneKey.currentState?.isDetailOpen ?? false)
        : _remoteSelectedId != null;
    if (detailOpen) return false;
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    _searchFocus.requestFocus();
    return true;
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
      if (_selectedPluginId != null) {
        _showLocalPlugins = true;
        _selectionNonce++;
      }
    });
  }

  /// Reloads Claude Code extensions and re-probes local plugin CLIs.
  Future<void> refresh() async {
    if (_showingLocalPlugins) {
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

  void _clearSearch() {
    _query.clear();
    _search.flush();
    setState(() {});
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
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                    child: Text(
                      l10n.customizeLoadFailed('$error'),
                      style: TextStyle(
                        color: themeColors['errorForeground'],
                        fontSize: 12,
                      ),
                    ),
                  ),
                Expanded(
                  child: _showingLocalPlugins
                      ? (_isRemote
                            ? _buildRemoteLocalPluginsBody(l10n)
                            : _buildLocalBody())
                      : _buildRemoteBody(l10n),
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
            if (widget.host case final host?) ...[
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

  Widget _buildBrowseHeader(
    BuildContext context, {
    required bool scrolled,
    required bool showFiltersAndActions,
  }) {
    final l10n = context.l10n;
    final canManageLocal = showFiltersAndActions && _effectiveManager != null;
    final createWithChat = canManageLocal ? widget.onCreateWithChat : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < 860;
        final narrow = width < 520;
        final baseSide = pluginBrowseSideInset(width);
        final side = math.max(
          baseSide,
          (width - pluginBrowseMaxWidth) / 2 + baseSide,
        );

        final title = Text(
          l10n.sidebarPlugins,
          style: SettingsText.title.copyWith(
            fontSize: 20,
            letterSpacing: -0.4,
            height: 1.2,
          ),
        );

        final Widget? middle = canManageLocal
            ? SettingsSegmented<PluginFilterTab>(
                value: _filter,
                options: [
                  (value: PluginFilterTab.all, label: l10n.pluginsFilterAll),
                  (
                    value: PluginFilterTab.enabled,
                    label: l10n.pluginsFilterEnabled,
                  ),
                  (
                    value: PluginFilterTab.available,
                    label: l10n.pluginsFilterAvailable,
                  ),
                ],
                onChanged: (next) => setState(() => _filter = next),
              )
            : switch (widget.host) {
                final host? => _RemoteHostBadge(host: host),
                null => null,
              };

        final search = CompactSearchField(
          controller: _query,
          focusNode: _searchFocus,
          placeholder: l10n.pluginsSearchPlaceholder,
          expand: compact,
          onSubmit: _search.flush,
          onClear: _clearSearch,
        );

        final leftGroup = Wrap(
          spacing: 14,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [title, ?middle],
        );

        final rightGroup = Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.end,
          children: [
            search,
            if (createWithChat != null)
              PluginPillButton(
                label: l10n.pluginsCreateWithChat,
                icon: Codicons.sparkle,
                iconOnly: narrow,
                tooltip: narrow ? l10n.pluginsCreateWithChat : null,
                onTap: createWithChat,
              ),
            if (canManageLocal)
              PluginPillButton(
                label: l10n.pluginsInstallButton,
                icon: Codicons.add,
                primary: true,
                onTap: _openInstallModal,
              ),
          ],
        );

        final Widget inner;
        if (compact) {
          inner = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [title, ?middle],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: search),
                  if (createWithChat != null) ...[
                    const SizedBox(width: 8),
                    PluginPillButton(
                      label: l10n.pluginsCreateWithChat,
                      icon: Codicons.sparkle,
                      iconOnly: narrow,
                      tooltip: narrow ? l10n.pluginsCreateWithChat : null,
                      onTap: createWithChat,
                    ),
                  ],
                  if (canManageLocal) ...[
                    const SizedBox(width: 8),
                    PluginPillButton(
                      label: l10n.pluginsInstallButton,
                      icon: Codicons.add,
                      primary: true,
                      onTap: _openInstallModal,
                    ),
                  ],
                ],
              ),
            ],
          );
        } else {
          inner = Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 10,
            children: [leftGroup, rightGroup],
          );
        }

        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: EdgeInsets.fromLTRB(
            side,
            compact ? 16 : 20,
            side,
            compact ? 12 : 14,
          ),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: scrolled ? SettingsColors.divider : Colors.transparent,
              ),
            ),
          ),
          child: inner,
        );
      },
    );
  }

  Widget _buildLocalBody() => AgentPluginsPane(
    key: _paneKey,
    manager: widget.manager,
    query: _search.text,
    filter: _filter,
    onClearSearch: _clearSearch,
    extensions: _extensions,
    showExtensionsEmptyHint: false,
    selectedPluginId: _selectedPluginId,
    selectionToken: _selectionNonce,
    onCreateWithChat: widget.onCreateWithChat,
    browseHeaderBuilder: (context, {required scrolled}) => _buildBrowseHeader(
      context,
      scrolled: scrolled,
      showFiltersAndActions: true,
    ),
    extensionRowBuilder:
        (context, item, {required selected, required onSelect}) =>
            _ExtensionCard(
              item: item,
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

  Widget _buildRemoteLocalPluginsBody(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _buildRemoteNoteBanner(
        l10n,
        actionLabel: l10n.pluginsSectionExtensions,
        actionIcon: Codicons.remote,
        onAction: () => setState(() => _showLocalPlugins = false),
      ),
      Expanded(child: _buildLocalBody()),
    ],
  );

  Widget _buildRemoteNoteBanner(
    AppLocalizations l10n, {
    String? actionLabel,
    IconData? actionIcon,
    VoidCallback? onAction,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
    decoration: BoxDecoration(
      color: SettingsColors.card,
      border: Border(bottom: BorderSide(color: SettingsColors.divider)),
    ),
    child: Row(
      children: [
        Icon(Codicons.info, size: 13.5, color: SettingsColors.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            l10n.pluginsRemoteOnlyNote,
            style: SettingsText.description,
          ),
        ),
        if (actionLabel != null && onAction != null) ...[
          const SizedBox(width: 12),
          PluginPillButton(
            label: actionLabel,
            icon: actionIcon ?? Codicons.package,
            onTap: onAction,
          ),
        ],
      ],
    ),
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

    if (selectedItem != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildRemoteNoteBanner(
            l10n,
            actionLabel: _effectiveManager != null
                ? l10n.modelPickerManagePlugins
                : null,
            actionIcon: Codicons.package,
            onAction: _effectiveManager != null
                ? () => setState(() => _showLocalPlugins = true)
                : null,
          ),
          Expanded(
            child: _ExtensionDetail(
              key: ValueKey(_extIdentity(selectedItem)),
              item: selectedItem,
              store: widget.store,
              toggling: _togglingExtensions.contains(
                _extIdentity(selectedItem),
              ),
              onBack: () => setState(() => _remoteSelectedId = null),
              onToggle:
                  widget.onToggleExtension != null &&
                      selectedItem.enabled != null
                  ? (enabled) =>
                        unawaited(_toggleExtension(selectedItem, enabled))
                  : null,
              menu: () => _extensionMenu(selectedItem, opened: true),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildRemoteNoteBanner(
          l10n,
          actionLabel: _effectiveManager != null
              ? l10n.modelPickerManagePlugins
              : null,
          actionIcon: Codicons.package,
          onAction: _effectiveManager != null
              ? () => setState(() => _showLocalPlugins = true)
              : null,
        ),
        _buildBrowseHeader(
          context,
          scrolled: _remoteScrolled,
          showFiltersAndActions: false,
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final baseSide = pluginBrowseSideInset(width);
              final side = math.max(
                baseSide,
                (width - pluginBrowseMaxWidth) / 2 + baseSide,
              );
              return ScrollEdgeFade(
                fadeLength: 24,
                repaint: _remoteScroll,
                child: CustomScrollView(
                  controller: _remoteScroll,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(side + 4, 8, side, 10),
                      sliver: SliverToBoxAdapter(
                        child: PluginSectionHeading(
                          title: l10n.pluginsSectionExtensions,
                          count: filtered.length,
                        ),
                      ),
                    ),
                    if (filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              searching
                                  ? l10n.pluginsNoMatches
                                  : l10n.customizeEmptyPlugins,
                              textAlign: TextAlign.center,
                              style: SettingsText.label.copyWith(
                                color: SettingsColors.textTertiary,
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: side),
                        sliver: SliverGrid(
                          gridDelegate: pluginGridDelegate(),
                          delegate: SliverChildListDelegate([
                            for (final item in filtered)
                              _ExtensionCard(
                                item: item,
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
                          ]),
                        ),
                      ),
                    const SliverToBoxAdapter(child: SizedBox(height: 64)),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Compact pill search input with `/` shortcut badge, clear button, and
/// optional inline trailing control (reused across Plugins, Skills and Stash).
class CompactSearchField extends StatefulWidget {
  const CompactSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.placeholder,
    required this.expand,
    required this.onSubmit,
    required this.onClear,
    this.inlineTrailing,
    this.width = 228,
    this.focusedWidth = 264,
    this.filledWidth = 264,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String placeholder;
  final bool expand;
  final VoidCallback onSubmit;
  final VoidCallback onClear;
  final Widget? inlineTrailing;
  final double width;
  final double focusedWidth;
  final double filledWidth;

  @override
  State<CompactSearchField> createState() => _CompactSearchFieldState();
}

class _CompactSearchFieldState extends State<CompactSearchField> {
  @override
  Widget build(BuildContext context) {
    final optical = ThemeSurfaceStyle.current;
    final radius = BorderRadius.circular(16);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, widget.focusNode]),
      builder: (context, _) {
        final focused = widget.focusNode.hasFocus;
        final hasValue = widget.controller.text.isNotEmpty;
        final field = TextField(
          controller: widget.controller,
          focusNode: widget.focusNode,
          onSubmitted: (_) => widget.onSubmit(),
          style: TextStyle(color: SettingsColors.textPrimary, fontSize: 12.5),
          cursorColor: AppColors.text,
          cursorHeight: 14,
          decoration: InputDecoration(
            isDense: true,
            hintText: widget.placeholder,
            hintStyle: TextStyle(
              color: SettingsColors.textTertiary,
              fontSize: 12.5,
            ),
            prefixIcon: Icon(
              Codicons.search,
              size: 14,
              color: SettingsColors.textTertiary,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 32),
            suffixIcon: hasValue
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.inlineTrailing case final extra?) ...[
                        extra,
                        const SizedBox(width: 2),
                      ],
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onClear,
                          child: SizedBox(
                            width: 26,
                            height: 28,
                            child: Icon(
                              Codicons.close,
                              size: 13,
                              color: SettingsColors.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : (!focused
                      ? IgnorePointer(
                          child: Center(
                            widthFactor: 1,
                            child: Container(
                              margin: const EdgeInsets.only(right: 9),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: SettingsColors.stroke,
                                ),
                              ),
                              child: Text(
                                '/',
                                style: AppFonts.uiCodeStyle(10.5).copyWith(
                                  color: SettingsColors.textQuaternary,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ),
                        )
                      : null),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 28,
              minHeight: 28,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            filled: optical == null,
            fillColor: focused ? SettingsColors.hover : SettingsColors.card,
            enabledBorder: optical == null
                ? OutlineInputBorder(
                    borderRadius: radius,
                    borderSide: BorderSide.none,
                  )
                : InputBorder.none,
            focusedBorder: optical == null
                ? OutlineInputBorder(
                    borderRadius: radius,
                    borderSide: BorderSide(color: AppColors.accent),
                  )
                : InputBorder.none,
          ),
        );
        final wrapped = optical == null
            ? field
            : OpticalInputSurface(
                style: optical,
                focused: focused,
                borderRadius: radius,
                child: field,
              );
        if (widget.expand) {
          return SizedBox(height: 32, child: wrapped);
        }
        return AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: hasValue && widget.inlineTrailing != null
              ? widget.filledWidth
              : (focused ? widget.focusedWidth : widget.width),
          height: 32,
          child: wrapped,
        );
      },
    );
  }
}

class _RemoteHostBadge extends StatelessWidget {
  const _RemoteHostBadge({required this.host});

  final String host;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: SettingsColors.card,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Codicons.remote, size: 12, color: SettingsColors.textSecondary),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            host,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SettingsText.description.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
}

class _ExtensionCard extends StatelessWidget {
  const _ExtensionCard({
    required this.item,
    required this.toggling,
    required this.onSelect,
    required this.menu,
    this.onToggle,
  });

  final Customization item;
  final bool toggling;
  final VoidCallback onSelect;
  final List<SidebarMenuItem> Function() menu;
  final ValueChanged<bool>? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final items = menu();
    final card = PluginGridCard(
      title: item.name,
      description: item.description,
      onTap: onSelect,
      trailing: onToggle == null
          ? null
          : IdeSwitch(
              value: item.enabled == true,
              enabled: !toggling,
              height: 18,
              semanticLabel: l10n.pluginsToggleSemantic(item.name),
              onChanged: onToggle!,
            ),
    );
    if (items.isEmpty) return card;
    return SidebarMenu(
      items: menu,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menuState) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: (details) => menuState.open(details.globalPosition),
        child: card,
      ),
    );
  }
}

class _ExtensionDetail extends StatefulWidget {
  const _ExtensionDetail({
    super.key,
    required this.item,
    required this.store,
    required this.toggling,
    required this.onBack,
    required this.menu,
    this.onToggle,
  });

  final Customization item;
  final CustomizationStore store;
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

    final rows = <Widget>[
      if (item.path.isNotEmpty)
        SettingsRow(
          label: l10n.pluginsInfoSource,
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SelectableText(
              item.path,
              textAlign: TextAlign.end,
              style: SettingsText.path.copyWith(
                color: SettingsColors.textSecondary,
              ),
            ),
          ),
        ),
      if (_loadError case final error?)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Text(
            l10n.customizeLoadFailed('$error'),
            style: SettingsText.description.copyWith(
              color: themeColors['errorForeground'],
            ),
          ),
        ),
      if (body != null && body.isNotEmpty)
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
            child: SelectableText(body, style: SettingsText.path),
          ),
        ),
    ];

    return PluginDetailFrame(
      title: item.name,
      onBack: widget.onBack,
      miniTrailing: widget.onToggle == null
          ? null
          : IdeSwitch(
              value: item.enabled == true,
              enabled: !widget.toggling,
              height: 18,
              semanticLabel: l10n.pluginsToggleSemantic(item.name),
              onChanged: widget.onToggle!,
            ),
      children: [
        PluginDetailHero(
          title: item.name,
          description: item.description,
          trailing: [
            if (widget.onToggle case final toggle?)
              IdeSwitch(
                value: item.enabled == true,
                enabled: !widget.toggling,
                height: 22,
                semanticLabel: l10n.pluginsToggleSemantic(item.name),
                onChanged: toggle,
              ),
            if (menuItems.isNotEmpty)
              SidebarMenu(
                items: widget.menu,
                placement: (
                  side: FloatingSide.bottom,
                  align: FloatingAlign.end,
                ),
                builder: (context, menuState) => IdeActionButton(
                  icon: Codicons.ellipsis,
                  tooltip: l10n.sidebarMoreActions,
                  onPressed: menuState.open,
                ),
              ),
          ],
        ),
        if (rows.isNotEmpty) SettingsCard(children: rows),
      ],
    );
  }
}
