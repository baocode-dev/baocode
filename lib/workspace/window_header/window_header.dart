import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../chat/chat_keys.dart';
import '../../chat/side_panel/side_panel_view.dart' show SidePanelToggle;
import '../../icons/project_icon_view.dart';
import '../../ide/editor_minimap_setting.dart';
import '../../ide/editor_word_wrap.dart';
import '../../ide/ide_command_center.dart';
import '../../ide/ide_commands.dart' show ideUsesMacKeys;
import '../../ide/ide_hover.dart';
import '../../ide/ide_layout.dart';
import '../../ide/ide_modern_ui.dart';
import '../../keybindings/chat_keybindings.dart';
import '../../keybindings/default_keybindings.dart'
    show openSettingsCommandId, toggleAutoSaveCommandId;
import '../../keybindings/window_keybindings.dart' show WindowCommandIds;
import '../../l10n/l10n.dart';
import '../../sidebar/sidebar.dart';
import '../../theme/codicons.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_surface_style.dart';
import '../back_to_chat_button.dart';
import '../chat_terminal.dart';
import '../islands.dart';
import '../open_in_editor_button.dart';
import '../pin_window_button.dart';
import '../title_bar_double_click.dart';
import '../window_controls.dart';
import '../workspace.dart';
import 'about_dialog.dart';
import 'header_menu.dart';
import 'header_menu_bar.dart';
import 'window_buttons.dart';

/// The bar the app draws itself on Windows and Linux, over everything: the
/// menu bar, the sidebar toggle, the session's tools and the window buttons
/// (see [WindowControls.drawsHeader]). Over the IDE it is the IDE's title
/// bar, as the IDE draws its own on macOS: the side bar's toggle after the
/// menus, and the panel's and the chat's, the pin and the way back to the
/// chat on the right.
///
/// On Windows it tells the window where its controls are; the window leaves
/// those pixels to Flutter, drags itself by the rest of the strip, and runs
/// the three window buttons (see [WindowControls.setHitTestAreas]). On Linux
/// the app does all that itself ([WindowControls.movesByHeader]): the rest
/// of the strip moves the window, a double click there maximizes it.
class WindowHeader extends StatefulWidget {
  const WindowHeader({
    super.key,
    required this.workspace,
    required this.sidebarShown,
    this.sidebarAtRight = false,
    required this.onToggleSidebar,
    required this.pinned,
    required this.onTogglePin,
    required this.onOpenFolder,
    required this.onToggleContextPanel,
    this.reloadChat,
    this.bookmarkChat,
    this.terminalShown = false,
    this.onToggleTerminal,
    this.sidePanelShown = false,
    this.onToggleSidePanel,
    this.chatTools = true,
    this.onOpenSettings,
    this.onCommand,
    this.onFileCommand,
    this.autoSave = false,
    this.project,
    this.ideLayout,
    this.ideNavigation,
    this.chatNavigation,
    this.chatNavigationTargets,
    this.onChatNavigate,
    this.onChatSearch,
    this.ide,
    this.hasFolder,
    this.onBack,
    this.backLabel,
    this.onOpenIde,
    this.onNewWindow,
    this.onCloseWindow,
    this.compact = false,
    this.title,
    this.settingsShown = false,
  });

  final Workspace workspace;

  /// The project the session works in, for opening it in an editor; null
  /// before there is one.
  final Project? project;

  /// Whether the sidebar is shown (the toggle offers the other way).
  final bool sidebarShown;

  /// The sidebar at the window's right: its toggle's icon says so.
  final bool sidebarAtRight;

  /// Shows or hides the sidebar; with none (an agent's window has no
  /// sidebar), its toggle is not offered.
  final VoidCallback? onToggleSidebar;

  /// Over the IDE, which of its parts show, for its layout toggles.
  final IdeLayout? ideLayout;

  /// Over the IDE, whether its Go Back and Go Forward have somewhere to
  /// go: its command center's arrows, beside its search box, in the middle
  /// of the strip as on its own title bar (#539). They run through
  /// [onFileCommand].
  final ValueListenable<({bool back, bool forward})>? ideNavigation;

  /// Over the chat, whether Go Back and Go Forward have an agent to jump to,
  /// paired with [onChatNavigate] and [onChatSearch] for the centred command
  /// center.
  final ValueListenable<({bool back, bool forward})>? chatNavigation;
  final ValueListenable<({String? back, String? forward})>?
  chatNavigationTargets;
  final ValueChanged<bool>? onChatNavigate;
  final VoidCallback? onChatSearch;

  /// Whether it is over the IDE; by default, whether the workspace shows
  /// it ([Workspace.layout]). An IDE window's always is.
  final bool? ide;

  /// Whether the IDE has a folder (Close Folder); by default, whether the
  /// workspace's has one.
  final bool? hasFolder;

  /// The IDE's way back to the chat, labelled [backLabel] (Back to Chat, by
  /// default); by default, the workspace's chat layout.
  final VoidCallback? onBack;
  final String? backLabel;

  /// Over the chat, Open in Fast Ide's way to the IDE (see
  /// [OpenInEditorButton.onOpenIde]); by default, the workspace's.
  final VoidCallback? onOpenIde;

  /// The File menu's New Window, where windows can be opened.
  final VoidCallback? onNewWindow;

  /// The File menu's Close Window; by default, the window's close button.
  final VoidCallback? onCloseWindow;

  /// The narrow window's: the menus fold into one button, to leave room for
  /// the rest of the strip.
  final bool compact;

  /// Over the chat, the session's title, after the sidebar's toggle and
  /// the menus' button, in place of a row of the chat's own: the narrow window's, as macOS's
  /// title bar has it. With no line under it; of the window's color, as
  /// around the conversation's card (islands, see [Islands.on]), or else the
  /// conversation's own, its top.
  final String? title;

  /// The settings dialog is over the window: the sidebar's toggle, the
  /// menus and the title, the chat's, give way to the dialog's own list
  /// toggle, which it draws where the sidebar's was (see
  /// [settingsToggleLeft]).
  final bool settingsShown;

  /// Where the settings dialog draws its list's toggle over the strip:
  /// from its left, the sidebar toggle's place.
  static const settingsToggleLeft = 6.0;
  static const settingsToggleSize = 24.0;

  /// The window is kept above other apps' windows.
  final bool pinned;
  final ValueChanged<bool> onTogglePin;

  /// The File menu's Open Folder: asks for a folder and opens it.
  final Future<void> Function() onOpenFolder;

  /// The View menu's Context Panel: the current chat's.
  final VoidCallback onToggleContextPanel;

  /// Over the chat, the terminal panel under the conversations: whether it
  /// shows, and its toggle (the button by the pin, and the View menu's
  /// Terminal); with none, neither is offered.
  final bool terminalShown;
  final VoidCallback? onToggleTerminal;

  /// Over the chat, the side panel at the right of the conversations:
  /// whether it shows, and its toggle (the button by the terminal's, and
  /// the View menu's Side Panel); with none, neither is offered.
  final bool sidePanelShown;
  final VoidCallback? onToggleSidePanel;

  /// Over the chat, the button that reads its conversation anew, once it
  /// was talked in elsewhere (see [Workspace.reload]); before the
  /// terminal's.
  final Widget? reloadChat;

  /// Over the chat, the manual unfinished bookmark toggle for the current
  /// conversation when the card renders without its own header.
  final Widget? bookmarkChat;

  /// Whether the strip has the chat's terminal and side panel buttons: only
  /// where it has the conversation's title, the card having no row of its
  /// own for them; else the card's row has them, as on macOS (the menus
  /// still toggle the focused one's). Open in Editor stays, the focused
  /// one's project's: the window's, at its top right.
  final bool chatTools;

  /// The File menu's Settings…: opens the settings dialog.
  final VoidCallback? onOpenSettings;

  /// Runs a chat command (see [ChatCommandIds]): the menus' New Agent,
  /// Search Agents… With none, they are not offered.
  final ValueChanged<String>? onCommand;

  /// Runs a command of the IDE's File menu (New Text File, Open File…,
  /// Save As…, Close Folder…), by its id; with none, the IDE's File menu
  /// is the chat's.
  final ValueChanged<String>? onFileCommand;

  /// Whether `files.autoSave` is on: the IDE's File menu's Auto Save ticked.
  final bool autoSave;

  @override
  State<WindowHeader> createState() => _WindowHeaderState();
}

class _WindowHeaderState extends State<WindowHeader> {
  static const _toggleSidebarCommand =
      'workbench.action.toggleSidebarVisibility';
  static const _backToChatCommand = 'baocode.ide.backToChat';

  /// The most of the strip the session's title takes (see
  /// [WindowHeader.title]): a long one is cut short well before the tools.
  static const _maxTitleWidth = 320.0;

  /// The controls the window leaves to Flutter, read back as rectangles
  /// after each layout (see [_report]).
  final _toggle = GlobalKey(debugLabel: 'header sidebar');
  final _nav = GlobalKey(debugLabel: 'header navigation');
  final _panel = GlobalKey(debugLabel: 'header panel');
  final _chat = GlobalKey(debugLabel: 'header chat');
  final _menus = GlobalKey(debugLabel: 'header menus');
  final _bookmark = GlobalKey(debugLabel: 'header bookmark');
  final _pin = GlobalKey(debugLabel: 'header pin');
  final _terminal = GlobalKey(debugLabel: 'header terminal');
  final _sidePanel = GlobalKey(debugLabel: 'header side panel');
  final _open = GlobalKey(debugLabel: 'header open in editor');
  final _back = GlobalKey(debugLabel: 'header back to chat');
  final _center = GlobalKey(debugLabel: 'header command center');
  final _minimize = GlobalKey(debugLabel: 'window minimize');
  final _maximize = GlobalKey(debugLabel: 'window maximize');
  final _close = GlobalKey(debugLabel: 'window close');

  /// What the window was last told, so an unchanged header is not told
  /// again.
  List<Rect>? _reported;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  /// Checks where the controls are after every frame, for as long as the
  /// header is there: they move without it being built again (the editor
  /// button's label is its own to change). No frame is asked for, and the
  /// window hears only of a change (see [_report]).
  void _watch() {
    if (!mounted) return;
    _report();
    SchedulerBinding.instance.addPostFrameCallback((_) => _watch());
  }

  @override
  Widget build(BuildContext context) {
    final layout = _ide ? widget.ideLayout : null;
    final ide = layout != null;
    final settings = widget.settingsShown;
    final title = ide || settings ? null : widget.title;
    // A Material of its own, as the sidebar has: the strip is outside the
    // chat's Scaffold, and this is what gives its text the app's own style.
    // Over the chat, the line under it is what tells it apart from what it
    // sits over — Flutter's own pixels are the whole of the window's top on
    // Windows (see WindowControls.drawsHeader), so the system draws none.
    // The same tint as the sidebar, so the material shows through the strip
    // too (on Windows 10, where there is none, that tint is opaque).
    // Over the IDE it is the IDE's title bar: its color, and the way back
    // to the chat on the right, as on macOS. With the session's title, it
    // is the top of the conversation: of the window's color all across, as
    // around its card, where it is one (islands); else of its own.
    final menus = KeyedSubtree(
      key: _menus,
      child: HeaderMenuBar(items: _items, compact: widget.compact),
    );
    final toggle = KeyedSubtree(
      key: _toggle,
      child: switch (layout) {
        final layout? => IdeLayoutToggle.sidebar(layout),
        null => switch (widget.onToggleSidebar) {
          null => const SizedBox.shrink(),
          // Matches Fast IDE's IdeLayoutToggle.sidebar size, glyph, and color.
          final toggle => SidebarIconButton(
            icon: switch ((widget.sidebarShown, widget.sidebarAtRight)) {
              (true, false) => Codicons.layoutSidebarLeft,
              (false, false) => Codicons.layoutSidebarLeftOff,
              (true, true) => Codicons.layoutSidebarRight,
              (false, true) => Codicons.layoutSidebarRightOff,
            },
            tooltip: widget.sidebarShown
                ? context.l10n.windowHideSidebar
                : context.l10n.windowShowSidebar,
            command: _toggleSidebarCommand,
            size: 22,
            iconSize: 16,
            color: IdeActionButton.foreground,
            onTap: toggle,
          ),
        },
      },
    );
    final transparentOptical =
        ThemeSurfaceStyle.current != null &&
        (ide || title == null || Islands.on(context));
    return Material(
      type: transparentOptical
          ? MaterialType.transparency
          : MaterialType.canvas,
      color: transparentOptical
          ? null
          : ide
          ? IdeModernUI.shell
          : title != null && !Islands.on(context)
          ? AppColors.conversationSurface
          : AppColors.sidebarSurface,
      // No line under it: in the IDE its tabs' strip is under it, and the
      // conversations' cards are on the window's color, as on macOS.
      child: TitleBarDoubleClick(
        header: true,
        child: SizedBox(
          height: AppMetrics.headerHeight,
          child: Row(
            children: [
              const SizedBox(width: WindowHeader.settingsToggleLeft),
              // Room for the settings' toggle, the window's to leave to
              // Flutter as the sidebar toggle's.
              if (settings)
                KeyedSubtree(
                  key: _toggle,
                  child: const SizedBox.square(
                    dimension: WindowHeader.settingsToggleSize,
                  ),
                )
              // Folded, the menus' button comes after the toggle, which is
              // first as by macOS's traffic lights; else the menu bar is.
              else if (widget.compact) ...[
                toggle,
                const SizedBox(width: 2),
                menus,
              ] else ...[
                menus,
                const SizedBox(width: 4),
                toggle,
              ],
              if (title != null) ...[
                if (!ide &&
                    !settings &&
                    widget.chatNavigation != null &&
                    widget.onChatNavigate != null) ...[
                  const SizedBox(width: 2),
                  KeyedSubtree(
                    key: _nav,
                    child: IdeNavigationButtons(
                      navigation: widget.chatNavigation!,
                      targets: widget.chatNavigationTargets,
                      keyContext: ChatKeys.chatLayout,
                      onNavigate: widget.onChatNavigate!,
                    ),
                  ),
                ],
                // Its own pixels drag the window, as the rest of the strip.
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: widget.compact ? 6 : 8,
                      right: widget.compact ? 6 : 12,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: _maxTitleWidth,
                        ),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          // As the chat's own title row.
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ] else if (_commandCenter(ide: ide, shown: !settings)
                  case final center?)
                Expanded(
                  child: Center(
                    child: KeyedSubtree(key: _center, child: center),
                  ),
                )
              else
                const Spacer(),
              // Under the settings, whose barrier takes their clicks, the
              // window's buttons alone (#312), as macOS's settings cover the
              // title bar's.
              if (!settings) ..._tools(layout, ide),
              SizedBox(width: widget.compact ? 4 : 10),
              WindowButtons(
                minimizeKey: _minimize,
                maximizeKey: _maximize,
                closeKey: _close,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Over the IDE or chat, the centred command center: Go Back, Go Forward
  /// and the search box.
  Widget? _commandCenter({required bool ide, required bool shown}) {
    if (!shown) return null;
    final l10n = context.l10n;
    if (!ide) {
      final navigation = widget.chatNavigation;
      final onNavigate = widget.onChatNavigate;
      final onSearch = widget.onChatSearch;
      if (navigation == null || onNavigate == null || onSearch == null) {
        return null;
      }
      return IdeCommandCenter(
        label: l10n.sidebarSearch,
        tooltip: ChatKeys.titleWithKey(
          l10n.sidebarSearch,
          ChatCommandIds.search,
          ChatKeys.chatLayout,
        ),
        shortcutKeys: ideUsesMacKeys ? const ['⌘', 'P'] : const ['Ctrl', 'P'],
        onSearch: onSearch,
        navigation: navigation,
        navigationTargets: widget.chatNavigationTargets,
        navigationKeyContext: ChatKeys.chatLayout,
        onNavigate: onNavigate,
      );
    }
    final navigation = widget.ideNavigation;
    final run = widget.onFileCommand;
    if (navigation == null || run == null) return null;
    final hasFolder = widget.hasFolder ?? widget.workspace.ideFolder != null;
    final project = hasFolder ? widget.project : null;
    return IdeCommandCenter(
      label: project?.name ?? l10n.ideSearchOpenFiles,
      tooltip: ChatKeys.titleWithKey(
        project == null
            ? l10n.ideSearchOpenFiles
            : l10n.ideSearchProject(project.name),
        _quickOpenCommand,
        ChatKeys.ideLayout,
      ),
      shortcutKeys: ideUsesMacKeys ? const ['⌘', 'P'] : const ['Ctrl', 'P'],
      onSearch: () => run(_quickOpenCommand),
      navigation: navigation,
      onNavigate: (back) => run(
        back ? IdeCommandCenter.backCommand : IdeCommandCenter.forwardCommand,
      ),
    );
  }

  static const _quickOpenCommand = 'workbench.action.quickOpen';

  /// The tools on the right of the strip, before the window's buttons.
  List<Widget> _tools(IdeLayout? layout, bool ide) => [
    if (layout != null) ...[
      KeyedSubtree(key: _panel, child: IdeLayoutToggle.panel(layout)),
      KeyedSubtree(key: _chat, child: IdeLayoutToggle.chat(layout)),
    ],
    // The chat's terminal and side panel where the IDE has its
    // panel and chat, the pin after them, and the way to the other
    // layout last: each where it was after a switch. Agents side by side
    // have theirs in their panes, the pin and the editor's here (see
    // [chatTools]).
    if (widget.reloadChat case final reload? when !ide && widget.chatTools)
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: reload,
      ),
    if (widget.bookmarkChat case final bookmark? when !ide && widget.chatTools)
      KeyedSubtree(
        key: _bookmark,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: bookmark,
        ),
      ),
    if (widget.onToggleTerminal case final toggle?
        when !ide && widget.chatTools)
      KeyedSubtree(
        key: _terminal,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: ChatTerminalToggle(
            shown: widget.terminalShown,
            onTap: toggle,
            size: 22,
          ),
        ),
      ),
    if (widget.onToggleSidePanel case final toggle?
        when !ide && widget.chatTools)
      KeyedSubtree(
        key: _sidePanel,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: SidePanelToggle(
            shown: widget.sidePanelShown,
            onTap: toggle,
            size: 22,
          ),
        ),
      ),
    const SizedBox(width: 2),
    KeyedSubtree(
      key: _pin,
      child: PinWindowButton(
        pinned: widget.pinned,
        onChanged: widget.onTogglePin,
      ),
    ),
    // The chat's; the IDE is the editor there.
    if (widget.project case final project? when !ide) ...[
      SizedBox(width: widget.compact ? 4 : 8),
      KeyedSubtree(
        key: _open,
        child: OpenInEditorButton(
          workspace: widget.workspace,
          project: project,
          onOpenIde: widget.onOpenIde,
          compact: widget.compact,
        ),
      ),
    ],
    if (ide) ...[
      const SizedBox(width: 8),
      KeyedSubtree(
        key: _back,
        // Its label and the keys of Back to Chat, as on the IDE's
        // own title bar.
        child: IdeHover(
          message: ChatKeys.titleWithKey(
            widget.backLabel ?? context.l10n.workspaceBackToChat,
            _backToChatCommand,
            ChatKeys.ideLayout,
          ),
          excludeFromSemantics: true,
          child: BackToChatButton(
            label: widget.backLabel,
            onPressed:
                widget.onBack ??
                () => widget.workspace.layout = WorkspaceLayout.chat,
          ),
        ),
      ),
    ],
  ];

  /// Tells the window where the header's controls are: the rest of the strip
  /// drags it, and its three buttons are the system's own to run.
  void _report() {
    final controls = <Rect>[
      for (final key in [
        _toggle,
        _nav,
        _menus,
        _panel,
        _chat,
        _bookmark,
        _terminal,
        _sidePanel,
        _pin,
        _open,
        _back,
        _center,
      ])
        ?_rect(key),
    ];
    final minimize = _rect(_minimize);
    final maximize = _rect(_maximize);
    final close = _rect(_close);
    // Not laid out yet (or going away): leave the window as it is.
    if (minimize == null || maximize == null || close == null) return;
    if (listEquals(_reported, [minimize, maximize, close, ...controls])) return;
    _reported = [minimize, maximize, close, ...controls];
    // In the window's pixels, as the rectangles: the interface's zoom in.
    final header = context.findRenderObject()! as RenderBox;
    WindowControls.setHitTestAreas(
      viewId: View.maybeOf(context)?.viewId ?? 0,
      height: header.localToGlobal(Offset(0, AppMetrics.headerHeight)).dy,
      controls: controls,
      minimize: minimize,
      maximize: maximize,
      close: close,
    );
  }

  /// Where [key]'s widget is in the window, in the app's own pixels; null
  /// while it is not laid out, or was not built at all (no project, so no
  /// editor button). Its size taken through the interface's zoom as its
  /// corner is: else, zoomed in, the right of a control (the editor
  /// button's chevron) is left to drag the window.
  Rect? _rect(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  bool get _ide => widget.ide ?? widget.workspace.layout == WorkspaceLayout.ide;

  /// New Window, where windows can be opened.
  List<HeaderMenuItem> _newWindow() => [
    if (widget.onNewWindow case final open?)
      HeaderMenuItem(
        context.l10n.cmdNewWindow,
        shortcut: _shortcut('workbench.action.newWindow', ChatKeys.ideLayout),
        onSelected: open,
      ),
  ];

  void _closeWindow() {
    if (widget.onCloseWindow case final close?) return close();
    WindowControls.windowCommand(
      'close',
      viewId: View.maybeOf(context)?.viewId,
    );
  }

  /// What a menu holds: this app's own commands, in the order such menus
  /// usually keep them. Read when the menu opens, so what is ticked and the
  /// recent projects are the ones there are now.
  List<HeaderMenuItem> _items(HeaderMenu menu) {
    final l10n = context.l10n;
    final ide = _ide;
    // The chat's commands, with their keybindings (in the chat only).
    final run = ide ? null : widget.onCommand;
    HeaderMenuItem command(String label, String id) => HeaderMenuItem(
      label,
      shortcut: _shortcut(id),
      onSelected: () => run!(id),
    );
    final file = ide ? widget.onFileCommand : null;
    HeaderMenuItem fileCommand(String label, String id) => HeaderMenuItem(
      label,
      shortcut: _shortcut(id, ChatKeys.ideLayout),
      onSelected: () => file!(id),
    );
    return switch (menu) {
      HeaderMenu.file when file != null => [
        fileCommand(
          l10n.cmdNewUntitledFile,
          'workbench.action.files.newUntitledFile',
        ),
        ..._newWindow(),
        const HeaderMenuItem.rule(),
        fileCommand(l10n.cmdOpenFile, 'workbench.action.files.openFile'),
        fileCommand(l10n.cmdOpenFolder, 'workbench.action.files.openFolder'),
        fileCommand(l10n.cmdOpenRecent, 'workbench.action.openRecent'),
        const HeaderMenuItem.rule(),
        fileCommand(l10n.cmdSave, 'workbench.action.files.save'),
        fileCommand(l10n.cmdSaveAs, 'workbench.action.files.saveAs'),
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.menuAutoSave,
          shortcut: _shortcut(toggleAutoSaveCommandId, ChatKeys.ideLayout),
          checked: widget.autoSave,
          onSelected: () => file(toggleAutoSaveCommandId),
        ),
        if (widget.hasFolder ?? widget.workspace.ideFolder != null) ...[
          const HeaderMenuItem.rule(),
          fileCommand(l10n.cmdCloseFolder, 'workbench.action.closeFolder'),
        ],
        if (widget.onOpenSettings case final openSettings?) ...[
          const HeaderMenuItem.rule(),
          HeaderMenuItem(
            '${l10n.settingsTitle}…',
            shortcut: _shortcut(openSettingsCommandId, ChatKeys.ideLayout),
            onSelected: openSettings,
          ),
        ],
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.menuCloseWindow,
          shortcut: 'Alt+F4',
          onSelected: _closeWindow,
        ),
      ],
      HeaderMenu.file => [
        if (run != null) ...[
          command(l10n.sidebarNewAgent, ChatCommandIds.newChat),
          ..._newWindow(),
          const HeaderMenuItem.rule(),
        ] else if (widget.onNewWindow != null) ...[
          ..._newWindow(),
          const HeaderMenuItem.rule(),
        ],
        HeaderMenuItem(l10n.menuOpenFolder, onSelected: widget.onOpenFolder),
        for (final (index, project) in _recent.indexed) ...[
          if (index == 0) const HeaderMenuItem.rule(),
          HeaderMenuItem(
            project.name,
            onSelected: () => widget.workspace.openFolder(project.path),
            leading: switch (widget.workspace.iconOf(project)) {
              null => null,
              final icon => (color) => ProjectIconView(
                icon: icon,
                library: widget.workspace.icons,
                size: 16,
                color: color,
              ),
            },
          ),
        ],
        if (widget.onOpenSettings case final openSettings?) ...[
          const HeaderMenuItem.rule(),
          HeaderMenuItem(
            '${l10n.settingsTitle}…',
            shortcut: _shortcut(openSettingsCommandId),
            onSelected: openSettings,
          ),
        ],
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.menuCloseWindow,
          shortcut: 'Alt+F4',
          onSelected: _closeWindow,
        ),
      ],
      HeaderMenu.edit => [
        HeaderMenuItem(
          l10n.commonUndo,
          shortcut: 'Ctrl+Z',
          onSelected: () => WindowControls.runEditCommand('undo'),
        ),
        HeaderMenuItem(
          l10n.commonRedo,
          shortcut: 'Ctrl+Y',
          onSelected: () => WindowControls.runEditCommand('redo'),
        ),
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.commonCut,
          shortcut: 'Ctrl+X',
          onSelected: () => WindowControls.runEditCommand('cut'),
        ),
        HeaderMenuItem(
          l10n.commonCopy,
          shortcut: 'Ctrl+C',
          onSelected: () => WindowControls.runEditCommand('copy'),
        ),
        HeaderMenuItem(
          l10n.commonPaste,
          shortcut: 'Ctrl+V',
          onSelected: () => WindowControls.runEditCommand('paste'),
        ),
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.commonSelectAll,
          shortcut: 'Ctrl+A',
          onSelected: () => WindowControls.runEditCommand('selectAll'),
        ),
      ],
      HeaderMenu.view => [
        if (widget.workspace.layout == WorkspaceLayout.ide)
          HeaderMenuItem(
            l10n.menuBackToChat,
            shortcut: _shortcut(_backToChatCommand, ChatKeys.ideLayout),
            onSelected: () => widget.workspace.layout = WorkspaceLayout.chat,
          )
        else if (widget.onToggleSidebar case final toggle?)
          HeaderMenuItem(
            widget.sidebarShown ? l10n.menuHideSidebar : l10n.menuShowSidebar,
            shortcut: _shortcut(_toggleSidebarCommand),
            onSelected: toggle,
          ),
        if (run != null) ...[
          command(l10n.cmdChatSearchAgents, ChatCommandIds.searchAgents),
          if (widget.project != null)
            command(l10n.cmdChatOpenIde, ChatCommandIds.openIde),
        ],
        if (widget.onToggleTerminal case final toggle? when !ide)
          HeaderMenuItem(
            l10n.idePanelTerminal,
            checked: widget.terminalShown,
            shortcut: _shortcut(toggleTerminalCommand),
            onSelected: toggle,
          ),
        if (widget.onToggleSidePanel case final toggle? when !ide)
          HeaderMenuItem(
            l10n.cmdToggleSidePanel,
            checked: widget.sidePanelShown,
            shortcut: _shortcut(ChatCommandIds.toggleSidePanel),
            onSelected: toggle,
          ),
        if (run != null && widget.onToggleSidePanel != null)
          command(
            l10n.cmdToggleSidePanelPosition,
            ChatCommandIds.toggleSidePanelPosition,
          ),
        if (WindowControls.canFullScreen)
          HeaderMenuItem(
            l10n.cmdToggleFullScreen,
            shortcut: _shortcut(
              WindowCommandIds.toggleFullScreen,
              ide ? ChatKeys.ideLayout : ChatKeys.chatLayout,
            ),
            onSelected: () => unawaited(
              WindowControls.toggleFullScreen(
                viewId: View.maybeOf(context)?.viewId,
              ),
            ),
          ),
        if (ide)
          HeaderMenuItem(
            l10n.menuWordWrap,
            checked: EditorWordWrap.on.value,
            shortcut: _shortcut(EditorWordWrap.commandId, ChatKeys.ideLayout),
            onSelected: EditorWordWrap.toggle,
          ),
        if (ide)
          HeaderMenuItem(
            l10n.menuMinimap,
            checked: EditorMinimap.on.value,
            shortcut: _shortcut(EditorMinimap.commandId, ChatKeys.ideLayout),
            onSelected: EditorMinimap.toggle,
          ),
        HeaderMenuItem(
          l10n.menuKeepOnTop,
          checked: widget.pinned,
          onSelected: () => widget.onTogglePin(!widget.pinned),
        ),
        const HeaderMenuItem.rule(),
        HeaderMenuItem(
          l10n.menuContextPanel,
          shortcut: _shortcut(ChatCommandIds.toggleContextPanel),
          onSelected: widget.onToggleContextPanel,
        ),
      ],
      HeaderMenu.help => [
        HeaderMenuItem(
          l10n.menuAboutBaoCode,
          onSelected: () => showAboutBaoCode(context),
        ),
      ],
    };
  }

  /// [command]'s keybinding in the chat (or the [layout] given), as the
  /// keybindings have it now.
  String? _shortcut(
    String command, [
    Map<String, Object> layout = ChatKeys.chatLayout,
  ]) => ChatKeys.keyLabel(command, layout);

  /// The projects File offers under the folder picker: the most recent ones,
  /// as the workspace keeps them.
  List<Project> get _recent =>
      widget.workspace.sidebarProjects.take(5).toList();
}
