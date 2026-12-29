import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';

import '../base/smooth_scroll.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../ide/file_service.dart' show readFileBytes;
import '../ide/ide_code_editor.dart';
import '../ide/ide_dialog.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_spinning.dart';
import '../ide/ide_switch.dart';
import '../ide/markdown/markdown_preview.dart';
import '../kernel/extension_switches.dart';
import '../l10n/l10n.dart';
import '../platform/app_platform.dart';
import '../remote/remote_location.dart';
import '../settings/pages/settings_widgets.dart'
    show
        SettingsCard,
        SettingsColors,
        SettingsFolding,
        SettingsGroup,
        SettingsSegmented,
        SettingsSwitchRow,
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
import '../workspace/workspace_page_header.dart'
    show SearchQueryDebouncer, WorkspaceWidthBuilder;
import 'agent_plugins_pane.dart';
import 'customization_store.dart';
import 'customizations.dart';
import 'mcp_probe.dart';
import 'plugins_view.dart' show CompactSearchField;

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

const _browseKinds = [
  CustomizationKind.skills,
  CustomizationKind.mcps,
  CustomizationKind.subagents,
  CustomizationKind.rules,
  CustomizationKind.memory,
  CustomizationKind.commands,
  CustomizationKind.hooks,
];

/// Claude Code's customizations, in place of the chat: a centered responsive
/// browse grid grouped by scope, drilling into a single-column detail view for
/// markdown editing or MCP server status and tool switches.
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
    this.onSignInMcp,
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

  /// Signs in to an MCP server needing it, as the `/mcp` panel does: the
  /// page to open, if any. None: no inline sign-in.
  final Future<Uri?> Function(String name)? onSignInMcp;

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

  /// Opens an MCP server's sign-in page in the browser; replaceable under
  /// test.
  @visibleForTesting
  static Future<bool> Function(String target) openLink = openExternal;

  @override
  State<CustomizeView> createState() => CustomizeViewState();
}

class CustomizeViewState extends State<CustomizeView> {
  static CustomizationKind _normalizeKind(CustomizationKind kind) =>
      kind == CustomizationKind.plugins ? CustomizationKind.skills : kind;

  late CustomizationKind _kind = _normalizeKind(widget.kind);
  late Project? _project = widget.project;
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final SearchQueryDebouncer _search;
  final _scroll = SmoothScrollController();

  List<Customization>? _items;
  Object? _error;
  int _generation = 0;
  bool _browseScrolled = false;
  double _savedScrollTop = 0;

  /// The item currently open in the secondary detail view; null while browsing.
  Customization? _open;
  GlobalKey<_CustomizationDetailState> _detailKey = GlobalKey();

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
    _scroll.addListener(_onBrowseScroll);
    HardwareKeyboard.instance.addHandler(_handleKey);
    ExtensionSwitches.changes?.addListener(_switchesChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CustomizeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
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

  String? get _projectPath => switch (_project) {
    final project? => RemoteLocation.pathOf(project.path),
    null => null,
  };

  p.Context get _paths => widget.store.paths;

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    ExtensionSwitches.changes?.removeListener(_switchesChanged);
    _scroll
      ..removeListener(_onBrowseScroll)
      ..dispose();
    _search.dispose();
    _searchFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onBrowseScroll() {
    final next = _scroll.hasClients && _scroll.offset > 6;
    if (next != _browseScrolled && mounted) {
      setState(() => _browseScrolled = next);
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        _open != null ||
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
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    _searchFocus.requestFocus();
    return true;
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
      _detailKey = GlobalKey();
      _savedScrollTop = 0;
      _browseScrolled = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _load();
  }

  Future<bool> _confirmLeaveOpen() async {
    final detail = _detailKey.currentState;
    if (detail == null) return true;
    return detail.confirmLeave();
  }

  Future<void> _selectItem(Customization item) async {
    if (_open case final current? when _sameItem(current, item)) return;
    if (!await _confirmLeaveOpen()) return;
    if (!mounted) return;
    if (_open == null && _scroll.hasClients) {
      _savedScrollTop = _scroll.offset;
    }
    setState(() {
      _open = item;
      _detailKey = GlobalKey();
    });
  }

  void _closeDetail() {
    setState(() {
      _open = null;
      _detailKey = GlobalKey();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo(_savedScrollTop.clamp(0.0, max));
    });
    unawaited(_load());
  }

  List<CustomizationScope> _scopesFor(CustomizationKind kind) => [
    if (kind == CustomizationKind.plugins)
      CustomizationScope.plugin
    else if (kind == CustomizationKind.memory)
      ?(_project == null ? null : CustomizationScope.project)
    else ...[
      CustomizationScope.user,
      if (_project != null) ...[
        CustomizationScope.project,
        if (kind == CustomizationKind.rules ||
            kind == CustomizationKind.mcps ||
            kind == CustomizationKind.hooks)
          CustomizationScope.local,
      ],
      if (kind == CustomizationKind.skills || kind == CustomizationKind.mcps)
        CustomizationScope.synced,
      if (kind == CustomizationKind.skills) CustomizationScope.plugin,
    ],
  ];

  Future<void> _load() async {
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
            _open = null;
          }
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

  final Map<String, McpProbeResult> _probes = {};
  final Map<String, int> _probing = {};
  int _probeCount = 0;

  /// Servers whose sign-in is under way, by [_probeKey].
  final Set<String> _signingIn = {};

  /// Why signing in to each failed, by [_probeKey], until tried again.
  final Map<String, String> _signInErrors = {};

  String _probeKey(Customization item) =>
      jsonEncode([item.scope.name, item.name, item.server, _projectPath]);

  bool _probeable(Customization item) =>
      item.kind == CustomizationKind.mcps &&
      item.server != null &&
      item.enabled != false &&
      widget.store.isLocal &&
      CustomizeView.mcpProber != null;

  McpProbeResult? _statusOf(Customization item) {
    if (item.kind != CustomizationKind.mcps) return null;
    if (item.enabled == false) return McpProbeResult.disabled;
    if (!_probeable(item)) return null;
    return _probes[_probeKey(item)] ?? McpProbeResult.checking;
  }

  void _probeNew() {
    if (_kind != CustomizationKind.mcps) return;
    for (final item in _items ?? const <Customization>[]) {
      if (_probeable(item) && !_probing.containsKey(_probeKey(item))) {
        unawaited(_probe(item));
      }
    }
  }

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
    setState(() {
      _probes[key] = result;
      if (result.status != McpProbeStatus.needsAuth) {
        _signInErrors.remove(key);
      }
    });
  }

  void _probeAll(Iterable<Customization> items) {
    for (final item in items) {
      unawaited(_probe(item));
    }
  }

  /// Signs in to [item]'s server as `/mcp` does, then asks it again.
  Future<void> _signIn(Customization item) async {
    final signIn = widget.onSignInMcp;
    if (signIn == null) return;
    final key = _probeKey(item);
    if (_signingIn.contains(key)) return;
    final l10n = context.l10n;
    setState(() {
      _signingIn.add(key);
      _signInErrors.remove(key);
    });
    String? error;
    try {
      final page = await signIn(item.name);
      if (page == null) {
        error = l10n.mcpSignInUnavailable;
      } else if (!await CustomizeView.openLink(page.toString())) {
        error = l10n.mcpSignInOpenFailed;
      }
    } on Object catch (e) {
      error = l10n.mcpSignInFailed('$e');
    }
    if (!mounted) return;
    setState(() {
      _signingIn.remove(key);
      if (error != null) _signInErrors[key] = error;
    });
    if (error == null) await _probe(item);
  }

  // --- Switches -----------------------------------------------------------

  ExtensionSwitches? _switched;
  ExtensionSwitches get _switches => _switched ?? ExtensionSwitches.current();

  bool _isSwitchableKind(CustomizationKind kind) =>
      kind == CustomizationKind.skills || kind == CustomizationKind.mcps;

  bool _isEnabled(Customization item) => switch (item.kind) {
    CustomizationKind.mcps => _switches.serverEnabled(item.name),
    CustomizationKind.skills => _switches.skillEnabled(item.name),
    _ => true,
  };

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

  Widget? _switchOf(Customization item, {double height = 18}) {
    if (!_isSwitchableKind(item.kind) || item.unreachable) return null;
    // Synthetic whole-file editors (e.g. "Edit .mcp.json") have no toggle.
    if (item.kind == CustomizationKind.mcps &&
        item.server == null &&
        item.editable) {
      return null;
    }
    final switches = _switches;
    final l10n = context.l10n;
    final on = _isEnabled(item);
    return IdeHover(
      message: on ? l10n.mcpDisable : l10n.mcpEnable,
      child: IdeSwitch(
        value: on,
        height: height,
        semanticLabel: item.name,
        onChanged: (enabled) => unawaited(
          _switch(
            item.kind == CustomizationKind.mcps
                ? switches.withServer(item.name, enabled)
                : switches.withSkills([item.name], enabled),
          ),
        ),
      ),
    );
  }

  Set<String> _takenNames(CustomizationScope scope) => {
    for (final item in _items ?? const <Customization>[])
      if (item.scope == scope && item.removePath != null)
        p.basenameWithoutExtension(
          item.kind == CustomizationKind.skills ? item.removePath! : item.path,
        ),
  };

  Future<void> _create({
    CustomizationScope initialScope = CustomizationScope.user,
  }) async {
    final l10n = context.l10n;
    final result =
        await showIdeModal<({String name, CustomizationScope scope})>(
          context,
          builder: (context) => _NameDialog(
            kind: _kind,
            title: l10n.customizeNewTitle(_kind.label(l10n)),
            initialScope: initialScope,
            projectName: _project?.name,
            takenFor: _takenNames,
          ),
        );
    if (result == null || !mounted) return;
    try {
      final path = await widget.store.create(
        _kind,
        result.scope,
        result.name,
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
      _closeDetail();
      return;
    }
    await _load();
  }

  void _clearSearch() {
    _search.clear();
    setState(() {});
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

  String _configName(CustomizationScope scope) => switch ((_kind, scope)) {
    (CustomizationKind.mcps, _) => '.mcp.json',
    (_, CustomizationScope.local) => 'settings.local.json',
    _ => 'settings.json',
  };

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

  List<SidebarMenuItem> _menu(Customization item, {bool opened = false}) {
    final l10n = context.l10n;
    final local = widget.store.isLocal;
    return [
      if (!opened && !item.unreachable)
        SidebarMenuItem(
          l10n.customizeEdit,
          icon: Icons.edit_outlined,
          onSelected: () => unawaited(_selectItem(item)),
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
          onSelected: () => unawaited(_selectItem(item)),
        ),
      ],
      if (widget.onOpenFile case final open?
          when item.editable && local && !item.unreachable)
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
      if (item.path.isNotEmpty)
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
                      style: SettingsText.description.copyWith(fontSize: 13),
                    ),
                  )
                : switch (_open) {
                    final open? => _CustomizationDetail(
                      key: _detailKey,
                      item: open,
                      store: widget.store,
                      onBack: _closeDetail,
                      onSaved: () => unawaited(_load()),
                      onOpenFile: widget.store.isLocal
                          ? widget.onOpenFile
                          : null,
                      headerToggle: _switchOf(open, height: 22),
                      menu: () => _menu(open, opened: true),
                      status: _statusOf(open),
                      onTest: _probeable(open)
                          ? () => unawaited(_probe(open))
                          : null,
                      onSignIn: widget.onSignInMcp == null || !_probeable(open)
                          ? null
                          : () => unawaited(_signIn(open)),
                      signingIn: _signingIn.contains(_probeKey(open)),
                      signInError: _signInErrors[_probeKey(open)],
                      serverEnabled: open.kind == CustomizationKind.mcps
                          ? _switches.serverEnabled(open.name)
                          : true,
                      switches: _switches,
                      onToggleTool: (tool, enabled) => unawaited(
                        _switch(_switches.withTool(open.name, tool, enabled)),
                      ),
                    ),
                    null => _buildBrowse(l10n),
                  },
          ),
        ),
      ],
    );
  }

  Widget _onIsland(Widget child) => switch (widget.island) {
    final color? => Island(color: color, child: child),
    null => child,
  };

  Widget _buildTitleBar(AppLocalizations l10n) => TitleBarDoubleClick(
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

  Widget _buildBrowse(AppLocalizations l10n) {
    final items = _shown;
    final allItems = _items;
    final searching = _search.text.trim().isNotEmpty;
    final scopes = _scopesFor(_kind);

    return WorkspaceWidthBuilder(
      builder: (context, side, width) {
        final contentWidth = width - side * 2;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildBrowseHeader(l10n, width: contentWidth, side: side),
            Expanded(
              child: ScrollEdgeFade(
                fadeLength: 24,
                repaint: _scroll,
                child: CustomScrollView(
                  controller: _scroll,
                  slivers: [
                    if (allItems != null && searching && items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.customizeNoMatches,
                                style: SettingsText.description.copyWith(
                                  fontSize: 13,
                                  color: SettingsColors.textTertiary,
                                ),
                              ),
                              const SizedBox(height: 10),
                              _QuietLink(
                                label: l10n.pluginsClearSearch,
                                accent: true,
                                onTap: _clearSearch,
                              ),
                            ],
                          ),
                        ),
                      )
                    else if (allItems != null) ...[
                      for (final scope in scopes)
                        ..._buildScopeSlivers(
                          l10n,
                          scope,
                          [
                            for (final item in items)
                              if (item.scope == scope) item,
                          ],
                          side: side,
                          searching: searching,
                        ),
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 72)),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBrowseHeader(
    AppLocalizations l10n, {
    required double width,
    required double side,
  }) {
    final compact = width < 680;
    final narrow = width < 440;
    final project = _project;
    final probeable = [
      for (final item in _items ?? const <Customization>[])
        if (_probeable(item)) item,
    ];
    final anyChecking = probeable.any(
      (item) => _statusOf(item)?.status == McpProbeStatus.checking,
    );

    final title = Text(
      l10n.sidebarCustomize,
      style: SettingsText.title.copyWith(
        fontSize: 20,
        letterSpacing: -0.4,
        height: 1.2,
      ),
    );

    final scopePicker = SidebarMenu(
      width: 228,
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
      builder: (context, menu) => _ScopePill(
        label: project == null
            ? l10n.customizeUserOnly
            : '${l10n.customizeScopeUser} + ${project.name}',
        open: menu.isOpen,
        onTap: menu.open,
      ),
    );

    final Widget? cta = switch (_kind) {
      final k when k.creatable => PluginPillButton(
        label: l10n.customizeNew,
        icon: Codicons.add,
        primary: true,
        iconOnly: narrow,
        tooltip: narrow ? l10n.customizeNewTitle(k.label(l10n)) : null,
        onTap: () => unawaited(_create()),
      ),
      CustomizationKind.mcps when probeable.isNotEmpty => PluginPillButton(
        label: l10n.mcpTestAll,
        icon: Codicons.refresh,
        spinning: anyChecking,
        iconOnly: narrow,
        tooltip: narrow ? l10n.mcpTestAll : null,
        onTap: anyChecking ? null : () => _probeAll(probeable),
      ),
      CustomizationKind.hooks => PluginPillButton(
        label: l10n.customizeEditFile(_configName(CustomizationScope.user)),
        icon: Codicons.edit,
        iconOnly: narrow,
        tooltip: narrow
            ? l10n.customizeEditFile(_configName(CustomizationScope.user))
            : null,
        onTap: () => unawaited(_openConfig(CustomizationScope.user)),
      ),
      _ => null,
    };

    final search = CompactSearchField(
      controller: _query,
      focusNode: _searchFocus,
      placeholder: l10n.customizeSearchKind(_kind.label(l10n)),
      expand: compact,
      onSubmit: _search.flush,
      onClear: _clearSearch,
    );

    final leftGroup = Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [title, scopePicker],
    );

    final topRow = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              leftGroup,
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: search),
                  if (cta != null) ...[const SizedBox(width: 8), cta],
                ],
              ),
            ],
          )
        : Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [
              leftGroup,
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [search, ?cta],
              ),
            ],
          );

    final tabs = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SettingsSegmented<CustomizationKind>(
        value: _kind,
        options: [
          for (final kind in _browseKinds)
            (value: kind, label: kind.label(l10n)),
        ],
        onChanged: show,
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: EdgeInsets.fromLTRB(side, 20, side, 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: _browseScrolled
                ? SettingsColors.divider
                : Colors.transparent,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          topRow,
          const SizedBox(height: 12),
          Align(alignment: AlignmentDirectional.centerStart, child: tabs),
          if (_error case final error?) ...[
            const SizedBox(height: 10),
            Text(
              l10n.customizeLoadFailed('$error'),
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildScopeSlivers(
    AppLocalizations l10n,
    CustomizationScope scope,
    List<Customization> items, {
    required double side,
    required bool searching,
  }) {
    final creatable =
        _kind.creatable &&
        (scope == CustomizationScope.user ||
            scope == CustomizationScope.project);
    final configurable = _kind.configuredIn(scope);
    final shownEmpty =
        creatable ||
        configurable ||
        _kind == CustomizationKind.memory ||
        (_kind == CustomizationKind.mcps && scope != CustomizationScope.synced);
    if (items.isEmpty && (searching || !shownEmpty)) return const [];

    final heading =
        (scope == CustomizationScope.project ||
                scope == CustomizationScope.local) &&
            _project != null
        ? '${scope.label(l10n)} · ${_project!.name}'
        : scope.label(l10n);

    final Widget? trailing =
        configurable &&
            !(_kind == CustomizationKind.hooks &&
                scope == CustomizationScope.user)
        ? _QuietLink(
            label: l10n.customizeEditFile(_configName(scope)),
            onTap: () => unawaited(_openConfig(scope)),
          )
        : null;

    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side + 4, 22, side + 2, 10),
        sliver: SliverToBoxAdapter(
          child: PluginSectionHeading(
            title: heading,
            count: items.length,
            trailing: trailing,
          ),
        ),
      ),
      if (items.isEmpty)
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: side),
          sliver: SliverToBoxAdapter(
            child: SettingsCard(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: SelectableText(
                    _emptyText(l10n, scope),
                    style: SettingsText.description.copyWith(
                      color: SettingsColors.textTertiary,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        )
      else
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: side),
          sliver: SliverGrid(
            gridDelegate: pluginGridDelegate(),
            delegate: SliverChildBuilderDelegate(
              (context, i) => _buildCard(l10n, items[i]),
              childCount: items.length,
            ),
          ),
        ),
    ];
  }

  Widget _buildCard(AppLocalizations l10n, Customization item) {
    final switchable = _isSwitchableKind(item.kind) && !item.unreachable;
    final muted = item.unreachable || (switchable && !_isEnabled(item));
    final card = PluginGridCard(
      title: item.name,
      description: item.unreachable
          ? l10n.customizeLinkUnreachable
          : item.description,
      descriptionColor: item.unreachable
          ? themeColors['list.warningForeground']
          : null,
      muted: muted,
      fallbackIcon: item.kind.icon,
      trailing: _switchOf(item),
      onTap: () => unawaited(_selectItem(item)),
    );
    final menuItems = _menu(item);
    if (menuItems.isEmpty) return card;
    return SidebarMenu(
      items: () => _menu(item),
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menuState) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: (details) => menuState.open(details.globalPosition),
        child: card,
      ),
    );
  }
}

class _ScopePill extends StatelessWidget {
  const _ScopePill({
    required this.label,
    required this.open,
    required this.onTap,
  });

  final String label;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: hovered || open ? SettingsColors.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Codicons.folder,
              size: 13,
              color: hovered || open
                  ? SettingsColors.textPrimary
                  : SettingsColors.textTertiary,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SettingsText.label.copyWith(
                  fontSize: 12.5,
                  color: hovered || open
                      ? SettingsColors.textPrimary
                      : SettingsColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Codicons.chevronDown,
              size: 11.5,
              color: SettingsColors.textTertiary,
            ),
          ],
        ),
      ),
    ),
  );
}

class _QuietLink extends StatelessWidget {
  const _QuietLink({
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: !accent && hovered ? SettingsColors.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: accent
                ? themeColors['textLink.foreground']
                : hovered
                ? SettingsColors.textPrimary
                : SettingsColors.textTertiary,
            decoration: accent && hovered ? TextDecoration.underline : null,
            decorationColor: themeColors['textLink.foreground'],
          ),
        ),
      ),
    ),
  );
}

// =============================================================================
// Detail View (Markdown / Code / MCP Server)
// =============================================================================

class _CustomizationDetail extends StatefulWidget {
  const _CustomizationDetail({
    super.key,
    required this.item,
    required this.store,
    required this.onBack,
    required this.menu,
    required this.serverEnabled,
    required this.switches,
    required this.onToggleTool,
    this.onSaved,
    this.onOpenFile,
    this.headerToggle,
    this.status,
    this.onTest,
    this.onSignIn,
    this.signingIn = false,
    this.signInError,
  });

  final Customization item;
  final CustomizationStore store;
  final VoidCallback onBack;
  final VoidCallback? onSaved;
  final List<SidebarMenuItem> Function() menu;
  final ValueChanged<String>? onOpenFile;
  final Widget? headerToggle;
  final McpProbeResult? status;
  final VoidCallback? onTest;
  final VoidCallback? onSignIn;
  final bool signingIn;
  final String? signInError;
  final bool serverEnabled;
  final ExtensionSwitches switches;
  final void Function(String tool, bool enabled) onToggleTool;

  @override
  State<_CustomizationDetail> createState() => _CustomizationDetailState();
}

class _CustomizationDetailState extends State<_CustomizationDetail> {
  final EditorSurfaceController _text = EditorSurfaceController();
  final FocusNode _focus = FocusNode(debugLabel: 'customization editor');

  String? _saved;
  Object? _error;
  bool _justSaved = false;
  bool _missing = false;
  bool _source = false;
  bool _logOpen = true;
  late bool _configOpen = widget.item.editable;

  late final bool _markdown = isMarkdownPath(widget.item.path);

  Customization get _item => widget.item;
  bool get _isMcpServer =>
      _item.kind == CustomizationKind.mcps &&
      (_item.server != null || !_item.editable);
  bool get _dirty => _saved != null && _text.document.text != _saved;
  bool get _savable => _item.editable && (_dirty || _missing);

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      if (_justSaved && _dirty) _justSaved = false;
      if (mounted) setState(() {});
    });
    if (_item.unreachable) return;
    if (_item.detail case final detail? when !_item.editable) {
      _load(detail);
    } else if (_item.path.isNotEmpty) {
      unawaited(_read());
    }
  }

  @override
  void didUpdateWidget(_CustomizationDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status?.status != McpProbeStatus.failed &&
        widget.status?.status == McpProbeStatus.failed) {
      _logOpen = true;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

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

  Widget _overflowButton(AppLocalizations l10n) => SidebarMenu(
    items: widget.menu,
    placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
    builder: (context, menu) => IdeActionButton(
      icon: Codicons.ellipsis,
      tooltip: l10n.sidebarMoreActions,
      onPressed: menu.open,
    ),
  );

  Widget _buildBarTrailing(AppLocalizations l10n) {
    final menuItems = widget.menu();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_item.editable && (_dirty || _justSaved)) ...[
          Text(
            _dirty ? l10n.customizeUnsaved : l10n.customizeSaved,
            style: SettingsText.description.copyWith(
              color: _dirty
                  ? themeColors['list.warningForeground']
                  : AppColors.added,
            ),
          ),
          const SizedBox(width: 8),
        ],
        if (_savable) ...[
          if (_dirty) ...[
            PluginPillButton(
              label: l10n.customizeRevert,
              compact: true,
              onTap: _revert,
            ),
            const SizedBox(width: 6),
          ],
          PluginPillButton(
            label: l10n.customizeSave,
            primary: true,
            compact: true,
            onTap: () => unawaited(_save()),
          ),
          const SizedBox(width: 8),
        ],
        if (!_isMcpServer && _markdown && !_item.unreachable) ...[
          SettingsSegmented<bool>(
            value: _source,
            options: [
              (value: false, label: l10n.markdownShowPreview),
              (value: true, label: l10n.markdownShowSource),
            ],
            onChanged: (next) => setState(() => _source = next),
          ),
          const SizedBox(width: 6),
        ],
        if (menuItems.isNotEmpty) _overflowButton(l10n),
      ],
    );
  }

  Widget _codeWell({double? height}) {
    final editor = IdeCodeEditor(
      controller: _text,
      path: _item.path,
      focusNode: _focus,
      readOnly: !_item.editable,
      background: Colors.transparent,
      glyphMargin: false,
    );
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(4, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.code,
        borderRadius: BorderRadius.circular(12),
        border: ThemeSurfaceStyle.subtleOutlineBorder(
          context,
          fallback: SettingsColors.divider,
        ),
      ),
      child: editor,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saveShortcut = AppPlatform.isMacOS
        ? const SingleActivator(LogicalKeyboardKey.keyS, meta: true)
        : const SingleActivator(LogicalKeyboardKey.keyS, control: true);

    return CallbackShortcuts(
      bindings: {saveShortcut: () => unawaited(_save())},
      child: _isMcpServer ? _buildMcpDetail(l10n) : _buildDocumentDetail(l10n),
    );
  }

  Widget _buildDocumentDetail(AppLocalizations l10n) {
    final readOnlyNote = !_item.editable && !_item.unreachable
        ? switch (_item.scope) {
            CustomizationScope.synced => l10n.customizeSyncedReadOnly,
            _ => l10n.customizeReadOnly,
          }
        : null;
    final local = widget.store.isLocal;
    final open = widget.onOpenFile;

    return PluginDetailFrame(
      title: _item.name,
      backLabel: _item.kind.label(l10n),
      fallbackIcon: _item.kind.icon,
      onBack: () => unawaited(_back()),
      trailing: _buildBarTrailing(l10n),
      body: (context, side) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, 0, side, 0),
            child: PluginDetailHero(
              title: _item.name,
              fallbackIcon: _item.kind.icon,
              subtitle: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_item.path.isNotEmpty)
                    IdeHover(
                      message: l10n.workspaceCopyPath,
                      child: HoverBuilder(
                        cursor: SystemMouseCursors.click,
                        builder: (context, hovered) => GestureDetector(
                          onTap: () => unawaited(
                            Clipboard.setData(ClipboardData(text: _item.path)),
                          ),
                          child: Text(
                            _item.path,
                            style: SettingsText.path.copyWith(
                              color: hovered
                                  ? SettingsColors.textPrimary
                                  : SettingsColors.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (readOnlyNote != null)
                    IdeHover(
                      message: readOnlyNote,
                      child: Text(
                        '· ${l10n.customizeReadOnlyShort} (${_item.scope.label(l10n)})',
                        style: SettingsText.description.copyWith(
                          color: SettingsColors.textTertiary,
                        ),
                      ),
                    ),
                ],
              ),
              trailing: [?widget.headerToggle],
            ),
          ),
          Container(
            height: 1,
            margin: EdgeInsets.symmetric(horizontal: side),
            color: SettingsColors.divider,
          ),
          if (_error case final error?)
            Padding(
              padding: EdgeInsets.fromLTRB(side + 4, 12, side, 0),
              child: Text(
                _saved == null
                    ? l10n.customizeLoadFailed('$error')
                    : l10n.customizeSaveFailed('$error'),
                style: SettingsText.description.copyWith(
                  color: themeColors['errorForeground'],
                ),
              ),
            ),
          if (_item.unreachable)
            Padding(
              padding: EdgeInsets.fromLTRB(side, 20, side, 0),
              child: SettingsCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Codicons.warning,
                          size: 15,
                          color: themeColors['list.warningForeground'],
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.customizeLinkUnreachable,
                            style: SettingsText.description.copyWith(
                              color: SettingsColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else
            Expanded(
              child: _markdown && !_source
                  ? ScrollEdgeFade(
                      fadeLength: 24,
                      child: IdeMarkdownPreview(
                        path: _item.path,
                        model: _text.document,
                        readOnly: !_item.editable,
                        readBytes: local
                            ? readFileBytes
                            : (path) => Future.error(UnsupportedError(path)),
                        pathContext: local ? p.context : widget.store.paths,
                        onEdited: _text.syncFromDocument,
                        background: Colors.transparent,
                        padding: EdgeInsets.fromLTRB(
                          side + 4,
                          20,
                          side + 4,
                          120,
                        ),
                        showFormatBar: false,
                        onOpenFile: open == null
                            ? null
                            : (path, _) => open(path),
                        onOpenExternal: (uri) =>
                            unawaited(openExternal(uri.toString())),
                      ),
                    )
                  : Padding(
                      padding: EdgeInsets.fromLTRB(side, 16, side, 28),
                      child: _codeWell(),
                    ),
            ),
        ],
      ),
    );
  }

  Widget _buildMcpDetail(AppLocalizations l10n) {
    final status = widget.status;
    final tools = status?.tools;
    final serverOn = widget.serverEnabled;
    final configText = _item.detail ?? _text.document.text;
    final hasConfig = _item.editable || configText.trim().isNotEmpty;

    return PluginDetailFrame(
      title: _item.name,
      backLabel: _item.kind.label(l10n),
      fallbackIcon: Codicons.server,
      onBack: () => unawaited(_back()),
      trailing: _buildBarTrailing(l10n),
      children: [
        PluginDetailHero(
          title: _item.name,
          description: _item.description,
          fallbackIcon: Codicons.server,
          trailing: [?widget.headerToggle],
        ),
        if (_error case final error?) ...[
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 12),
            child: Text(
              _saved == null
                  ? l10n.customizeLoadFailed('$error')
                  : l10n.customizeSaveFailed('$error'),
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
              ),
            ),
          ),
        ],
        if (status != null) ...[
          SettingsGroup(
            title: l10n.mcpConnectionHeading,
            children: [
              _McpStatusRow(status: status, onTest: widget.onTest),
              if (status.status == McpProbeStatus.needsAuth)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.mcpSignInHint,
                              style: SettingsText.description,
                            ),
                          ),
                          if (widget.onSignIn case final onSignIn?) ...[
                            const SizedBox(width: 12),
                            PluginPillButton(
                              label: widget.signingIn
                                  ? l10n.mcpSigningIn
                                  : l10n.mcpSignIn,
                              primary: true,
                              compact: true,
                              spinning: widget.signingIn,
                              onTap: widget.signingIn ? null : onSignIn,
                            ),
                          ],
                        ],
                      ),
                      if (widget.signInError case final error?) ...[
                        const SizedBox(height: 6),
                        Text(
                          error,
                          style: SettingsText.description.copyWith(
                            color: themeColors['errorForeground'],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
          if (status.status == McpProbeStatus.failed ||
              status.log.isNotEmpty) ...[
            const SizedBox(height: 10),
            SettingsFolding(
              title: l10n.mcpLog,
              open: _logOpen,
              onToggle: () => setState(() => _logOpen = !_logOpen),
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 200),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.code,
                      borderRadius: BorderRadius.circular(8),
                      border: ThemeSurfaceStyle.subtleOutlineBorder(
                        context,
                        fallback: SettingsColors.divider,
                      ),
                    ),
                    child: SingleChildScrollView(
                      reverse: true,
                      child: SelectableText(
                        status.log.isEmpty ? l10n.mcpNoLog : status.log,
                        style: AppFonts.uiCodeStyle(11.5).copyWith(
                          color: status.log.isEmpty
                              ? SettingsColors.textTertiary
                              : SettingsColors.textSecondary,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
        if (tools != null && tools.isNotEmpty) ...[
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 8),
            child: PluginSectionHeading(
              title: l10n.mcpToolsHeading,
              count: tools.length,
            ),
          ),
          SettingsCard(
            children: [
              for (final tool in tools)
                SettingsSwitchRow(
                  label: tool.name,
                  description: tool.description.isEmpty
                      ? null
                      : tool.description,
                  value:
                      serverOn &&
                      widget.switches.toolEnabled(_item.name, tool.name),
                  enabled: serverOn,
                  onChanged: (enabled) =>
                      widget.onToggleTool(tool.name, enabled),
                ),
            ],
          ),
        ],
        if (hasConfig) ...[
          const SizedBox(height: 20),
          SettingsFolding(
            title: l10n.pluginsConfigHeading,
            summary: _item.path.isNotEmpty ? _item.path : null,
            open: _configOpen,
            onToggle: () => setState(() => _configOpen = !_configOpen),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_item.editable)
                      _codeWell(height: 260)
                    else
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.code,
                          borderRadius: BorderRadius.circular(8),
                          border: ThemeSurfaceStyle.subtleOutlineBorder(
                            context,
                            fallback: SettingsColors.divider,
                          ),
                        ),
                        child: SelectableText(
                          configText,
                          style: SettingsText.path.copyWith(
                            color: SettingsColors.textSecondary,
                            height: 1.55,
                          ),
                        ),
                      ),
                    if (_item.path.isNotEmpty || !_item.editable) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (_item.path.isNotEmpty)
                            Expanded(
                              child: SelectableText(
                                _item.path,
                                style: SettingsText.path.copyWith(
                                  color: SettingsColors.textQuaternary,
                                  fontSize: 11.2,
                                ),
                              ),
                            ),
                          if (!_item.editable)
                            Text(
                              l10n.customizeReadOnlyShort,
                              style: SettingsText.description.copyWith(
                                color: SettingsColors.textQuaternary,
                                fontSize: 11.5,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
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

  Color get color => switch (status) {
    McpProbeStatus.connected => AppColors.added,
    McpProbeStatus.needsAuth => themeColors['list.warningForeground'],
    McpProbeStatus.failed => themeColors['errorForeground'],
    McpProbeStatus.checking || McpProbeStatus.disabled => AppColors.textFaint,
  };

  IconData get icon => switch (status) {
    McpProbeStatus.connected => Codicons.pass,
    McpProbeStatus.needsAuth => Codicons.warning,
    McpProbeStatus.failed => Codicons.error,
    McpProbeStatus.disabled => Codicons.circleSlash,
    McpProbeStatus.checking => Codicons.loading,
  };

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

class _McpStatusRow extends StatelessWidget {
  const _McpStatusRow({required this.status, this.onTest});

  final McpProbeResult status;
  final VoidCallback? onTest;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reason = status.reason(l10n);
    final server = status.server;
    final checking = status.status == McpProbeStatus.checking;
    final icon = Icon(status.icon, size: 14, color: status.color);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    checking ? IdeSpinning(icon) : icon,
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        status.label(l10n),
                        style: SettingsText.label.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                if (reason != null) ...[
                  const SizedBox(height: 3),
                  SelectableText(
                    reason,
                    style: SettingsText.description.copyWith(
                      color: themeColors['errorForeground'],
                    ),
                  ),
                ] else if (server != null && server.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    server,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SettingsText.description,
                  ),
                ],
              ],
            ),
          ),
          if (onTest case final onTest?) ...[
            const SizedBox(width: 14),
            PluginPillButton(
              label: l10n.mcpTest,
              compact: true,
              spinning: checking,
              onTap: checking ? null : onTest,
            ),
          ],
        ],
      ),
    );
  }
}

/// Asks the name (and, when a project is active, scope) of a new skill,
/// subagent, command or rule.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.kind,
    required this.title,
    required this.initialScope,
    required this.takenFor,
    this.projectName,
  });

  final CustomizationKind kind;
  final String title;
  final CustomizationScope initialScope;
  final String? projectName;
  final Set<String> Function(CustomizationScope scope) takenFor;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final TextEditingController _name = TextEditingController();
  final FocusNode _focus = FocusNode();
  late CustomizationScope _scope = widget.initialScope;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _focus.dispose();
    _name.dispose();
    super.dispose();
  }

  String? _problem(AppLocalizations l10n) {
    final name = _name.text.trim();
    if (name.isEmpty) return null;
    if (!isCustomizationName(name)) return l10n.customizeNameInvalid;
    if (widget.takenFor(_scope).contains(name)) return l10n.customizeNameTaken;
    return null;
  }

  String? _note(AppLocalizations l10n) {
    final name = _name.text.trim();
    if (name.isEmpty || followsOfficialNaming(widget.kind, name)) return null;
    return l10n.customizeNameUnofficial;
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty || _problem(context.l10n) != null) return;
    Navigator.pop(context, (name: name, scope: _scope));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final problem = _problem(l10n);
    final note = problem == null ? _note(l10n) : null;
    return IdeModal(
      maxWidth: 420,
      title: widget.title,
      actions: [
        PluginPillButton(
          label: l10n.commonCancel,
          compact: true,
          onTap: () => Navigator.pop(context),
        ),
        PluginPillButton(
          label: l10n.customizeCreate,
          primary: true,
          compact: true,
          onTap: _name.text.trim().isEmpty || problem != null ? null : _submit,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListenableBuilder(
            listenable: _focus,
            builder: (context, _) {
              final optical = ThemeSurfaceStyle.current != null;
              return OpticalInputSurface.wrap(
                focused: _focus.hasFocus,
                hasError: problem != null,
                borderRadius: BorderRadius.circular(6),
                child: TextField(
                  controller: _name,
                  focusNode: _focus,
                  autofocus: true,
                  autocorrect: false,
                  onSubmitted: (_) => _submit(),
                  style: TextStyle(
                    color: colors['input.foreground'],
                    fontSize: 13,
                  ),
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
                    filled: !optical,
                    fillColor: optical ? null : colors['input.background'],
                    border: optical ? InputBorder.none : null,
                    enabledBorder: optical
                        ? InputBorder.none
                        : OutlineInputBorder(
                            borderRadius: BorderRadius.circular(6),
                            borderSide: BorderSide(
                              color: problem == null
                                  ? AppColors.borderStrong
                                  : colors['inputValidation.errorBorder'],
                            ),
                          ),
                    focusedBorder: optical
                        ? InputBorder.none
                        : OutlineInputBorder(
                            borderRadius: BorderRadius.circular(6),
                            borderSide: BorderSide(
                              color: problem == null
                                  ? colors['focusBorder']
                                  : colors['inputValidation.errorBorder'],
                            ),
                          ),
                  ),
                ),
              );
            },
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
          if (widget.projectName case final projectName?) ...[
            const SizedBox(height: 14),
            Text(l10n.customizeSaveIn, style: SettingsText.heading),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: SettingsSegmented<CustomizationScope>(
                value: _scope,
                options: [
                  (
                    value: CustomizationScope.user,
                    label: l10n.customizeScopeUser,
                  ),
                  (
                    value: CustomizationScope.project,
                    label: '${l10n.customizeScopeProject} ($projectName)',
                  ),
                ],
                onChanged: (next) => setState(() => _scope = next),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
