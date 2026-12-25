import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../base/give_way_row.dart';
import '../base/smooth_scroll.dart';
import '../chat/composer/file_drop.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../icons/brand_logos.dart' show BaoCodeLogo;
import '../ide/ide_commands.dart' show ideUsesMacKeys;
import '../ide/ide_dialog.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_list.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modern_ui.dart';
import '../ide/ide_motion.dart';
import '../keybindings/keybinding_service.dart';
import '../l10n/l10n.dart';
import '../models/auxiliary_model_menu.dart';
import '../models/model_providers.dart';
import '../platform/app_platform.dart';
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../sidebar/sidebar_menu.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/svg_icons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/islands.dart';
import '../workspace/pin_window_button.dart';
import '../workspace/window_controls.dart';
import 'stash_actions.dart'
    show implementStash, stashReferenceOf, stashProjectIcon, stashProjectLabel;
import 'stash_controller.dart';
import 'stash_editor.dart' show StashRefs;
import 'stash_note.dart';
import 'stash_note_editor.dart';
import 'stash_search_palette.dart';
import 'stash_settings.dart';
import 'stash_view.dart' show stashStatusLabel;

/// The top bar's height, matching the conversation window's header.
double get _barHeight => WindowControls.drawsHeader
    ? AppMetrics.headerHeight
    : AppMetrics.titleBarHeight;

/// The stash's floating panel (see docs/stash.md): what the shortcut
/// shows over any app, with a new stash. What is written is kept as it is
/// typed (⌘S writes it at once); ⌘N starts another, ⌘W or Esc (or the
/// shortcut again) closes it. "All" lists every stash beside it, to go on
/// with one.
class StashPanelView extends StatefulWidget {
  const StashPanelView({
    super.key,
    required this.controller,
    required this.viewId,
  });

  final StashController controller;
  final int viewId;

  @override
  State<StashPanelView> createState() => _StashPanelViewState();
}

class _StashPanelViewState extends State<StashPanelView> {
  final GlobalKey<StashNoteEditorState> _editor = GlobalKey();
  final FocusNode _focus = FocusNode(debugLabel: 'stash');

  /// The list of all's: left with the keyboard as a stash opens from it.
  final FocusNode _listFocus = FocusNode(debugLabel: 'stash list');

  StashController get _controller => widget.controller;

  int _presentation = -1;

  /// "Saved" shows in the footer a moment after ⌘S.
  bool _saved = false;
  Timer? _savedTimer;

  /// Guards against stacking multiple Quick Open search modals on rapid ⌘P.
  bool _searchOpen = false;

  /// Narrower than this, there is no room for the list of all: neither it
  /// nor its button shows.
  static const _narrow = 560.0;
  static const _defaultListWidth = 220.0;
  static const _minListWidth = 150.0;
  static const _maxListWidth = 420.0;
  static const _minMainWidth = 300.0;

  /// Matches the main chat window's sidebar slide duration (`workbench.dart`).
  static const _sidebarDuration = Duration(milliseconds: 200);

  /// Sidebar width set by dragging; updating it rebuilds only the column
  /// widths so dragging matches the chat sidebar's feel.
  late final ValueNotifier<double> _listWidth = ValueNotifier(
    _controller.panelListWidth ?? _defaultListWidth,
  );
  bool _dragging = false;
  ({double x, double width})? _dragOrigin;

  /// Keeps the sidebar mounted while sliding shut so the closing animation
  /// matches the chat sidebar, then unmounts it cleanly once width reaches 0.
  bool _sidebarClosing = false;
  bool _wasNarrow = false;

  /// While resizing, the pointer may be far from the border: keep the resize
  /// cursor everywhere and suppress hover flicker underneath.
  static const _resizeCursorLayer = MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
  );

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    _controller.store.addListener(_changed);
    _controller.onHiding = _flush;
    _keepOnTop();
    WindowControls.handleEditCommands(widget.viewId);
    WindowControls.setMenuCommands(widget.viewId, _menuCommand);
    FileDrops.listen(widget.viewId);
    FileDrops.setUnhandledDrop(widget.viewId, (files) {
      final editor = _editor.currentState?.editor;
      if (editor == null) return false;
      unawaited(editor.insertFiles(files));
      return true;
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _controller.store.removeListener(_changed);
    if (_controller.onHiding == _flush) _controller.onHiding = null;
    WindowControls.setMenuCommands(widget.viewId, null);
    FileDrops.setUnhandledDrop(widget.viewId, null);
    _savedTimer?.cancel();
    _listWidth.dispose();
    _focus.dispose();
    _listFocus.dispose();
    super.dispose();
  }

  double _maxWidthFor(double totalWidth) => math.min(
    _maxListWidth,
    math.max(_minListWidth, totalWidth - _minMainWidth),
  );

  double _shownWidthFor(double totalWidth) {
    final max = _maxWidthFor(totalWidth);
    return _listWidth.value.clamp(math.min(_minListWidth, max), max);
  }

  void _endDrag() {
    if (!_dragging && _dragOrigin == null) return;
    _controller.panelListWidth = _listWidth.value;
    setState(() {
      _dragging = false;
      _dragOrigin = null;
    });
  }

  void _resetListWidth() {
    _listWidth.value = _defaultListWidth;
    _controller.panelListWidth = null;
  }

  /// Draggable edge between the sidebar and the island card, matching the
  /// chat sidebar's island resize handle.
  Widget _buildResizeHandle(double totalWidth) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    child: GestureDetector(
      key: const ValueKey('stash-panel-resize-handle'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) => setState(() {
        _dragging = true;
        _dragOrigin = (
          x: details.globalPosition.dx,
          width: _shownWidthFor(totalWidth),
        );
      }),
      onHorizontalDragUpdate: (details) {
        final origin = _dragOrigin;
        if (origin == null) return;
        final max = _maxWidthFor(totalWidth);
        _listWidth.value =
            (origin.width + (details.globalPosition.dx - origin.x)).clamp(
              math.min(_minListWidth, max),
              max,
            );
      },
      onHorizontalDragEnd: (_) => _endDrag(),
      onHorizontalDragCancel: _endDrag,
      onDoubleTap: _resetListWidth,
      child: SizedBox(
        width: IdeModernUI.gap,
        child: Islands.sashLine(dragging: _dragging, axis: Axis.horizontal),
      ),
    ),
  );

  /// Whether the panel was last asked to stay on top.
  bool? _onTop;

  /// The panel over other apps' windows while pinned, as the pin is.
  void _keepOnTop() {
    final pinned = _controller.pinned;
    if (pinned == _onTop) return;
    _onTop = pinned;
    unawaited(WindowControls.setAlwaysOnTop(pinned, viewId: widget.viewId));
  }

  void _changed() {
    if (!mounted) return;
    _keepOnTop();
    setState(() {});
    if (_controller.presentation != _presentation) {
      _presentation = _controller.presentation;
      // Shown again: the keyboard in its text, at its end; unless it was
      // opened from the list, which keeps it (its arrows go on).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_listFocus.hasFocus) return;
        _editor.currentState?.focusEnd();
      });
    }
  }

  Future<void> _flush() async => _editor.currentState?.flush();

  Future<void> _save() async {
    await _flush();
    if (!mounted) return;
    _savedTimer?.cancel();
    setState(() => _saved = true);
    _savedTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _saved = false);
    });
  }

  void _toggleSidebar() {
    final next = !_controller.showAll;
    setState(() => _sidebarClosing = !next);
    _controller.showAll = next;
  }

  void _close() => unawaited(_controller.hide());

  void _new() => unawaited(_controller.startNew());

  /// Says the stash clearly, in the background (see
  /// [StashController.clarify]): what it has written first.
  Future<void> _clarify(int id) async {
    await _flush();
    await _controller.clarify(id);
  }

  /// Carries the stash out in BaoCode (see [implementStash]): its project
  /// and how asked here, the agent made shown in BaoCode's window, the
  /// panel out of its way.
  Future<void> _implement(int id, Rect anchor) async {
    await _flush();
    if (!mounted) return;
    final thread = await implementStash(
      context,
      _controller,
      id,
      anchor: anchor,
    );
    if (thread == null) return;
    await _controller.hide();
    _controller.windows?.showAgent(thread);
  }

  Future<void> _openSearch() async {
    if (_searchOpen || !mounted) return;
    _searchOpen = true;
    try {
      await showStashSearchPalette(
        context,
        controller: _controller,
        onPick: (id) => unawaited(_controller.edit(id)),
      );
    } finally {
      _searchOpen = false;
    }
  }

  /// The panel's own keys (StashPanel.swift sends them, ahead of the app's
  /// menu), Esc among them.
  void _menuCommand(String command) {
    switch (command) {
      case 'baocode.stash.close' || 'workbench.action.closeWindow':
        if (_searchOpen) {
          unawaited(Navigator.of(context).maybePop());
        } else {
          _close();
        }
      case 'baocode.stash.save':
        unawaited(_save());
      case 'baocode.stash.new':
        _new();
      case 'baocode.stash.search':
        unawaited(_openSearch());
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _searchOpen) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final command = AppPlatform.isMacOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (!command || keyboard.isShiftPressed || keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyW) {
      _close();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      unawaited(_save());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyN) {
      _new();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      unawaited(_openSearch());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final note = _controller.editing == null
        ? null
        : _controller.store.byId(_controller.editing!);
    final mac = AppPlatform.isMacOS;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final editor = StashNoteEditor(
      key: _editor,
      store: _controller.store,
      id: _controller.editing,
      generation: _controller.presentation,
      create: (body) => _controller.ensureNote(body: body),
      autofocus: true,
      attachments: true,
      refs: _controller.refs((href) {
        if (StashRefs.stashOf(href) case final id?) {
          unawaited(_controller.edit(id));
        }
      }),
      placeholder: l10n.stashPlaceholder,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
    );
    // Sidebar + right pane over one sidebarSurface backdrop: the sidebar
    // slides in/out identically to the main chat window's sidebar, with the
    // collapse toggle anchored at top-left and note actions + pin/close in
    // the right top bar above the island.
    final style = ThemeSurfaceStyle.current;
    final layout = LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < _narrow;
        if (narrow != _wasNarrow) {
          _wasNarrow = narrow;
          _sidebarClosing = false;
        }
        final showAll = _controller.showAll;
        final showSidebar = showAll && !narrow;
        final keepSidebar = showSidebar || (_sidebarClosing && !narrow);
        final slideDuration = _dragging ? Duration.zero : _sidebarDuration;
        final islandRadius = BorderRadius.circular(Islands.radius);
        final islandContent = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: editor),
            _Footer(
              status: _saved ? l10n.stashSaved : null,
              hints: [
                (mac ? '⌘S' : 'Ctrl+S', l10n.stashHintSave),
                (mac ? '⌘N' : 'Ctrl+N', l10n.stashHintNew),
                (mac ? '⌘W' : 'Ctrl+W', l10n.stashHintClose),
              ],
            ),
          ],
        );
        final island = AnimatedPadding(
          duration: slideDuration,
          curve: Curves.easeOutCubic,
          // 1px top inset keeps ThicknessBorderDecoration's 0.5px outer
          // top hairline clear of the top bar edge.
          padding: EdgeInsets.fromLTRB(
            showSidebar ? 0 : Islands.gap,
            1,
            Islands.gap,
            Islands.gap,
          ),
          child: style != null
              ? OpticalHoverRim(
                  scale: SpecularScale.surface,
                  borderRadius: islandRadius,
                  enabled: !themeColors.highContrast,
                  isolateRepaints: false,
                  showStaticRim: true,
                  showTopHighlight: true,
                  outsetShadows: themeColors.highContrast
                      ? null
                      : style.islandShadows,
                  child: OpticalCardSurface(
                    style: style,
                    frosted: true,
                    borderRadius: islandRadius,
                    child: islandContent,
                  ),
                )
              : DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: ThicknessBorderDecoration.fromSurface(
                    color: AppColors.code,
                    borderRadius: Islands.radius,
                    isDark: isDark,
                    paintFill: false,
                  ),
                  child: ClipRRect(
                    borderRadius: islandRadius,
                    child: ColoredBox(
                      color: AppColors.conversationSurface,
                      child: islandContent,
                    ),
                  ),
                ),
        );
        final main = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TopBar(
              viewId: widget.viewId,
              note: note,
              // Reserve space for the fixed top-left toggle when the
              // sidebar is collapsed in a wide panel.
              leadingReserve: !showSidebar && !narrow ? 28.0 : 0.0,
              slideDuration: slideDuration,
              onNew: showSidebar ? null : _new,
              onSearch: showSidebar ? null : () => unawaited(_openSearch()),
              onClose: _close,
              projectLabel: _projectLabel(note),
              onProject: _pickProject,
              headline: note == null ? '' : _controller.store.headline(note),
              pinned: _controller.pinned,
              onPinned: (pinned) => _controller.pinned = pinned,
              clarify: switch (note) {
                final note? when !note.isBlank => (compact) => _ClarifyPill(
                  clarifying: _controller.clarifying(note.id),
                  failure: _controller.clarifyFailure(note.id),
                  onClarify: () => _clarify(note.id),
                  onCancel: () => _controller.cancelClarify(note.id),
                  compact: compact,
                ),
                _ => null,
              },
              implement: switch (note) {
                final note? when !note.isBlank => (anchor) => unawaited(
                  _implement(note.id, anchor),
                ),
                _ => null,
              },
            ),
            Expanded(child: island),
          ],
        );
        // Built once across the widths a drag goes through (see
        // [_listWidth]).
        final sidebar = keepSidebar
            ? IgnorePointer(
                ignoring: !showSidebar,
                child: FocusScope(
                  canRequestFocus: showSidebar,
                  child: _AllStashes(
                    viewId: widget.viewId,
                    controller: _controller,
                    focusNode: _listFocus,
                    onNew: _new,
                    onSearch: () => unawaited(_openSearch()),
                    onPick: (id) => unawaited(_controller.edit(id)),
                    onEdit: () => _editor.currentState?.focusEnd(),
                    flush: _flush,
                  ),
                ),
              )
            : null;
        final row = ValueListenableBuilder<double>(
          valueListenable: _listWidth,
          builder: (context, _, _) {
            final width = _shownWidthFor(constraints.maxWidth);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedContainer(
                  duration: slideDuration,
                  curve: Curves.easeOutCubic,
                  width: showSidebar ? width : 0,
                  onEnd: () {
                    if (!showSidebar && _sidebarClosing && mounted) {
                      setState(() => _sidebarClosing = false);
                    }
                  },
                  child: ClipRect(
                    child: OverflowBox(
                      // Its edge by the island seen first, as it slides
                      // in, matching the chat sidebar.
                      alignment: Alignment.centerRight,
                      minWidth: width,
                      maxWidth: width,
                      child: sidebar ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      main,
                      if (showSidebar)
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          child: _buildResizeHandle(constraints.maxWidth),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            row,
            if (!narrow)
              Positioned(
                left: 8,
                top: (_barHeight - 22) / 2,
                child: SidebarIconButton(
                  key: const ValueKey('stash-sidebar-toggle'),
                  icon: showSidebar
                      ? Codicons.layoutSidebarLeft
                      : Codicons.layoutSidebarLeftOff,
                  tooltip: showSidebar
                      ? l10n.windowHideSidebar
                      : l10n.windowShowSidebar,
                  size: 22,
                  iconSize: 16,
                  color: IdeActionButton.foreground,
                  onTap: _toggleSidebar,
                ),
              ),
            if (_dragging) _resizeCursorLayer,
          ],
        );
      },
    );
    return IdeMotion(
      lively: true,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: ColoredBox(
          color: AppColors.sidebarSurface,
          child: OpticalAmbientBackdrop(child: layout),
        ),
      ),
    );
  }

  /// The project the stash is about: its own, none until one is picked.
  String? _projectLabel(StashNote? note) {
    final project = note?.project;
    if (project == null) return null;
    for (final known in _controller.workspace.projects) {
      if (known.path == project) {
        return stashProjectLabel(_controller.workspace, known);
      }
    }
    return p.basename(project);
  }

  Future<void> _pickProject(Rect anchor) async {
    final l10n = context.l10n;
    final current = _controller.editing == null
        ? null
        : _controller.store.byId(_controller.editing!)?.project;
    Future<void> set(String? project) async {
      final id = await _controller.ensureNote();
      await _controller.store.update(id, (note) {
        note.project = project;
        note.suggestedProject = project == null ? note.suggestedProject : '';
      }, touch: false);
      await _controller.forge?.projectChanged(id);
    }

    await showIdeMenu(
      context,
      anchor: anchor,
      speedSearch: true,
      iconsInCheckColumn: true,
      entries: [
        IdeMenuAction(
          l10n.stashNoProject,
          checked: current == null,
          onSelected: () => unawaited(set(null)),
        ),
        const IdeMenuSeparator(),
        for (final project in _controller.workspace.projects)
          IdeMenuAction(
            stashProjectLabel(_controller.workspace, project),
            icon: stashProjectIcon(_controller.workspace, project),
            checked: project.path == current,
            onSelected: () => unawaited(set(project.path)),
          ),
      ],
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.viewId,
    required this.note,
    required this.leadingReserve,
    required this.slideDuration,
    required this.onNew,
    required this.onSearch,
    required this.onClose,
    required this.projectLabel,
    required this.onProject,
    required this.headline,
    required this.pinned,
    required this.onPinned,
    this.clarify,
    this.implement,
  });

  final int viewId;
  final StashNote? note;

  /// Horizontal room left for the fixed top-left sidebar toggle when the
  /// sidebar is collapsed in a wide panel.
  final double leadingReserve;
  final Duration slideDuration;

  /// Shown when the sidebar is hidden; while the sidebar is open, New Stash
  /// and Search live inside the sidebar instead.
  final VoidCallback? onNew;
  final VoidCallback? onSearch;
  final VoidCallback onClose;
  final String? projectLabel;
  final void Function(Rect anchor) onProject;
  final String headline;
  final bool pinned;
  final ValueChanged<bool> onPinned;
  final Widget Function(bool compact)? clarify;
  final void Function(Rect anchor)? implement;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final note = this.note;
    final mac = AppPlatform.isMacOS;
    final projectLabel = this.projectLabel;
    Widget project({required bool compact}) => Builder(
      builder: (context) => _PillButton(
        icon: Codicons.folder,
        label: compact ? null : projectLabel ?? l10n.stashNoProject,
        faint: projectLabel == null,
        tooltip: compact
            ? '${l10n.stashProjectTooltip} · '
                  '${projectLabel ?? l10n.stashNoProject}'
            : l10n.stashProjectTooltip,
        onTap: () {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null) return;
          onProject(box.localToGlobal(Offset.zero) & box.size);
        },
      ),
    );
    final implement = this.implement;
    Widget implementPill({required bool compact}) => Builder(
      builder: (context) => _PillButton(
        leading: const BaoCodeLogo(size: 13),
        label: compact ? null : l10n.stashImplementShort,
        tooltip: implement == null
            ? l10n.stashImplementEmpty
            : l10n.stashImplement,
        faint: implement == null,
        onTap: implement == null
            ? null
            : () {
                final box = context.findRenderObject() as RenderBox?;
                if (box == null) return;
                implement(box.localToGlobal(Offset.zero) & box.size);
              },
      ),
    );
    final hasLeadingControls =
        leadingReserve > 0 || onNew != null || onSearch != null;
    final searchTooltip =
        '${l10n.stashSearchPlaceholder}  ${ideUsesMacKeys ? '⌘P' : 'Ctrl+P'}';
    return GestureDetector(
      key: const ValueKey('stash-window-header'),
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => unawaited(
        WindowControls.channelFor(viewId)
            .invokeMethod<void>('dragWindow')
            .catchError((Object _) {}),
      ),
      child: AnimatedPadding(
        duration: slideDuration,
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.fromLTRB(8 + leadingReserve, 0, 8, 0),
        child: SizedBox(
          height: _barHeight,
          // Too narrow, the pills give way to their icons, New's first, then
          // Say Clearly's, the project's, the stash's number, and Implement's
          // words. The pin and close buttons never give way.
          child: GiveWayRow(
            children: [
              if (onNew case final onNew?)
                GiveWay(
                  priority: 1,
                  compact: _PillButton(
                    icon: Codicons.add,
                    tooltip: l10n.stashNewTooltip,
                    onTap: onNew,
                  ),
                  _PillButton(
                    icon: Codicons.add,
                    label: l10n.stashNewButton,
                    tooltip: l10n.stashNewTooltip,
                    onTap: onNew,
                  ),
                ),
              if (onSearch case final onSearch?)
                GiveWay(
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: _PillButton(
                      key: const ValueKey('stash-header-search'),
                      icon: Codicons.search,
                      tooltip: searchTooltip,
                      onTap: onSearch,
                    ),
                  ),
                ),
              GiveWay(
                priority: 4,
                Padding(
                  padding: EdgeInsets.only(left: hasLeadingControls ? 8 : 2),
                  child: Text(
                    note == null ? l10n.stashNew : note.tag,
                    maxLines: 1,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              GiveWay.fill(
                minWidth: 16,
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ),
              if (clarify case final clarify?)
                GiveWay(
                  priority: 2,
                  compact: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: clarify(true),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: clarify(false),
                  ),
                ),
              GiveWay(
                priority: 5,
                compact: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: implementPill(compact: true),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: implementPill(compact: false),
                ),
              ),
              GiveWay(
                priority: 3,
                compact: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: project(compact: true),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: project(compact: false),
                ),
              ),
              GiveWay(
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: PinWindowButton(pinned: pinned, onChanged: onPinned),
                ),
              ),
              GiveWay(
                _PillButton(
                  icon: Codicons.close,
                  tooltip: '${l10n.stashHintClose}  ${mac ? '⌘W' : 'Ctrl+W'}',
                  onTap: onClose,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every stash, beside the one written in, as the explorer lists files:
/// searched and filtered, sorted (or in the order dragged), built as they
/// scroll into view. A click opens one; with Cmd (Ctrl) or Shift, selects
/// more, to drag, delete or change together; the keyboard moves in it.
class _AllStashes extends StatefulWidget {
  const _AllStashes({
    required this.viewId,
    required this.controller,
    required this.focusNode,
    required this.onNew,
    required this.onSearch,
    required this.onPick,
    required this.onEdit,
    required this.flush,
  });

  final int viewId;
  final StashController controller;

  /// The list's, which the panel leaves the keyboard in as a stash opens.
  final FocusNode focusNode;
  final VoidCallback onNew;
  final VoidCallback onSearch;
  final ValueChanged<int> onPick;

  /// Enter, or a double click: the keyboard to the text.
  final VoidCallback onEdit;

  /// Writes what is typed, before the stashes change.
  final Future<void> Function() flush;

  @override
  State<_AllStashes> createState() => _AllStashesState();
}

enum _Shown { all, open, done }

class _StashGroup {
  const _StashGroup({
    required this.id,
    required this.label,
    required this.notes,
    this.icon,
  });

  final String id;
  final String label;
  final List<StashNote> notes;
  final Widget? icon;
}

sealed class _ListEntry {
  const _ListEntry();
}

class _GroupHeaderEntry extends _ListEntry {
  const _GroupHeaderEntry(this.group);

  final _StashGroup group;
}

class _NoteRowEntry extends _ListEntry {
  const _NoteRowEntry(this.note);

  final StashNote note;
}

class _AllStashesState extends State<_AllStashes> {
  final ScrollController _scroll = SmoothScrollController();
  final GlobalKey _listKey = GlobalKey();
  _Shown _shown = _Shown.all;

  /// A project's path, '' for none; null for all.
  String? _project;

  /// Group IDs currently collapsed by the user.
  final Set<String> _collapsedGroups = {};

  /// The rows selected, and the one a Shift click selects from.
  Set<int> _selection = {};
  int? _anchor;

  /// The stash the panel showed when last built: one opened elsewhere is
  /// the selection then.
  int? _editing;

  /// Being dragged; where they would go (before the row at that index).
  List<int>? _dragging;
  int? _dropAt;
  Timer? _autoScroll;

  static const _rowHeight = 28.0;
  static const _groupHeaderHeight = 26.0;
  static const _groupHeaderTopMargin = 4.0;
  // 4px + IdeListRow's 4px horizontal margin = 8px, aligning rows and group
  // headers flush with the 8px inset of the New Stash button above them.
  static const _listPadding = EdgeInsets.fromLTRB(4, 2, 4, 8);

  StashController get _controller => widget.controller;
  StashPanelGrouping get _grouping => _controller.panelGrouping;

  bool get _command {
    final keyboard = HardwareKeyboard.instance;
    return AppPlatform.isMacOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
  }

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_focusChanged);
    _renameFocus.addListener(_renameFocusChanged);
  }

  @override
  void didUpdateWidget(_AllStashes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_focusChanged);
      widget.focusNode.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_focusChanged);
    _autoScroll?.cancel();
    _scroll.dispose();
    _renameText.dispose();
    _renameFocus.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  List<StashNote> _filteredNotes() {
    final store = _controller.store;
    final among = store.notes.where((note) {
      final shown = switch (_shown) {
        _Shown.all => true,
        _Shown.open => note.status != StashStatus.done,
        _Shown.done => note.status == StashStatus.done,
      };
      final project = switch (_project) {
        null => true,
        '' => note.project == null,
        final project => _controller.isAbout(note, project),
      };
      return shown && project;
    });
    final sort = _grouping == StashPanelGrouping.manual
        ? StashSort.manual
        : StashSort.updated;
    return store.sorted(among, sort);
  }

  /// Dragging to reorder is enabled only in flat manual grouping so manual
  /// order never fights project/date/status buckets.
  bool get _canReorder => _grouping == StashPanelGrouping.manual;

  List<_StashGroup> _groupsFor(List<StashNote> notes, AppLocalizations l10n) {
    final pinned = <StashNote>[];
    final rest = <StashNote>[];
    for (final note in notes) {
      (note.pinned ? pinned : rest).add(note);
    }
    final groups = <_StashGroup>[
      if (pinned.isNotEmpty)
        _StashGroup(id: 'pinned', label: l10n.sidebarPinned, notes: pinned),
    ];
    switch (_grouping) {
      case StashPanelGrouping.manual:
        return const [];
      case StashPanelGrouping.project:
        final byProject = <String, List<StashNote>>{};
        for (final note in rest) {
          (byProject[note.project ?? ''] ??= []).add(note);
        }
        final known = {
          for (final project in _controller.workspace.projects)
            project.path: project,
        };
        final keys = byProject.keys.where((k) => k.isNotEmpty).toList()
          ..sort((a, b) {
            final latestA = byProject[a]!.first.updated;
            final latestB = byProject[b]!.first.updated;
            return latestB.compareTo(latestA);
          });
        for (final path in keys) {
          final project = known[path];
          groups.add(
            _StashGroup(
              id: 'project:$path',
              label: project != null
                  ? stashProjectLabel(_controller.workspace, project)
                  : p.basename(path),
              notes: byProject[path]!,
              icon: project != null
                  ? stashProjectIcon(_controller.workspace, project)
                  : Icon(Codicons.folder, size: 13, color: AppColors.textMuted),
            ),
          );
        }
        if (byProject[''] case final unassigned? when unassigned.isNotEmpty) {
          groups.add(
            _StashGroup(
              id: 'project:',
              label: l10n.stashNoProject,
              notes: unassigned,
              icon: Icon(Codicons.folder, size: 13, color: AppColors.textFaint),
            ),
          );
        }
      case StashPanelGrouping.date:
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final todayList = <StashNote>[];
        final yesterdayList = <StashNote>[];
        final weekList = <StashNote>[];
        final olderList = <StashNote>[];
        for (final note in rest) {
          final day = DateTime(
            note.updated.year,
            note.updated.month,
            note.updated.day,
          );
          final days = today.difference(day).inDays;
          if (days <= 0) {
            todayList.add(note);
          } else if (days == 1) {
            yesterdayList.add(note);
          } else if (days <= 7) {
            weekList.add(note);
          } else {
            olderList.add(note);
          }
        }
        for (final (id, label, list) in [
          ('date:today', l10n.sidebarToday, todayList),
          ('date:yesterday', l10n.sidebarYesterday, yesterdayList),
          ('date:week', l10n.sidebarPrevious7Days, weekList),
          ('date:older', l10n.sidebarOlder, olderList),
        ]) {
          if (list.isNotEmpty) {
            groups.add(_StashGroup(id: id, label: label, notes: list));
          }
        }
      case StashPanelGrouping.status:
        for (final status in StashStatus.values) {
          final list = [
            for (final note in rest)
              if (note.status == status) note,
          ];
          if (list.isNotEmpty) {
            groups.add(
              _StashGroup(
                id: 'status:${status.name}',
                label: stashStatusLabel(l10n, status),
                notes: list,
              ),
            );
          }
        }
    }
    return groups;
  }

  static const _groupingOrder = [
    StashPanelGrouping.manual,
    StashPanelGrouping.project,
    StashPanelGrouping.date,
    StashPanelGrouping.status,
  ];

  static IconData _groupingIcon(StashPanelGrouping grouping) =>
      switch (grouping) {
        StashPanelGrouping.project => Icons.folder_outlined,
        StashPanelGrouping.date => Icons.schedule_rounded,
        StashPanelGrouping.status => Icons.radio_button_checked_rounded,
        StashPanelGrouping.manual => Icons.format_list_bulleted_rounded,
      };

  static String _groupingLabel(
    AppLocalizations l10n,
    StashPanelGrouping grouping,
  ) => switch (grouping) {
    StashPanelGrouping.project => l10n.sidebarGroupingProject,
    StashPanelGrouping.date => l10n.sidebarGroupingDate,
    StashPanelGrouping.status => l10n.sidebarGroupingStatus,
    StashPanelGrouping.manual => l10n.stashGroupingDefault,
  };

  static String _groupingByLabel(
    AppLocalizations l10n,
    StashPanelGrouping grouping,
  ) => switch (grouping) {
    StashPanelGrouping.project => l10n.sidebarByProject,
    StashPanelGrouping.date => l10n.sidebarByDate,
    StashPanelGrouping.status => l10n.sidebarByStatus,
    StashPanelGrouping.manual => l10n.stashGroupingDefault,
  };

  // --- Selection ----------------------------------------------------------------

  /// A click: with Shift, selects from the last one clicked; with Cmd
  /// (Ctrl), adds it to the selection or takes it out; else opens it.
  void _click(List<StashNote> notes, StashNote note) {
    widget.focusNode.requestFocus();
    if (HardwareKeyboard.instance.isShiftPressed) {
      _selectRange(notes, note.id);
    } else if (_command) {
      setState(() {
        _anchor = note.id;
        if (!_selection.remove(note.id)) _selection.add(note.id);
      });
    } else {
      _open(note.id);
    }
  }

  void _open(int id) {
    setState(() {
      _selection = {id};
      _anchor = id;
    });
    widget.onPick(id);
  }

  void _selectRange(List<StashNote> notes, int id) {
    final ids = [for (final note in notes) note.id];
    final to = ids.indexOf(id);
    if (to < 0) return;
    var from = _anchor == null ? -1 : ids.indexOf(_anchor!);
    if (from < 0) {
      from = to;
      _anchor = id;
    }
    setState(() {
      _selection = {...ids.sublist(math.min(from, to), math.max(from, to) + 1)};
    });
  }

  /// What the menu, Delete or a drag act on for [note]: the selection when
  /// it is in it, else it alone; as the list shows them.
  List<int> _targets(List<StashNote> notes, StashNote note) {
    if (_selection.length < 2 || !_selection.contains(note.id)) {
      return [note.id];
    }
    return [
      for (final note in notes)
        if (_selection.contains(note.id)) note.id,
    ];
  }

  // --- Keyboard -----------------------------------------------------------------

  /// The explorer's commands this list runs, by their keybindings (the
  /// user's own among them): moving, selecting, opening, renaming,
  /// deleting, copying and pasting as the files are.
  static const _commands = {
    'list.focusDown',
    'list.focusUp',
    'list.focusPageDown',
    'list.focusPageUp',
    'list.focusFirst',
    'list.focusLast',
    'list.expandSelectionDown',
    'list.expandSelectionUp',
    'list.selectAll',
    'list.clear',
    'list.select',
    'list.toggleExpand',
    'filesExplorer.openFilePreserveFocus',
    'renameFile',
    'moveFileToTrash',
    'deleteFile',
    'filesExplorer.copy',
    'filesExplorer.paste',
  };

  /// As the explorer's rows are when they have the keyboard: a file (not
  /// a folder, not the root) that can go to the trash.
  Object? _context(String key) => switch (key) {
    'listFocus' ||
    'filesExplorerFocus' ||
    'foldersViewVisible' ||
    'listSupportsMultiselect' ||
    'explorerResourceMoveableToTrash' => true,
    // Escape takes back a selection of more than one; else it closes the
    // panel.
    'listHasSelectionOrFocus' => _selection.length > 1,
    _ => false,
  };

  KeyEventResult _key(List<StashNote> notes, KeyEvent event) {
    if (event is KeyUpEvent || notes.isEmpty || _renaming != null) {
      return KeyEventResult.ignored;
    }
    final found = KeybindingService.instance.resolveEvent(
      event,
      context: _context,
      canRun: (item) => _commands.contains(item.command),
    );
    if (found is! KeybindingFound) return KeyEventResult.ignored;
    _run(notes, found.command);
    return KeyEventResult.handled;
  }

  void _run(List<StashNote> notes, String command) {
    final ids = [for (final note in notes) note.id];
    final at = ids.indexOf(_editing ?? -1);
    final current = at < 0 ? null : notes[at];
    void move(int to, {bool extend = false}) {
      to = to.clamp(0, ids.length - 1);
      if (extend) {
        _anchor ??= at < 0 ? ids[to] : ids[at];
        _selectRange(notes, ids[to]);
        // The row moved to is the one shown, the selection kept.
        widget.onPick(ids[to]);
      } else {
        _open(ids[to]);
      }
      ideRevealRow(_scroll, to, rowHeight: _rowHeight);
    }

    final page = math.max(
      1,
      ideRowsPerPage(_scroll, rowHeight: _rowHeight) - 1,
    );
    switch (command) {
      case 'list.focusDown':
        move(at < 0 ? 0 : at + 1);
      case 'list.focusUp':
        move(at < 0 ? 0 : at - 1);
      case 'list.focusPageDown':
        move(at + page);
      case 'list.focusPageUp':
        move(at - page);
      case 'list.focusFirst':
        move(0);
      case 'list.focusLast':
        move(ids.length - 1);
      case 'list.expandSelectionDown':
        move(at < 0 ? 0 : at + 1, extend: true);
      case 'list.expandSelectionUp':
        move(at < 0 ? 0 : at - 1, extend: true);
      case 'list.selectAll':
        setState(() => _selection = {...ids});
      case 'list.clear':
        setState(() => _selection = {?_editing});
      case 'list.select':
        widget.onEdit();
      case 'list.toggleExpand' || 'filesExplorer.openFilePreserveFocus':
        if (current != null) _open(current.id);
      case 'renameFile':
        if (current != null) _rename(current);
      case 'moveFileToTrash' || 'deleteFile':
        if (current != null) {
          unawaited(_delete(notes, _targets(notes, current)));
        }
      case 'filesExplorer.copy':
        if (current != null) unawaited(_copy(notes, _targets(notes, current)));
      case 'filesExplorer.paste':
        unawaited(_paste());
    }
  }

  // --- Renaming, copying, pasting -------------------------------------------------

  /// The stash whose title is being typed in its row.
  int? _renaming;
  final TextEditingController _renameText = TextEditingController();
  final FocusNode _renameFocus = FocusNode(debugLabel: 'stash rename');

  /// Its title typed in its row, as a file's name is: Enter keeps it,
  /// Escape (or nothing typed) leaves it as it was.
  void _rename(StashNote note) {
    _renameText
      ..text = _controller.store.headline(note)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.store.headline(note).length,
      );
    setState(() => _renaming = note.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _renameFocus.requestFocus();
    });
  }

  void _renameFocusChanged() {
    // Clicked away: kept, as the explorer keeps a name typed.
    if (!_renameFocus.hasFocus && _renaming != null) _endRename(keep: true);
  }

  void _endRename({required bool keep}) {
    final id = _renaming;
    if (id == null) return;
    final title = _renameText.text.trim();
    setState(() => _renaming = null);
    widget.focusNode.requestFocus();
    final note = _controller.store.byId(id);
    if (!keep || note == null || title == _controller.store.headline(note)) {
      return;
    }
    unawaited(
      _controller.store.update(id, (note) => note.title = title, touch: false),
    );
  }

  /// [ids]' texts, one after another, their pictures and files by where
  /// they are: what a message or another app takes in.
  Future<void> _copy(List<StashNote> notes, List<int> ids) async {
    await widget.flush();
    final store = _controller.store;
    final text = [
      for (final id in ids)
        if (store.byId(id) case final note?) stashReferenceOf(store, note).text,
    ].where((text) => text.isNotEmpty).join('\n\n---\n\n');
    await Clipboard.setData(ClipboardData(text: text));
  }

  /// The clipboard's text as a new stash, shown (as a file pasted in the
  /// explorer is made there).
  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    final note = await _controller.store.create(body: text);
    if (!mounted) return;
    await _controller.edit(note.id);
    if (mounted) _open(note.id);
  }

  // --- Changing them ------------------------------------------------------------

  Future<void> _delete(List<StashNote> notes, List<int> ids) async {
    final l10n = context.l10n;
    final choice = await showIdeDialog(
      context,
      message: ids.length == 1
          ? l10n.stashDeleteOne('#${ids.single}')
          : l10n.stashDeleteMany(ids.length),
      detail: l10n.stashDeleteDetail,
      buttons: [l10n.stashDelete],
    );
    if (choice != 0 || !mounted) return;
    final editing = _controller.editing;
    // The one shown goes: the next one below it (else above) is shown.
    StashNote? next;
    if (editing != null && ids.contains(editing)) {
      final at = notes.indexWhere((note) => note.id == editing);
      next =
          notes.skip(at + 1).where((n) => !ids.contains(n.id)).firstOrNull ??
          notes
              .take(math.max(0, at))
              .where((n) => !ids.contains(n.id))
              .lastOrNull;
      if (next != null) await _controller.edit(next.id);
    }
    for (final id in ids) {
      await _controller.store.delete(id);
    }
    if (editing != null && ids.contains(editing) && next == null) {
      await _controller.startNew();
    }
    if (!mounted) return;
    setState(() {
      _selection = {?_controller.editing};
      _anchor = _controller.editing;
    });
  }

  Future<void> _merge(List<int> ids) async {
    final l10n = context.l10n;
    final sorted = [...ids]..sort();
    final choice = await showIdeDialog(
      context,
      message: l10n.stashMergeTitle(sorted.map((id) => '#$id').join(', ')),
      detail: l10n.stashMergeDetail('#${sorted.first}'),
      buttons: [l10n.stashMerge],
      type: IdeDialogType.question,
    );
    if (choice != 0 || !mounted) return;
    await widget.flush();
    final kept = await _controller.store.merge(sorted);
    if (kept == null || !mounted) return;
    if (ids.contains(_controller.editing)) await _controller.edit(kept.id);
    if (mounted) _open(kept.id);
  }

  /// [projectChanged]: their issues let go where no longer theirs (see
  /// [StashForge.projectChanged]).
  Future<void> _each(
    List<int> ids,
    void Function(StashNote note) change, {
    bool projectChanged = false,
  }) async {
    await widget.flush();
    for (final id in ids) {
      await _controller.store.update(id, change, touch: false);
      if (projectChanged) await _controller.forge?.projectChanged(id);
    }
  }

  Future<void> _menu(
    List<StashNote> notes,
    StashNote note,
    Offset position,
  ) async {
    final l10n = context.l10n;
    final ids = _targets(notes, note);
    final several = ids.length > 1;
    await showIdeMenu(
      context,
      position: position,
      entries: [
        if (!several) ...[
          IdeMenuAction(l10n.stashOpen, onSelected: () => _open(note.id)),
          IdeMenuAction(
            l10n.commonRename,
            keybinding: _keys('renameFile'),
            onSelected: () => _rename(note),
          ),
          IdeMenuAction(
            note.pinned ? l10n.stashUnpin : l10n.stashPin,
            onSelected: () =>
                unawaited(_each(ids, (n) => n.pinned = !note.pinned)),
          ),
        ],
        IdeMenuAction(
          l10n.stashStatus,
          submenu: [
            for (final status in StashStatus.values)
              IdeMenuAction(
                stashStatusLabel(l10n, status),
                checked: !several && status == note.status,
                onSelected: () =>
                    unawaited(_each(ids, (n) => n.status = status)),
              ),
          ],
        ),
        IdeMenuAction(
          l10n.stashLinkProject,
          submenu: [
            IdeMenuAction(
              l10n.stashNoProject,
              checked: !several && note.project == null,
              onSelected: () => unawaited(
                _each(ids, (n) => n.project = null, projectChanged: true),
              ),
            ),
            const IdeMenuSeparator(),
            for (final project in _controller.workspace.projects)
              IdeMenuAction(
                stashProjectLabel(_controller.workspace, project),
                icon: stashProjectIcon(_controller.workspace, project),
                checked: !several && note.project == project.path,
                onSelected: () => unawaited(
                  _each(ids, (n) {
                    n.project = project.path;
                    n.suggestedProject = '';
                  }, projectChanged: true),
                ),
              ),
          ],
        ),
        if (several)
          IdeMenuAction(
            l10n.stashMerge,
            onSelected: () => unawaited(_merge(ids)),
          ),
        const IdeMenuSeparator(),
        if (!several && WindowControls.canRevealInFileManager)
          IdeMenuAction(
            l10n.revealInFileManager,
            onSelected: () => unawaited(
              WindowControls.revealInFileManager(
                p.join(_controller.store.root, '${note.id}.md'),
              ),
            ),
          ),
        IdeMenuAction(
          l10n.commonCopy,
          keybinding: _keys('filesExplorer.copy'),
          onSelected: () => unawaited(_copy(notes, ids)),
        ),
        IdeMenuAction(
          l10n.stashDelete,
          keybinding: _keys('moveFileToTrash'),
          onSelected: () => unawaited(_delete(notes, ids)),
        ),
      ],
    );
  }

  /// [command]'s keys here, for the menu to show.
  String? _keys(String command) =>
      KeybindingService.instance.labelFor(command, context: _context);

  Future<void> _filter(Rect anchor) async {
    final l10n = context.l10n;
    final projects = _controller.workspace.projects;
    await showIdeMenu(
      context,
      anchor: anchor,
      entries: [
        for (final (shown, label) in [
          (_Shown.all, l10n.stashFilterAnyStatus),
          (_Shown.open, l10n.stashFilterOpen),
          (_Shown.done, l10n.stashStatusDone),
        ])
          IdeMenuAction(
            label,
            checked: _shown == shown,
            onSelected: () => setState(() => _shown = shown),
          ),
        const IdeMenuSeparator(),
        IdeMenuAction(
          l10n.stashFilterAnyProject,
          checked: _project == null,
          onSelected: () => setState(() => _project = null),
        ),
        IdeMenuAction(
          l10n.stashNoProject,
          checked: _project == '',
          onSelected: () => setState(() => _project = ''),
        ),
        for (final project in projects)
          IdeMenuAction(
            stashProjectLabel(_controller.workspace, project),
            icon: stashProjectIcon(_controller.workspace, project),
            checked: _project == project.path,
            onSelected: () => setState(() => _project = project.path),
          ),
      ],
    );
  }

  // --- Dragging -----------------------------------------------------------------

  /// Where a drag at [global] would put what is dragged: before the row at
  /// the index (the count of them: after the last); the list scrolled
  /// while it is near its top or bottom.
  void _dragAt(Offset global, int count) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !_scroll.hasClients) return;
    final local = box.globalToLocal(global);
    final y = local.dy + _scroll.offset - _listPadding.top;
    final at = (y / _rowHeight).round().clamp(0, count);
    if (at != _dropAt) setState(() => _dropAt = at);
    const edge = 24.0;
    final step = local.dy < edge
        ? -6.0
        : local.dy > box.size.height - edge
        ? 6.0
        : 0.0;
    _autoScroll?.cancel();
    _autoScroll = step == 0
        ? null
        : Timer.periodic(const Duration(milliseconds: 16), (_) {
            if (!_scroll.hasClients) return;
            final position = _scroll.position;
            _scroll.jumpTo(
              (_scroll.offset + step).clamp(
                position.minScrollExtent,
                position.maxScrollExtent,
              ),
            );
          });
  }

  void _dragEnded() {
    _autoScroll?.cancel();
    _autoScroll = null;
    if (!mounted) return;
    setState(() {
      _dragging = null;
      _dropAt = null;
    });
  }

  /// [moving] put before the row at [at] of [notes]: the order of all of
  /// them from then on (the list sorted as dragged).
  Future<void> _drop(List<StashNote> notes, List<int> moving, int at) async {
    final before = notes
        .skip(at)
        .where((note) => !moving.contains(note.id))
        .firstOrNull;
    final after = notes
        .take(at)
        .where((note) => !moving.contains(note.id))
        .lastOrNull;
    if (before == null && after == null) return;
    final store = _controller.store;
    // As they show now, every one of them: what is not shown keeps its
    // place among the rest.
    final ids = [
      for (final note in store.sorted(store.notes, _controller.sort))
        if (!moving.contains(note.id)) note.id,
    ];
    final index = before != null
        ? ids.indexOf(before.id)
        : ids.indexOf(after!.id) + 1;
    ids.insertAll(index, moving);
    if (_controller.sort != StashSort.manual) {
      _controller.sort = StashSort.manual;
    }
    await store.reorder(ids);
  }

  // --- Building -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final notes = _filteredNotes();
    final editing = _controller.editing;
    if (editing != _editing) {
      // Opened elsewhere (New, a link, the keyboard): it is the selection.
      _editing = editing;
      if (!_selection.contains(editing)) {
        _selection = {?editing};
        _anchor = editing;
      }
    }
    final filtered = _shown != _Shown.all || _project != null;
    final groups = _grouping == StashPanelGrouping.manual
        ? const <_StashGroup>[]
        : _groupsFor(notes, l10n);
    final visibleNotes = _grouping == StashPanelGrouping.manual
        ? notes
        : [
            for (final group in groups)
              if (!_collapsedGroups.contains(group.id)) ...group.notes,
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => unawaited(
            WindowControls.channelFor(widget.viewId)
                .invokeMethod<void>('dragWindow')
                .catchError((Object _) {}),
          ),
          child: SizedBox(height: _barHeight),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, AppMetrics.contentInset, 8, 6),
          child: _NewStashButton(onTap: widget.onNew),
        ),
        _buildGroupingBar(l10n, groups: groups, filtered: filtered),
        Expanded(
          child: notes.isEmpty
              ? Center(
                  child: Text(
                    l10n.stashNoMatch,
                    style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                  ),
                )
              : Focus(
                  focusNode: widget.focusNode,
                  onKeyEvent: (_, event) => _key(visibleNotes, event),
                  child: _grouping == StashPanelGrouping.manual
                      ? _flatList(notes)
                      : _groupedList(groups, visibleNotes),
                ),
        ),
      ],
    );
  }

  Widget _buildGroupingBar(
    AppLocalizations l10n, {
    required List<_StashGroup> groups,
    required bool filtered,
  }) {
    final collapsibleIds = [for (final group in groups) group.id];
    final showCollapseAll = collapsibleIds.length >= 2;
    final allCollapsed =
        showCollapseAll && collapsibleIds.every(_collapsedGroups.contains);
    return Padding(
      // Left 16px aligns "Stash" with the New Stash icon and list item text
      // (8px box inset + 8px inner padding); right 8px aligns flush with the
      // right edge of the New Stash button and list rows.
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 2),
      child: GiveWayRow(
        children: [
          GiveWay.fill(
            minWidth: 36,
            Text(
              l10n.stashTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (showCollapseAll)
            GiveWay(
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: SidebarIconButton(
                  icon: allCollapsed
                      ? SvgIcons.expandAll
                      : SvgIcons.collapseAll,
                  tooltip: allCollapsed
                      ? l10n.sidebarExpandAll
                      : l10n.sidebarCollapseAll,
                  size: 20,
                  onTap: () => setState(() {
                    if (allCollapsed) {
                      _collapsedGroups.removeAll(collapsibleIds);
                    } else {
                      _collapsedGroups.addAll(collapsibleIds);
                    }
                  }),
                ),
              ),
            ),
          GiveWay(
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: SidebarIconButton(
                key: const ValueKey('stash-sidebar-search'),
                icon: Codicons.search,
                tooltip:
                    '${l10n.stashSearchPlaceholder}  ${ideUsesMacKeys ? '⌘P' : 'Ctrl+P'}',
                size: 20,
                iconSize: 13,
                onTap: widget.onSearch,
              ),
            ),
          ),
          GiveWay(
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Builder(
                builder: (context) => IdeHover(
                  message: l10n.stashFilter,
                  child: HoverBuilder(
                    cursor: SystemMouseCursors.click,
                    builder: (context, hovered) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final box = context.findRenderObject() as RenderBox?;
                        if (box == null) return;
                        unawaited(
                          _filter(box.localToGlobal(Offset.zero) & box.size),
                        );
                      },
                      child: OpticalControlSurface(
                        tier: OpticalControlTier.ghost,
                        hovered: hovered,
                        selected: filtered,
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        borderRadius: BorderRadius.circular(4),
                        fallbackDecoration: BoxDecoration(
                          color: filtered || hovered
                              ? AppColors.hover
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Icon(
                          Codicons.filter,
                          size: 13,
                          color: filtered || hovered
                              ? AppColors.text
                              : AppColors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          GiveWay(
            _buildGroupingMenu(l10n, compact: false),
            priority: 0,
            compact: _buildGroupingMenu(l10n, compact: true),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupingMenu(AppLocalizations l10n, {required bool compact}) {
    final label = _groupingByLabel(l10n, _grouping);
    return SidebarMenu(
      width: 156,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      items: () => [
        for (final grouping in _groupingOrder)
          SidebarMenuItem(
            _groupingLabel(l10n, grouping),
            icon: _groupingIcon(grouping),
            checked: grouping == _grouping,
            onSelected: () {
              _controller.panelGrouping = grouping;
              if (grouping == StashPanelGrouping.manual &&
                  _controller.sort != StashSort.manual) {
                _controller.sort = StashSort.manual;
              }
            },
          ),
      ],
      builder: (context, menu) {
        final trigger = HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            key: const ValueKey('stash-sidebar-grouping'),
            onTap: menu.open,
            child: OpticalControlSurface(
              tier: OpticalControlTier.menuTrigger,
              hovered: hovered || menu.isOpen,
              selected: menu.isOpen,
              height: 20,
              padding: EdgeInsets.only(left: compact ? 4 : 6, right: 2),
              borderRadius: BorderRadius.circular(4),
              fallbackDecoration: BoxDecoration(
                color: hovered || menu.isOpen
                    ? AppColors.hover
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (compact)
                    Icon(
                      _groupingIcon(_grouping),
                      size: 13,
                      color: AppColors.textMuted,
                    )
                  else
                    Text(
                      label,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 14,
                    color: AppColors.textFaint,
                  ),
                ],
              ),
            ),
          ),
        );
        return compact ? IdeHover(message: label, child: trigger) : trigger;
      },
    );
  }

  Widget _flatList(List<StashNote> notes) {
    final list = ListView.builder(
      key: _listKey,
      controller: _scroll,
      padding: _listPadding,
      itemExtent: _rowHeight,
      itemCount: notes.length,
      itemBuilder: (context, index) => _row(notes, notes[index]),
    );
    final dropAt = _dropAt;
    return DragTarget<_StashRows>(
      onWillAcceptWithDetails: (_) => true,
      onLeave: (_) => setState(() => _dropAt = null),
      onAcceptWithDetails: (details) {
        final at = _dropAt;
        _dragEnded();
        if (at != null) unawaited(_drop(notes, details.data.ids, at));
      },
      builder: (context, _, _) => Stack(
        children: [
          Positioned.fill(child: ScrollEdgeFade(child: list)),
          // Where they would go: a line between the rows.
          if (dropAt != null && _scroll.hasClients)
            Positioned(
              left: 8,
              right: 8,
              top: _listPadding.top + dropAt * _rowHeight - _scroll.offset - 1,
              height: 2,
              child: IgnorePointer(child: ColoredBox(color: AppColors.accent)),
            ),
        ],
      ),
    );
  }

  Widget _groupedList(List<_StashGroup> groups, List<StashNote> visibleNotes) {
    final entries = <_ListEntry>[];
    for (final group in groups) {
      entries.add(_GroupHeaderEntry(group));
      if (!_collapsedGroups.contains(group.id)) {
        for (final note in group.notes) {
          entries.add(_NoteRowEntry(note));
        }
      }
    }
    return ScrollEdgeFade(
      child: ListView.builder(
        key: _listKey,
        controller: _scroll,
        padding: _listPadding,
        itemCount: entries.length,
        itemBuilder: (context, index) => switch (entries[index]) {
          _GroupHeaderEntry(:final group) => _groupHeader(
            group,
            first: index == 0,
          ),
          _NoteRowEntry(:final note) => _row(visibleNotes, note),
        },
      ),
    );
  }

  Widget _groupHeader(_StashGroup group, {required bool first}) {
    final collapsed = _collapsedGroups.contains(group.id);
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: ValueKey('stash-group-${group.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          if (!_collapsedGroups.remove(group.id)) {
            _collapsedGroups.add(group.id);
          }
        }),
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          height: _groupHeaderHeight,
          margin: EdgeInsets.only(
            top: first ? 0 : _groupHeaderTopMargin,
            left: 4,
            right: 4,
          ),
          padding: const EdgeInsets.only(left: 6, right: 8),
          borderRadius: BorderRadius.circular(5),
          fallbackDecoration: BoxDecoration(
            color: hovered ? AppColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            children: [
              AnimatedRotation(
                turns: collapsed ? 0 : 0.25,
                duration: const Duration(milliseconds: 150),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 15,
                  color: hovered ? AppColors.textMuted : AppColors.textFaint,
                ),
              ),
              const SizedBox(width: 2),
              if (group.icon case final icon?) ...[
                icon,
                const SizedBox(width: 5),
              ],
              Expanded(
                child: Text(
                  group.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hovered ? AppColors.text : AppColors.textMuted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '${group.notes.length}',
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Title only in the row; the title, number, time and project stay in its
  /// tooltip.
  Widget _row(List<StashNote> notes, StashNote note) {
    final l10n = context.l10n;
    final store = _controller.store;
    final focused = widget.focusNode.hasFocus;
    final selected = _selection.contains(note.id);
    final done = note.status == StashStatus.done;
    final headline = store.headline(note);
    final title = note.isDraft
        ? l10n.stashDraft
        : headline.isEmpty
        ? l10n.stashNew
        : headline;
    final foreground = selected
        ? IdeListColors.activeSelectionForeground
        : AppColors.text;
    final project = note.project;
    final tooltip = [
      title,
      [
        note.tag,
        _when(note.updated),
        if (project != null) p.basename(project),
      ].join(' · '),
    ].join('\n');
    final row = IdeListRow(
      height: _rowHeight,
      selected: selected,
      focusedItem: note.id == _editing,
      focused: focused,
      keepSelectionActive: true,
      tooltip: _dragging == null ? tooltip : null,
      onTap: () => _click(notes, note),
      onDoubleTap: widget.onEdit,
      onContextMenu: (position) {
        widget.focusNode.requestFocus();
        unawaited(_menu(notes, note, position));
      },
      builder: (context, _) {
        final renaming = _renaming == note.id;
        return Opacity(
          opacity: done || (_dragging?.contains(note.id) ?? false) ? 0.5 : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Expanded(
                  child: renaming
                      ? IdeInputBox(
                          controller: _renameText,
                          focusNode: _renameFocus,
                          fontSize: 12.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          onSubmitted: (_) => _endRename(keep: true),
                          shortcuts: {
                            const SingleActivator(
                              LogicalKeyboardKey.escape,
                            ): () =>
                                _endRename(keep: false),
                          },
                        )
                      : Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: note.isDraft && !selected
                                ? AppColors.textMuted
                                : foreground,
                            fontSize: 12.5,
                            decoration: done
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                ),
                if (note.pinned && !renaming)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(
                      Codicons.pinned,
                      size: 12,
                      color: selected ? foreground : AppColors.textFaint,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    final moving = _targets(notes, note);
    return Draggable<_StashRows>(
      key: ValueKey(note.id),
      data: _StashRows(moving),
      maxSimultaneousDrags: _canReorder ? 1 : 0,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () => setState(() => _dragging = moving),
      onDragUpdate: (details) => _dragAt(details.globalPosition, notes.length),
      onDragEnd: (_) => _dragEnded(),
      feedback: _DragFeedback(
        label: moving.length == 1
            ? '${note.tag}  $title'
            : l10n.stashCount(moving.length),
      ),
      child: row,
    );
  }

  /// `14:05` today, `10/3` this year, `2024/10/3` before.
  static String _when(DateTime time) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return '${two(time.hour)}:${two(time.minute)}';
    }
    if (time.year == now.year) return '${time.month}/${time.day}';
    return '${time.year}/${time.month}/${time.day}';
  }
}

/// Rows of the list of all, dragged to another place in it.
class _StashRows {
  const _StashRows(this.ids);

  final List<int> ids;
}

/// What follows the pointer while rows are dragged.
class _DragFeedback extends StatelessWidget {
  const _DragFeedback({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final isOptical = ThemeSurfaceStyle.current != null;
    return Transform.translate(
      offset: const Offset(12, 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: OpticalHoverRim.card(
          borderRadius: BorderRadius.circular(12),
          frosted: true,
          showInnerTopHighlight: true,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          fallbackDecoration: BoxDecoration(
            color: themeColors['list.activeSelectionBackground'],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.partBorder),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isOptical
                  ? AppColors.textPrimary
                  : themeColors['list.activeSelectionForeground'],
              fontSize: 12,
              decoration: TextDecoration.none,
            ),
          ),
        ),
      ),
    );
  }
}

/// A button of the panel's bars: with a [label], a capsule (an icon
/// before it, a faint outline round it); an icon alone, a circle.
class _PillButton extends StatelessWidget {
  const _PillButton({
    super.key,
    this.icon,
    required this.tooltip,
    required this.onTap,
    this.label,
    this.faint = false,
    this.leading,
  });

  final IconData? icon;

  /// In place of [icon], in its color.
  final Widget? leading;
  final String? label;
  final String tooltip;

  /// Null: it does nothing now (not lit on hover).
  final VoidCallback? onTap;
  final bool faint;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: HoverBuilder(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) {
        final label = this.label;
        final lit = hovered && onTap != null;
        final color = faint && !lit
            ? AppColors.textFaint
            : lit
            ? (ThemeSurfaceStyle.current != null
                  ? AppColors.textPrimary
                  : AppColors.text)
            : AppColors.textMuted;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: label == null
                ? OpticalControlTier.ghost
                : OpticalControlTier.chip,
            hovered: hovered,
            selected: false,
            enabled: onTap != null,
            height: 22,
            constraints: const BoxConstraints(minWidth: 22),
            padding: EdgeInsets.fromLTRB(
              label == null ? 0 : 7,
              0,
              label == null ? 0 : 9,
              0,
            ),
            borderRadius: BorderRadius.circular(11),
            fallbackDecoration: BoxDecoration(
              color: lit ? AppColors.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
              border: label == null
                  ? null
                  : Border.all(color: AppColors.partBorder),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (leading case final leading?)
                  IconTheme.merge(
                    data: IconThemeData(color: color),
                    child: leading,
                  )
                else if (icon case final icon?)
                  Icon(icon, size: 13, color: color),
                if (label != null) ...[
                  if (icon != null || leading != null) const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: color, fontSize: 12),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Say Clearly in the bar, as in the Stash page's detail: the model it
/// asks picked by its arrow (one for every AI action, picked the first
/// time it is used); a click cancels while it goes on; where it failed,
/// why in its tooltip, and a click tries again.
class _ClarifyPill extends StatelessWidget {
  const _ClarifyPill({
    required this.clarifying,
    required this.failure,
    required this.onClarify,
    required this.onCancel,
    this.compact = false,
  });

  final bool clarifying;
  final StashClarifyFailure? failure;
  final Future<void> Function() onClarify;
  final VoidCallback onCancel;

  /// Its icon without its words, in a bar with no room for them.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final failure = this.failure;
    final error = themeColors['errorForeground'];
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) {
        final optical = ThemeSurfaceStyle.current != null;
        final color = failure != null
            ? error
            : hovered
            ? (optical ? AppColors.textPrimary : AppColors.text)
            : AppColors.textMuted;
        final icon = Icon(
          clarifying
              ? Codicons.stop
              : failure == null
              ? Codicons.sparkle
              : Codicons.error,
          size: 13,
          color: color,
        );
        return OpticalControlSurface(
          tier: OpticalControlTier.chip,
          hovered: hovered,
          selected: clarifying,
          semanticTint: failure != null ? error : null,
          height: 22,
          alignment: optical ? Alignment.center : null,
          borderRadius: BorderRadius.circular(11),
          fallbackDecoration: BoxDecoration(
            color: hovered ? AppColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: AppColors.partBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Builder(
                builder: (context) => IdeHover(
                  message: clarifying
                      ? l10n.stashCancelClarify
                      : switch (failure) {
                          null => l10n.stashExpandHint,
                          (changed: true, message: _) =>
                            l10n.stashClarifyChanged,
                          (changed: false, :final message) =>
                            l10n.stashExpandFailed(
                              message ?? l10n.stashAiNoAnswer,
                            ),
                        },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: clarifying
                        ? onCancel
                        : () {
                            final anchor = anchorOf(context);
                            if (anchor == null) return;
                            unawaited(
                              withActionsModel(context, anchor, onClarify),
                            );
                          },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 6, 0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          icon,
                          if (!compact) ...[
                            const SizedBox(width: 5),
                            Text(
                              clarifying
                                  ? l10n.stashCancelClarify
                                  : failure != null
                                  ? l10n.stashClarifyFailedShort
                                  : l10n.stashExpand,
                              maxLines: 1,
                              style: TextStyle(color: color, fontSize: 12),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Container(width: 1, height: 12, color: AppColors.partBorder),
              Builder(
                builder: (context) => IdeHover(
                  message: l10n.aiModelTooltip(
                    actionsModelName(l10n, ModelProviders.current) ??
                        l10n.aiModelNone,
                  ),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      final anchor = anchorOf(context);
                      if (anchor == null) return;
                      unawaited(pickActionsModel(context, anchor));
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(3, 0, 6, 0),
                      child: Icon(
                        Codicons.chevronDown,
                        size: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.status, required this.hints});

  /// "Saved", a moment after ⌘S.
  final String? status;
  final List<(String, String)> hints;

  @override
  Widget build(BuildContext context) {
    final faint = TextStyle(color: AppColors.textFaint, fontSize: 11.5);
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      // Too narrow, the hints give way, the last first.
      child: GiveWayRow(
        children: [
          GiveWay.fill(
            Text(
              status ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: faint,
            ),
          ),
          for (final (key, label) in hints)
            GiveWay(
              priority: 0,
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      key,
                      maxLines: 1,
                      style: faint.copyWith(color: AppColors.textMuted),
                    ),
                    const SizedBox(width: 4),
                    Text(label, maxLines: 1, style: faint),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Primary "New Stash" action at the top of the sidebar, matching the main
/// chat sidebar's "New Chat" button surface and [ThicknessBorderDecoration].
class _NewStashButton extends StatefulWidget {
  const _NewStashButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_NewStashButton> createState() => _NewStashButtonState();
}

class _NewStashButtonState extends State<_NewStashButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mac = AppPlatform.isMacOS;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = AppColors.text;
    final rail = AppColors.background;
    final baseCard = ThicknessBorderDecoration.controlSurface(
      background: rail,
      isDark: isDark,
    );
    final hoverCard = ThicknessBorderDecoration.controlSurface(
      background: rail,
      isDark: isDark,
      hovered: true,
    );
    const radius = Islands.controlRadius;
    return IdeHover(
      message: '${l10n.stashNewTooltip}  ${mac ? '⌘N' : 'Ctrl+N'}',
      excludeFromSemantics: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final surface = hovered ? hoverCard : baseCard;
          final style = ThemeSurfaceStyle.current;
          final row = Row(
            children: [
              Icon(Codicons.add, size: 15, color: foreground),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.stashNew,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: foreground, fontSize: 12.5),
                ),
              ),
            ],
          );
          return GestureDetector(
            key: const ValueKey('stash-sidebar-new'),
            onTap: widget.onTap,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            child: style != null
                ? OpticalControlSurface(
                    tier: OpticalControlTier.glass,
                    hovered: hovered,
                    pressed: _pressed,
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    borderRadius: BorderRadius.circular(radius),
                    child: row,
                  )
                : AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    transform: Matrix4.translationValues(
                      0,
                      _pressed ? 0.5 : 0,
                      0,
                    ),
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: ThicknessBorderDecoration.fromSurface(
                      color: surface,
                      borderRadius: radius,
                      isDark: isDark,
                      emphasized: hovered,
                    ),
                    child: row,
                  ),
          );
        },
      ),
    );
  }
}
