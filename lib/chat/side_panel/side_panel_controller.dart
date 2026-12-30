import 'dart:async';

import 'package:bao_editor/monaco/flutter/editor_surface_controller.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../../ide/file_service.dart';
import '../../ide/git/git_branch_tree.dart' show IdeGitFavoriteBranches;
import '../../ide/git/git_repository.dart';
import '../../ide/git/ide_scm_view.dart' show IdeScmSession;
import '../../ide/ide_code_editor.dart' show IdeCodeHighlights;
import '../../ide/ide_explorer.dart';
import '../../ide/search/ide_search_view.dart';
import '../../ide/search/text_search.dart';
import '../../ide/ide_diff_options.dart';
import '../../ide/ide_view_state.dart';
import '../../settings/user_settings.dart';
import 'file_edit.dart';
import 'file_open.dart';
import 'session_panel_isolation_setting.dart';

/// A file the side panel shows: its text or its changes, as [request]
/// asked last.
class SidePanelTab {
  SidePanelTab(this.request) : _preview = request.preview;

  FileOpenRequest request;

  /// The tab of what was looked at last ([FileOpenRequest.preview]): the
  /// next look takes it over, unless it is pinned or edited meanwhile.
  bool get preview => _preview && !dirty;
  bool _preview;

  /// Goes up each time it is asked for again, for the preview to scroll to
  /// the lines asked for once more.
  int reveal = 0;

  /// Where its changes were scrolled, for them to show there again when
  /// it is in front once more; none once it is asked for again.
  Offset? diffScroll;

  /// Its file's text as edited, once read: kept while the tab is open (see
  /// [AgentSidePanel.keepEdit]); none for changes.
  SidePanelFileEdit? edit;

  String get path => request.path;
  bool get diff => request.diff;

  /// Its text differs from the file's, not saved.
  bool get dirty => edit?.dirty ?? false;

  /// Its edit let go of, with its highlighting in [panel]'s highlights,
  /// once its preview (built with it until the tab closed) is gone: where
  /// it was left kept in [panel], for the file opened again to show there.
  void _dropEdit(AgentSidePanel panel) {
    final edit = this.edit;
    this.edit = null;
    if (edit != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Its editor, gone, left its view in the controller.
        panel._keepViewState(path, edit.controller);
        panel.highlights.release(edit.controller);
        edit.dispose();
      });
    }
  }
}

/// The side panel's pages, each a list at the left and the tabs it opened
/// at the right: the project's files, the agent's changes, its background
/// commands; and the plan the agent wrote, alone, while there is one.
/// The usage page: what the conversation took of its upstream (see
/// lib/usage/).
enum SidePanelSection {
  files,
  changes,
  terminal,
  usage,
  orchestrator,
  plan,

  /// An SSH project's ports forwarded (see PortsView).
  ports,
}

/// How the agent window lays out, from its left: the sidebar (the
/// conversations' list), the conversations, the side panel. Each of the
/// window's conversations alike; kept between runs.
enum ChatLayout {
  /// Sidebar, conversations, side panel.
  sidebarChatPanel(sidebarAtRight: false, panelAtLeft: false),

  /// Sidebar, side panel, conversations.
  sidebarPanelChat(sidebarAtRight: false, panelAtLeft: true),

  /// Side panel, conversations, sidebar: the first, mirrored.
  panelChatSidebar(sidebarAtRight: true, panelAtLeft: true),

  /// Conversations, side panel, sidebar: the second, mirrored.
  chatPanelSidebar(sidebarAtRight: true, panelAtLeft: false);

  const ChatLayout({required this.sidebarAtRight, required this.panelAtLeft});

  /// The sidebar at the window's right, not its left.
  final bool sidebarAtRight;

  /// The side panel at the conversations' left, not their right.
  final bool panelAtLeft;

  static ChatLayout of({
    required bool sidebarAtRight,
    required bool panelAtLeft,
  }) => values.firstWhere(
    (layout) =>
        layout.sidebarAtRight == sidebarAtRight &&
        layout.panelAtLeft == panelAtLeft,
  );
}

/// The pages there whether or not there is anything on them: not the
/// plan's, there only once the agent wrote one.
const alwaysShownSections = [
  SidePanelSection.files,
  SidePanelSection.changes,
  SidePanelSection.terminal,
  SidePanelSection.usage,
];

/// Each conversation keeps its page, and the tabs open on each.
class SidePanelTabs {
  SidePanelSection section = SidePanelSection.changes;

  /// The plan the agent wrote, on the plan page: none until it writes one.
  SidePanelTab? plan;

  /// The page that shows: [section], but the changes page for the plan's
  /// without a plan.
  SidePanelSection get shown => switch (section) {
    SidePanelSection.plan when plan == null => SidePanelSection.changes,
    _ => section,
  };

  /// The files previewed, on the files page.
  final List<SidePanelTab> files = [];
  SidePanelTab? active;

  /// The changes shown, on the changes page.
  final List<SidePanelTab> diffs = [];
  SidePanelTab? activeDiff;

  /// The changes in front when the log came back over them ([AgentSidePanel
  /// .showLog]): what the mouse's forward button shows again.
  SidePanelTab? _leftDiff;

  /// What the terminal page shows: a terminal (its instance), or a
  /// background command's output (its id); none: its first terminal.
  Object? terminal;

  /// The tab in front on the page shown; none on the terminal page.
  SidePanelTab? get current => switch (section) {
    SidePanelSection.files => active,
    SidePanelSection.changes => activeDiff,
    SidePanelSection.terminal ||
    SidePanelSection.usage ||
    SidePanelSection.orchestrator ||
    SidePanelSection.ports => null,
    SidePanelSection.plan => plan,
  };
}

/// The agent window's side panel, at the right of the conversations as
/// the secondary side bar is in VS Code (or at their left, [atLeft]): the
/// project's files, the changes of the agent focused and its background
/// commands. Shown or not, its side, its width, its lists' width and how
/// changes are listed are the window's, kept between runs ([toJson]); the
/// tabs open are each conversation's own.
class AgentSidePanel extends ChangeNotifier {
  AgentSidePanel({
    Map<String, Object?>? state,
    this.onSave,
    this.settings,
    this.isolatePerSession,
  }) : _isolationChanges = SessionPanelIsolationSetting.changes {
    IdeDiffOptions.instance.attach(settings);
    _wasIsolating = _isolateSinglePane;
    _isolationChanges?.addListener(_onIsolationSettingChanged);
    _read(state);
  }

  /// Whether single-pane side panel visibility is isolated per conversation.
  /// Defaults to [SessionPanelIsolationSetting.current] when omitted.
  final bool Function()? isolatePerSession;

  final Listenable? _isolationChanges;
  late bool _wasIsolating;

  bool get _isSinglePane => singlePane?.call() ?? false;

  bool get _isolateSinglePane =>
      isolatePerSession?.call() ?? SessionPanelIsolationSetting.current();

  bool get _usesWindowShown =>
      _pane == null || (_isSinglePane && !_isolateSinglePane);

  void _onIsolationSettingChanged() {
    if (_disposed) return;
    final isolating = _isolateSinglePane;
    if (isolating == _wasIsolating) return;
    _wasIsolating = isolating;
    if (!_isSinglePane) return;
    final active = _pane;
    _restoreShownPending = false;
    if (isolating) {
      if (active != null) _shownIn[active] = _shown;
      notifyListeners();
      return;
    }
    var saved = false;
    if (active != null) {
      final current = _shownIn[active] ?? false;
      if (_shown != current) {
        _shown = current;
        _changed = true;
        saved = true;
      }
    }
    notifyListeners();
    if (saved) onSave?.call();
  }

  /// As [state] (what [toJson] gave) has it, once that is read; not once
  /// it was shown, hidden or resized meanwhile.
  void restore(Map<String, Object?>? state) {
    if (state == null || _changed) return;
    _read(state);
    notifyListeners();
  }

  /// Shown, hidden or resized since it was made.
  bool _changed = false;

  void _read(Map<String, Object?>? state) {
    if (state?['shown'] case final bool shown) {
      _shown = shown;
      _restoreShownPending = shown;
      if (shown && _isolateSinglePane) {
        if (_pane case final pane?) {
          _restoreShownPending = false;
          _shownIn[pane] ??= true;
        }
      }
    }
    if (state?['width'] case final num width) {
      _width = width.toDouble().clamp(minWidth, maxWidth);
    }
    if (state?['listWidth'] case final num width) {
      _listWidth = width.toDouble().clamp(minListWidth, maxListWidth);
    }
    if (state?['listShown'] case final bool shown) _listShown = shown;
    if (state?['changesAsTree'] case final bool tree) _changesAsTree = tree;
    if (state?['atLeft'] case final bool left) {
      _layout = ChatLayout.of(sidebarAtRight: false, panelAtLeft: left);
    }
    if (state?['layout'] case final String name) {
      _layout = ChatLayout.values.asNameMap()[name] ?? _layout;
    }
    if (state?['searches'] case final Map<Object?, Object?> searches) {
      for (final MapEntry(:key, :value) in searches.entries) {
        if (value is Map) _keptSearches['$key'] = value.cast<String, Object?>();
      }
    }
    _viewStates.restore(state?['viewStates']);
  }

  /// Told when what [toJson] gives changed, to keep it.
  final VoidCallback? onSave;

  /// settings.json, where the commit's choices (the smart commit's Always
  /// and Never) are kept, as the IDE keeps them; none under test.
  final UserSettings? settings;

  /// Each conversation's own of each repository: its commit message, its
  /// commit being written, the log's row and changes selected; kept while
  /// the panel is (as the IDE's Source Control view keeps its own).
  final Map<Object, Map<IdeGitRepository, IdeScmSession>> _scm = Map.identity();

  /// The favorite branches, the same in every conversation.
  final IdeGitFavoriteBranches _favoriteBranches = IdeGitFavoriteBranches();

  /// Where each file's tab was left (its editor's scroll and carets, its
  /// markdown preview's line), by path: shown there when opened again, in
  /// any conversation, as the IDE's editors are; kept between runs.
  final IdeViewStates _viewStates = IdeViewStates();

  /// Where [path]'s tab was left.
  IdeViewState viewStateOf(String path) => _viewStates[path];

  /// Keeps where [path]'s tab is, [update]d.
  void keepViewState(
    String path,
    IdeViewState Function(IdeViewState kept) update,
  ) {
    if (_disposed) return;
    _viewStates.keep(path, update(_viewStates[path]));
    onSave?.call();
  }

  /// Keeps where [controller], [path]'s editor's, was left.
  void _keepViewState(String path, EditorSurfaceController controller) =>
      keepViewState(
        path,
        (kept) => kept.copyWith(
          selections: controller.selections,
          editor: controller.viewState,
        ),
      );

  /// [conversation]'s commit message, choices and log of [git]; its
  /// changes as a tree or a list as last picked ([changesAsTree]).
  IdeScmSession scmOf(Object conversation, IdeGitRepository git) =>
      (_scm[conversation] ??= {})[git] ??= IdeScmSession(
        settings: settings,
        favoriteBranches: _favoriteBranches,
      )..treeView = changesAsTree;

  /// The repositories folded under their headers on the changes page of
  /// each project (by its folder), as Source Control's.
  final Map<String, Set<String>> _scmCollapsed = {};

  Set<String> scmCollapsedOf(String root) =>
      _scmCollapsed.putIfAbsent(p.normalize(root), () => {});

  static const defaultWidth = 640.0;
  static const minWidth = 280.0;
  static const maxWidth = 1400.0;

  static const defaultListWidth = 220.0;
  static const minListWidth = 140.0;
  static const maxListWidth = 480.0;

  /// The most tabs open at once on a page, for a conversation: the oldest
  /// out of sight close.
  static const maxTabs = 12;

  bool get shown => _shown;
  bool _shown = false;

  double get width => _width;
  double _width = defaultWidth;

  /// The width of the list at the left of each page.
  double get listWidth => _listWidth;
  double _listWidth = defaultListWidth;

  /// Whether the list at the left of each page shows: as kept, unless a
  /// file the conversation opened put it out of the way ([open]'s
  /// `listAway`) until the panel is asked for itself or the list is.
  bool get listShown => _listShown && !_listAway;
  bool _listShown = true;
  bool _listAway = false;

  /// The changes as a tree of their folders (as the Source Control view's
  /// View as Tree), or as a list.
  bool get changesAsTree => _changesAsTree;
  bool _changesAsTree = true;

  /// Where it, the sidebar and the conversations are in the window.
  ChatLayout get layout => _layout;
  ChatLayout _layout = ChatLayout.sidebarChatPanel;

  set layout(ChatLayout layout) {
    if (layout == _layout) return;
    _layout = layout;
    _changed = true;
    notifyListeners();
    onSave?.call();
  }

  /// Whether it is at the conversations' left, not their right (Move Side
  /// Panel Left / Right): it keeps its width and pages there, the sidebar
  /// where it is.
  bool get atLeft => _layout.panelAtLeft;

  set atLeft(bool left) => layout = ChatLayout.of(
    sidebarAtRight: _layout.sidebarAtRight,
    panelAtLeft: left,
  );

  final Expando<SidePanelTabs> _tabs = Expando();

  /// Has the focus while it is anywhere in the panel: its keys (Close Tab)
  /// hold there. Of agents side by side, each pane's has its own
  /// ([focusNodeOf]).
  final FocusNode focusNode = FocusNode(debugLabel: 'side panel');

  final Map<Object, FocusNode> _focusNodes = Map.identity();

  /// The focus of [conversation]'s panel, beside its pane of agents side
  /// by side.
  FocusNode focusNodeOf(Object conversation) =>
      _focusNodes[conversation] ??= FocusNode(debugLabel: 'side panel');

  /// Whether the focus is in a panel: the window's, or a pane's.
  bool get hasFocus =>
      focusNode.hasFocus || _focusNodes.values.any((node) => node.hasFocus);

  /// The active conversation whose [_shownIn] entry [show], [hide], [isShown]
  /// and tab/page opening operate on (single-pane or focused split pane).
  /// None: the standalone window panel, [_shown].
  Object? Function()? pane;

  /// Whether [pane] drives a single window-level view (rather than one view
  /// per side-by-side pane): changes to [pane] are also kept as `'shown'` in
  /// [toJson], and [givenWay] reads the window's layout state.
  bool Function()? singlePane;

  Object? get _pane => pane?.call();

  /// Whether a restored `'shown': true` state still waits to seed the first
  /// active conversation once one exists.
  bool _restoreShownPending = false;

  /// Each conversation's panel shown or not: hidden until asked for there.
  final Expando<bool> _shownIn = Expando();

  /// Seeds a restored `'shown': true` state onto [conversation] once, if it
  /// was read before a conversation became active.
  void applyRestoredShown(Object conversation) {
    if (!_restoreShownPending || !_isolateSinglePane) return;
    _restoreShownPending = false;
    if (_shownIn[conversation] != null) return;
    _shownIn[conversation] = true;
    notifyListeners();
  }

  /// Whether [conversation]'s pane has its panel shown.
  bool shownIn(Object conversation) => (_isSinglePane && !_isolateSinglePane)
      ? _shown
      : (_shownIn[conversation] ?? false);

  /// Shown, or hidden, for [conversation].
  void setShownIn(
    Object conversation,
    bool shown, {
    bool resetListAway = true,
  }) {
    if (_isSinglePane && !_isolateSinglePane) {
      _restoreShownPending = false;
      if (shown) {
        _asks += 1;
        if (resetListAway) _listAway = false;
        if (!_setShown(true)) notifyListeners();
      } else {
        _setShown(false);
      }
      return;
    }
    final isActive = identical(conversation, _pane);
    if (isActive) _restoreShownPending = false;
    final keeps = isActive && _isSinglePane;
    if (shown) {
      _asks += 1;
      _asksIn[conversation] = asksIn(conversation) + 1;
      if (resetListAway) _listAway = false;
    }
    if (shownIn(conversation) == shown && !shown) return;
    _shownIn[conversation] = shown;
    final saved = keeps && _shown != shown;
    if (saved) {
      _shown = shown;
      _changed = true;
    }
    notifyListeners();
    if (saved) onSave?.call();
  }

  /// The tabs open for [conversation] (its session).
  SidePanelTabs tabsOf(Object conversation) =>
      _tabs[conversation] ??= SidePanelTabs();

  /// [to] has [from]'s panel as it was, its tabs and its being shown: the
  /// same conversation read anew.
  void carryOver(Object from, Object to) {
    if (_tabs[from] case final tabs?) _tabs[to] = tabs;
    if (_shownIn[from] case final shown?) _shownIn[to] = shown;
    if (_focusNodes.remove(from) case final node?) _focusNodes[to] = node;
    notifyListeners();
  }

  /// The files page's tree of each project (by its folder), kept while
  /// the panel is, so it stays expanded as it was.
  final Map<String, IdeExplorerController> _explorers = {};

  /// The tree of the project in [root], read with [files]; a multi-folder
  /// workspace's [roots] at its top (see [setRoots] as they change).
  IdeExplorerController explorerOf(
    String root,
    IdeFileService files, {
    Stream<void> Function(String directory)? watch,
    List<String> roots = const [],
    p.Context? paths,
  }) {
    final key = root;
    final explorer = _explorers[key];
    if (explorer != null && identical(explorer.files, files)) return explorer;
    explorer?.dispose();
    final made = _explorers[key] = IdeExplorerController(
      files: files,
      root: root,
      watch: watch,
      roots: roots,
      paths: paths ?? p.context,
    );
    if (_folderAsked case final folder? when made.shows(folder)) {
      _folderAsked = null;
      // Made as the page builds: changed after it.
      scheduleMicrotask(() => _revealFolder(folder));
    }
    return made;
  }

  /// The files page's text search of each project (by its folder), kept
  /// while the panel is: its query and results stay as they were when
  /// another page or project shows.
  final Map<String, IdeSearchSession> _searches = {};

  /// The search of the project in [root], run by [engine]; made once per
  /// project (its results then still there on coming back). Given
  /// [files], its results follow their files (an agent's edits), read
  /// with them and watched with [watch] (as the tree's own when null).
  IdeSearchSession searchOf(
    String root,
    IdeTextSearch engine, {
    IdeFileService? files,
    Stream<void> Function(String directory)? watch,
  }) {
    final search = _searches[root] ??= _keptSearch(
      root,
      IdeSearchSession(engine: engine),
    );
    if (files != null) {
      search
        ..read = files.read
        ..watch =
            watch ??
            switch (files) {
              final IdeHostFiles files => files.watchDirectory,
              _ => watchDirectory,
            };
    }
    return search;
  }

  /// Each project's search as it was left ([IdeSearchSession.kept]), its
  /// files to include and exclude and its options, kept between runs.
  final Map<String, Map<String, Object?>> _keptSearches = {};

  /// [search] as [root]'s was left, kept as it changes.
  IdeSearchSession _keptSearch(String root, IdeSearchSession search) {
    search
      ..restore(_keptSearches[root])
      ..keptChanges.addListener(() {
        final kept = search.kept;
        if (mapEquals(kept, _keptSearches[root] ?? const {})) return;
        if (kept.isEmpty) {
          _keptSearches.remove(root);
        } else {
          _keptSearches[root] = kept;
        }
        onSave?.call();
      });
    return search;
  }

  /// The projects whose files page shows the search rather than the tree.
  final Set<String> _searching = {};

  /// Whether the project in [root] shows its files page's search.
  bool searchShown(String root) => _searching.contains(root);

  void setSearchShown(String root, bool shown) {
    final changed = shown ? _searching.add(root) : _searching.remove(root);
    if (changed) notifyListeners();
  }

  /// Has the tree of the workspace in [root] show [roots], its folders
  /// now.
  void setRoots(String root, List<String> roots) =>
      _explorers[root]?.roots = roots;

  /// The repository picked on the changes page of each multi-folder
  /// workspace (by its folder): its folder's path.
  final Map<String, String> _repositories = {};

  /// The folder whose repository's changes show for the workspace in
  /// [root]; none picked yet when null (its first's show).
  String? repositoryOf(String root) => _repositories[p.normalize(root)];

  void selectRepository(String root, String folder) {
    if (_repositories[p.normalize(root)] == folder) return;
    _repositories[p.normalize(root)] = folder;
    notifyListeners();
  }

  /// The worktree of [folder]'s repository picked for [conversation]'s
  /// changes; null while they follow its agent.
  String? worktreeOf(Object conversation, String folder) =>
      _worktrees[conversation]?[p.normalize(folder)];

  /// Shows [path]'s changes for [folder]'s repository in [conversation];
  /// null to follow its agent again.
  void chooseWorktree(Object conversation, String folder, String? path) {
    final chosen = _worktrees.putIfAbsent(conversation, () => {});
    final key = p.normalize(folder);
    if (chosen[key] == path) return;
    if (path == null) {
      chosen.remove(key);
    } else {
      chosen[key] = path;
    }
    notifyListeners();
  }

  final Map<Object, Map<String, String>> _worktrees = Map.identity();

  /// Goes up each time it is asked for: shown, or a page or a tab opened in
  /// it. The window's sidebar gives way to it then where the two do not
  /// both fit, though it showed already (having given way to the sidebar).
  int get asks => _asks;
  int _asks = 0;

  /// As [asks], for [conversation]'s pane alone, of agents side by side.
  int asksIn(Object conversation) => _asksIn[conversation] ?? 0;
  final Expando<int> _asksIn = Expando();

  /// Whether it gave way to the conversations, though shown: the window's
  /// (or, of agents side by side, [conversation]'s pane's) too narrow for it
  /// beside them, it is out of their way until the room is back, or it is
  /// asked for again (see AgentSidePanelArea). Its toggles show it hidden
  /// meanwhile, and show it again.
  bool gaveWay([Object? conversation]) =>
      _gaveWay[conversation ?? _window] ?? false;
  final Expando<bool> _gaveWay = Expando();
  static final _window = Object();

  /// [gaveWay] the focused pane's, of agents side by side, else the
  /// window's: what [show] and [hide] are for.
  bool get givenWay =>
      (singlePane?.call() ?? false) ? gaveWay() : gaveWay(_pane);

  /// As AgentSidePanelArea lays it out.
  void setGaveWay(Object? conversation, bool gaveWay) {
    if (this.gaveWay(conversation) == gaveWay) return;
    _gaveWay[conversation ?? _window] = gaveWay;
    notifyListeners();
  }

  /// Shown: the focused pane's, of agents side by side ([pane]), else the
  /// window's.
  void show() {
    if (!_usesWindowShown) {
      if (_pane case final pane?) return setShownIn(pane, true);
    }
    _restoreShownPending = false;
    _asks += 1;
    _listAway = false;
    if (!_setShown(true)) notifyListeners();
  }

  void hide() {
    if (!_usesWindowShown) {
      if (_pane case final pane?) return setShownIn(pane, false);
    }
    _restoreShownPending = false;
    _setShown(false);
  }

  void toggle() => isShown ? hide() : show();

  /// Hides [conversation]'s: beside its pane where agents are side by
  /// side, else the window's.
  void hideFor(Object conversation) {
    if (!_usesWindowShown) return setShownIn(conversation, false);
    hide();
  }

  /// Whether the panel [show] and [hide] are for shows: the focused
  /// pane's, else the window's.
  bool get isShown => switch (_pane) {
    final pane? => shownIn(pane),
    null => _shown,
  };

  /// Shown for [conversation]: beside its pane where it is one of agents
  /// side by side, else the window's.
  void _showFor(Object conversation) {
    if (!_usesWindowShown) return setShownIn(conversation, true);
    show();
  }

  void showSection(Object conversation, SidePanelSection section) {
    tabsOf(conversation).section = section;
    _showFor(conversation);
  }

  /// Resolves the section currently shown for [conversation], normalizing
  /// [SidePanelTabs.section] back to [SidePanelSection.changes] whenever the
  /// dynamic orchestrator section is no longer [orchestratorAvailable].
  SidePanelSection effectiveSection(
    Object conversation, {
    required bool orchestratorAvailable,
  }) {
    final tabs = tabsOf(conversation);
    if (!orchestratorAvailable &&
        tabs.section == SidePanelSection.orchestrator) {
      tabs.section = SidePanelSection.changes;
    }
    return tabs.shown;
  }

  /// Opens [section] for [conversation] (asking for the panel again if it is
  /// hidden, gave way, or showing another section), or hides the panel if
  /// [section] is already visible ([currentlyShown]).
  void toggleSection(
    Object conversation,
    SidePanelSection section, {
    required bool currentlyShown,
    bool orchestratorAvailable = true,
  }) {
    final current = effectiveSection(
      conversation,
      orchestratorAvailable: orchestratorAvailable,
    );
    if (currentlyShown && current == section) {
      hideFor(conversation);
    } else {
      showSection(conversation, section);
    }
  }

  /// Shows [id] on the terminal page: a terminal (its instance), or a
  /// background command's output (its id).
  void openTerminal(Object conversation, Object id) {
    tabsOf(conversation).terminal = id;
    showSection(conversation, SidePanelSection.terminal);
  }

  /// Whether it changed.
  bool _setShown(bool shown) {
    if (shown == _shown) return false;
    _shown = shown;
    _changed = true;
    notifyListeners();
    onSave?.call();
    return true;
  }

  /// As dragged; kept once the drag ends ([save]).
  set width(double width) {
    final clamped = width.clamp(minWidth, maxWidth);
    if (clamped == _width) return;
    _width = clamped;
    _changed = true;
    notifyListeners();
  }

  /// As dragged; kept once the drag ends ([save]).
  set listWidth(double width) {
    final clamped = width.clamp(minListWidth, maxListWidth);
    if (clamped == _listWidth) return;
    _listWidth = clamped;
    _changed = true;
    notifyListeners();
  }

  void toggleList() {
    _listShown = _listAway || !_listShown;
    _listAway = false;
    _changed = true;
    notifyListeners();
    onSave?.call();
  }

  set changesAsTree(bool tree) {
    if (tree == _changesAsTree) return;
    _changesAsTree = tree;
    _changed = true;
    notifyListeners();
    onSave?.call();
  }

  void save() => onSave?.call();

  /// Shows [request] for [conversation], in front: a file on the files
  /// page, a file's changes on the changes page, the plan on its own; in
  /// the tab of the same file if there is one. [listAway]: a file opened
  /// from elsewhere (the conversation) shows alone, the page's list out
  /// of the way until it is asked for (see [listShown]).
  void open(
    Object conversation,
    FileOpenRequest request, {
    bool listAway = false,
  }) {
    final tabs = tabsOf(conversation);
    if (request.plan) return _openPlan(conversation, tabs, request);
    if (!request.diff) {
      if (listAway) {
        _listAway = true;
      } else if (!(_pane != null ? shownIn(conversation) : _shown)) {
        _listAway = false;
      }
    }
    final list = request.diff ? tabs.diffs : tabs.files;
    if (request.diff) {
      // One change at a time, as the log shows them: the one before goes,
      // but for edits not saved.
      list.removeWhere((tab) {
        final other = tab.path != request.path && !tab.dirty;
        if (other) tab._dropEdit(this);
        return other;
      });
    }
    var tab = list.where((tab) => tab.path == request.path).firstOrNull;
    if (tab == null) {
      tab = SidePanelTab(request);
      // In place of the one looked at last, if this is a look too.
      final looked = request.preview
          ? list.indexWhere((tab) => tab.preview)
          : -1;
      if (looked >= 0) {
        list[looked]._dropEdit(this);
        list[looked] = tab;
      } else {
        list.add(tab);
      }
      // The oldest out of sight close; not one with unsaved changes.
      while (list.length > maxTabs) {
        final oldest = list.indexWhere((tab) => !tab.dirty);
        if (oldest < 0 || oldest == list.length - 1) break;
        list.removeAt(oldest)._dropEdit(this);
      }
    } else {
      // Opened for itself: kept.
      if (!request.preview) tab._preview = false;
      tab
        ..request = request
        ..reveal += 1
        ..diffScroll = null;
    }
    if (request.diff) {
      tabs
        ..activeDiff = tab
        ..section = SidePanelSection.changes;
    } else {
      tabs
        ..active = tab
        ..section = SidePanelSection.files;
      _reveal(request.path);
    }
    _showAsked(conversation);
  }

  /// The plan page, [request]'s plan on it: read anew where it showed.
  void _openPlan(
    Object conversation,
    SidePanelTabs tabs,
    FileOpenRequest request,
  ) {
    if (tabs.plan case final tab? when tab.path == request.path) {
      tab
        ..request = request
        ..reveal += 1;
    } else {
      tabs.plan?._dropEdit(this);
      tabs.plan = SidePanelTab(request);
    }
    tabs.section = SidePanelSection.plan;
    _showAsked(conversation);
  }

  /// Shown, as a page or tab asked for in it: for [conversation], beside
  /// its pane where it is one of agents side by side.
  void _showAsked(Object conversation) {
    if (!_usesWindowShown) {
      return setShownIn(conversation, true, resetListAway: false);
    }
    _restoreShownPending = false;
    _asks += 1;
    if (!_shown) {
      _shown = true;
      _changed = true;
      notifyListeners();
      onSave?.call();
    } else {
      notifyListeners();
    }
  }

  /// Selects [path] in the tree of its project, as the explorer follows
  /// the editor.
  void _reveal(String path) {
    for (final explorer in _explorers.values) {
      if (explorer.shows(path)) unawaited(explorer.reveal(path));
    }
  }

  /// Shows the folder at [directory] for [conversation] (a folder the
  /// conversation names): the files page, its tree beside, the folder
  /// selected and expanded there; once the tree is made if it is not yet.
  void openFolder(Object conversation, String directory) {
    _listShown = true;
    _listAway = false;
    _changed = true;
    tabsOf(conversation).section = SidePanelSection.files;
    if (!_revealFolder(directory)) _folderAsked = directory;
    _showAsked(conversation);
    onSave?.call();
  }

  /// A folder asked for before the tree that shows it was made.
  String? _folderAsked;

  /// Whether a tree shows [directory]: selected and expanded in it.
  bool _revealFolder(String directory) {
    var shown = false;
    for (final explorer in _explorers.values) {
      if (!explorer.shows(directory)) continue;
      shown = true;
      unawaited(
        explorer.reveal(directory).then((_) => explorer.expand(directory)),
      );
    }
    return shown;
  }

  /// Keeps [tab] (a double click on it): the next look opens beside it.
  void pin(SidePanelTab tab) {
    if (!tab._preview) return;
    tab._preview = false;
    notifyListeners();
  }

  /// Puts [tab] at [index] among [conversation]'s others on its page (a
  /// tab dragged).
  void moveTab(Object conversation, SidePanelTab tab, int index) {
    final tabs = tabsOf(conversation);
    final list = tab.diff ? tabs.diffs : tabs.files;
    if (!list.remove(tab)) return;
    list.insert(index.clamp(0, list.length), tab);
    notifyListeners();
  }

  /// Brings [tab] to the front for [conversation], on its page.
  void activate(Object conversation, SidePanelTab tab) {
    final tabs = tabsOf(conversation);
    if (tab.diff) {
      tabs
        ..activeDiff = tab
        ..section = SidePanelSection.changes;
    } else {
      tabs
        ..active = tab
        ..section = SidePanelSection.files;
      _reveal(tab.path);
    }
    notifyListeners();
  }

  /// The changes page's Git log for [conversation], its changes open kept
  /// behind it.
  void showLog(Object conversation) {
    final tabs = tabsOf(conversation);
    if (tabs.activeDiff == null) return;
    tabs._leftDiff = tabs.activeDiff;
    tabs.activeDiff = null;
    notifyListeners();
  }

  /// The changes [showLog] left for [conversation], in front again if
  /// still open and nothing came in front since; whether they were.
  bool reopenDiff(Object conversation) {
    final tabs = tabsOf(conversation);
    final tab = tabs._leftDiff;
    tabs._leftDiff = null;
    if (tab == null || tabs.activeDiff != null || !tabs.diffs.contains(tab)) {
      return false;
    }
    activate(conversation, tab);
    return true;
  }

  /// Keeps [edit], its file's text as edited, with [tab] until it closes;
  /// its tab shows whether it has unsaved changes.
  void keepEdit(SidePanelTab tab, SidePanelFileEdit edit) {
    if (identical(tab.edit, edit)) return;
    tab._dropEdit(this);
    tab.edit = edit
      ..addListener(() {
        // A save may end once the panel is gone.
        if (!_disposed) notifyListeners();
      });
    notifyListeners();
  }

  /// Closes [tab], its changes not saved (see [SidePanelTab.dirty]);
  /// selects the one after it, else before it, else none. The plan's, its
  /// page with it, back to the changes page.
  void close(Object conversation, SidePanelTab tab) {
    final tabs = tabsOf(conversation);
    tab._dropEdit(this);
    if (identical(tabs.plan, tab)) {
      tabs.plan = null;
      if (tabs.section == SidePanelSection.plan) {
        tabs.section = SidePanelSection.changes;
      }
      return notifyListeners();
    }
    final list = tab.diff ? tabs.diffs : tabs.files;
    final index = list.indexOf(tab);
    if (index < 0) return;
    list.removeAt(index);
    final next = list.isEmpty ? null : list[index.clamp(0, list.length - 1)];
    if (identical(tabs.active, tab)) tabs.active = next;
    if (identical(tabs.activeDiff, tab)) tabs.activeDiff = next;
    notifyListeners();
  }

  /// Closes the tab in front of [conversation]'s page shown, as Close
  /// Editor; hides the panel where the page has none.
  void closeCurrent(Object conversation, {bool orchestratorAvailable = true}) {
    final tabs = tabsOf(conversation);
    final section = effectiveSection(
      conversation,
      orchestratorAvailable: orchestratorAvailable,
    );
    switch (section) {
      case SidePanelSection.files ||
          SidePanelSection.changes ||
          SidePanelSection.plan:
        if (tabs.current case final tab?) return close(conversation, tab);
      // Its tabs are the terminals themselves, killed by their own Close.
      case SidePanelSection.terminal ||
          SidePanelSection.usage ||
          SidePanelSection.orchestrator ||
          SidePanelSection.ports:
        break;
    }
    hide();
  }

  Map<String, Object?> toJson() => {
    'shown': _shown,
    'width': _width,
    'listWidth': _listWidth,
    'listShown': _listShown,
    'changesAsTree': _changesAsTree,
    if (_layout != ChatLayout.sidebarChatPanel) 'layout': _layout.name,
    if (_keptSearches.isNotEmpty) 'searches': {..._keptSearches},
    if (_viewStates.toJson((_) => true) case final states
        when states.isNotEmpty)
      'viewStates': states,
  };

  bool _disposed = false;

  /// Its tabs' files' highlighting, kept while they are open, for a tab
  /// shown again to be colored at once.
  final IdeCodeHighlights highlights = IdeCodeHighlights();

  @override
  void dispose() {
    _disposed = true;
    _isolationChanges?.removeListener(_onIsolationSettingChanged);
    highlights.dispose();
    focusNode.dispose();
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    for (final sessions in _scm.values) {
      for (final scm in sessions.values) {
        scm.dispose();
      }
    }
    _favoriteBranches.dispose();
    for (final explorer in _explorers.values) {
      explorer.dispose();
    }
    _explorers.clear();
    for (final search in _searches.values) {
      search.dispose();
    }
    _searches.clear();
    super.dispose();
  }
}
