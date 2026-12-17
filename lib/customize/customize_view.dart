import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;

import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';

import '../base/smooth_scroll.dart';
import '../ide/ide_switch.dart';
import '../kernel/extension_switches.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/ide_code_editor.dart';
import '../ide/file_service.dart' show readFileBytes;
import '../ide/ide_dialog.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_modern_ui.dart' show IdeModernUI;
import '../ide/markdown/markdown_preview.dart';
import '../l10n/l10n.dart';
import '../platform/app_platform.dart';
import '../remote/remote_location.dart';
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/editor_launcher.dart';
import '../workspace/islands.dart';
import '../workspace/pane_widths.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_page_header.dart';
import 'customization_store.dart';
import 'customizations.dart';
import 'mcp_probe.dart';

extension CustomizationKindLabels on CustomizationKind {
  String label(AppLocalizations l10n) => switch (this) {
    CustomizationKind.plugins => l10n.customizeKindPlugins,
    CustomizationKind.mcps => l10n.customizeKindMcps,
    CustomizationKind.skills => l10n.customizeKindSkills,
    CustomizationKind.subagents => l10n.customizeKindSubagents,
    CustomizationKind.rules => l10n.customizeKindRules,
    CustomizationKind.memory => l10n.customizeKindMemory,
    CustomizationKind.commands => l10n.customizeKindCommands,
    CustomizationKind.hooks => l10n.customizeKindHooks,
  };

  IconData get icon => switch (this) {
    CustomizationKind.plugins => Codicons.package,
    CustomizationKind.mcps => Codicons.server,
    CustomizationKind.skills => Codicons.zap,
    CustomizationKind.subagents => Codicons.hubot,
    CustomizationKind.rules => Codicons.law,
    CustomizationKind.memory => Codicons.book,
    CustomizationKind.commands => Codicons.terminal,
    CustomizationKind.hooks => Codicons.link,
  };
}

extension on CustomizationScope {
  String label(AppLocalizations l10n) => switch (this) {
    CustomizationScope.user => l10n.customizeScopeUser,
    CustomizationScope.synced => l10n.customizeScopeSynced,
    CustomizationScope.project => l10n.customizeScopeProject,
    CustomizationScope.local => l10n.customizeScopeLocal,
    CustomizationScope.plugin => l10n.customizeScopePlugin,
  };
}

/// Claude Code's customizations, in place of the chat: a chip for each
/// kind (skills, subagents, commands, rules, MCP servers, hooks, plugins),
/// the user's and the project's of each; skills, subagents, commands and
/// rules made new, edited and deleted here, the others' files edited or
/// shown.
class CustomizeView extends StatefulWidget {
  const CustomizeView({
    super.key,
    required this.store,
    required this.projects,
    required this.onClose,
    this.project,
    this.kind = CustomizationKind.skills,
    this.pluginId,
    this.leading,
    this.titleBarInset = 12,
    this.onOpenFile,
    this.host,
    this.showTitleBar = true,
    this.island,
  });

  /// Given, what is under the title bar is on a card of this color (see
  /// [Island]), the title bar on the window's.
  final Color? island;

  /// The customizations of the machine shown: this one's, or [host]'s.
  final CustomizationStore store;

  /// The remote host whose customizations these are, as the sidebar names
  /// it; null for this machine's.
  final String? host;

  /// The projects whose customizations can be shown beside the user's:
  /// those of the machine shown.
  final List<Project> projects;

  /// The one shown first; the user's alone when null.
  final Project? project;
  final CustomizationKind kind;

  /// Retained for callers such as `CustomizeSettingsPage`; plugins now live
  /// in the dedicated `PluginsView`.
  final String? pluginId;
  final VoidCallback onClose;

  /// The title bar's first widget, right of [titleBarInset]: the
  /// sidebar's toggle.
  final Widget? leading;

  /// From the window's left edge to the title bar's first widget: clear of
  /// the native traffic lights on macOS, which the leading sits after.
  final double titleBarInset;

  /// Opens a file in the IDE; none when null.
  final ValueChanged<String>? onOpenFile;

  /// Whether its own title bar shows (a Close button and the like); false
  /// where it is a settings page, under the dialog's own.
  final bool showTitleBar;

  /// Opens a folder in Finder; replaceable under test.
  @visibleForTesting
  static Future<bool> Function(Editor editor, String path) launch =
      openInEditor;

  /// Asks an MCP server whether it answers (this machine's servers alone);
  /// replaceable under test. None: no status shown.
  @visibleForTesting
  static McpProber? mcpProber = platformMcpProber;

  @override
  State<CustomizeView> createState() => CustomizeViewState();
}

class CustomizeViewState extends State<CustomizeView> {
  static CustomizationKind _normalizeKind(CustomizationKind kind) =>
      kind == CustomizationKind.plugins ? CustomizationKind.skills : kind;

  late CustomizationKind _kind = _normalizeKind(widget.kind);
  late Project? _project = widget.project;
  final TextEditingController _query = TextEditingController();
  late final SearchQueryDebouncer _search;
  final _scroll = SmoothScrollController();

  List<Customization>? _items;
  Object? _error;
  int _generation = 0;

  /// The one currently shown in the detail pane.
  Customization? _open;
  final GlobalKey _listKey = GlobalKey();
  GlobalKey<_CustomizationEditorState> _editorKey = GlobalKey();

  /// Width of the left list pane when split, as dragged and kept
  /// ([PaneWidths]); null for default.
  double? _listWidth = PaneWidths.of(PaneWidths.customizeList);
  ({double x, double width})? _dragStart;
  bool _wide = true;

  CustomizationKind get kind => _kind;

  String _itemIdentity(Customization item) =>
      '${item.kind.name}\u0000${item.scope.name}\u0000${item.path}\u0000${item.name}';

  bool _sameItem(Customization a, Customization b) =>
      _itemIdentity(a) == _itemIdentity(b);

  @override
  void initState() {
    super.initState();
    _search = SearchQueryDebouncer(
      _query,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    ExtensionSwitches.changes?.addListener(_switchesChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CustomizeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      // Another machine's: from its own projects, the list again.
      _project = widget.project;
      _open = null;
      _items = null;
      _error = null;
      if (oldWidget.kind != widget.kind) _kind = _normalizeKind(widget.kind);
      unawaited(_load());
    } else if (oldWidget.kind != widget.kind) {
      show(widget.kind);
    }
  }

  /// The project's folder on its machine (a remote one's path there).
  String? get _projectPath => switch (_project) {
    final project? => RemoteLocation.pathOf(project.path),
    null => null,
  };

  /// How paths are spelled where the customizations are.
  p.Context get _paths => widget.store.paths;

  @override
  void dispose() {
    ExtensionSwitches.changes?.removeListener(_switchesChanged);
    _search.dispose();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Shows [kind]'s list. Requests for [CustomizationKind.plugins] fall back
  /// to [CustomizationKind.skills] now that plugins live in `PluginsView`.
  void show(CustomizationKind kind, {String? pluginId}) {
    final next = _normalizeKind(kind);
    if (next == _kind) return;
    unawaited(_switchKind(next));
  }

  Future<void> _switchKind(CustomizationKind kind) async {
    if (!await _confirmLeaveOpen()) return;
    if (!mounted) return;
    setState(() {
      _kind = kind;
      _open = null;
      _editorKey = GlobalKey();
    });
    await _load();
  }

  Future<bool> _confirmLeaveOpen() async {
    final editor = _editorKey.currentState;
    if (editor == null) return true;
    return editor.confirmLeave();
  }

  Future<void> _selectItem(Customization item) async {
    if (_open case final current? when _sameItem(current, item)) return;
    if (!await _confirmLeaveOpen()) return;
    if (!mounted) return;
    setState(() {
      _open = item;
      _editorKey = GlobalKey();
    });
  }

  List<CustomizationScope> _scopesFor(CustomizationKind kind) => [
    if (kind == CustomizationKind.plugins)
      CustomizationScope.plugin
    // Claude's memories are a project's alone.
    else if (kind == CustomizationKind.memory)
      ?(_project == null ? null : CustomizationScope.project)
    else ...[
      CustomizationScope.user,
      if (kind == CustomizationKind.skills || kind == CustomizationKind.mcps)
        CustomizationScope.synced,
      if (_project != null) ...[
        CustomizationScope.project,
        if (kind == CustomizationKind.rules ||
            kind == CustomizationKind.mcps ||
            kind == CustomizationKind.hooks)
          CustomizationScope.local,
      ],
      if (kind == CustomizationKind.skills) CustomizationScope.plugin,
    ],
  ];

  Customization? _firstVisibleItem(List<Customization> items) {
    final scopes = _scopesFor(_kind);
    for (final scope in scopes) {
      for (final item in items) {
        if (item.scope == scope) return item;
      }
    }
    return items.firstOrNull;
  }

  Future<void> _load({bool autoSelect = true}) async {
    final generation = ++_generation;
    try {
      final items = await widget.store.list(_kind, project: _projectPath);
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = items;
        _error = null;
        if (_open case final current?) {
          final match = items
              .where((item) => _sameItem(item, current))
              .firstOrNull;
          if (match != null) {
            _open = match;
          } else if (current.kind != _kind) {
            _open = autoSelect && _wide ? _firstVisibleItem(_shown) : null;
          }
          // Keep synthetic config files (e.g. "Edit settings.json") open even
          // when they are not listed as individual items.
        } else if (autoSelect && _wide) {
          _open = _firstVisibleItem(_shown);
        }
      });
      _probeNew();
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = const [];
        _error = error;
      });
    }
  }

  void _setProject(Project? project) {
    setState(() => _project = project);
    unawaited(_load());
  }

  // --- MCP servers' status ------------------------------------------------

  /// What asking each MCP server found, by [_probeKey]: kept while the
  /// page is, so a server is asked again only when asked to or changed.
  final Map<String, McpProbeResult> _probes = {};

  /// The asking under way for each, the latest winning.
  final Map<String, int> _probing = {};
  int _probeCount = 0;

  /// A server as it is configured, for its project: changed, asked anew.
  String _probeKey(Customization item) =>
      jsonEncode([item.scope.name, item.name, item.server, _projectPath]);

  /// Whether [item], an MCP server, can be asked: one of this machine's
  /// with a command or URL (not a claude.ai connector), turned on.
  bool _probeable(Customization item) =>
      item.kind == CustomizationKind.mcps &&
      item.server != null &&
      item.enabled != false &&
      widget.store.isLocal &&
      CustomizeView.mcpProber != null;

  /// Where [item], an MCP server, stands; null for none to show.
  McpProbeResult? _statusOf(Customization item) {
    if (item.kind != CustomizationKind.mcps) return null;
    if (item.enabled == false) return McpProbeResult.disabled;
    if (!_probeable(item)) return null;
    return _probes[_probeKey(item)] ?? McpProbeResult.checking;
  }

  /// The servers listed not yet asked (new, or changed), asked.
  void _probeNew() {
    if (_kind != CustomizationKind.mcps) return;
    for (final item in _items ?? const <Customization>[]) {
      if (_probeable(item) && !_probing.containsKey(_probeKey(item))) {
        unawaited(_probe(item));
      }
    }
  }

  /// Asks [item], an MCP server (again, for Test connection).
  Future<void> _probe(Customization item) async {
    final prober = CustomizeView.mcpProber;
    if (prober == null || !_probeable(item)) return;
    final key = _probeKey(item);
    final count = _probing[key] = ++_probeCount;
    setState(() => _probes.remove(key));
    McpProbeResult result;
    try {
      result = await prober(item.server!, cwd: _projectPath);
    } on Object catch (error) {
      result = McpProbeResult(McpProbeStatus.failed, message: '$error');
    }
    if (!mounted || _probing[key] != count) return;
    setState(() => _probes[key] = result);
  }

  void _probeAll(Iterable<Customization> items) {
    for (final item in items) {
      unawaited(_probe(item));
    }
  }

  // --- Switches -----------------------------------------------------------

  /// What was switched, shown until it is written (or, with nowhere to
  /// write it, kept here).
  ExtensionSwitches? _switched;

  ExtensionSwitches get _switches => _switched ?? ExtensionSwitches.current();

  /// Whether [_kind]'s rows have switches: skills and MCP servers, which
  /// Claude Code is given as flag settings.
  bool get _switchable =>
      _kind == CustomizationKind.skills || _kind == CustomizationKind.mcps;

  void _switchesChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _switch(ExtensionSwitches switches) async {
    setState(() => _switched = switches);
    final save = ExtensionSwitches.save;
    if (save == null) return;
    try {
      await save(switches);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
    if (mounted && identical(_switched, switches)) {
      setState(() => _switched = null);
    }
  }

  /// The MCP servers whose tools are shown, by [_groupKey].
  final Set<String> _expanded = {};

  String _groupKey(Customization item) =>
      '${item.scope.name}\u0000${item.name}';

  void _toggleExpanded(String key) => setState(
    () => _expanded.contains(key) ? _expanded.remove(key) : _expanded.add(key),
  );

  /// [item]'s switch, an MCP server's or a skill's; null for none.
  Widget? _switchOf(Customization item) {
    if (!_switchable) return null;
    final switches = _switches;
    final l10n = context.l10n;
    final on = item.kind == CustomizationKind.mcps
        ? switches.serverEnabled(item.name)
        : switches.skillEnabled(item.name);
    return _RowSwitch(
      value: on,
      label: item.name,
      tooltip: on ? l10n.mcpDisable : l10n.mcpEnable,
      onChanged: (enabled) => unawaited(
        _switch(
          item.kind == CustomizationKind.mcps
              ? switches.withServer(item.name, enabled)
              : switches.withSkills([item.name], enabled),
        ),
      ),
    );
  }

  Future<void> _create(CustomizationScope scope) async {
    final l10n = context.l10n;
    final name = await showIdeModal<String>(
      context,
      builder: (context) => _NameDialog(
        kind: _kind,
        title: l10n.customizeNewTitle(_kind.label(l10n)),
        taken: {
          for (final item in _items ?? const <Customization>[])
            if (item.scope == scope && item.removePath != null)
              p.basenameWithoutExtension(
                item.kind == CustomizationKind.skills
                    ? item.removePath!
                    : item.path,
              ),
        },
      ),
    );
    if (name == null || !mounted) return;
    try {
      final path = await widget.store.create(
        _kind,
        scope,
        name,
        project: _projectPath,
      );
      await _load();
      if (!mounted) return;
      final made = _items?.where((item) => item.path == path).firstOrNull;
      if (made != null) await _selectItem(made);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
  }

  Future<void> _delete(Customization item) async {
    final l10n = context.l10n;
    final choice = await showIdeDialog(
      context,
      message: l10n.customizeDeleteTitle(item.name),
      detail: l10n.customizeDeleteMessage(item.removePath!),
      buttons: [l10n.commonDelete],
    );
    if (choice != 0 || !mounted) return;
    try {
      await widget.store.delete(item);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
    if (mounted && _open != null && _sameItem(_open!, item)) {
      setState(() {
        _open = null;
        _editorKey = GlobalKey();
      });
    }
    await _load();
  }

  static const _defaultList = 360.0;
  static const _minList = 280.0;
  static const _maxList = 520.0;
  static const _minDetail = 380.0;
  static const _sashWidth = 5.0;

  double _maxListFor(double room) =>
      math.min(_maxList, math.max(_minList, room - _minDetail - _sashWidth));

  double _widthOfList(double room) =>
      (_listWidth ?? _defaultList).clamp(_minList, _maxListFor(room));

  void _endDrag() {
    if (!mounted || _dragStart == null) return;
    setState(() => _dragStart = null);
    PaneWidths.remember(PaneWidths.customizeList, _listWidth);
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
        setState(
          () =>
              _listWidth = (start.width + (details.globalPosition.dx - start.x))
                  .clamp(_minList, _maxListFor(room)),
        );
      },
      onHorizontalDragEnd: (_) => _endDrag(),
      onHorizontalDragCancel: _endDrag,
      onDoubleTap: () {
        setState(() => _listWidth = null);
        PaneWidths.remember(PaneWidths.customizeList, null);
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
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitleBar) _buildTitleBar(l10n),
        Expanded(
          child: _onIsland(
            !widget.store.supported
                ? Center(
                    child: Text(
                      l10n.customizeUnsupported,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 13,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final room = constraints.maxWidth;
                      final wide = room >= 700;
                      _wide = wide;
                      final open = _open;
                      final list = KeyedSubtree(
                        key: _listKey,
                        child: _buildList(l10n, split: wide),
                      );
                      if (!wide) {
                        if (open == null) return list;
                        return _buildDetail(open, split: false);
                      }
                      final width = _widthOfList(room);
                      final dragging = _dragStart != null;
                      final rightPane = open != null
                          ? _buildDetail(open, split: true)
                          : _buildEmptyDetail(l10n);
                      // The search and the filters over both panes, the list
                      // and the detail side by side under them.
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildSearchHeader(l10n, 16, divided: true),
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(width: width, child: list),
                                    _sash(room, dragging: dragging),
                                    Expanded(child: rightPane),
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
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetail(Customization open, {required bool split}) =>
      _CustomizationEditor(
        key: _editorKey,
        item: open,
        store: widget.store,
        split: split,
        onBack: () {
          setState(() {
            _open = null;
            _editorKey = GlobalKey();
          });
          unawaited(_load(autoSelect: false));
        },
        onSaved: () => unawaited(_load(autoSelect: false)),
        onOpenFile: widget.store.isLocal ? widget.onOpenFile : null,
        headerToggle: _switchOf(open),
        menu: () => _menu(open, opened: true),
        status: switch (_statusOf(open)) {
          final status? => _McpStatusPanel(
            status: status,
            onTest: _probeable(open) ? () => unawaited(_probe(open)) : null,
          ),
          null => null,
        },
      );

  Widget _buildEmptyDetail(AppLocalizations l10n) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_kind.icon, size: 28, color: AppColors.textFaint),
          const SizedBox(height: 10),
          Text(
            _search.text.trim().isNotEmpty
                ? l10n.customizeNoMatches
                : _emptyText(
                    l10n,
                    _scopesFor(_kind).firstOrNull ?? CustomizationScope.user,
                  ),
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textFaint, fontSize: 13),
          ),
        ],
      ),
    ),
  );

  /// [child] on its card, where it has one ([CustomizeView.island]).
  Widget _onIsland(Widget child) => switch (widget.island) {
    final color? => Island(color: color, child: child),
    null => child,
  };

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
              l10n.customizeTitle,
              style: TextStyle(
                color: AppColors.textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            // Whose: a remote host's, named as the sidebar names it. It
            // takes the rest of the row, the close button at its end: a
            // Flexible beside a Spacer would keep half of it empty, the
            // button short of the edge.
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
              tooltip: l10n.customizeClose,
              onTap: widget.onClose,
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  List<Customization> get _shown {
    final query = _search.text.trim().toLowerCase();
    final items = _items ?? const <Customization>[];
    if (query.isEmpty) return items;
    return [
      for (final item in items)
        if (item.name.toLowerCase().contains(query) ||
            item.description.toLowerCase().contains(query))
          item,
    ];
  }

  Widget _buildSearchHeader(
    AppLocalizations l10n,
    double side, {
    bool divided = false,
  }) {
    return WorkspaceSearchHeader(
      divided: divided,
      controller: _query,
      placeholder: l10n.customizeSearchPlaceholder,
      onSubmit: _search.flush,
      sideInset: side,
      filters: _buildChips(l10n),
      below: [
        if (_error case final error?) ...[
          const SizedBox(height: 10),
          Text(
            l10n.customizeLoadFailed('$error'),
            style: TextStyle(
              color: themeColors['errorForeground'],
              fontSize: 12,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildList(AppLocalizations l10n, {required bool split}) {
    final items = _shown;
    final scopes = _scopesFor(_kind);
    // Split, the search is over both panes ([build]); alone, over the list.
    Widget buildColumn(double side) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!split) _buildSearchHeader(l10n, side),
        Expanded(
          child: ScrollEdgeFade(
            fadeLength: 28,
            child: ListView(
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(side, 0, side, 32),
              children: [
                if (_items != null)
                  for (var i = 0; i < scopes.length; i++)
                    ..._buildGroup(l10n, scopes[i], [
                      for (final item in items)
                        if (item.scope == scopes[i]) item,
                    ], first: i == 0),
              ],
            ),
          ),
        ),
      ],
    );
    if (split) return buildColumn(16);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => buildColumn(side),
    );
  }

  Widget _buildChips(AppLocalizations l10n) {
    final project = _project;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SidebarMenu(
          width: 220,
          placement: (side: FloatingSide.bottom, align: FloatingAlign.start),
          items: () => [
            SidebarMenuItem(
              l10n.customizeUserOnly,
              icon: Icons.person_outline_rounded,
              checked: project == null,
              onSelected: () => _setProject(null),
            ),
            for (final other in widget.projects)
              SidebarMenuItem(
                other.name,
                icon: Icons.folder_outlined,
                checked: other.path == project?.path,
                onSelected: () => _setProject(other),
              ),
          ],
          builder: (context, menu) => _Chip(
            selected: menu.isOpen,
            onTap: menu.open,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Codicons.globe, size: 13, color: AppColors.textMuted),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    project == null
                        ? l10n.customizeUserOnly
                        : '${l10n.customizeScopeUser} + ${project.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 14,
                  color: AppColors.textFaint,
                ),
              ],
            ),
          ),
        ),
        Container(width: 1, height: 16, color: AppColors.partBorder),
        for (final kind in CustomizationKind.values)
          if (kind != CustomizationKind.plugins)
            _Chip(
              selected: kind == _kind,
              onTap: () => show(kind),
              child: Text(kind.label(l10n)),
            ),
      ],
    );
  }

  List<Widget> _buildGroup(
    AppLocalizations l10n,
    CustomizationScope scope,
    List<Customization> items, {
    bool first = false,
  }) {
    final creatable =
        _kind.creatable &&
        (scope == CustomizationScope.user ||
            scope == CustomizationScope.project);
    final configurable = _kind.configuredIn(scope);
    // Where none are, what is said of adding some is shown: all but those
    // synced from claude.ai.
    final shownEmpty =
        creatable ||
        configurable ||
        _kind == CustomizationKind.plugins ||
        _kind == CustomizationKind.memory ||
        (_kind == CustomizationKind.mcps && scope != CustomizationScope.synced);
    final searching = _search.text.trim().isNotEmpty;
    if (items.isEmpty && (searching || !shownEmpty)) return const [];
    return [
      SizedBox(height: first ? 10 : 20),
      // As tall as its button, with one or not: the groups line up from
      // kind to kind, wrapping actions below when the list menu is narrow.
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _Chip.height),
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
                    scope.label(l10n),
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
                  '${items.length}',
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                ),
                if (scope == CustomizationScope.project &&
                    _project != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      _project!.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (creatable || configurable || items.any(_probeable))
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (creatable)
                    _Chip(
                      outlined: true,
                      onTap: () => unawaited(_create(scope)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_rounded,
                            size: 14,
                            color: AppColors.text,
                          ),
                          const SizedBox(width: 3),
                          Text(l10n.customizeNew),
                        ],
                      ),
                    ),
                  if (items.where(_probeable).toList() case final probeable
                      when probeable.isNotEmpty)
                    _Chip(
                      outlined: true,
                      onTap: () => _probeAll(probeable),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Codicons.refresh,
                            size: 13,
                            color: AppColors.text,
                          ),
                          const SizedBox(width: 5),
                          Text(l10n.mcpTestAll),
                        ],
                      ),
                    ),
                  if (configurable)
                    _Chip(
                      outlined: true,
                      onTap: () => unawaited(_openConfig(scope)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Codicons.edit, size: 13, color: AppColors.text),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              l10n.customizeEditFile(_configName(scope)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      if (items.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SelectableText(
            _emptyText(l10n, scope),
            style: TextStyle(color: AppColors.textFaint, fontSize: 12.5),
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
            children: [
              for (final (i, row) in _rows(items).indexed) ...[
                if (i > 0) Divider(height: 1, color: AppColors.partBorder),
                row,
              ],
            ],
          ),
        ),
    ];
  }

  /// A group's rows: each item's, an MCP server's tools under its, when
  /// shown.
  List<Widget> _rows(List<Customization> items) => [
    for (final item in items) ...[
      _itemRow(item),
      if (item.kind == CustomizationKind.mcps &&
          _expanded.contains(_groupKey(item)))
        ..._toolRows(item),
    ],
  ];

  Widget _itemRow(Customization item) {
    final tools = item.kind == CustomizationKind.mcps
        ? _probes[_probeKey(item)]?.tools
        : null;
    final on = switch (item.kind) {
      CustomizationKind.mcps => _switches.serverEnabled(item.name),
      CustomizationKind.skills => _switches.skillEnabled(item.name),
      _ => true,
    };
    return _ItemRow(
      item: item,
      selected: _open != null && _sameItem(_open!, item),
      status: _statusOf(item),
      onOpen: () => unawaited(_selectItem(item)),
      menu: () => _menu(item),
      toggle: _switchOf(item),
      dimmed: !on,
      expanded: tools == null || tools.isEmpty
          ? null
          : _expanded.contains(_groupKey(item)),
      onExpand: () => _toggleExpanded(_groupKey(item)),
      detail: tools == null || tools.isEmpty
          ? null
          : context.l10n.chatToolCount(tools.length),
    );
  }

  /// [server]'s tools, as asking it found them, each with its switch;
  /// shown off while the server is.
  List<Widget> _toolRows(Customization server) {
    final l10n = context.l10n;
    final switches = _switches;
    final serverOn = switches.serverEnabled(server.name);
    return [
      for (final tool in _probes[_probeKey(server)]?.tools ?? const [])
        _ToolRow(
          name: tool.name,
          description: tool.description,
          dimmed: !serverOn || !switches.toolEnabled(server.name, tool.name),
          toggle: _RowSwitch(
            value: serverOn && switches.toolEnabled(server.name, tool.name),
            enabled: serverOn,
            label: tool.name,
            tooltip: switches.toolEnabled(server.name, tool.name)
                ? l10n.mcpDisable
                : l10n.mcpEnable,
            onChanged: (enabled) => unawaited(
              _switch(switches.withTool(server.name, tool.name, enabled)),
            ),
          ),
        ),
    ];
  }

  /// The name of the file [_kind] is kept in for [scope] (see
  /// [CustomizationKind.configuredIn]).
  String _configName(CustomizationScope scope) => switch ((_kind, scope)) {
    (CustomizationKind.mcps, _) => '.mcp.json',
    (_, CustomizationScope.local) => 'settings.local.json',
    _ => 'settings.json',
  };

  /// What a group with none says: where some come from.
  String _emptyText(AppLocalizations l10n, CustomizationScope scope) =>
      switch ((_kind, scope)) {
        (CustomizationKind.plugins, _) => l10n.customizeEmptyPlugins,
        (CustomizationKind.memory, _) => l10n.customizeEmptyMemory,
        (CustomizationKind.mcps, CustomizationScope.user) =>
          l10n.customizeEmptyMcpsUser,
        (CustomizationKind.mcps, CustomizationScope.local) =>
          l10n.customizeEmptyMcpsLocal,
        (CustomizationKind.mcps, _) => l10n.customizeEmptyMcpsProject,
        (CustomizationKind.hooks, _) => l10n.customizeEmptyHooks(
          _configName(scope),
        ),
        _ => l10n.customizeEmpty,
      };

  /// Opens the file [_kind] is kept in for [scope], as it is or, not there
  /// yet, as it would start.
  Future<void> _openConfig(CustomizationScope scope) async {
    final project = _projectPath;
    final path = await widget.store.configFile(_kind, scope, project: project);
    if (path == null || !mounted) return;
    await _selectItem(
      Customization(
        kind: _kind,
        scope: scope,
        name: project == null || scope == CustomizationScope.user
            ? _paths.basename(path)
            : _paths.relative(path, from: project),
        path: path,
        detail: _kind.configTemplate,
      ),
    );
  }

  /// [item]'s actions: its row's, or, [opened], its editor's (less what
  /// opens it).
  List<SidebarMenuItem> _menu(
    Customization item, {
    bool opened = false,
    VoidCallback? onOpen,
  }) {
    final l10n = context.l10n;
    // A remote host's files are neither opened nor shown here.
    final local = widget.store.isLocal;
    return [
      if (!opened)
        SidebarMenuItem(
          l10n.customizeEdit,
          icon: Icons.edit_outlined,
          onSelected: onOpen ?? () => setState(() => _open = item),
        ),
      if (_probeable(item) && !opened) ...[
        SidebarMenuItem(
          l10n.mcpTest,
          icon: Icons.refresh_rounded,
          onSelected: () => unawaited(_probe(item)),
        ),
        SidebarMenuItem(
          l10n.mcpViewLog,
          icon: Icons.article_outlined,
          onSelected: () => setState(() => _open = item),
        ),
      ],
      if (widget.onOpenFile case final open? when item.editable && local)
        SidebarMenuItem(
          l10n.workspaceOpenIn(Editor.fastIde.localizedPlatformLabel(l10n)),
          icon: Editor.fastIde.icon,
          onSelected: () => open(item.path),
        ),
      if (local)
        SidebarMenuItem(
          l10n.revealInFileManager,
          icon: Editor.folder.icon,
          onSelected: () => unawaited(
            CustomizeView.launch(Editor.folder, p.dirname(item.path)),
          ),
        ),
      SidebarMenuItem(
        l10n.workspaceCopyPath,
        icon: Icons.content_copy_rounded,
        onSelected: () =>
            unawaited(Clipboard.setData(ClipboardData(text: item.path))),
      ),
      if (item.removePath != null)
        SidebarMenuItem(
          l10n.commonDelete,
          icon: Icons.delete_outline_rounded,
          destructive: true,
          onSelected: () => unawaited(_delete(item)),
        ),
    ];
  }
}

class _HeaderSvgButton extends StatelessWidget {
  const _HeaderSvgButton({
    required this.asset,
    required this.tooltip,
    required this.onTap,
  });

  final String asset;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      label: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered,
            width: 24,
            height: 24,
            alignment: Alignment.center,
            borderRadius: BorderRadius.circular(5),
            fallbackDecoration: BoxDecoration(
              color: hovered
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: SvgPicture.asset(
              asset,
              width: 15,
              height: 15,
              colorFilter: ColorFilter.mode(
                hovered ? AppColors.text : AppColors.textMuted,
                BlendMode.srcIn,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.child,
    required this.onTap,
    this.selected = false,
    this.outlined = false,
  });

  final Widget child;
  final VoidCallback onTap;
  final bool selected;
  final bool outlined;

  static const height = 26.0;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: !selected && outlined
            ? OpticalControlTier.glass
            : OpticalControlTier.chip,
        hovered: hovered,
        selected: selected,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        borderRadius: BorderRadius.circular(13),
        fallbackDecoration: BoxDecoration(
          color: selected
              ? themeColors['toolbar.activeBackground']
              : hovered
              ? AppColors.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected && !outlined
                ? Colors.transparent
                : AppColors.borderStrong,
          ),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(
            color: selected || (ThemeSurfaceStyle.current != null && hovered)
                ? AppColors.textPrimary
                : AppColors.text,
            fontSize: 12.5,
            fontWeight: ThemeSurfaceStyle.current != null && selected
                ? FontWeight.w500
                : null,
          ),
          // As wide as what it says, in a Wrap or a ListView alike, shrinking
          // cleanly when a long label hits the narrow list menu's width.
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [Flexible(child: child)],
          ),
        ),
      ),
    ),
  );
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.onOpen,
    required this.menu,
    this.selected = false,
    this.status,
    this.toggle,
    this.dimmed = false,
    this.expanded,
    this.onExpand,
    this.detail,
  });

  final Customization item;
  final VoidCallback onOpen;
  final List<SidebarMenuItem> Function() menu;
  final bool selected;

  /// An MCP server's: whether it answers.
  final McpProbeResult? status;

  /// Its switch, before its actions; none when null.
  final Widget? toggle;

  /// Switched off: its name and description fainter.
  final bool dimmed;

  /// Whether what is under it (an MCP server's tools) is shown; null for
  /// nothing under it.
  final bool? expanded;
  final VoidCallback? onExpand;

  /// Beside its name, with [expanded]'s chevron: how many are under it.
  final String? detail;

  /// A tool's indent, under its server: its name under the server's.
  static const childIndent = 40.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = ThemeSurfaceStyle.current;
    return SidebarMenu(
      items: menu,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menuState) => HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          onSecondaryTapUp: (details) => menuState.open(details.globalPosition),
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered || menuState.isOpen,
            selected: selected || menuState.isOpen,
            borderRadius: BorderRadius.zero,
            padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
            fallbackColor: selected
                ? themeColors['list.inactiveSelectionBackground']
                : hovered || menuState.isOpen
                ? AppColors.hover
                : Colors.transparent,
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: style != null ? null : AppColors.hover,
                    gradient: style != null
                        ? LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: hovered || menuState.isOpen
                                ? [
                                    style.glassButtonHoverTop,
                                    style.glassButtonHoverBottom,
                                  ]
                                : [
                                    style.glassButtonTop,
                                    style.glassButtonBottom,
                                  ],
                          )
                        : null,
                    border: style != null
                        ? Border.all(
                            color: hovered || menuState.isOpen
                                ? const Color(0x1EFFFFFF)
                                : const Color(0x10FFFFFF),
                            width: 0.75,
                          )
                        : null,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    item.kind.icon,
                    size: 14,
                    color: style != null && (hovered || menuState.isOpen)
                        ? AppColors.textPrimary
                        : AppColors.textMuted,
                  ),
                ),
                const SizedBox(width: 12),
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
                          if (expanded case final expanded?)
                            _Disclosure(
                              expanded: expanded,
                              label: detail,
                              onTap: onExpand,
                            ),
                          if (status case final status?)
                            _McpStatusBadge(status)
                          else if (item.enabled case final enabled?)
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
                      // Why it failed, at a glance: the whole in its log.
                      if (item.unreachable
                              ? l10n.customizeLinkUnreachable
                              : status?.reason(l10n)
                          case final reason?) ...[
                        const SizedBox(height: 2),
                        Text(
                          reason,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: themeColors['errorForeground'],
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (toggle case final toggle?) ...[
                  toggle,
                  const SizedBox(width: 10),
                ],
                SidebarIconButton(
                  icon: Icons.more_horiz_rounded,
                  tooltip: l10n.sidebarMoreActions,
                  size: 22,
                  onTap: menuState.open,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row's switch, with what turning it says on hover.
class _RowSwitch extends StatelessWidget {
  const _RowSwitch({
    required this.value,
    required this.label,
    required this.tooltip,
    required this.onChanged,
    this.enabled = true,
  });

  final bool value;
  final String label;
  final String tooltip;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: IdeSwitch(
      value: value,
      enabled: enabled,
      semanticLabel: label,
      onChanged: onChanged,
    ),
  );
}

/// A chevron, and how many it shows or hides: a row's own button.
class _Disclosure extends StatelessWidget {
  const _Disclosure({required this.expanded, this.label, this.onTap});

  final bool expanded;
  final String? label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: OpticalControlTier.ghost,
        hovered: hovered,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        borderRadius: BorderRadius.circular(4),
        fallbackDecoration: BoxDecoration(
          color: hovered ? AppColors.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (label case final label?) ...[
              Text(
                label,
                style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
              ),
              const SizedBox(width: 2),
            ],
            Icon(
              expanded ? Codicons.chevronDown : Codicons.chevronRight,
              size: 12,
              color: hovered ? AppColors.text : AppColors.textFaint,
            ),
          ],
        ),
      ),
    ),
  );
}

/// One of an MCP server's tools, under it, with its switch.
class _ToolRow extends StatelessWidget {
  const _ToolRow({
    required this.name,
    required this.description,
    required this.toggle,
    this.dimmed = false,
  });

  final String name;
  final String description;
  final Widget toggle;
  final bool dimmed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12 + _ItemRow.childIndent, 7, 40, 7),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: dimmed ? AppColors.textMuted : AppColors.text,
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: 12,
                ),
              ),
              if (description.isNotEmpty)
                Text(
                  description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        toggle,
      ],
    ),
  );
}

/// One customization's file, edited as text (⌘S saves); or, where it is
/// not to be edited here, what it is.
class _CustomizationEditor extends StatefulWidget {
  const _CustomizationEditor({
    super.key,
    required this.item,
    required this.store,
    required this.onBack,
    required this.menu,
    this.split = false,
    this.onSaved,
    this.onOpenFile,
    this.headerToggle,
    this.status,
  });

  final Customization item;
  final CustomizationStore store;
  final VoidCallback onBack;
  final bool split;
  final VoidCallback? onSaved;

  /// Its actions, under ⋯ (opened in the IDE, shown in the file manager…).
  final List<SidebarMenuItem> Function() menu;

  /// Opens a file a markdown link goes to.
  final ValueChanged<String>? onOpenFile;

  /// Optional master enable/disable toggle in the detail header.
  final Widget? headerToggle;

  /// Above its text: an MCP server's status and log.
  final Widget? status;

  @override
  State<_CustomizationEditor> createState() => _CustomizationEditorState();
}

class _CustomizationEditorState extends State<_CustomizationEditor> {
  final EditorSurfaceController _text = EditorSurfaceController();
  final FocusNode _focus = FocusNode(debugLabel: 'customization editor');

  /// As last read or saved: the text differs from it while unsaved.
  String? _saved;
  Object? _error;
  bool _justSaved = false;

  /// Its file is not there yet: shown as it would start
  /// ([Customization.detail]), made when saved.
  bool _missing = false;

  /// A markdown file (a skill's, a rule's…) shows as the IDE shows one:
  /// edited as it reads, unless switched to its source.
  late final bool _markdown = isMarkdownPath(widget.item.path);
  bool _source = false;

  Customization get _item => widget.item;
  bool get _dirty => _saved != null && _text.document.text != _saved;
  bool get _savable => _item.editable && (_dirty || _missing);

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      if (_justSaved && _dirty) _justSaved = false;
      setState(() {});
    });
    if (_item.detail case final detail? when !_item.editable) {
      _load(detail);
    } else {
      unawaited(_read());
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// [text] in the editor in place of what it had, not to be undone.
  void _load(String text) {
    _text.document.replaceText(text);
    _text.syncFromDocument();
    _text.detectIndentation();
  }

  Future<void> _read() async {
    try {
      if (_item.detail case final start?
          when !await widget.store.exists(_item.path)) {
        if (!mounted) return;
        setState(() {
          _missing = true;
          _saved = start;
          _load(start);
        });
        return;
      }
      final text = await widget.store.read(_item.path);
      if (!mounted) return;
      setState(() {
        _saved = text;
        _load(text);
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _save() async {
    if (!_savable) return;
    final text = _text.document.text;
    try {
      await widget.store.write(_item.path, text);
      if (!mounted) return;
      setState(() {
        _saved = text;
        _missing = false;
        _error = null;
        _justSaved = true;
      });
      widget.onSaved?.call();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  void _revert() {
    if (_saved case final saved?) _load(saved);
  }

  Future<bool> confirmLeave() async {
    if (!_dirty) return true;
    final l10n = context.l10n;
    final choice = await showIdeDialog(
      context,
      message: l10n.wbConfirmSave(p.basename(_item.path)),
      detail: l10n.explorerChangesLost,
      buttons: [l10n.commonSave, l10n.commonDontSave],
    );
    if (choice == null || choice > 1 || !mounted) return false;
    if (choice == 0) {
      await _save();
      if (_dirty) return false;
    }
    return true;
  }

  Future<void> _back() async {
    if (!await confirmLeave()) return;
    if (mounted) widget.onBack();
  }

  /// The file as its preview, its text the editor's: what is typed in
  /// either is the other's, saved as one.
  Widget _preview(double side) {
    final local = widget.store.isLocal;
    final open = widget.onOpenFile;
    return IdeMarkdownPreview(
      path: _item.path,
      model: _text.document,
      readOnly: !_item.editable,
      // A remote host's pictures are not read from here.
      readBytes: local
          ? readFileBytes
          : (path) => Future.error(UnsupportedError(path)),
      pathContext: local ? p.context : widget.store.paths,
      // Its source's editor told, which keeps whether it is saved.
      onEdited: _text.syncFromDocument,
      // Content respects ChatWidth.current while the scroll bar stays flush
      // on the island card edge.
      background: Colors.transparent,
      padding: EdgeInsets.fromLTRB(side + 8, 20, side + 8, 160),
      showFormatBar: false,
      onOpenFile: open == null ? null : (path, _) => open(path),
      onOpenExternal: (uri) => unawaited(openExternal(uri.toString())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final command = AppPlatform.isMacOS
        ? const SingleActivator(LogicalKeyboardKey.keyS, meta: true)
        : const SingleActivator(LogicalKeyboardKey.keyS, control: true);
    // Open on the right and below: the markdown's scroll bar on the page's
    // edge; all else centered inside ChatWidth.current.
    Widget buildBody(double side) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.split ? side : math.max(16, side - 4),
            10,
            side,
            6,
          ),
          child: SizedBox(
            height: 30,
            child: Row(
              children: [
                if (!widget.split) ...[
                  SidebarIconButton(
                    icon: Codicons.arrowLeft,
                    tooltip: l10n.customizeBack,
                    onTap: () => unawaited(_back()),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: SelectableText(
                          _item.path.isNotEmpty ? _item.path : _item.name,
                          maxLines: 1,
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      if (_item.editable && (_dirty || _justSaved)) ...[
                        const SizedBox(width: 10),
                        Text(
                          _dirty ? l10n.customizeUnsaved : l10n.customizeSaved,
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (_savable) ...[
                  if (_dirty) ...[
                    _Button(label: l10n.customizeRevert, onTap: _revert),
                    const SizedBox(width: 6),
                  ],
                  _Button(
                    label: l10n.customizeSave,
                    primary: true,
                    onTap: () => unawaited(_save()),
                  ),
                  const SizedBox(width: 10),
                ],
                if (_markdown) ...[
                  _HeaderSvgButton(
                    asset: _source
                        ? 'assets/icons/lucide-eye.svg'
                        : 'assets/icons/lucide-square-pen.svg',
                    tooltip: _source
                        ? l10n.markdownShowPreview
                        : l10n.markdownShowSource,
                    onTap: () => setState(() => _source = !_source),
                  ),
                  const SizedBox(width: 6),
                ],
                if (widget.headerToggle case final toggle?) ...[
                  toggle,
                  const SizedBox(width: 8),
                ],
                SidebarMenu(
                  items: widget.menu,
                  placement: (
                    side: FloatingSide.bottom,
                    align: FloatingAlign.end,
                  ),
                  builder: (context, menu) => SidebarIconButton(
                    icon: Icons.more_horiz_rounded,
                    tooltip: l10n.sidebarMoreActions,
                    onTap: menu.open,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_error case final error?)
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.split ? side : side + 8,
              0,
              side,
              8,
            ),
            child: Text(
              _saved == null
                  ? l10n.customizeLoadFailed('$error')
                  : l10n.customizeSaveFailed('$error'),
              style: TextStyle(color: colors['errorForeground'], fontSize: 12),
            ),
          ),
        if (widget.status case final status?)
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.split ? side : side + 8,
              0,
              side,
              10,
            ),
            child: status,
          ),
        Expanded(
          child: CallbackShortcuts(
            bindings: {command: () => unawaited(_save())},
            child: _markdown && !_source
                ? ScrollEdgeFade(
                    fadeLength: 28,
                    child: _preview(widget.split ? side - 8 : side),
                  )
                : ScrollEdgeFade(
                    fadeLength: 28,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        widget.split
                            ? math.max(0, side - 12)
                            : math.max(0, side - 8),
                        8,
                        side,
                        20,
                      ),
                      child: IdeCodeEditor(
                        controller: _text,
                        path: _item.path,
                        focusNode: _focus,
                        readOnly: !_item.editable,
                        background: Colors.transparent,
                        glyphMargin: false,
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
    if (widget.split) return buildBody(20);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => buildBody(side),
    );
  }
}

extension on McpProbeResult {
  String label(AppLocalizations l10n) => switch (status) {
    McpProbeStatus.checking => l10n.mcpConnecting,
    McpProbeStatus.connected => l10n.mcpConnected,
    McpProbeStatus.needsAuth => l10n.mcpNeedsSignIn,
    McpProbeStatus.failed => l10n.mcpFailed,
    McpProbeStatus.disabled => l10n.mcpDisabled,
  };

  /// As the chat's MCP servers panel colors them.
  Color get color => switch (status) {
    McpProbeStatus.connected => AppColors.added,
    McpProbeStatus.needsAuth => themeColors['list.warningForeground'],
    McpProbeStatus.failed => themeColors['errorForeground'],
    McpProbeStatus.checking || McpProbeStatus.disabled => AppColors.textFaint,
  };

  /// One line of why it failed (or what it wants); null otherwise.
  String? reason(AppLocalizations l10n) {
    if (status == McpProbeStatus.needsAuth) return null;
    if (status != McpProbeStatus.failed) return null;
    final last = log
        .split('\n')
        .map((line) => line.trim())
        .lastWhere((line) => line.isNotEmpty, orElse: () => '');
    final parts = [
      ?message,
      if (timedOut) l10n.mcpTimedOut(mcpProbeTimeout.inSeconds),
      if (exitCode case final code?) l10n.mcpExitCode(code),
      if (message == null && last.isNotEmpty) last,
    ];
    return parts.isEmpty ? l10n.mcpFailed : parts.join(' · ');
  }
}

/// A dot in its color and what it says, in a server's row.
class _McpStatusBadge extends StatelessWidget {
  const _McpStatusBadge(this.status);

  final McpProbeResult status;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final color = status.color;
    final badge = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            status.label(l10n),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 11.5),
          ),
        ),
      ],
    );
    return switch (status.server) {
      final server? when server.isNotEmpty => IdeHover(
        message: server,
        child: badge,
      ),
      _ => badge,
    };
  }
}

/// An MCP server's status over its entry: why it failed and what it
/// wrote, and the way to ask again.
class _McpStatusPanel extends StatelessWidget {
  const _McpStatusPanel({required this.status, this.onTest});

  final McpProbeResult status;
  final VoidCallback? onTest;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final failed = status.status == McpProbeStatus.failed;
    final reason = status.reason(l10n);
    return OpticalHoverRim.card(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      borderRadius: BorderRadius.circular(8),
      fallbackDecoration: BoxDecoration(
        color: themeColors['editorWidget.background'],
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.partBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _McpStatusBadge(status),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  status.server ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                ),
              ),
              if (onTest case final onTest?)
                _Button(
                  label: l10n.mcpTest,
                  onTap: status.status == McpProbeStatus.checking
                      ? null
                      : onTest,
                ),
            ],
          ),
          if (reason != null) ...[
            const SizedBox(height: 6),
            SelectableText(
              reason,
              style: TextStyle(
                color: themeColors['errorForeground'],
                fontSize: 12,
              ),
            ),
          ],
          if (status.status == McpProbeStatus.needsAuth) ...[
            const SizedBox(height: 6),
            Text(
              l10n.mcpSignInHint,
              style: TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ],
          if (failed || status.log.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              l10n.mcpLog,
              style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
            ),
            const SizedBox(height: 4),
            Container(
              constraints: const BoxConstraints(maxHeight: 160),
              decoration: BoxDecoration(
                color: AppColors.code,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.partBorder),
              ),
              child: SingleChildScrollView(
                reverse: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: SelectableText(
                  status.log.isEmpty ? l10n.mcpNoLog : status.log,
                  style: AppFonts.uiCodeStyle(11.5).copyWith(
                    color: status.log.isEmpty
                        ? AppColors.textFaint
                        : AppColors.text,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ],
          if (status.status != McpProbeStatus.disabled) ...[
            const SizedBox(height: 6),
            Text(
              l10n.mcpProbeNote,
              style: TextStyle(color: AppColors.textFaint, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }
}

class _Button extends StatelessWidget {
  const _Button({
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final enabled = onTap != null;
    return HoverBuilder(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Opacity(
          opacity: enabled || (primary && style != null) ? 1 : 0.5,
          child: OpticalControlSurface(
            tier: primary
                ? OpticalControlTier.primary
                : OpticalControlTier.glass,
            hovered: hovered,
            enabled: enabled,
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            borderRadius: BorderRadius.circular(5),
            fallbackDecoration: BoxDecoration(
              color:
                  colors[switch ((primary, hovered && enabled)) {
                    (true, true) => 'button.hoverBackground',
                    (true, false) => 'button.background',
                    (false, true) => 'button.secondaryHoverBackground',
                    (false, false) => 'button.secondaryBackground',
                  }],
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: style != null && !primary && hovered && enabled
                    ? AppColors.textPrimary
                    : colors[primary
                          ? 'button.foreground'
                          : 'button.secondaryForeground'],
                fontSize: 12,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks the name of a new skill, subagent, command or rule.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.kind,
    required this.title,
    required this.taken,
  });

  final CustomizationKind kind;
  final String title;

  /// Names already taken where it is to go.
  final Set<String> taken;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final TextEditingController _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String? _problem(AppLocalizations l10n) {
    final name = _name.text.trim();
    if (name.isEmpty) return null;
    if (!isCustomizationName(name)) return l10n.customizeNameInvalid;
    if (widget.taken.contains(name)) return l10n.customizeNameTaken;
    return null;
  }

  /// A note, not a [_problem]: the name works, but not everywhere.
  String? _note(AppLocalizations l10n) {
    final name = _name.text.trim();
    if (name.isEmpty || followsOfficialNaming(widget.kind, name)) return null;
    return l10n.customizeNameUnofficial;
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty || _problem(context.l10n) != null) return;
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final problem = _problem(l10n);
    final note = problem == null ? _note(l10n) : null;
    return IdeModal(
      maxWidth: 400,
      title: widget.title,
      actions: [
        _Button(label: l10n.commonCancel, onTap: () => Navigator.pop(context)),
        _Button(
          label: l10n.customizeCreate,
          primary: true,
          onTap: _name.text.trim().isEmpty || problem != null ? null : _submit,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            autocorrect: false,
            onSubmitted: (_) => _submit(),
            style: TextStyle(color: colors['input.foreground'], fontSize: 13),
            cursorColor: AppColors.text,
            decoration: InputDecoration(
              isDense: true,
              hintText: l10n.customizeNameHint,
              hintStyle: TextStyle(
                color: colors['input.placeholderForeground'],
                fontSize: 13,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 9,
              ),
              filled: true,
              fillColor: colors['input.background'],
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(
                  color: problem == null
                      ? AppColors.borderStrong
                      : colors['inputValidation.errorBorder'],
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(
                  color: problem == null
                      ? colors['focusBorder']
                      : colors['inputValidation.errorBorder'],
                ),
              ),
            ),
          ),
          if (problem != null || note != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                problem ?? note!,
                style: TextStyle(
                  color: problem != null
                      ? colors['errorForeground']
                      : AppColors.textMuted,
                  fontSize: 11.5,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
