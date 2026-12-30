import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_keys.dart';
import '../chat/side_panel/session_panel_isolation_setting.dart';
import '../ide/file_service.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_rows.dart';
import '../ide/terminal/links/terminal_links.dart';
import '../ide/terminal/terminal_hosts.dart';
import '../ide/terminal/terminal_instance.dart';
import '../ide/terminal/terminal_profiles.dart';
import '../ide/terminal/terminal_service.dart';
import '../ide/terminal/terminal_tasks.dart';
import '../keybindings/keybinding_service.dart';
import '../l10n/l10n.dart';
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import 'islands.dart';
import 'terminal_deck.dart';

/// Toggle Terminal (⌃`): the chat window's panel, as the IDE's.
const toggleTerminalCommand = 'workbench.action.terminal.toggleTerminal';

/// Toggle Panel Visibility (no key by default): in the chat window, its
/// panel being the terminal's, the same as [toggleTerminalCommand].
const togglePanelCommand = 'workbench.action.togglePanel';

/// Create New Terminal (⌃⇧`).
const newTerminalCommand = 'workbench.action.terminal.new';

/// The chat window's terminals, in a panel under each conversation as the
/// IDE's is under its editor. Each project has its own, started in its
/// folder; each shows under the pane of that project (see
/// [ChatTerminalArea]), and the window's commands act on [root]'s, the
/// focused agent's project. Visibility is kept per session (shared across
/// split panes of the same project when [sharedSessionsOf] is set). They run
/// on while their panel is hidden, or shows another project's.
class ChatTerminals extends ChangeNotifier {
  ChatTerminals(
    this.backend, {
    required this.rootOf,
    required this.sessionOf,
    this.sharedSessionsOf,
    this.backendFor,
    this.pathOf,
    this.foldersOf,
    this.isolatePerSession,
  }) : _isolationChanges = SessionPanelIsolationSetting.changes {
    _wasIsolating = _isolatePerSession;
    _isolationChanges?.addListener(_onIsolationSettingChanged);
  }

  /// Whether terminal panel visibility is isolated per conversation.
  /// Defaults to [SessionPanelIsolationSetting.current] when omitted.
  final bool Function()? isolatePerSession;

  final Listenable? _isolationChanges;
  late bool _wasIsolating;
  bool _disposed = false;

  bool get _isolatePerSession =>
      isolatePerSession?.call() ?? SessionPanelIsolationSetting.current();

  final TerminalBackend backend;

  /// What the terminals of a project run on, if not [backend] (a remote
  /// project's run on its host).
  final TerminalBackend Function(String root)? backendFor;

  /// The folder a project's terminals start in, if not [root] itself (a
  /// remote project's path on its host).
  final String Function(String root)? pathOf;

  /// A workspace's folders, New Terminal asking which one to start in
  /// (see [TerminalDeck.folders]); none for a project of one folder.
  final List<String> Function(String root)? foldersOf;

  /// The project the window's commands act on: the focused agent's; none
  /// without one.
  final String? Function() rootOf;

  /// The conversation the window's commands act on: the focused agent's;
  /// none without one.
  final Object? Function() sessionOf;

  /// The visible conversations sharing [root]'s panel (its split panes, or
  /// the active conversation alone when single-pane).
  final Iterable<Object> Function(String root)? sharedSessionsOf;

  /// Each project's terminals: the panel's under its conversation, and its
  /// side panel's terminal page's.
  final Map<String, TerminalService> _services = {};

  /// Which of the two places shows each terminal (see [TerminalDeck]).
  final hosts = TerminalHosts();

  /// The background command each project's panel shows, by id, in place
  /// of its active terminal.
  final Map<String, String> _shownTasks = {};

  String? get root => rootOf();
  Object? get session => sessionOf();

  /// The terminals of [root]; none until its panel first shows there.
  TerminalService? serviceOf(String? root) => switch (root) {
    final root? => _services[root],
    null => null,
  };

  /// The terminals of [root] (the focused project's); none until the panel
  /// first shows there.
  TerminalService? get current => serviceOf(root);

  /// The projects whose panel is open when per-session isolation is off.
  final Set<String> _shownRoots = {};

  /// Monotonic generation per project, bumped whenever its last terminal
  /// closes so every session's saved visibility for that project is cleared
  /// without retaining references to disposed sessions.
  final Map<String, int> _shownGenerations = {};

  /// Each session's open panel entry, valid while its generation matches
  /// [_shownGenerations].
  final Expando<({String root, int generation})> _shown = Expando();

  int _generationOf(String root) => _shownGenerations[root] ?? 0;

  bool _isShownFor(String root, Object session) => switch (_shown[session]) {
    final entry? =>
      entry.root == root && entry.generation == _generationOf(root),
    null => false,
  };

  void _setShownFor(String root, Object session) {
    _shown[session] = (root: root, generation: _generationOf(root));
  }

  bool _clearShownFor(String root, Object session) {
    if (!_isShownFor(root, session)) return false;
    _shown[session] = null;
    return true;
  }

  bool _markedShownIsolated(String root) => switch (sharedSessionsOf) {
    final shared? => shared(root).any((each) => _isShownFor(root, each)),
    null => switch (session) {
      final current? => _isShownFor(root, current),
      null => false,
    },
  };

  bool _markedShown(String root) => _isolatePerSession
      ? _markedShownIsolated(root)
      : _shownRoots.contains(root);

  void _onIsolationSettingChanged() {
    if (_disposed) return;
    final isolating = _isolatePerSession;
    if (isolating == _wasIsolating) return;
    _wasIsolating = isolating;
    final activeRoot = root;
    final roots = <String>{..._services.keys, ?activeRoot};
    if (isolating) {
      if (sharedSessionsOf case final shared?) {
        for (final projectRoot in roots) {
          final isOpen = _shownRoots.contains(projectRoot);
          for (final each in shared(projectRoot)) {
            if (isOpen) {
              _setShownFor(projectRoot, each);
            } else {
              _clearShownFor(projectRoot, each);
            }
          }
        }
      } else if (activeRoot != null && session != null) {
        if (_shownRoots.contains(activeRoot)) {
          _setShownFor(activeRoot, session!);
        } else {
          _clearShownFor(activeRoot, session!);
        }
      }
    } else {
      for (final projectRoot in roots) {
        final hasVisibleSession = switch (sharedSessionsOf) {
          final shared? => shared(projectRoot).isNotEmpty,
          null => projectRoot == activeRoot && session != null,
        };
        if (!hasVisibleSession) continue;
        if (_markedShownIsolated(projectRoot)) {
          _shownRoots.add(projectRoot);
        } else {
          _shownRoots.remove(projectRoot);
        }
      }
    }
    notifyListeners();
  }

  Object? _targetSession(String target, Object? session) =>
      session ??
      (target == root ? this.session : null) ??
      sharedSessionsOf?.call(target).firstOrNull;

  /// Whether [root]'s panel shows for [session] (or any conversation
  /// sharing [root]'s panel when omitted): opened, and [root] has terminals.
  bool shownFor(String root, {Object? session}) {
    final service = serviceOf(root);
    if (service == null || service.instances.isEmpty) return false;
    if (!_isolatePerSession) return _shownRoots.contains(root);
    if (session != null) return _isShownFor(root, session);
    return _markedShownIsolated(root);
  }

  /// Whether [root]'s panel, the focused conversation's, shows.
  bool get shown => switch (root) {
    final root? => shownFor(root),
    null => false,
  };

  /// Moves [from]'s open state to [to] when the same conversation is loaded
  /// anew.
  void carryOver(Object from, Object to) {
    if (_shown[from] case final entry?
        when entry.generation == _generationOf(entry.root)) {
      _shown[to] = entry;
      if (_isolatePerSession) notifyListeners();
    }
  }

  /// Each project's panel as dragged; null: a third of the room, as the
  /// IDE's panel opens.
  final Map<String, double> _heights = {};

  /// How high [root]'s panel was dragged to; null while it is the room's
  /// third.
  double? heightOf(String root) => _heights[root];

  /// [root]'s panel dragged to [height]; null: back to the room's third.
  void setHeight(String root, double? height) {
    if (height == null) {
      _heights.remove(root);
    } else {
      _heights[root] = height;
    }
  }

  /// Once the panel shows a project's last terminal closed, it hides (as
  /// VS Code's `terminal.integrated.hideOnLastClosed`); this is told, for
  /// the keyboard to go back to the chat if the terminal had it.
  VoidCallback? onLastClosed;

  TerminalService _serviceOf(String root) => _services.putIfAbsent(root, () {
    late final TerminalService service;
    service = TerminalService(
      root: pathOf?.call(root) ?? root,
      backend: backendFor?.call(root) ?? backend,
    )..addListener(() => _changed(root, service));
    return service;
  });

  /// The terminals of the project in [root], for its side panel's page as
  /// for its panel (none made).
  TerminalService terminalsOf(String root) => _serviceOf(root);

  /// The background command [root]'s panel shows; none: its active
  /// terminal.
  String? taskShownOf(String root) => _shownTasks[root];

  /// [root]'s panel on the background command [id]; null: back on its
  /// active terminal.
  void showTask(String root, String? id) {
    if (_shownTasks[root] == id) return;
    if (id == null) {
      _shownTasks.remove(root);
    } else {
      _shownTasks[root] = id;
    }
    notifyListeners();
  }

  void _changed(String root, TerminalService service) {
    if (service.instances.isEmpty) {
      final focusedWasShown = root == this.root && _markedShown(root);
      _shownRoots.remove(root);
      _shownGenerations[root] = _generationOf(root) + 1;
      notifyListeners();
      // Only the focused conversation's open panel, whose terminal may have
      // had the keyboard: another session's or project's closing leaves the
      // chat where it is.
      if (focusedWasShown) onLastClosed?.call();
      return;
    }
    notifyListeners();
  }

  /// [root]'s panel (the focused project's) for [session] (or the focused
  /// conversation's), with a terminal made if there is none, the active one
  /// focused.
  void show({String? root, Object? session}) {
    final target = root ?? this.root;
    if (target == null) return;
    if (!_isolatePerSession) {
      final service = _serviceOf(target);
      _shownRoots.add(target);
      _shownTasks.remove(target);
      hosts.claim(service.ensureTerminal(), service);
      notifyListeners();
      _focusSoon(service);
      return;
    }
    final targetSession = _targetSession(target, session);
    if (targetSession == null) return;
    final service = _serviceOf(target);
    _setShownFor(target, targetSession);
    _shownTasks.remove(target);
    hosts.claim(service.ensureTerminal(), service);
    notifyListeners();
    _focusSoon(service);
  }

  /// Hides [root]'s panel for [session] (or every conversation sharing
  /// [root]'s panel when omitted); true if a terminal of it had the keyboard.
  bool hide({String? root, Object? session}) {
    final target = root ?? this.root;
    if (target == null) return false;
    if (!_isolatePerSession) {
      if (!_shownRoots.remove(target)) return false;
      final hadFocus = serviceOf(target)?.active?.focusNode.hasFocus ?? false;
      notifyListeners();
      return hadFocus;
    }
    final wasVisible = _markedShownIsolated(target);
    var changed = false;
    if (session != null) {
      changed = _clearShownFor(target, session);
    } else if (sharedSessionsOf case final shared?) {
      for (final each in shared(target)) {
        if (_clearShownFor(target, each)) changed = true;
      }
    } else if (this.session case final current? when target == this.root) {
      changed = _clearShownFor(target, current);
    }
    if (!changed) return false;
    final hidVisible = wasVisible && !_markedShownIsolated(target);
    final hadFocus =
        hidVisible && (serviceOf(target)?.active?.focusNode.hasFocus ?? false);
    notifyListeners();
    return hadFocus;
  }

  /// A new terminal for [root] (the focused project) on [profile]'s shell
  /// (else the default profile's), in [cwd] (else where the project's
  /// start), shown for [session] (when not already shown) and focused.
  TerminalInstance? create({
    TerminalProfile? profile,
    String? root,
    String? cwd,
    Object? session,
  }) {
    final target = root ?? this.root;
    if (target == null) return null;
    if (!_isolatePerSession) {
      final service = _serviceOf(target);
      final terminal = service.create(profile: profile, cwd: cwd);
      _shownRoots.add(target);
      _shownTasks.remove(target);
      hosts.claim(terminal, service);
      notifyListeners();
      _focusSoon(service);
      return terminal;
    }
    final wasShown = session != null
        ? _isShownFor(target, session)
        : _markedShownIsolated(target);
    final targetSession = _targetSession(target, session);
    if (!wasShown && targetSession == null) return null;
    final service = _serviceOf(target);
    final terminal = service.create(profile: profile, cwd: cwd);
    if (!wasShown) _setShownFor(target, targetSession!);
    _shownTasks.remove(target);
    hosts.claim(terminal, service);
    notifyListeners();
    _focusSoon(service);
    return terminal;
  }

  /// Focus Next (Previous) Terminal Group, among [root]'s.
  void cycle({required bool next}) {
    final service = current;
    if (service == null) return;
    next ? service.focusNext() : service.focusPrevious();
    if (service.active case final active?) hosts.claim(active, service);
    _focusSoon(service);
  }

  /// Kill Terminal: the active one of [root]'s.
  void kill() => current?.kill();

  /// Once the panel is built (and lets its terminals have the keyboard).
  static void _focusSoon(TerminalService service) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      service.active?.focus();
    });
  }

  /// Whether one of the terminals has the keyboard.
  bool get focused => shown && (current?.active?.focusNode.hasFocus ?? false);

  /// Whether a shell is alive, or ([childProcesses]) one runs a command
  /// (`terminal.integrated.confirmOnExit`), in any project's terminals.
  bool running({required bool childProcesses}) {
    for (final service in _services.values) {
      for (final terminal in service.instances) {
        if (terminal.exited) continue;
        if (!childProcesses) return true;
        final command =
            terminal.shellIntegration?.commandDetection?.executingCommand;
        if (command != null && command.isNotEmpty) return true;
      }
    }
    return false;
  }

  /// Hangs up every terminal.
  @override
  void dispose() {
    _disposed = true;
    _isolationChanges?.removeListener(_onIsolationSettingChanged);
    for (final service in _services.values) {
      service.dispose();
    }
    _services.clear();
    _shownRoots.clear();
    _shownGenerations.clear();
    hosts.dispose();
    super.dispose();
  }
}

/// [child] (a conversation) and, under it while its project's panel shows,
/// the terminal panel: its top edge drags it higher or lower (snapped shut
/// below half its least height), a double click on it gives it back a
/// third of the room. The conversation keeps [IdeRows.minChat].
///
/// Each pane has its own, in its width, so a project's terminals show
/// under its conversation and not across the window.
class ChatTerminalArea extends StatefulWidget {
  const ChatTerminalArea({
    super.key,
    required this.terminals,
    required this.root,
    required this.child,
    this.below,
    this.tasks,
    this.files,
    this.onOpenLink,
  });

  final ChatTerminals terminals;

  /// The conversation's row under its card (its branch): under the
  /// panel's card while that shows, at the window's foot.
  final Widget? below;

  /// The project whose terminals the panel shows.
  final String root;

  final Widget child;

  /// The conversation's background commands, in a tab of the panel's, and
  /// what reads their output.
  final TerminalTasks? tasks;
  final IdeFileService? files;

  /// Opens a link ⌘-clicked (Ctrl-clicked off macOS) in a terminal.
  final ValueChanged<TerminalLink>? onOpenLink;

  /// The gap between the conversation's card and the panel's, which takes
  /// the drag.
  static const sashHeight = Islands.gap;

  @override
  State<ChatTerminalArea> createState() => _ChatTerminalAreaState();
}

class _ChatTerminalAreaState extends State<ChatTerminalArea> {
  /// The rows and the pointer's height in the window when a drag began:
  /// the sash moves under the pointer, so the drag is measured from there.
  ({IdeRows rows, double room, double y})? _dragStart;
  bool _dragging = false;

  ChatTerminals get _terminals => widget.terminals;
  String get _root => widget.root;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _terminals,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final service = _terminals.serviceOf(_root);
        final shown = _terminals.shownFor(_root);
        final foot = widget.below == null ? 0.0 : Islands.belowHeight;
        final room = constraints.maxHeight - ChatTerminalArea.sashHeight - foot;
        final rows = IdeRows.fit(
          room,
          panel: shown
              ? _terminals.heightOf(_root) ?? IdeRows.defaultPanel(room)
              : null,
          minAbove: IdeRows.minChat,
        );
        final panel = shown && service != null && rows.panel > 0;
        // The conversations stay the first child, whether the panel shows
        // or not, so they are never built anew for it.
        return Stack(
          fit: StackFit.expand,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: IslandFootHosted(
                    hosted: panel && widget.below != null,
                    child: widget.child,
                  ),
                ),
                if (panel) ...[
                  const SizedBox(height: ChatTerminalArea.sashHeight),
                  SizedBox(
                    height: rows.panel,
                    child: _ChatTerminalPanel(
                      // The shared panel can move to another pane of the
                      // same project without remounting its focused
                      // terminal.
                      key: GlobalObjectKey(service),
                      terminals: _terminals,
                      root: _root,
                      service: service,
                      tasks: widget.tasks,
                      files: widget.files,
                      onOpenLink: widget.onOpenLink,
                    ),
                  ),
                  if (widget.below case final below?)
                    SizedBox(
                      height: Islands.belowHeight,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Islands.inset,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: below,
                        ),
                      ),
                    ),
                ],
              ],
            ),
            if (panel)
              Positioned(
                left: 0,
                right: 0,
                bottom: rows.panel + foot,
                height: ChatTerminalArea.sashHeight,
                child: _sash(rows, room),
              ),
          ],
        );
      },
    ),
  );

  Widget _sash(IdeRows rows, double room) => MouseRegion(
    cursor: SystemMouseCursors.resizeRow,
    child: GestureDetector(
      key: const ValueKey('chat-terminal-sash'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: (details) => setState(() {
        _dragging = true;
        _dragStart = (rows: rows, room: room, y: details.globalPosition.dy);
      }),
      onVerticalDragUpdate: (details) {
        final start = _dragStart;
        if (start == null) return;
        final next = start.rows.drag(
          start.room,
          details.globalPosition.dy - start.y,
        );
        if (next.panel > 0) {
          _terminals.setHeight(_root, next.panel);
          setState(() {});
        } else {
          // Snapped shut: it opens again as high as it was.
          _terminals.setHeight(_root, start.rows.panel);
          _endDrag();
          _terminals.hide(root: _root);
        }
      },
      onVerticalDragEnd: (_) => _endDrag(),
      onVerticalDragCancel: _endDrag,
      onDoubleTap: () => setState(() => _terminals.setHeight(_root, null)),
      // The gap alone at rest; dragged, the IDE's sash in it.
      child: Islands.sashLine(dragging: _dragging, axis: Axis.vertical),
    ),
  );

  void _endDrag() {
    if (!mounted) return;
    setState(() {
      _dragging = false;
      _dragStart = null;
    });
  }
}

/// The panel: the project's terminals as a [TerminalDeck], as the side
/// panel's terminal page shows them; Hide at the end of its tabs.
class _ChatTerminalPanel extends StatelessWidget {
  const _ChatTerminalPanel({
    super.key,
    required this.terminals,
    required this.root,
    required this.service,
    this.tasks,
    this.files,
    this.onOpenLink,
  });

  final ChatTerminals terminals;

  /// The project the panel is of: what New Terminal makes one for, and
  /// Hide hides.
  final String root;

  final TerminalService service;
  final TerminalTasks? tasks;
  final IdeFileService? files;
  final ValueChanged<TerminalLink>? onOpenLink;

  @override
  Widget build(BuildContext context) =>
      Island(color: AppColors.code, child: _deck(context));

  Widget _deck(BuildContext context) => TerminalDeck(
    key: const ValueKey('chat-terminal-panel'),
    // One panel a project, wherever it shows.
    place: service,
    hosts: terminals.hosts,
    terminals: service,
    // A background command chosen, else the active terminal (which the
    // window's terminal commands act on).
    shown: terminals.taskShownOf(root) ?? service.active,
    onShow: (id) {
      if (id case final TerminalInstance shell) {
        terminals.showTask(root, null);
        service.setActive(shell);
      } else if (id case final String task) {
        terminals.showTask(root, task);
      }
    },
    onNew: ({cwd}) => terminals.create(root: root, cwd: cwd),
    onNewWithProfile: (profile, {cwd}) =>
        terminals.create(profile: profile, root: root, cwd: cwd),
    folders: terminals.foldersOf?.call(root) ?? const [],
    tasks: tasks,
    files: files,
    skipShell: chatTerminalSkipShell,
    onOpenLink: onOpenLink,
    trailing: IdeActionButton(
      icon: Codicons.close,
      tooltip: KeybindingService.instance.titleWithKeybinding(
        context.l10n.chatTerminalHide,
        toggleTerminalCommand,
      ),
      onPressed: () => terminals.hide(root: root),
    ),
  );
}

/// The window's keys skip the shell of a terminal in it: those it has run
/// (see ChatKeys).
const chatTerminalSkipShell = <ShortcutActivator>[_HandledByWindow()];

/// A key the window's keyboard handler ran a command for (which sees every
/// key before the focus does): not the shell's.
class _HandledByWindow extends ShortcutActivator {
  const _HandledByWindow();

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      ChatKeys.isHandled(event);

  @override
  Iterable<LogicalKeyboardKey>? get triggers => null;

  @override
  String debugDescribeKeys() => 'run by the window';
}

/// The title bar's button for the panel: the IDE's layout icon, which
/// shows whether it is open. Its hover is Toggle Terminal's title, the one
/// the keyboard page lists.
class ChatTerminalToggle extends StatelessWidget {
  const ChatTerminalToggle({
    super.key,
    required this.shown,
    required this.onTap,
    this.size = 24,
  });

  final bool shown;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) => SidebarIconButton(
    icon: shown ? Codicons.layoutPanel : Codicons.layoutPanelOff,
    tooltip: context.l10n.cmdToggleTerminal,
    command: toggleTerminalCommand,
    size: size,
    onTap: onTap,
  );
}
