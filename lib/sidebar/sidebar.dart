import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../base/give_way_row.dart';
import '../base/smooth_scroll.dart';
import '../chat/chat_keys.dart';
import '../chat/composer/composer_files.dart' show ComposerFile;
import '../chat/composer/composer_mock_data.dart' show fuzzyMatch;
import '../chat/composer/file_drop.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/hover_scroll_text.dart';
import '../chat/widgets/inline_rename_field.dart';
import '../chat/widgets/pixel_loader.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../chat/widgets/undo_toast.dart';
import '../forge/forge_api.dart' show ForgeState;
import '../forge/forge_ref.dart' show ForgeItemKind;
import '../forge/forge_view.dart' show forgeStateLook;
import '../icons/project_icon_picker.dart';
import '../icons/project_icon_view.dart';
import '../ide/host_paths.dart';
import '../ide/ide_button.dart' show IdeButtonColors;
import '../ide/ide_commands.dart' show ideUsesMacKeys;
import '../ide/ide_hover.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_list.dart';
import '../ide/ide_speed_search.dart';
import '../ide/ide_spinning.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../kernel/plugins/kernel_plugin_manager.dart';
import '../keybindings/chat_keybindings.dart';
import '../keybindings/default_keybindings.dart' show openSettingsCommandId;
import '../keybindings/keybinding_service.dart';
import '../l10n/l10n.dart';
import '../models/model_provider.dart' show parseModelRef;
import '../models/model_providers.dart';
import '../remote/remote_location.dart';
import '../remote/remote_status.dart' show sshErrorText;
import '../remote/ssh_host.dart' show SshHost, SshHostState, SshHosts;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../update/update_service.dart';
import '../workspace/chat_drag.dart';
import '../workspace/editor_launcher.dart';
import '../workspace/islands.dart';
import '../workspace/thread_status_mark.dart' show ThreadStatusMark;
import '../workspace/thread_tag.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/window_controls.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_dialog.dart';
import 'sidebar_attention.dart';
import 'sidebar_menu.dart';
import 'sidebar_times.dart';
import 'thread_tag_picker.dart';
import 'thread_tag_view.dart';
import '../theme/svg_icons.dart';

enum SidebarGrouping {
  folders('Folder tree', Icons.folder_open_outlined),
  project('Project', Icons.folder_outlined),
  time('Date', Icons.schedule_rounded),
  status('Status', Icons.radio_button_checked_rounded);

  const SidebarGrouping(this.label, this.icon);

  /// In English; see [localizedLabel].
  final String label;
  final IconData icon;

  String localizedLabel(AppLocalizations l10n) => switch (this) {
    folders => l10n.sidebarFolderTree,
    project => l10n.sidebarGroupingProject,
    time => l10n.sidebarGroupingDate,
    status => l10n.sidebarGroupingStatus,
  };

  /// `By project`, as the list's heading says how it is grouped.
  String localizedBy(AppLocalizations l10n) => switch (this) {
    folders => localizedLabel(l10n),
    project => l10n.sidebarByProject,
    time => l10n.sidebarByDate,
    status => l10n.sidebarByStatus,
  };
}

/// `now`, `5m`, `3h`, `2d`, `3w`, then the date; in [l10n]'s language
/// (English when null).
String relativeTime(DateTime time, DateTime now, [AppLocalizations? l10n]) {
  final strings = l10n ?? englishLocalizations;
  final elapsed = now.difference(time);
  if (elapsed.inMinutes < 1) return strings.sidebarTimeNow;
  if (elapsed.inHours < 1) return strings.sidebarTimeMinutes(elapsed.inMinutes);
  if (elapsed.inDays < 1) return strings.sidebarTimeHours(elapsed.inHours);
  if (elapsed.inDays < 7) return strings.sidebarTimeDays(elapsed.inDays);
  if (elapsed.inDays < 35) return strings.sidebarTimeWeeks(elapsed.inDays ~/ 7);
  return strings.sidebarMonthDay('${time.month}', time.day);
}

/// A heading and the agents under it.
class _Group {
  const _Group(
    this.id,
    this.label,
    this.threads, {
    this.project,
    this.archivedOf,
    this.parents = const [],
    this.folderPath,
    this.descendantThreads,
  });

  final List<String> parents;
  final String? folderPath;
  final List<AgentThread>? descendantThreads;
  bool get folder => folderPath != null;

  /// The agents summarized by this header (count, statuses, located state).
  List<AgentThread> get summaryThreads => descendantThreads ?? threads;

  final String id;
  final String label;
  final List<AgentThread> threads;

  /// Set for a project group, which can start a new agent there.
  final Project? project;

  /// Set for a group of a folder's archived agents.
  final Project? archivedOf;

  bool get pinned => id == _pinnedGroup;
  bool get pending => id == _pendingGroup;
}

class _FolderNode {
  final children = <String, _FolderNode>{};
  _Group? projectGroup;

  List<AgentThread> descendantThreads() => [
    ...?projectGroup?.threads,
    for (final child in children.values) ...child.descendantThreads(),
  ];

  Iterable<_Group> flatten(List<String> parents) sync* {
    for (final MapEntry(key: path, value: node) in children.entries) {
      final group = node.projectGroup;
      // Skip unbranched ancestors such as the drive and home directory.
      if (group == null && node.children.length == 1) {
        yield* node.flatten(parents);
        continue;
      }
      final id = group?.id ?? Workspace.folderGroup(path);
      final name = hostBasename(path);
      yield _Group(
        id,
        group?.label ?? (name.isEmpty ? path : name),
        group?.threads ?? const [],
        project: group?.project,
        parents: parents,
        folderPath: group == null ? path : null,
        descendantThreads: group == null || node.children.isNotEmpty
            ? node.descendantThreads()
            : null,
      );
      yield* node.flatten([...parents, id]);
    }
  }
}

List<_Group> _folderTree(List<_Group> projects, Workspace workspace) {
  final root = _FolderNode();
  final pinned = <_Group>[];
  for (final group in projects) {
    final project = group.project!;
    if (workspace.isPinnedProject(project)) {
      pinned.add(group);
      continue;
    }
    // A workspace's own path is private storage. Only a single member
    // gives it an unambiguous place in the local folder tree.
    final space = workspace.workspaceOf(project);
    final path = switch (space?.folders) {
      null => project.path,
      [final folder] => folder,
      _ => null,
    };
    final treePaths =
        path == null || project.host != null || RemoteLocation.isRemote(path)
        ? const <String>[]
        : Workspace.folderTreePaths(path, parentOnly: space != null);
    if (treePaths.isEmpty) {
      root.children[group.id] = _FolderNode()..projectGroup = group;
      continue;
    }
    var node = root;
    for (final key in treePaths) {
      node = node.children.putIfAbsent(key, _FolderNode.new);
    }
    // Keep the workspace distinct from a project opened at the same path.
    if (space != null) {
      node = node.children.putIfAbsent(group.id, _FolderNode.new);
    }
    node.projectGroup = group;
  }
  return [...pinned, ...root.flatten(const [])];
}

const _pendingGroup = 'pending';
const _pinnedGroup = 'pinned';

/// How much further in an aside's row is than the one it was asked
/// beside (see [Workspace.askBeside]).
const _asideIndent = 16.0;

/// The groups of the archived agents, a folder's each, while they show:
/// their ids' start.
const _archivedGroup = 'archived';

/// Where an agent dragged within the list would go: in [group], before or
/// after an agent there, or on top (neither).
@immutable
class _Spot {
  const _Spot(this.group, {this.before, this.after});

  final _Group group;
  final AgentThread? before;
  final AgentThread? after;

  @override
  bool operator ==(Object other) =>
      other is _Spot &&
      other.group.id == group.id &&
      identical(other.before, before) &&
      identical(other.after, after);

  @override
  int get hashCode => Object.hash(group.id, before, after);
}

/// What the list shows of a group: its rows, and how many more there are
/// (shown on asking), or that all are and can be fewer again.
typedef _Rows = ({List<AgentThread> threads, int more, bool less});

enum _ListRowKind { header, thread, scrollSection, more, pinZone }

/// Tree connector shape drawn on a child conversation row under its parent.
enum SidebarAsideLine {
  /// Has another visible sibling below (`├─`).
  middle,

  /// Last visible child under its parent (`╰─`).
  last,
}

typedef _ThreadLocation = ({int outerIndex, int? innerIndex, String? groupId});

/// Visible row data, independent of whether the list built its widget.
class _ListRow {
  const _ListRow(
    this.kind,
    this.group,
    this.key,
    this.extent, {
    this.thread,
    this.more,
    this.asideLine,
    this.sectionRows,
  });

  final _ListRowKind kind;
  final _Group group;
  final Key key;
  final double extent;
  final AgentThread? thread;
  final _Rows? more;

  /// Non-null when [thread] is a nested child conversation under its parent,
  /// specifying whether siblings continue below it.
  final SidebarAsideLine? asideLine;

  bool get aside => asideLine != null;

  /// Rows scrolled inside a height-capped project section ([_ListRowKind.scrollSection]).
  final List<_ListRow>? sectionRows;
}

/// What the window asks of its sidebar, for the chat's keybindings: the
/// agents in the order it lists them.
class SidebarLink {
  _SidebarState? _state;

  /// Whether a sidebar is built (shown, or tucked away beside the chat).
  bool get attached => _state != null;

  /// The agents listed, top to bottom (not those of collapsed groups);
  /// null without a sidebar.
  List<AgentThread>? get visibleThreads => _state?._visibleThreads();
}

/// Agents list: new agent, search and customize, the agents grouped by
/// project, date or status, pinned ones on top and archived ones tucked
/// away at the bottom.
class Sidebar extends StatefulWidget {
  const Sidebar({
    super.key,
    required this.workspace,
    required this.onCollapse,
    this.onOpened,
    this.onOpenFolder,
    this.onAddSshHost,
    this.onOpenFolderOn,
    this.editSshHost,
    this.onOpenSettings,
    this.onPlugins,
    this.pluginsOpen = false,
    this.pluginManager,
    this.onSchedules,
    this.schedulesOpen = false,
    this.onSearch,
    this.onCustomize,
    this.customizing = false,
    this.onStash,
    this.stashing = false,
    this.stashes,
    this.drag,
    this.link,
    this.current,
    this.onSelect,
    this.onNewAgent,
    this.updates,
    this.onUpdate,
    this.setup,
    this.surface,
    this.atRight = false,
    this.showTopBar = true,
  });

  /// Under it: [AppColors.sidebarSurface] by default; none where the
  /// window's own color is under it already.
  final Color? surface;

  /// At the window's right (see ChatLayout): its collapse button at its
  /// left, by the conversations.
  final bool atRight;

  /// Whether to draw the top title bar row with its own collapse button
  /// (disabled when the workbench draws a single shared top title bar above
  /// the sidebar and conversations).
  final bool showTopBar;

  /// Over the foot's row: the setup checklist folded ("Setup n/m"), which
  /// shows nothing when the checklist does not fold there.
  final Widget? setup;

  final Workspace workspace;

  /// The app's updates: while one waits to be installed
  /// ([UpdateService.pending]), an Update button beside the gear, which
  /// runs [onUpdate] (Restart to Update).
  final UpdateService? updates;
  final VoidCallback? onUpdate;

  /// The agent shown where the sidebar is, selected among the rows: an
  /// agent's window's own; by default the workspace's current one.
  final AgentThread? current;

  /// Shows an agent picked here; by default the workspace selects it.
  final ValueChanged<AgentThread>? onSelect;

  /// Opens a new agent in a project (by default the current one's); by
  /// default the workspace creates it.
  final ValueChanged<Project?>? onNewAgent;

  /// Opens a project's folder in an app (a project's menu); replaceable
  /// under test.
  @visibleForTesting
  static Future<bool> Function(Editor editor, String path) launch =
      openInEditor;
  final VoidCallback onCollapse;

  /// Where rows are dragged to show beside the open agent; none when null.
  final ChatDrag? drag;

  /// Asks for a folder to open as a project; null where there is none to
  /// ask (the web).
  final VoidCallback? onOpenFolder;

  /// Adds an SSH host (connected to, then a folder there to open, or not),
  /// listed once connected: the heading switches between this machine and
  /// the hosts. None, none added here.
  final VoidCallback? onAddSshHost;

  /// Asks for a folder of an SSH host to open as a project.
  final ValueChanged<String>? onOpenFolderOn;

  /// How to edit an SSH host's connection (the host picker's form): null
  /// where it cannot be (one of `~/.ssh/config`, edited there).
  final VoidCallback? Function(String host)? editSshHost;

  /// Opens the settings: the gear at the bottom; none without it.
  final VoidCallback? onOpenSettings;

  /// Shows the plugins manager in place of the chat; no Plugins row
  /// without it.
  final VoidCallback? onPlugins;

  /// It shows: the Plugins row is selected.
  final bool pluginsOpen;

  /// Optional plugin manager whose [KernelPluginManager.availableUpdateCount]
  /// drives the Plugins row's numeric badge.
  final KernelPluginManager? pluginManager;

  /// Shows the built-in task scheduler in place of the chat; no Schedules row
  /// without it.
  final VoidCallback? onSchedules;

  /// It shows: the Schedules row is selected.
  final bool schedulesOpen;

  /// Opens the search palette (agents, what was said in them, files,
  /// actions); no Search row without it.
  final VoidCallback? onSearch;

  /// Shows Claude Code's customizations in place of the chat; no
  /// Customize row without it.
  final VoidCallback? onCustomize;

  /// They show: the Customize row is selected.
  final bool customizing;

  /// Shows the stashes in place of the chat (docs/stash.md); no Stash row
  /// without it.
  final VoidCallback? onStash;

  /// They show: the Stash row is selected.
  final bool stashing;

  /// The stashes each conversation carries out, on its row; none without
  /// the Stash.
  final SidebarStashes? stashes;

  /// An agent was opened or created from here (the drawer closes).
  final VoidCallback? onOpened;

  /// Reaches this sidebar from the window.
  final SidebarLink? link;

  @override
  State<Sidebar> createState() => _SidebarState();
}

enum _FolderDropTarget { newChat, list }

final class _FolderDropDelegate implements FileDropDelegate {
  const _FolderDropDelegate(this._onOver, this._onLeave, this._onDrop);

  final VoidCallback _onOver;
  final VoidCallback _onLeave;
  final ValueChanged<List<ComposerFile>> _onDrop;

  @override
  void fileDragOver(Offset position, List<ComposerFile> files) => _onOver();

  @override
  void fileDragLeave() => _onLeave();

  @override
  void fileDrop(Offset position, List<ComposerFile> files) => _onDrop(files);
}

class _SidebarState extends State<Sidebar>
    with IdeKeyboardList<Sidebar>, SingleTickerProviderStateMixin<Sidebar>
    implements ChatDragList {
  static const _rowHeight = IdeListColors.rowHeight;
  static const _headerHeight = 32.0;
  static const _moreHeight = 24.0;
  static const _listBottomPadding = 12.0;
  static const _maxOtherProjectsVisible = 6;
  static const _selectionSlideMinMs = 180.0;
  static const _selectionSlideMaxExtraMs = 70.0;
  static const _selectionSlideMaxStepMs = 32.0;
  static final Listenable _neverNotify = ChangeNotifier();

  /// The agents a project shows until asked for more (pinned ones apart).
  static const _recent = 5;

  AgentThread? _renaming;
  final Set<AgentThread> _summarizing = {};

  /// Renaming the SSH host switched to, in the heading.
  bool _renamingHost = false;

  /// The heading's host icon, the icon picker's anchor.
  final GlobalKey _hostIconKey = GlobalKey();

  /// Keeps the relative times current.
  late final Timer _clock;

  Workspace get _workspace => widget.workspace;

  // Kept by the workspace, between runs and as the sidebar is built anew
  // (between the docked sidebar and the drawer, not built while closed).
  SidebarGrouping get _grouping =>
      SidebarGrouping.values.asNameMap()[_workspace.sidebarGrouping] ??
      SidebarGrouping.project;
  bool get _showArchived => _workspace.showArchived;

  final ScrollController _listScroll = SmoothScrollController();
  final Map<String, SmoothScrollController> _sectionScrolls = {};
  final ValueNotifier<int> _sectionScrollTick = ValueNotifier(0);
  final Set<String> _activeSectionIds = {};
  bool _sectionPruneScheduled = false;
  double? _listViewportHeight;
  final FocusNode _listFocus = FocusNode();
  final IdeListSelection<AgentThread> _listSelection = IdeListSelection();

  /// Slides the single-row selection highlight between agent rows.
  final ValueNotifier<double> _selectionSlideProgress = ValueNotifier(0);

  /// Fires only when a slide finishes so the overlay and target row hand off
  /// locally without rebuilding the rest of the sidebar.
  final ValueNotifier<int> _selectionSlideDone = ValueNotifier(0);
  late final Listenable _selectionSlideRepaint = Listenable.merge([
    _selectionSlideProgress,
    _listScroll,
    _sectionScrollTick,
  ]);
  Ticker? _selectionTicker;
  Duration? _lastSlideElapsed;
  double _selectionDurationMs = _selectionSlideMinMs;
  AgentThread? _selectionThread;
  double? _selectionFrom;
  double? _selectionTo;
  double? _selectionFromLeft;
  double? _selectionToLeft;
  bool _selectionSliding = false;

  bool _rowsDirty = true;
  AgentThread? _listedCurrent;

  /// The agent whose row was just clicked to open it: in view, under the
  /// pointer, it is not scrolled to (see [_revealCurrent]).
  AgentThread? _clickedOpen;
  List<Project> _listProjects = const [];
  List<_ListRow> _listRows = const [];

  /// The groups listed, those the speed search hides too.
  List<_Group> _listGroups = const [];

  /// The asides listed under each conversation, as [_groups] took them out
  /// of the groups.
  Map<AgentThread, List<AgentThread>> _asides = const {};
  List<double> _rowOffsets = const [0];
  Map<Key, int> _rowIndices = const {};
  Map<AgentThread, _ThreadLocation> _threadLocations = const {};
  List<AgentThread> _orderedThreads = const [];
  Timer? _autoScroll;
  Offset? _dragPosition;
  Offset? _projectDragPosition;
  List<Project> _projectDragProjects = const [];

  /// Speed search, as IntelliJ's trees have: typed with the list focused (a
  /// row or a project clicked), the project whose name matches best is
  /// scrolled to; its characters matched stand out. Only the list's keys:
  /// what is typed elsewhere (the chat's input, wherever the pointer is)
  /// stays there.
  String _speedQuery = '';

  /// The project headers the search matches, top to bottom, by their
  /// groups' ids: the characters of their names matched.
  Map<String, List<int>> _speedHits = const {};

  /// The project found, among [_speedHits] (or found before, while none
  /// matches).
  String? _speedFound;

  /// Shows the archived agents or hides them; shown, they are scrolled to,
  /// at the bottom of the list.
  void _toggleArchived() {
    final show = !_showArchived;
    _workspace.showArchived = show;
    if (!show) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_scrollToEnd());
    });
  }

  /// The list lays out only nearby rows; its extent can settle by a few
  /// pixels as the last rows enter the viewport.
  Future<void> _scrollToEnd() async {
    for (var i = 0; i < 4; i++) {
      if (!mounted || !_listScroll.hasClients) return;
      final position = _listScroll.position;
      final end = position.maxScrollExtent;
      if (position.pixels >= end) return;
      await position.animateTo(
        end,
        duration: Duration(milliseconds: i == 0 ? 240 : 120),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      _rowsDirty = true;
      setState(() {});
    });
    _workspace.addListener(_markRowsDirty);
    SidebarTimes.shown.addListener(_timesChanged);
    _listFocus.addListener(_focusChanged);
    widget.link?._state = this;
    _attachDrag(widget.drag);
  }

  void _markRowsDirty() => _rowsDirty = true;

  void _timesChanged() => setState(_markRowsDirty);

  void _focusChanged() {
    if (!mounted) return;
    setState(() {
      // The keys taken elsewhere: the search is done.
      if (!_listFocus.hasFocus) _speedClear();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rowsDirty = true;
  }

  @override
  void didUpdateWidget(Sidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspace != widget.workspace) {
      oldWidget.workspace.removeListener(_markRowsDirty);
      widget.workspace.addListener(_markRowsDirty);
      _rowsDirty = true;
      _resetSelectionSlide();
    }
    if (oldWidget.link != widget.link) {
      if (oldWidget.link?._state == this) oldWidget.link!._state = null;
      widget.link?._state = this;
    }
    if (oldWidget.drag != widget.drag) {
      _dragPosition = null;
      _stopAutoScroll();
      _detachDrag(oldWidget.drag);
      _attachDrag(widget.drag);
    }
    // Plugins, Schedules, Customize or the Stash shown: its row is the one
    // picked, not the conversation picked before it.
    if (_onPage &&
        !(oldWidget.pluginsOpen ||
            oldWidget.schedulesOpen ||
            oldWidget.customizing ||
            oldWidget.stashing)) {
      _listSelection.select(null);
    }
  }

  /// Plugins, Schedules, Customize or the Stash is shown in place of the chat.
  bool get _onPage =>
      widget.pluginsOpen ||
      widget.schedulesOpen ||
      widget.customizing ||
      widget.stashing;

  @override
  void dispose() {
    if (widget.link?._state == this) widget.link!._state = null;
    _detachDrag(widget.drag);
    _workspace.removeListener(_markRowsDirty);
    SidebarTimes.shown.removeListener(_timesChanged);
    _clock.cancel();
    _autoScroll?.cancel();
    _selectionTicker?.dispose();
    _selectionSlideProgress.dispose();
    _selectionSlideDone.dispose();
    _listFocus.removeListener(_focusChanged);
    _listFocus.dispose();
    _listScroll.dispose();
    for (final controller in _sectionScrolls.values) {
      controller.removeListener(_onSectionScroll);
      controller.dispose();
    }
    _sectionScrolls.clear();
    _sectionScrollTick.dispose();
    super.dispose();
  }

  /// The agents listed, top to bottom (see [_buildList]).
  List<AgentThread> _visibleThreads() => [
    for (final group in _groups())
      if (_speedQuery.isEmpty
          ? !group.parents.any(_workspace.isCollapsed)
          : _speedHits.containsKey(group.id))
        for (final thread in _rows(group).threads) ...[
          thread,
          ..._asidesListed(thread),
        ],
  ];

  double _rowIndent(_Group group) =>
      _speedQuery.isEmpty ? math.min(60.0, group.parents.length * 12.0) : 0;

  bool _groupContains(_Group group, AgentThread? thread) =>
      thread != null &&
      group.summaryThreads.any(
        (one) => one == thread || (_asides[one]?.contains(thread) ?? false),
      );

  /// The asides listed under [thread]: folded, none but the one shown.
  List<AgentThread> _asidesListed(AgentThread thread) {
    final asides = _asides[thread] ?? const <AgentThread>[];
    if (!_workspace.asidesFolded(thread)) return asides;
    return [
      for (final aside in asides)
        if (identical(aside, _current)) aside,
    ];
  }

  /// Whether [group] folds: not the only project's, which is all there is.
  bool _collapsible(_Group group) => group.project == null || _projectsShown;

  bool _collapsed(_Group group) =>
      _collapsible(group) && _workspace.isCollapsed(group.id);

  /// Folded asides share their parent's slot, with the most urgent mark first.
  ThreadIndicator _indicatorOf(AgentThread thread) {
    var indicator = thread.indicator;
    if (_workspace.asidesFolded(thread)) {
      for (final aside in _asides[thread] ?? const <AgentThread>[]) {
        final next = aside.indicator;
        if (next.index < indicator.index) indicator = next;
      }
    }
    return indicator;
  }

  /// Keep all active threads visible, even when an unread dot takes the
  /// place of a background command's icon.
  bool _activeRow(AgentThread thread) {
    bool active(AgentThread one) =>
        one.shownStatus.index <= ThreadStatus.running.index;
    return active(thread) ||
        (_workspace.asidesFolded(thread) &&
            (_asides[thread]?.any(active) ?? false));
  }

  /// How many of [group]'s agents (and their asides) are at work, waiting
  /// on the user, or finished unseen: told on its header while it is
  /// folded, where its rows are not.
  Map<ThreadIndicator, int> _groupStatuses(_Group group) {
    final counts = <ThreadIndicator, int>{};
    for (final thread in group.summaryThreads) {
      for (final one in [thread, ...?_asides[thread]]) {
        final status = one.indicator;
        if (status != ThreadIndicator.idle) {
          counts[status] = (counts[status] ?? 0) + 1;
        }
      }
    }
    return counts;
  }

  /// A project's most recent agents, unless asked for all (the open one
  /// too, wherever it is, and those at work or waiting on the user: not to
  /// be lost under "show more").
  _Rows _rows(_Group group) {
    if (_collapsed(group)) return (threads: const [], more: 0, less: false);
    final all = group.threads;
    if (group.project == null || all.length <= _recent) {
      return (threads: all, more: 0, less: false);
    }
    if (_workspace.isExpanded(group.id)) {
      return (threads: all, more: 0, less: true);
    }
    final current = _current;
    final shown = [
      for (final (i, thread) in all.indexed)
        if (i < _recent || identical(thread, current) || _activeRow(thread))
          thread,
    ];
    return (threads: shown, more: all.length - shown.length, less: false);
  }

  /// A new agent nothing was sent to is listed only while it shows: one
  /// left for another is not worth a row.
  bool _listed(AgentThread thread) =>
      !_workspace.isHidden(thread.project) &&
      _workspace.listsHost(thread.project.host) &&
      (!thread.untouched ||
          identical(thread, _current) ||
          _workspace.grid.contains(thread));

  AgentThread? get _current => widget.current ?? _workspace.current;

  void _open(AgentThread thread) {
    (widget.onSelect ?? _workspace.select)(thread);
    widget.onOpened?.call();
  }

  /// A plain click opens immediately; modifier clicks only change selection.
  void _handleRowTap(AgentThread thread) {
    _listFocus.requestFocus();
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isShiftPressed) {
      _selectRange(thread);
      return;
    }
    if (ideUsesMacKeys ? keyboard.isMetaPressed : keyboard.isControlPressed) {
      setState(() => _listSelection.toggle(thread));
      return;
    }
    setState(() => _listSelection.select(thread));
    _clickedOpen = thread;
    _open(thread);
  }

  List<AgentThread> get _selectable => _orderedThreads;

  void _selectRange(AgentThread thread) =>
      setState(() => _listSelection.range(thread, _selectable));

  List<AgentThread> _targetsFor(AgentThread thread) =>
      _listSelection.values.length < 2 ||
          !_listSelection.values.contains(thread)
      ? [thread]
      : [
          for (final t in _orderedThreads)
            if (_listSelection.values.contains(t)) t,
        ];

  @override
  bool get listHasFocus => _listFocus.hasFocus;

  @override
  int get listLength => _selectable.length;

  @override
  int get listFocusedIndex => switch (_listSelection.focused) {
    final thread? => _selectable.indexOf(thread),
    null => -1,
  };

  @override
  int get listPageSize => ideRowsPerPage(_listScroll, rowHeight: _rowHeight);

  @override
  bool get listSupportsMultiselect => true;

  @override
  bool get listHasSelection =>
      _listSelection.focused != null || _listSelection.values.isNotEmpty;

  @override
  void listFocusAt(int index) {
    final visible = _selectable;
    if (visible.isEmpty) return;
    final thread = visible[index.clamp(0, visible.length - 1)];
    setState(() => _listSelection.select(thread));
    _revealRow(thread);
  }

  @override
  void listSelect() {
    if (_listSelection.focused case final thread?) _open(thread);
  }

  @override
  void listExpandSelection(int delta) {
    final visible = _selectable;
    if (visible.isEmpty) return;
    final index = listFocusedIndex;
    if (index < 0) return listFocusAt(0);
    final next = visible[(index + delta).clamp(0, visible.length - 1)];
    _selectRange(next);
    _revealRow(next);
  }

  @override
  void listSelectAll() => setState(() => _listSelection.selectAll(_selectable));

  @override
  void listClear() => setState(() => _listSelection.select(null));

  KeyEventResult _onListKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _renaming != null) {
      return KeyEventResult.ignored;
    }
    if (FloatingRegistry.handleKey(event) case final result?) return result;
    // Searching, its keys come first; else a key bound is the binding's.
    if (_speedQuery.isNotEmpty && _speedKey(event)) {
      return KeyEventResult.handled;
    }
    int rows(Object? args) => args is num ? args.toInt() : 1;
    final commands = <String, void Function(Object?)>{
      'list.focusDown': (args) => listFocusNext(rows(args)),
      'list.focusUp': (args) => listFocusNext(-rows(args)),
      'list.focusPageDown': (_) => listFocusPage(1),
      'list.focusPageUp': (_) => listFocusPage(-1),
      'list.focusFirst': (_) => listFocusFirst(),
      'list.focusLast': (_) => listFocusLast(),
      'list.expandSelectionDown': (_) => listExpandSelection(1),
      'list.expandSelectionUp': (_) => listExpandSelection(-1),
      'list.selectAll': (_) => listSelectAll(),
      'list.clear': (_) => listClear(),
      'list.select': (_) => listSelect(),
      'list.toggleExpand': (_) => listToggleExpand(),
    };
    final resolution = KeybindingService.instance.resolveEvent(
      event,
      context: (key) => switch (key) {
        'listFocus' || 'listSupportsKeyboardNavigation' => true,
        'listSupportsMultiselect' => listSupportsMultiselect,
        'listHasSelectionOrFocus' => listHasSelection,
        'inputFocus' || 'textInputFocus' => false,
        _ => null,
      },
      canRun: (item) => commands.containsKey(item.command),
    );
    if (resolution case KeybindingFound(:final command, :final item)) {
      commands[command]!(item.entry.args);
      return KeyEventResult.handled;
    }
    if (_speedKey(event)) return KeyEventResult.handled;
    return ideListNavigationKeys.contains(event.logicalKey)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  void _onSectionScroll() {
    if (_selectionSliding) {
      _stopSelectionSlide();
      _selectionFrom = _selectionTo;
      _selectionSlideDone.value++;
    }
    _sectionScrollTick.value++;
  }

  SmoothScrollController _sectionScrollFor(String groupId) =>
      _sectionScrolls.putIfAbsent(
        groupId,
        () => SmoothScrollController()..addListener(_onSectionScroll),
      );

  void _scheduleSectionScrollPrune() {
    if (_sectionPruneScheduled) return;
    _sectionPruneScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sectionPruneScheduled = false;
      if (!mounted) return;
      final stale = [
        for (final id in _sectionScrolls.keys)
          if (!_activeSectionIds.contains(id)) id,
      ];
      for (final id in stale) {
        final controller = _sectionScrolls.remove(id);
        controller?.removeListener(_onSectionScroll);
        controller?.dispose();
      }
    });
  }

  /// Maximum body height for a project group when other projects share the
  /// sidebar: keeps up to [_maxOtherProjectsVisible] other project headers
  /// reachable without scrolling past a long project.
  double? _maxProjectSectionHeight(int projectCount) {
    final viewport = _listViewportHeight;
    if ((_grouping != SidebarGrouping.project &&
            _grouping != SidebarGrouping.folders) ||
        _speedQuery.isNotEmpty ||
        projectCount <= 1 ||
        viewport == null ||
        !viewport.isFinite ||
        viewport <= 0) {
      return null;
    }
    final otherProjects = math.min(projectCount - 1, _maxOtherProjectsVisible);
    final reserved = math.min(otherProjects * _headerHeight, viewport * 0.45);
    final available =
        viewport - _headerHeight - _moreHeight - _listBottomPadding - reserved;
    final minHeight = math.min(
      _recent * _rowHeight,
      math.max(_rowHeight * 2, viewport - _headerHeight - _moreHeight),
    );
    return math.max(minHeight, available).floorToDouble();
  }

  void _revealRow(AgentThread thread) {
    final loc = _threadLocations[thread];
    if (loc == null) return;
    if (loc.innerIndex case final inner?) {
      final groupId = loc.groupId!;
      final sectionScroll = _sectionScrolls[groupId];
      final top = inner * _rowHeight;
      final bottom = top + _rowHeight;
      if (sectionScroll != null && sectionScroll.hasClients) {
        ideRevealRange(sectionScroll, top, bottom);
        final sectionTop = _rowOffsets[loc.outerIndex];
        final sectionBottom = _rowOffsets[loc.outerIndex + 1];
        final rowTop = (sectionTop + top - sectionScroll.offset)
            .clamp(sectionTop, math.max(sectionTop, sectionBottom - _rowHeight))
            .toDouble();
        ideRevealRange(_listScroll, rowTop, rowTop + _rowHeight);
      } else {
        ideRevealRange(
          _listScroll,
          _rowOffsets[loc.outerIndex],
          _rowOffsets[loc.outerIndex + 1],
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final scroll = _sectionScrolls[groupId];
          if (scroll != null && scroll.hasClients) {
            ideRevealRange(scroll, top, bottom);
          }
        });
      }
      return;
    }
    ideRevealRange(
      _listScroll,
      _rowOffsets[loc.outerIndex],
      _rowOffsets[loc.outerIndex + 1],
    );
  }

  /// The open agent brought into view, once another is open (its pane
  /// clicked, a shortcut, the search): its row; in a folded project, the
  /// project's header, marked (see [_GroupHeader.located]), the project
  /// left folded as the user had it.
  void _revealCurrent() {
    final current = _current;
    // Searching, the list is the search's.
    if (current == null || _onPage || _speedQuery.isNotEmpty) return;
    if (_threadLocations[current] case final loc?) {
      if (loc.innerIndex case final inner?) {
        _bringSectionRowTo(loc.outerIndex, loc.groupId!, inner);
        return;
      }
      return _bringTo(loc.outerIndex);
    }
    for (final (index, row) in _listRows.indexed) {
      if (row.kind == _ListRowKind.header &&
          _collapsed(row.group) &&
          _groupContains(row.group, current)) {
        return _bringTo(index);
      }
    }
  }

  void _bringSectionRowTo(int outerIndex, String groupId, int innerIndex) {
    void scrollInner() {
      final scroll = _sectionScrolls[groupId];
      if (scroll == null || !scroll.hasClients) return;
      final position = scroll.position;
      final view = position.viewportDimension;
      final top = innerIndex * _rowHeight - position.pixels;
      final bottom = top + _rowHeight;
      if (top >= view * .15 && bottom <= view * .85) return;
      final target = (innerIndex * _rowHeight - view / 3).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() < 1) return;
      unawaited(
        position.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    }

    if (_listScroll.hasClients) {
      final position = _listScroll.position;
      final view = position.viewportDimension;
      final sectionTop = _rowOffsets[outerIndex];
      final sectionBottom = _rowOffsets[outerIndex + 1];
      final visibleTop = sectionTop - position.pixels;
      final visibleBottom = sectionBottom - position.pixels;
      if (visibleTop < 0 || visibleBottom > view) {
        final header = _listRows
            .take(outerIndex)
            .toList()
            .lastIndexWhere((row) => row.kind == _ListRowKind.header);
        final anchor = header >= 0 ? _rowOffsets[header] - 8 : sectionTop - 8;
        final target = anchor.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() >= 1) {
          unawaited(
            position.animateTo(
              target,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      }
    }
    final scroll = _sectionScrolls[groupId];
    if (scroll != null && scroll.hasClients) {
      scrollInner();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) scrollInner();
      });
    }
  }

  /// Scrolls row [index] to a third of the way down the list, where it is
  /// seen, an agent's project's header above it where that fits, unless it
  /// is well within the list already (not near its top or bottom edge,
  /// where it would go unnoticed).
  void _bringTo(int index) {
    if (!_listScroll.hasClients) return;
    final position = _listScroll.position;
    final view = position.viewportDimension;
    final top = _rowOffsets[index] - position.pixels;
    final bottom = _rowOffsets[index + 1] - position.pixels;
    if (top >= view * .15 && bottom <= view * .85) return;
    var at = _rowOffsets[index] - view / 3;
    if (_listRows[index].kind != _ListRowKind.header) {
      final header = _listRows
          .take(index)
          .toList()
          .lastIndexWhere((row) => row.kind == _ListRowKind.header);
      // The header at the top, where the row is still in the upper half.
      if (header >= 0 &&
          _rowOffsets[index + 1] - _rowOffsets[header] <= view / 2) {
        at = math.min(at, _rowOffsets[header] - 8);
      }
    }
    final target = at.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 1) return;
    unawaited(
      position.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  /// Speed search's keys, the list's own: a character typed searches;
  /// while it does, Backspace, Escape, Enter and the arrows are its.
  bool _speedKey(KeyEvent event) {
    if (event is KeyUpEvent || _renaming != null || _renamingHost) {
      return false;
    }
    if (_speedQuery.isNotEmpty) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.escape:
          _speedEnd();
          return true;
        case LogicalKeyboardKey.backspace:
          final query = _speedQuery.characters.skipLast(1).toString();
          query.isEmpty ? _speedEnd() : _speedSearch(query);
          return true;
        case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
          _speedEnter();
          return true;
        case LogicalKeyboardKey.arrowDown:
          _speedStep(1);
          return true;
        case LogicalKeyboardKey.arrowUp:
          _speedStep(-1);
          return true;
      }
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return false;
    }
    final char = event.character;
    if (char == null ||
        char.isEmpty ||
        char.codeUnitAt(0) < 0x20 ||
        char.codeUnitAt(0) == 0x7f) {
      return false;
    }
    // Space is the list's (toggles a group); no projects, nothing to find.
    if (_speedQuery.isEmpty && (char == ' ' || _listProjects.isEmpty)) {
      return false;
    }
    _speedSearch(_speedQuery + char);
    return true;
  }

  void _speedClear() {
    if (_speedQuery.isNotEmpty) _rowsDirty = true;
    _speedQuery = '';
    _speedHits = const {};
    _speedFound = null;
  }

  /// Ends the search, every project listed again: the agent picked among
  /// those it showed kept in view, else the project found.
  void _speedEnd() {
    if (_speedQuery.isEmpty) return;
    final found = _speedHits.containsKey(_speedFound) ? _speedFound : null;
    final shown = {..._orderedThreads};
    setState(_speedClear);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_listSelection.focused case final thread?
          when shown.contains(thread)) {
        _revealRow(thread);
      } else if (found != null) {
        _revealHeader(found);
      }
    });
  }

  /// Finds [query] among the projects' names, listing only those it
  /// matches: the best match, the one found before while it is as good.
  void _speedSearch(String query) {
    final hits = <String, ({List<int> indexes, int score})>{};
    for (final group in _listGroups) {
      if (group.project == null) continue;
      if (fuzzyMatch(group.label, query) case final hit?) {
        hits[group.id] = hit;
      }
    }
    String? best;
    for (final MapEntry(:key, :value) in hits.entries) {
      final bestScore = best == null ? null : hits[best]!.score;
      if (bestScore == null ||
          value.score > bestScore ||
          (value.score == bestScore && key == _speedFound)) {
        best = key;
      }
    }
    setState(() {
      _speedQuery = query;
      _speedHits = {
        for (final MapEntry(:key, :value) in hits.entries) key: value.indexes,
      };
      if (best != null) _speedFound = best;
      _rowsDirty = true;
    });
    if (best == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealHeader(best!);
    });
  }

  /// The next match below (or above) the one found.
  void _speedStep(int delta) {
    final ids = _speedHits.keys.toList();
    if (ids.isEmpty) return;
    final at = ids.indexOf(_speedFound ?? '');
    final next = ids[(at + delta).clamp(0, ids.length - 1)];
    setState(() => _speedFound = next);
    _revealHeader(next);
  }

  /// Into the project found: unfolded, its first agent focused.
  void _speedEnter() {
    final id = _speedFound;
    final group = _speedHits.containsKey(id)
        ? _listGroups.where((group) => group.id == id).firstOrNull
        : null;
    setState(_speedClear);
    if (group == null) return;
    _workspace.setCollapsed([...group.parents, group.id], false);
    final first = _rows(group).threads.firstOrNull;
    if (first != null) setState(() => _listSelection.select(first));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      first == null ? _revealHeader(group.id) : _revealRow(first);
    });
  }

  void _revealHeader(String id) {
    final index = _rowIndices[ValueKey(id)];
    if (index == null) return;
    ideRevealRange(_listScroll, _rowOffsets[index], _rowOffsets[index + 1]);
  }

  void _create([Project? project]) {
    // Where the sidebar lists: the open agent's project if it is there.
    project ??= switch (_current?.project) {
      final current? when _workspace.listsHost(current.host) => current,
      _ => _workspace.sidebarProjectsHere.firstOrNull,
    };
    if (widget.onNewAgent case final open?) {
      open(project);
    } else {
      _workspace.create(project: project);
    }
    widget.onOpened?.call();
  }

  List<_Group> _groups() {
    final l10n = context.l10n;
    final tagFiltering = _workspace.hasSidebarTagFilter;
    final threads = [
      for (final thread in _workspace.threads)
        // Archived ones are listed whatever their project: the footer
        // counts them all, so one of a project taken off the sidebar (see
        // [Workspace.hideProject]) would be counted with no way back.
        if ((thread.archived
                ? _workspace.listsHost(thread.project.host)
                : _listed(thread)) &&
            _workspace.listsInSidebar(thread) &&
            (!tagFiltering || _workspace.matchesSidebarTagFilter(thread)))
          thread,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    // Sub-conversations (/btw asides and delegated child conversations)
    // nested under their parent whenever the parent is listed with them
    // (both archived, or neither), including cross-project children.
    final listed = threads.toSet();
    _asides = {
      for (final MapEntry(key: parent, value: asides)
          in _workspace.asidesByParent.entries)
        if (listed.contains(parent))
          parent: [
            for (final aside in asides)
              if (_workspace.listsInSidebar(aside) &&
                  aside.archived == parent.archived &&
                  (!tagFiltering || _workspace.matchesSidebarTagFilter(aside)))
                aside,
          ],
    }..removeWhere((_, asides) => asides.isEmpty);
    final nested = {for (final asides in _asides.values) ...asides};
    threads.removeWhere(nested.contains);
    final active = [
      for (final thread in threads)
        if (!thread.archived) thread,
    ];
    bool isPendingBucket(AgentThread thread) {
      final ind = _indicatorOf(thread);
      return ind == ThreadIndicator.needsInput ||
          ind == ThreadIndicator.unread ||
          ind == ThreadIndicator.pending;
    }

    int pendingRank(AgentThread thread) => switch (_indicatorOf(thread)) {
      ThreadIndicator.needsInput => 0,
      ThreadIndicator.unread => 1,
      ThreadIndicator.pending => 2,
      _ => 3,
    };

    DateTime pendingAt(AgentThread thread) => switch (_indicatorOf(thread)) {
      ThreadIndicator.needsInput => thread.needsInputSince ?? thread.updatedAt,
      ThreadIndicator.unread => thread.lastCompletedAt ?? thread.updatedAt,
      ThreadIndicator.pending => thread.pendingSince ?? thread.updatedAt,
      _ => thread.updatedAt,
    };

    final pendingThreads = _grouping == SidebarGrouping.status
        ? const <AgentThread>[]
        : ([
            for (final thread in active)
              if (isPendingBucket(thread)) thread,
          ]..sort((a, b) {
            final byRank = pendingRank(a).compareTo(pendingRank(b));
            if (byRank != 0) return byRank;
            return pendingAt(b).compareTo(pendingAt(a));
          }));
    final pendingSet = pendingThreads.toSet();
    final pinned = _workspace.inPinnedOrder([
      for (final thread in active)
        if (thread.pinned && !pendingSet.contains(thread)) thread,
    ]);
    final rest = [
      for (final thread in active)
        if (!thread.pinned && !pendingSet.contains(thread)) thread,
    ];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    int daysAgo(AgentThread thread) {
      final time = thread.updatedAt;
      return today.difference(DateTime(time.year, time.month, time.day)).inDays;
    }

    List<_Group> grouped() {
      switch (_grouping) {
        case SidebarGrouping.folders:
        case SidebarGrouping.project:
          final byProject = <Project, List<AgentThread>>{};
          for (final thread in rest) {
            (byProject[thread.project] ??= []).add(thread);
          }
          final projects = [
            for (final project in _workspace.sidebarProjectsHere)
              if (!tagFiltering || (byProject[project]?.isNotEmpty ?? false))
                _Group(
                  Workspace.projectGroup(project.path),
                  // Every host's together: a remote one's says where it is.
                  switch (project.host) {
                    final host? when _workspace.sidebarAllHosts =>
                      '${project.name} · ${_workspace.hostLabel(host)}',
                    _ => project.name,
                  },
                  _workspace.inProjectOrder(
                    project,
                    byProject[project] ?? const [],
                  ),
                  project: project,
                ),
          ];
          return _grouping == SidebarGrouping.folders && projects.length > 1
              ? _folderTree(projects, _workspace)
              : projects;
        case SidebarGrouping.time:
          final todayList = <AgentThread>[];
          final yesterdayList = <AgentThread>[];
          final weekList = <AgentThread>[];
          final olderList = <AgentThread>[];
          for (final thread in rest) {
            final days = daysAgo(thread);
            if (days <= 0) {
              todayList.add(thread);
            } else if (days == 1) {
              yesterdayList.add(thread);
            } else if (days <= 7) {
              weekList.add(thread);
            } else {
              olderList.add(thread);
            }
          }
          return [
            _Group('today', l10n.sidebarToday, todayList),
            _Group('yesterday', l10n.sidebarYesterday, yesterdayList),
            _Group('week', l10n.sidebarPrevious7Days, weekList),
            _Group('older', l10n.sidebarOlder, olderList),
          ];
        case SidebarGrouping.status:
          final needsInput = <AgentThread>[];
          final running = <AgentThread>[];
          final unread = <AgentThread>[];
          final pending = <AgentThread>[];
          final idle = <AgentThread>[];
          for (final thread in rest) {
            switch (_indicatorOf(thread).status) {
              case ThreadStatus.needsInput:
                needsInput.add(thread);
              case ThreadStatus.running:
                running.add(thread);
              case ThreadStatus.unread:
                unread.add(thread);
              case ThreadStatus.pending:
                pending.add(thread);
              case ThreadStatus.idle:
                idle.add(thread);
            }
          }
          return [
            _Group('needsInput', l10n.sidebarNeedsInput, needsInput),
            _Group('running', l10n.sidebarRunning, running),
            _Group('unread', l10n.sidebarUnread, unread),
            _Group('pending', l10n.sidebarPending, pending),
            _Group('idle', l10n.sidebarDone, idle),
          ];
      }
    }

    return [
      // Top aggregated pending queue (needsInput, unread, manual pending),
      // auto-hidden when empty and omitted in status grouping to avoid duplication.
      if (pendingThreads.isNotEmpty)
        _Group(_pendingGroup, l10n.sidebarPendingSection, pendingThreads),
      // While an agent is dragged, a place to pin it, if none is yet.
      if (pinned.isNotEmpty || _pinZone)
        _Group(_pinnedGroup, l10n.sidebarPinned, pinned),
      ...grouped(),
      // By folder, the one talked in last first.
      if (_showArchived)
        for (final project in {
          for (final thread in threads)
            if (thread.archived) thread.project,
        })
          _Group(
            '$_archivedGroup:${project.path}',
            l10n.sidebarArchivedIn(project.name),
            [
              for (final thread in threads)
                if (thread.archived && thread.project == project) thread,
            ],
            archivedOf: project,
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: widget.surface ?? AppColors.sidebarSurface,
      child: Listener(
        // On the way up, so a click lands on the row it went down on
        // before every project is listed again.
        onPointerUp: (_) => _speedEnd(),
        child: _buildContent(),
      ),
    );
  }

  _FolderDropTarget? _folderDropOver;
  late final FileDropDelegate _newChatDropDelegate = _FolderDropDelegate(
    () => _setFolderDropOver(_FolderDropTarget.newChat),
    () => _clearFolderDropOver(_FolderDropTarget.newChat),
    _dropProjectFolders,
  );
  late final FileDropDelegate _listDropDelegate = _FolderDropDelegate(
    () => _setFolderDropOver(_FolderDropTarget.list),
    () => _clearFolderDropOver(_FolderDropTarget.list),
    _dropProjectFolders,
  );

  FileDropDelegate _folderDropDelegate(_FolderDropTarget target) =>
      switch (target) {
        _FolderDropTarget.newChat => _newChatDropDelegate,
        _FolderDropTarget.list => _listDropDelegate,
      };

  void _setFolderDropOver(_FolderDropTarget target) {
    if (!mounted || _folderDropOver == target) return;
    setState(() => _folderDropOver = target);
  }

  void _clearFolderDropOver(_FolderDropTarget target) {
    if (!mounted || _folderDropOver != target) return;
    setState(() => _folderDropOver = null);
  }

  void _dropProjectFolders(List<ComposerFile> files) {
    if (mounted && _folderDropOver != null) {
      setState(() => _folderDropOver = null);
    }
    _workspace.addProjectFolders(files.map((file) => file.path));
  }

  // Keep the list in place when its grouping or host changes. The translucent
  // drop region lets pointer events reach the controls beneath it.
  Widget _folderDrop({
    required _FolderDropTarget target,
    required bool enabled,
    required BorderRadius borderRadius,
    EdgeInsetsGeometry margin = EdgeInsets.zero,
    required Widget child,
  }) {
    if (!enabled && _folderDropOver == target) {
      _folderDropOver = null;
    }
    final highlighted = enabled && _folderDropOver == target;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        // Keep the drop region in the same slot so showing the highlight
        // never remounts it and clears [FileDrops._over].
        if (enabled)
          Positioned.fill(
            child: FileDropRegion(
              delegate: _folderDropDelegate(target),
              directoriesOnly: true,
            ),
          ),
        if (highlighted)
          Positioned.fill(
            child: IgnorePointer(
              child: Padding(
                padding: margin,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.accent.withValues(alpha: 0.08),
                    border: Border.all(
                      color: AppColors.accent.withValues(alpha: 0.45),
                    ),
                    borderRadius: borderRadius,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildContent() {
    return ListenableBuilder(
      listenable: _workspace,
      builder: (context, _) {
        _ensureRows();
        final host = _workspace.sidebarHost;
        final needsFolder = _workspace.sidebarProjectsHere.isEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The toggle lives in the window's header on Windows (see
            // window_header/), which is where this row would have been.
            if (!WindowControls.drawsHeader && widget.showTopBar)
              _buildTopBar(),
            _folderDrop(
              target: _FolderDropTarget.newChat,
              enabled:
                  needsFolder && host == null && widget.onOpenFolder != null,
              margin: const EdgeInsets.fromLTRB(
                8,
                AppMetrics.contentInset,
                8,
                6,
              ),
              borderRadius: BorderRadius.circular(Islands.controlRadius),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  8,
                  AppMetrics.contentInset,
                  8,
                  6,
                ),
                // A new chat picks its folder over its input (see
                // NewChatFolderBar): a folder first only without any.
                child: _NewAgentButton(
                  onTap: switch (host) {
                    _ when !needsFolder => _create,
                    final remote? => () => widget.onOpenFolderOn?.call(remote),
                    null => widget.onOpenFolder ?? () {},
                  },
                ),
              ),
            ),
            if (widget.onPlugins case final plugins?)
              switch (widget.pluginManager) {
                final manager? => ListenableBuilder(
                  listenable: manager,
                  builder: (context, _) => _NavRow(
                    icon: Codicons.extensions,
                    label: context.l10n.sidebarPlugins,
                    selected: widget.pluginsOpen,
                    badge: manager.availableUpdateCount,
                    badgeHover: manager.availableUpdateCount > 0
                        ? context.l10n.pluginsUpdatesSidebarBadge(
                            manager.availableUpdateCount,
                          )
                        : null,
                    onTap: plugins,
                  ),
                ),
                null => _NavRow(
                  icon: Codicons.extensions,
                  label: context.l10n.sidebarPlugins,
                  selected: widget.pluginsOpen,
                  onTap: plugins,
                ),
              },
            if (widget.onSchedules case final schedules?)
              _NavRow(
                icon: Codicons.clock,
                label: context.l10n.sidebarSchedules,
                selected: widget.schedulesOpen,
                onTap: schedules,
              ),
            if (widget.onSearch case final search?)
              _NavRow(
                icon: Codicons.search,
                label: context.l10n.sidebarSearch,
                hover: ChatKeys.titleWithKey(
                  context.l10n.cmdChatSearch,
                  ChatCommandIds.search,
                  ChatKeys.chatLayout,
                ),
                onTap: search,
              ),
            if (widget.onCustomize case final customize?)
              _NavRow(
                icon: Codicons.plug,
                label: context.l10n.sidebarCustomize,
                selected: widget.customizing,
                onTap: customize,
              ),
            if (widget.onStash case final stash?)
              switch (widget.stashes) {
                final stashes? => ListenableBuilder(
                  listenable: stashes.changes,
                  builder: (context, _) => _NavRow(
                    icon: Codicons.note,
                    label: context.l10n.stashTitle,
                    selected: widget.stashing,
                    badge: stashes.news(),
                    badgeHover: context.l10n.stashNewsSidebar(stashes.news()),
                    onTap: stash,
                  ),
                ),
                null => _NavRow(
                  icon: Codicons.note,
                  label: context.l10n.stashTitle,
                  selected: widget.stashing,
                  onTap: stash,
                ),
              },
            if (widget.onPlugins != null ||
                widget.onSchedules != null ||
                widget.onSearch != null ||
                widget.onCustomize != null ||
                widget.onStash != null)
              const SizedBox(height: 4),
            _buildGroupingBar(),
            Expanded(
              child: _folderDrop(
                target: _FolderDropTarget.list,
                enabled:
                    (_grouping == SidebarGrouping.project ||
                        _grouping == SidebarGrouping.folders) &&
                    _workspace.listsHost(null),
                margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                borderRadius: BorderRadius.circular(Islands.controlRadius),
                child: _buildList(),
              ),
            ),
            _buildFooter(),
          ],
        );
      },
    );
  }

  /// Under the window's traffic lights; aligned with the IDE's sidebar toggle
  /// right next to the traffic lights on the left (both docked and drawer), or
  /// tucked to the trailing edge when the sidebar is on the right.
  Widget _buildTopBar() {
    final right = widget.atRight;
    return TitleBarDoubleClick(
      child: SizedBox(
        height: AppMetrics.titleBarHeight,
        child: Row(
          children: [
            if (!right) ...[
              SizedBox(width: AppMetrics.trafficLightsWidth + 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: SidebarIconButton(
                  icon: Codicons.layoutSidebarLeft,
                  tooltip: context.l10n.windowHideSidebar,
                  command: 'workbench.action.toggleSidebarVisibility',
                  size: 22,
                  iconSize: 16,
                  color: IdeActionButton.foreground,
                  onTap: widget.onCollapse,
                ),
              ),
              const Spacer(),
            ] else ...[
              const Spacer(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: SidebarIconButton(
                  icon: Codicons.layoutSidebarRight,
                  tooltip: context.l10n.windowHideSidebar,
                  command: 'workbench.action.toggleSidebarVisibility',
                  size: 22,
                  iconSize: 16,
                  color: IdeActionButton.foreground,
                  onTap: widget.onCollapse,
                ),
              ),
              const SizedBox(width: 6),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGroupingBar() {
    // Searching, the filter is the whole row.
    if (_speedQuery.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 5, 8, 1),
        child: _buildSpeedHeading(),
      );
    }
    final collapseAll = _buildCollapseAll();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 2),
      child: GiveWayRow(
        children: [
          GiveWay.fill(
            minWidth: 44,
            _workspace.sshHosts.isEmpty
                ? Text(
                    context.l10n.sidebarAgents,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                : Align(
                    alignment: Alignment.centerLeft,
                    child: _buildHostSwitcher(),
                  ),
          ),
          GiveWay(
            SidebarAttentionButton(
              workspace: _workspace,
              surface: widget.surface,
              onSelect: _open,
            ),
            priority: 1,
            compact: SidebarAttentionButton(
              workspace: _workspace,
              surface: widget.surface,
              onSelect: _open,
              compact: true,
            ),
          ),
          GiveWay(collapseAll ?? const SizedBox.shrink()),
          GiveWay(
            _buildGroupingMenu(compact: false),
            priority: 0,
            compact: _buildGroupingMenu(compact: true),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupingMenu({required bool compact}) {
    final label = _grouping.localizedBy(context.l10n);
    final tags = _workspace.threadTags;
    final filterCount = _workspace.sidebarTagFilter.length;
    final filterActive = filterCount > 0;
    return SidebarMenu(
      // `Recent activity` and its check whole.
      width: 168,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      sidePanelWidth: 176,
      sidePanelBuilder: tags.isEmpty
          ? null
          : (context, close) => ThreadTagFilterPanel(
              tags: _workspace.threadTags,
              selectedTagIds: _workspace.sidebarTagFilter,
              onClear: _workspace.clearSidebarTagFilter,
              onToggle: (tag) => _workspace.toggleSidebarTagFilter(tag.id),
            ),
      items: () => [
        for (final grouping in SidebarGrouping.values)
          SidebarMenuItem(
            grouping.localizedLabel(context.l10n),
            icon: grouping.icon,
            checked: grouping == _grouping,
            onSelected: () => _workspace.sidebarGrouping = grouping.name,
          ),
        // How the projects are ordered: only while they are the groups.
        if (_grouping == SidebarGrouping.project) ...[
          const SidebarMenuItem.divider(),
          for (final (sort, label, icon) in [
            (
              ProjectSort.recent,
              context.l10n.sidebarProjectSortRecent,
              Icons.update_rounded,
            ),
            (
              ProjectSort.manual,
              context.l10n.sidebarProjectSortManual,
              Icons.drag_indicator_rounded,
            ),
          ])
            SidebarMenuItem(
              label,
              icon: icon,
              checked: sort == _workspace.projectSort,
              onSelected: () => _workspace.projectSort = sort,
            ),
        ],
      ],
      builder: (context, menu) {
        final style = ThemeSurfaceStyle.current;
        final dark = themeColors.dark;
        final activeAccent = style != null
            ? style.selectedTimeColor
            : AppColors.accent;
        final fgColor = filterActive
            ? (style != null ? AppColors.textPrimary : activeAccent)
            : style != null && (menu.isOpen)
            ? AppColors.textPrimary
            : AppColors.textMuted;
        final trigger = Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) {
              final textColor = filterActive
                  ? fgColor
                  : style != null && (hovered || menu.isOpen)
                  ? AppColors.textPrimary
                  : AppColors.textMuted;
              final chevronColor = filterActive
                  ? activeAccent
                  : style != null && menu.isOpen
                  ? AppColors.accent
                  : AppColors.textFaint;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: menu.open,
                child: OpticalControlSurface(
                  tier: OpticalControlTier.menuTrigger,
                  hovered: hovered,
                  selected: menu.isOpen || filterActive,
                  height: 20,
                  padding: EdgeInsets.only(left: compact ? 4 : 6, right: 2),
                  borderRadius: BorderRadius.circular(5),
                  fallbackDecoration: BoxDecoration(
                    color: filterActive
                        ? AppColors.accent.withValues(
                            alpha: hovered || menu.isOpen
                                ? (dark ? 0.24 : 0.16)
                                : (dark ? 0.16 : 0.10),
                          )
                        : hovered || menu.isOpen
                        ? AppColors.hover
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (compact)
                        Icon(_grouping.icon, size: 13, color: textColor)
                      else
                        Text(
                          label,
                          style: TextStyle(
                            color: textColor,
                            fontSize: 11.5,
                            fontWeight: filterActive ? FontWeight.w500 : null,
                          ),
                        ),
                      if (filterActive) ...[
                        const SizedBox(width: 3),
                        Text(
                          '$filterCount',
                          style: TextStyle(
                            color: activeAccent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 14,
                        color: chevronColor,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
        return compact
            ? IdeHover(
                message: filterActive ? '$label · $filterCount' : label,
                excludeFromSemantics: true,
                child: trigger,
              )
            : trigger;
      },
    );
  }

  /// What the speed search has been typed, in place of the heading, as a
  /// filter on: how many projects it leaves of all.
  Widget _buildSpeedHeading() => IdeSpeedSearchField(
    query: _speedQuery,
    found: _speedHits.length,
    total: _listProjects.length,
    onClear: _speedEnd,
  );

  /// Folds every group that folds, or, all folded, unfolds them (#300):
  /// shown where there are several to fold.
  Widget? _buildCollapseAll() {
    final groups = [
      for (final group in _listGroups)
        if (_collapsible(group)) group.id,
    ];
    if (groups.length < 2) return null;
    final expand = groups.every(_workspace.isCollapsed);
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: SidebarIconButton(
        icon: expand ? SvgIcons.expandAll : SvgIcons.collapseAll,
        tooltip: expand ? l10n.sidebarExpandAll : l10n.sidebarCollapseAll,
        size: 20,
        onTap: () => _workspace.setCollapsed(groups, !expand),
      ),
    );
  }

  /// The heading once there are SSH hosts: where the sidebar lists (this
  /// machine, or a host, its connection's dot after it), and a menu to
  /// switch, add a host, or open a folder there, reconnect, disconnect or
  /// remove it. A dot over the icon while agents elsewhere need the user.
  Widget _buildHostSwitcher() {
    final l10n = context.l10n;
    final hosts = SshHosts.instance;
    return ListenableBuilder(
      listenable: hosts,
      builder: (context, _) {
        final current = _workspace.sidebarHost;
        final all = _workspace.sidebarAllHosts;
        final elsewhere = _needingYou(
          where: (host) => !_workspace.listsHost(host),
        );
        // All's: the hosts of its projects that cannot be reached, which
        // it lists as if they could.
        final down = [
          if (all)
            for (final host in _workspace.sshHosts)
              if (hosts[host].down) host,
        ];
        final icon = _HostIcon(
          key: _hostIconKey,
          workspace: _workspace,
          host: current,
          all: all,
          attention: _mostUrgent(elsewhere),
        );
        if (_renamingHost && current != null) {
          return Row(
            children: [
              icon,
              const SizedBox(width: 5),
              Expanded(
                child: InlineRenameField(
                  initial: _workspace.hostLabel(current),
                  style: TextStyle(color: AppColors.text, fontSize: 11.5),
                  onDone: (name) {
                    setState(() => _renamingHost = false);
                    if (name != null) _workspace.renameHost(current, name);
                  },
                ),
              ),
            ],
          );
        }
        final label = all
            ? l10n.sidebarAllHosts
            : current == null
            ? l10n.sidebarThisMachine
            : _workspace.hostLabel(current);
        return SidebarMenu(
          width: 240,
          placement: (side: FloatingSide.bottom, align: FloatingAlign.start),
          items: () => _hostItems(l10n),
          builder: (context, menu) => HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => _RowHover(
              content: (context) => Text(
                [
                  if (current != null && label != current) current,
                  for (final host in down)
                    '${_workspace.hostLabel(host)}: '
                        '${_hostStateLabel(l10n, hosts[host])}',
                  elsewhere.isEmpty
                      ? l10n.sidebarSwitchHost
                      : l10n.sidebarElsewhereNeedsYou(elsewhere.length),
                ].join('\n'),
              ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: menu.open,
                child: OpticalControlSurface(
                  tier: OpticalControlTier.menuTrigger,
                  hovered: hovered,
                  selected: menu.isOpen,
                  height: 20,
                  padding: const EdgeInsets.only(left: 4, right: 2),
                  borderRadius: BorderRadius.circular(5),
                  fallbackDecoration: BoxDecoration(
                    color: hovered || menu.isOpen
                        ? AppColors.hover
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      icon,
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color:
                                ThemeSurfaceStyle.current != null &&
                                    (hovered || menu.isOpen)
                                ? AppColors.textPrimary
                                : AppColors.textMuted,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (current != null) ...[
                        const SizedBox(width: 5),
                        _HostDot(hosts[current]),
                      ] else if (all && down.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        const _HostDot.down(),
                      ],
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 14,
                        color: ThemeSurfaceStyle.current != null && menu.isOpen
                            ? AppColors.accent
                            : AppColors.textFaint,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The agents not archived that wait on the user or finished unseen, on
  /// the hosts [where] takes (null for this machine).
  List<AgentThread> _needingYou({required bool Function(String?) where}) => [
    for (final thread in _workspace.threads)
      if (!thread.archived &&
          (thread.status == ThreadStatus.needsInput ||
              thread.status == ThreadStatus.unread) &&
          where(thread.project.host) &&
          _workspace.isVisibleInSidebar(thread))
        thread,
  ];

  static ThreadStatus? _mostUrgent(List<AgentThread> threads) =>
      threads.any((t) => t.status == ThreadStatus.needsInput)
      ? ThreadStatus.needsInput
      : threads.isEmpty
      ? null
      : ThreadStatus.unread;

  List<SidebarMenuItem> _hostItems(AppLocalizations l10n) {
    final current = _workspace.sidebarHost;
    final hosts = SshHosts.instance;
    String? waiting(String? host) {
      final count = _needingYou(where: (h) => h == host).length;
      return count == 0 ? null : '$count';
    }

    final add = widget.onAddSshHost;
    final open = widget.onOpenFolderOn;
    final ssh = current == null ? null : hosts[current];
    final all = _workspace.sidebarAllHosts;
    return [
      SidebarMenuItem(
        l10n.sidebarAllHosts,
        leading: _HostIcon(
          workspace: _workspace,
          host: null,
          all: true,
          attention: null,
        ),
        checked: all,
        onSelected: () => _workspace.sidebarAllHosts = true,
      ),
      SidebarMenuItem(
        l10n.sidebarThisMachine,
        leading: _HostIcon(workspace: _workspace, host: null, attention: null),
        detail: waiting(null),
        checked: !all && current == null,
        onSelected: () => _workspace.sidebarHost = null,
      ),
      for (final host in _workspace.sshHosts)
        SidebarMenuItem(
          RemoteLocation.hostName(host),
          leading: _HostIcon(
            workspace: _workspace,
            host: host,
            attention: null,
          ),
          // Down, said over what waits there: it waits on the host too.
          detail: hosts[host].down
              ? _hostStateLabel(l10n, hosts[host])
              : waiting(host) ?? _hostStateLabel(l10n, hosts[host]),
          checked: current == host,
          onSelected: () => _workspace.sidebarHost = host,
        ),
      if (add != null) ...[
        const SidebarMenuItem.divider(),
        SidebarMenuItem(
          l10n.sidebarAddSshHost,
          icon: Codicons.add,
          onSelected: add,
        ),
      ],
      if (current != null && ssh != null) ...[
        const SidebarMenuItem.divider(),
        if (open != null)
          SidebarMenuItem(
            l10n.sidebarOpenFolderOn(current),
            icon: Codicons.folderOpened,
            onSelected: () => open(current),
          ),
        SidebarMenuItem(
          l10n.sidebarRenameHost,
          icon: Icons.edit_outlined,
          onSelected: () => setState(() => _renamingHost = true),
        ),
        if (widget.editSshHost?.call(current) case final edit?)
          SidebarMenuItem(
            l10n.sidebarEditHost,
            icon: Codicons.gear,
            onSelected: edit,
          ),
        SidebarMenuItem(
          l10n.sidebarChangeIcon,
          icon: Icons.emoji_emotions_outlined,
          onSelected: () => _openHostIconPicker(current),
        ),
        if (ssh.state == SshHostState.connected)
          SidebarMenuItem(
            l10n.sidebarDisconnectHost,
            icon: Codicons.debugDisconnect,
            onSelected: () => unawaited(ssh.close()),
          )
        else
          SidebarMenuItem(
            l10n.remoteReconnect,
            icon: Codicons.refresh,
            onSelected: () => ssh.reconnect().ignore(),
          ),
        SidebarMenuItem(
          l10n.sidebarRemoveHost,
          icon: Codicons.trash,
          destructive: true,
          onSelected: () => unawaited(_confirmRemoveHost(current)),
        ),
      ],
    ];
  }

  /// [host]'s icon picker, under its icon in the heading.
  void _openHostIconPicker(String host) {
    final box = _hostIconKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    ProjectIconPicker.toggle(
      context,
      workspace: _workspace,
      project: _workspace.hostIconProject(host),
      anchor: box.localToGlobal(Offset.zero) & box.size,
    );
  }

  Future<void> _confirmRemoveHost(String host) async {
    final confirmed = await showIdeModal<bool>(
      context,
      builder: (context) {
        final l10n = context.l10n;
        return _ConfirmDialog(
          title: l10n.sidebarRemoveHostTitle(RemoteLocation.hostName(host)),
          message: l10n.sidebarRemoveHostMessage,
          action: l10n.sidebarRemove,
        );
      },
    );
    if (confirmed ?? false) _workspace.removeSshHost(host);
  }

  /// A host switched to with no project there: a folder there to open.
  Widget _buildNoTagMatches() {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l10n.sidebarTagFilterEmpty,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textFaint, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Semantics(
            button: true,
            label: l10n.sidebarTagFilterClear,
            child: HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _workspace.clearSidebarTagFilter,
                child: OpticalControlSurface(
                  tier: OpticalControlTier.glass,
                  hovered: hovered,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  fallbackDecoration: BoxDecoration(
                    color: hovered ? AppColors.hover : Colors.transparent,
                    border: Border.all(color: AppColors.border),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    l10n.sidebarTagFilterClear,
                    style: TextStyle(
                      color: hovered ? AppColors.text : AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoProjectsOn(String host) {
    final open = widget.onOpenFolderOn;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.l10n.sidebarNoProjectsOn(RemoteLocation.hostName(host)),
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textFaint, fontSize: 12),
          ),
          if (open != null) ...[
            const SizedBox(height: 10),
            HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => open(host),
                child: OpticalControlSurface(
                  tier: OpticalControlTier.glass,
                  hovered: hovered,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  fallbackDecoration: BoxDecoration(
                    color: hovered ? AppColors.hover : Colors.transparent,
                    border: Border.all(color: AppColors.border),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Codicons.folderOpened,
                        size: 13,
                        color: ThemeSurfaceStyle.current != null && hovered
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          context.l10n.sidebarOpenFolderOn(
                            RemoteLocation.hostName(host),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ThemeSurfaceStyle.current != null && hovered
                                ? AppColors.textPrimary
                                : AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Anchors for the list and project icon popovers.
  final Map<Object, BuildContext> _slots = {};
  static const _listSlot = #list;

  void _stopSelectionSlide() {
    _selectionTicker?.stop();
    _lastSlideElapsed = null;
    _selectionSlideProgress.value = 0;
    _selectionSliding = false;
  }

  void _resetSelectionSlide() {
    _stopSelectionSlide();
    _selectionThread = null;
    _selectionFrom = null;
    _selectionTo = null;
    _selectionFromLeft = null;
    _selectionToLeft = null;
  }

  void _onSelectionSlideTick(Duration elapsed) {
    final last = _lastSlideElapsed;
    _lastSlideElapsed = elapsed;
    if (last == null) return;
    final rawMs = (elapsed - last).inMicroseconds / 1000.0;
    if (rawMs <= 0) return;
    // Cap per-frame advancement so a heavy chat-switch frame (especially in
    // debug builds) cannot swallow the whole slide in a single jump.
    final stepMs = math.min(rawMs, _selectionSlideMaxStepMs);
    final next = (_selectionSlideProgress.value + stepMs / _selectionDurationMs)
        .clamp(0.0, 1.0);
    _selectionSlideProgress.value = next;
    if (next >= 1.0) {
      _selectionTicker?.stop();
      _lastSlideElapsed = null;
      if (_selectionSliding && mounted) {
        _selectionSliding = false;
        _selectionFrom = _selectionTo;
        _selectionFromLeft = _selectionToLeft;
        _selectionSlideDone.value++;
      }
    }
  }

  /// Current origin of [thread] in the outer list's coordinate space.
  ({double left, double top})? _threadOuterRect(AgentThread thread) {
    final loc = _threadLocations[thread];
    if (loc == null) return null;
    final left = _rowIndent(_listRows[loc.outerIndex].group);
    if (loc.innerIndex case final inner?) {
      final scroll = _sectionScrolls[loc.groupId];
      final offset = scroll != null && scroll.hasClients ? scroll.offset : 0.0;
      return (
        left: left,
        top: _rowOffsets[loc.outerIndex] + inner * _rowHeight - offset,
      );
    }
    return (left: left, top: _rowOffsets[loc.outerIndex]);
  }

  /// The single visible thread row currently highlighted, if any; multi-select
  /// or an empty/hidden selection returns null so each row paints itself.
  ({AgentThread thread, double left, double top})? _singleSelectedRow() {
    final AgentThread? thread;
    if (_listSelection.values.length == 1) {
      thread = _listSelection.values.single;
    } else if (_listSelection.values.isEmpty &&
        !_onPage &&
        !_listFocus.hasFocus) {
      thread = _current;
    } else {
      thread = null;
    }
    if (thread == null) return null;
    final rect = _threadOuterRect(thread);
    if (rect == null) return null;
    return (thread: thread, left: rect.left, top: rect.top);
  }

  ({double left, double top}) _currentSelectionRect() {
    final fromTop = _selectionFrom ?? _selectionTo ?? 0;
    final fromLeft = _selectionFromLeft ?? _selectionToLeft ?? 0;
    final live = switch (_selectionThread) {
      final thread? => _threadOuterRect(thread),
      null => null,
    };
    final liveTop = live?.top ?? _selectionTo ?? fromTop;
    final liveLeft = live?.left ?? _selectionToLeft ?? fromLeft;
    if (!_selectionSliding) return (left: liveLeft, top: liveTop);
    final t = Curves.easeOutCubic.transform(_selectionSlideProgress.value);
    return (
      left: fromLeft + (liveLeft - fromLeft) * t,
      top: fromTop + (liveTop - fromTop) * t,
    );
  }

  ({double left, double top}) _selectionSlideScreenRect() {
    final scroll = _listScroll.hasClients ? _listScroll.offset : 0.0;
    final rect = _currentSelectionRect();
    return (left: rect.left, top: rect.top - scroll);
  }

  void _syncSelectionSlide(bool disableAnimations) {
    final target = _singleSelectedRow();
    if (target == null) {
      if (_selectionThread != null || _selectionSliding) {
        _resetSelectionSlide();
      }
      return;
    }
    if (_selectionThread == null) {
      _selectionThread = target.thread;
      _selectionFrom = target.top;
      _selectionTo = target.top;
      _selectionFromLeft = target.left;
      _selectionToLeft = target.left;
      _selectionSliding = false;
      return;
    }
    if (identical(target.thread, _selectionThread)) {
      final previousTop = _selectionTo ?? target.top;
      if (target.top != previousTop) {
        if (_selectionSliding) {
          final delta = target.top - previousTop;
          _selectionFrom = (_selectionFrom ?? previousTop) + delta;
        } else {
          _selectionFrom = target.top;
        }
        _selectionTo = target.top;
      }
      final previousLeft = _selectionToLeft ?? target.left;
      if (target.left != previousLeft) {
        if (_selectionSliding) {
          final delta = target.left - previousLeft;
          _selectionFromLeft = (_selectionFromLeft ?? previousLeft) + delta;
        } else {
          _selectionFromLeft = target.left;
        }
        _selectionToLeft = target.left;
      }
      return;
    }
    final current = _selectionSliding
        ? _currentSelectionRect()
        : (
            left: _selectionToLeft ?? target.left,
            top: _selectionTo ?? target.top,
          );
    final rawDelta = target.top - current.top;
    final leftDelta = target.left - current.left;
    if (disableAnimations || (rawDelta.abs() < 0.5 && leftDelta.abs() < 0.5)) {
      _stopSelectionSlide();
      _selectionThread = target.thread;
      _selectionFrom = target.top;
      _selectionTo = target.top;
      _selectionFromLeft = target.left;
      _selectionToLeft = target.left;
      return;
    }
    // Keep the slide exact whenever the previous row is on screen; when
    // jumping across a long list from far offscreen, cap the travel so the
    // highlight enters smoothly from the right direction.
    var start = current.top;
    if (_listScroll.hasClients) {
      final scroll = _listScroll.offset;
      final viewport = _listScroll.position.viewportDimension;
      final inView =
          current.top + _rowHeight >= scroll &&
          current.top <= scroll + viewport;
      final maxTravel = math.max(viewport, 320.0);
      if (!inView && rawDelta.abs() > maxTravel) {
        start = target.top - rawDelta.sign * maxTravel;
      }
    }
    final distance = (target.top - start).abs();
    _selectionDurationMs =
        _selectionSlideMinMs +
        (distance / 8).clamp(0.0, _selectionSlideMaxExtraMs);
    _selectionThread = target.thread;
    _selectionFrom = start;
    _selectionTo = target.top;
    _selectionFromLeft = current.left;
    _selectionToLeft = target.left;
    _selectionSliding = true;
    _selectionSlideProgress.value = 0;
    final ticker = _selectionTicker ??= createTicker(_onSelectionSlideTick);
    if (!ticker.isActive) {
      _lastSlideElapsed = null;
      ticker.start();
    }
  }

  Widget _buildSelectionSlide(
    BuildContext context, {
    required bool foreground,
  }) {
    final radius = BorderRadius.circular(
      Islands.on(context) ? Islands.rowRadius : 4,
    );
    final outline = IdeListColors.selectionOutline(
      focused: _listFocus.hasFocus,
    );
    final focusBorder = foreground && outline != null
        ? ThemeSurfaceStyle.focusOutlineBorder(
            context,
            fallback: outline,
            selected: true,
          )
        : null;
    if (foreground && focusBorder == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: _selectionSlideRepaint,
      child: RepaintBoundary(
        child: Container(
          key: foreground
              ? const ValueKey('sidebar.selectionSlide.outline')
              : const ValueKey('sidebar.selectionSlide.fill'),
          height: _rowHeight,
          margin: const EdgeInsets.symmetric(horizontal: IdeListColors.inset),
          decoration: foreground
              ? BoxDecoration(borderRadius: radius, border: focusBorder)
              : BoxDecoration(
                  borderRadius: radius,
                  color: IdeListColors.activeSelection,
                ),
        ),
      ),
      builder: (context, child) {
        final rect = _selectionSlideScreenRect();
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: rect.left,
              right: 0,
              top: rect.top,
              height: _rowHeight,
              child: child!,
            ),
          ],
        );
      },
    );
  }

  void _ensureRows() {
    final switched = !identical(_listedCurrent, _current);
    if (switched) _rowsDirty = true;
    if (!_rowsDirty) return;
    _listedCurrent = _current;
    final all = [
      for (final group in _groups())
        // Empty projects stay to start an agent in; other empty groups go.
        if (group.folder ||
            group.threads.isNotEmpty ||
            group.project != null ||
            group.pinned)
          group,
    ];
    _listGroups = all;
    _listProjects = [for (final group in all) ?group.project];
    // Searching, only the projects it matches.
    final groups = _speedQuery.isEmpty
        ? all
        : [
            for (final group in all)
              if (_speedHits.containsKey(group.id)) group,
          ];
    final rows = <_ListRow>[];
    final maxSectionHeight = _maxProjectSectionHeight(_listProjects.length);
    final activeSections = <String>{};
    for (final group in groups) {
      if (_speedQuery.isEmpty && group.parents.any(_workspace.isCollapsed)) {
        continue;
      }
      rows.add(
        _ListRow(_ListRowKind.header, group, ValueKey(group.id), _headerHeight),
      );
      if (group.pinned && group.threads.isEmpty) {
        rows.add(
          _ListRow(_ListRowKind.pinZone, group, const ValueKey(#pinZone), 30),
        );
      }
      final shown = _rows(group);
      final groupRows = <_ListRow>[];
      for (final thread in shown.threads) {
        groupRows.add(
          _ListRow(
            _ListRowKind.thread,
            group,
            ObjectKey(thread),
            _rowHeight,
            thread: thread,
          ),
        );
        final asides = _asidesListed(thread);
        for (final (i, aside) in asides.indexed) {
          groupRows.add(
            _ListRow(
              _ListRowKind.thread,
              group,
              ObjectKey(aside),
              _rowHeight,
              thread: aside,
              asideLine: i == asides.length - 1
                  ? SidebarAsideLine.last
                  : SidebarAsideLine.middle,
            ),
          );
        }
      }
      final contentHeight = groupRows.length * _rowHeight;
      if (group.project != null &&
          maxSectionHeight != null &&
          contentHeight > maxSectionHeight) {
        activeSections.add(group.id);
        rows.add(
          _ListRow(
            _ListRowKind.scrollSection,
            group,
            ValueKey('${group.id}.section'),
            maxSectionHeight,
            sectionRows: groupRows,
          ),
        );
      } else {
        rows.addAll(groupRows);
      }
      if (shown.more > 0 || shown.less) {
        rows.add(
          _ListRow(
            _ListRowKind.more,
            group,
            ValueKey('${group.id}.more'),
            _moreHeight,
            more: shown,
          ),
        );
      }
    }
    _activeSectionIds
      ..clear()
      ..addAll(activeSections);
    if (_sectionScrolls.keys.any((id) => !activeSections.contains(id))) {
      _scheduleSectionScrollPrune();
    }
    _listRows = rows;
    final offsets = <double>[0];
    for (final row in rows) {
      offsets.add(offsets.last + row.extent);
    }
    _rowOffsets = offsets;
    _rowIndices = {for (final (index, row) in rows.indexed) row.key: index};
    final locations = <AgentThread, _ThreadLocation>{};
    final orderedThreads = <AgentThread>[];
    for (final (index, row) in rows.indexed) {
      if (row.thread case final thread?) {
        locations[thread] = (
          outerIndex: index,
          innerIndex: null,
          groupId: null,
        );
        orderedThreads.add(thread);
      } else if (row.sectionRows case final sectionRows?) {
        for (final (innerIndex, innerRow) in sectionRows.indexed) {
          if (innerRow.thread case final thread?) {
            locations[thread] = (
              outerIndex: index,
              innerIndex: innerIndex,
              groupId: row.group.id,
            );
            orderedThreads.add(thread);
          }
        }
      }
    }
    _threadLocations = locations;
    _orderedThreads = orderedThreads;
    // Another agent shown, opened from wherever (a new one, the search,
    // a shortcut): the rows picked follow it, not left on the one before.
    if (switched && !_listSelection.values.contains(_current)) {
      _listSelection.select(
        _onPage || !_threadLocations.containsKey(_current) ? null : _current,
      );
    }
    // And the list goes to it, laid out first; not from its own row,
    // clicked: that moving away under the pointer.
    if (switched) {
      final clicked = identical(_current, _clickedOpen);
      _clickedOpen = null;
      if (!clicked) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _revealCurrent();
        });
      }
    }
    // The rows picked stay while the search hides them.
    if (_speedQuery.isEmpty) {
      _listSelection.values.retainWhere(_threadLocations.containsKey);
      if (!_threadLocations.containsKey(_listSelection.focused)) {
        _listSelection.focused = null;
      }
      if (!_threadLocations.containsKey(_listSelection.anchor)) {
        _listSelection.anchor = null;
      }
    }
    _rowsDirty = false;
  }

  void _toggleExpandedGroup(String groupId) {
    final expanding = !_workspace.isExpanded(groupId);
    _workspace.toggleExpanded(groupId);
    if (!expanding) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listScroll.hasClients) return;
      final headerIndex = _rowIndices[ValueKey(groupId)];
      final moreIndex = _rowIndices[ValueKey('$groupId.more')];
      if (headerIndex == null || moreIndex == null) return;
      final position = _listScroll.position;
      final view = position.viewportDimension;
      final headerTop = _rowOffsets[headerIndex];
      final moreBottom = _rowOffsets[moreIndex + 1] + _listBottomPadding;
      if (moreBottom <= position.pixels + view) return;
      final desired = math.min(headerTop, moreBottom - view);
      final target = desired.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() < 1) return;
      unawaited(
        position.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  Widget _buildScrollSection(_ListRow section) {
    final items = section.sectionRows!;
    final controller = _sectionScrollFor(section.group.id);
    final spot = _spot;
    return ScrollEdgeFade(
      fadeLength: 18,
      child: ListView.builder(
        key: ValueKey('sidebar.sectionList.${section.group.id}'),
        controller: controller,
        primary: false,
        padding: EdgeInsets.zero,
        itemCount: items.length,
        itemExtent: _rowHeight,
        itemBuilder: (context, index) {
          final item = items[index];
          final thread = item.thread!;
          final child = _buildRow(
            thread,
            section.group,
            asideLine: item.asideLine,
          );
          final before = identical(spot?.before, thread);
          final after = identical(spot?.after, thread);
          if (!before && !after) {
            return KeyedSubtree(key: item.key, child: child);
          }
          return Stack(
            key: item.key,
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: child),
              if (before)
                const Positioned(top: 0, left: 0, right: 0, child: _DropLine()),
              if (after)
                const Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: _DropLine(),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildList() => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      if (height.isFinite &&
          height > 0 &&
          (_listViewportHeight == null ||
              (height - _listViewportHeight!).abs() > 0.5)) {
        _listViewportHeight = height;
        _rowsDirty = true;
      }
      _ensureRows();
      final rows = _listRows;
      final projects = _listProjects;
      _syncSelectionSlide(MediaQuery.disableAnimationsOf(context));
      if (rows.isEmpty && _speedQuery.isEmpty) {
        if (_workspace.hasSidebarTagFilter) {
          return _buildNoTagMatches();
        }
        if (_workspace.sidebarHost case final host?) {
          return _buildNoProjectsOn(host);
        }
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            context.l10n.sidebarNoAgentsYet,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textFaint, fontSize: 12),
          ),
        );
      }
      return Focus(
        focusNode: _listFocus,
        onKeyEvent: _onListKey,
        child: _Slot(
          slot: _listSlot,
          slots: _slots,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              _listFocus.requestFocus();
              listClear();
            },
            // Faded out towards an edge scrolled past, as the conversation's
            // list is. Keep the sliding highlight outside ScrollEdgeFade and in
            // its own RepaintBoundary so animating frames never repaint the
            // shader mask or list rows.
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: ListenableBuilder(
                          listenable: _selectionSlideDone,
                          builder: (context, _) => _selectionSliding
                              ? _buildSelectionSlide(context, foreground: false)
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    child: ScrollEdgeFade(
                      child: ListView.builder(
                        controller: _listScroll,
                        padding: const EdgeInsets.only(
                          bottom: _listBottomPadding,
                        ),
                        itemCount: rows.length,
                        itemExtentBuilder: (index, _) =>
                            index < rows.length ? rows[index].extent : null,
                        findChildIndexCallback: (key) => _rowIndices[key],
                        itemBuilder: (context, index) {
                          final row = rows[index];
                          final child = switch (row.kind) {
                            _ListRowKind.header => _Slot(
                              slot: row.group.id,
                              slots: _slots,
                              child: _buildHeader(row.group, projects),
                            ),
                            _ListRowKind.thread => _buildRow(
                              row.thread!,
                              row.group,
                              asideLine: row.asideLine,
                            ),
                            _ListRowKind.scrollSection => _buildScrollSection(
                              row,
                            ),
                            _ListRowKind.pinZone => _PinZone(
                              height: _rowHeight,
                              active: _spot?.group.id == row.group.id,
                            ),
                            _ListRowKind.more => _MoreRow(
                              label: row.more!.less
                                  ? context.l10n.sidebarShowLess
                                  : context.l10n.sidebarShowMore(
                                      row.more!.more,
                                    ),
                              onTap: () => _toggleExpandedGroup(row.group.id),
                            ),
                          };
                          final spot = _spot;
                          final before =
                              (row.thread != null &&
                                  identical(spot?.before, row.thread)) ||
                              (row.kind == _ListRowKind.header &&
                                  row.group.project != null &&
                                  _projectSpot ==
                                      projects.indexOf(row.group.project!));
                          final after =
                              (row.thread != null &&
                                  identical(spot?.after, row.thread)) ||
                              (row.kind == _ListRowKind.header &&
                                  spot != null &&
                                  spot.group.id == row.group.id &&
                                  spot.before == null &&
                                  spot.after == null &&
                                  row.group.threads.isNotEmpty) ||
                              (index == rows.length - 1 &&
                                  _projectSpot == projects.length);
                          final indent = _rowIndent(row.group);
                          return Stack(
                            key: row.key,
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(left: indent, child: child),
                              if (before)
                                Positioned(
                                  top: 0,
                                  left: indent,
                                  right: 0,
                                  child: const _DropLine(),
                                ),
                              if (after)
                                Positioned(
                                  bottom: 0,
                                  left: indent,
                                  right: 0,
                                  child: const _DropLine(),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: ListenableBuilder(
                          listenable: _selectionSlideDone,
                          builder: (context, _) => _selectionSliding
                              ? _buildSelectionSlide(context, foreground: true)
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _buildHeader(_Group group, List<Project> projects) {
    final project = group.project;
    final collapsible = _collapsible(group);
    final hasClearablePending =
        group.pending &&
        [
          for (final thread in group.threads) ...[thread, ...?_asides[thread]],
        ].any((thread) {
          final indicator = thread.indicator;
          return indicator == ThreadIndicator.unread ||
              indicator == ThreadIndicator.pending;
        });
    final header = _GroupHeader(
      group: group,
      // Every host's together: how each remote project's host is, which
      // the heading does not say then.
      host: switch (project?.host) {
        final host? when _workspace.sidebarAllHosts => SshHosts.instance[host],
        _ => null,
      },
      collapsed: _collapsed(group),
      statuses: _collapsed(group) ? _groupStatuses(group) : const {},
      light: !collapsible,
      showCountWhenExpanded: group.pending,
      onClear: hasClearablePending
          ? () => _workspace.markAllPendingHandled(only: group.threads)
          : null,
      clearTooltip: hasClearablePending
          ? context.l10n.sidebarPendingClearAll
          : null,
      // As a row clicked: the list has the keys then (its speed search).
      onToggle: collapsible
          ? () {
              _listFocus.requestFocus();
              _workspace.toggleCollapsed(group.id);
            }
          : null,
      onCreate: project == null ? null : () => _create(project),
      // Dragged onto the panes, beside them; not in an agent's window,
      // which has its one conversation.
      dragNew: switch ((project, widget.drag)) {
        (final project?, final drag?) when widget.onNewAgent == null => (
          drag: drag,
          make: () => _workspace.dragAgent(project),
          onMissed: _workspace.dropDragAgent,
        ),
        _ => null,
      },
      // The archived agents' as the footer's toggle has it: unarchive or
      // delete them all.
      menu: project != null
          ? () => _projectItems(project)
          : group.archivedOf != null
          ? () => _archivedItems(context.l10n, project: group.archivedOf)
          : null,
      folders: project == null
          ? null
          : _workspace.workspaceOf(project)?.folders,
      added: project == null
          ? const []
          : _workspace.multiRootAt(project.path)?.added ?? const [],
      dragged: project != null && identical(project, _draggedProject),
      speedMatch: _speedHits[group.id],
      // The one the speed search found; else one folded over the agent open.
      located:
          (group.id == _speedFound && _speedHits.containsKey(group.id)) ||
          (_speedQuery.isEmpty &&
              _collapsed(group) &&
              _groupContains(group, _current)),
      pinned: project != null && _workspace.isPinnedProject(project),
      icon: group.folder
          ? SizedBox.square(
              dimension: _HeaderIcon.extent,
              child: Center(
                child: Icon(
                  _collapsed(group)
                      ? Icons.folder_outlined
                      : Icons.folder_open_outlined,
                  size: _HeaderIcon.iconSize * ProjectIconView.glyphScale,
                  color: AppColors.textMuted,
                ),
              ),
            )
          : project == null
          ? null
          : _Slot(
              slot: _iconSlot(project),
              slots: _slots,
              child: _HeaderIcon(
                project: project,
                workspace: _workspace,
                onTap: () => _openIconPicker(project),
              ),
            ),
    );
    // Projects are ordered by dragging their headers, where there are
    // several to order.
    if (project == null ||
        projects.length < 2 ||
        _grouping == SidebarGrouping.folders) {
      return header;
    }
    return _ProjectDragSource(
      onStart: () => setState(() => _draggedProject = project),
      onUpdate: (position) => _moveProjectDrag(position, projects),
      onEnd: () => _endProjectDrag(projects),
      child: header,
    );
  }

  Widget _buildRow(
    AgentThread thread,
    _Group group, {
    SidebarAsideLine? asideLine,
  }) => switch (widget.stashes) {
    // Linked to one, or done with it, meanwhile.
    final stashes? => ListenableBuilder(
      listenable: stashes.changes,
      builder: (context, _) =>
          _buildThreadRow(thread, group, asideLine: asideLine),
    ),
    null => _buildThreadRow(thread, group, asideLine: asideLine),
  };

  /// The model [thread] runs on, by its upstream and name: its session's,
  /// open, else the one it opens with again (#245).
  String? _modelOf(AgentThread thread) {
    if (thread.isOpen) {
      if (thread.session.models?.selected case final model?) {
        return [?model.group?.label, model.label].join(' · ');
      }
    }
    final kept = _workspace.keptChoice(thread, KernelChoiceKind.model);
    if (parseModelRef(kept) case (:final provider, :final model)) {
      final upstream = ModelProviders.current.provider(provider);
      final name = upstream?.models
          .where((option) => option.id == model)
          .firstOrNull
          ?.displayName;
      return [?upstream?.name, name ?? model].join(' · ');
    }
    return kept;
  }

  Widget _buildThreadRow(
    AgentThread thread,
    _Group group, {
    SidebarAsideLine? asideLine,
  }) {
    final aside = asideLine != null;
    final isSlideTarget =
        _selectionSliding && identical(thread, _selectionThread);
    final projectIconData = switch (_workspace.iconOf(thread.project)) {
      null when _workspace.workspaceOf(thread.project) != null => (
        widget: Icon(
          Codicons.folderLibrary,
          size: 12,
          color: AppColors.textFaint,
        ),
        size: 12.0,
      ),
      null => null,
      final icon => (
        widget: ProjectIconView(
          icon: icon,
          library: _workspace.icons,
          size: 14,
          color: AppColors.textFaint,
        ),
        size: 14.0,
      ),
    };
    return ListenableBuilder(
      listenable: isSlideTarget ? _selectionSlideDone : _neverNotify,
      builder: (context, _) => _ThreadRow(
        thread: thread,
        indicator: _indicatorOf(thread),
        model: () => _modelOf(thread),
        height: _rowHeight,
        tags: _workspace.tagsOf(thread),
        allTags: _workspace.threadTags,
        hasTag: _workspace.hasThreadTag,
        onToggleTagAll: (threads, tagId, applied) =>
            _workspace.setThreadTagAll(threads, tagId, applied),
        onOpenTagPicker: (targets, anchor, {required bool closeOnCreate}) =>
            ThreadTagPicker.open(
              context,
              workspace: _workspace,
              targets: targets,
              anchor: anchor,
              closeOnCreate: closeOnCreate,
            ),
        stashes: switch ((widget.stashes, thread.id)) {
          (final stashes?, final session?) => stashes.of(session),
          _ => const [],
        },
        onOpenStash: widget.stashes?.open,
        pulls: switch ((widget.stashes, thread.id)) {
          (final stashes?, final session?) => stashes.pulls(session),
          _ => const [],
        },
        onOpenPull: widget.stashes?.openPull,
        selected:
            _listSelection.values.contains(thread) ||
            (!_onPage &&
                !_listFocus.hasFocus &&
                _listSelection.values.isEmpty &&
                identical(thread, _current)),
        paintSelection:
            !(_selectionSliding && identical(thread, _selectionThread)),
        focusedItem: identical(_listSelection.focused, thread),
        focused: _listFocus.hasFocus,
        menuTargets: () => _targetsFor(thread),
        onPinAll: (threads, pinned) => _workspace.setPinnedAll(threads, pinned),
        onPendingAll: (threads, pending) =>
            _workspace.setPendingAll(threads, pending),
        onArchiveAll: (threads, archived) =>
            _workspace.setArchivedAll(threads, archived),
        onDeleteAll: _delete,
        dragThreads: () => _targetsFor(thread),
        drag: widget.drag,
        // Archived ones are under a heading naming their folder. Nested child
        // conversations only show a project label when they cross projects,
        // avoiding duplicate project labels inside the top Pending section.
        showProject: aside
            ? _workspace.parentOf(thread)?.project != thread.project
            : (group.project == null && group.archivedOf == null),
        showInlinePin: group.pending && thread.pinned,
        showTime: SidebarTimes.shown.value,
        projectIcon: projectIconData?.widget,
        projectIconSize: projectIconData?.size ?? 14.0,
        renaming: identical(thread, _renaming),
        onTap: () => _handleRowTap(thread),
        onRename: () => setState(() => _renaming = thread),
        onRenamed: (title) {
          if (title != null) _workspace.rename(thread, title);
          setState(() => _renaming = null);
        },
        canSummarizeTitle: () => _workspace.canSummarizeTitle(thread),
        onSummarizeTitle: () => _workspace.summarizeTitle(thread),
        onRegenerateTitle: () => unawaited(_summarizeTitle(thread)),
        summarizingTitle: _summarizing.contains(thread),
        onPin: () => _workspace.setPinned(thread, !thread.pinned),
        onTogglePending: () => _workspace.setPending(thread, !thread.pending),
        onArchive: () => _workspace.setArchived(thread, !thread.archived),
        onFork: () => unawaited(
          _workspace.fork(thread).then((forked) {
            if (forked != null && mounted) _open(forked);
          }),
        ),
        asideLine: asideLine,
        onDetach: aside ? () => _workspace.detach(thread) : null,
        asides: switch (_asides[thread]?.length) {
          final count? when !aside => (
            count: count,
            folded: _workspace.asidesFolded(thread),
            onToggle: () => _workspace.toggleAsidesFolded(thread),
          ),
          _ => null,
        },
        onDelete: () => _delete([thread]),
      ),
    );
  }

  Future<void> _summarizeTitle(AgentThread thread) async {
    if (!_summarizing.add(thread)) return;
    final renameVersion = thread.manualRenameVersion;
    setState(() {});
    String? title;
    try {
      title = await _workspace.summarizeTitle(thread);
    } on Object {
      title = null;
    }
    if (!mounted) return;
    setState(() => _summarizing.remove(thread));
    if (_renaming == thread ||
        thread.manualRenameVersion != renameVersion ||
        !_workspace.threads.contains(thread)) {
      return;
    }
    if (title != null) {
      _workspace.rename(thread, title);
    } else {
      showNoticeToast(context, context.l10n.chatTitleSummarizeFailed);
    }
  }

  // --- A project's menu ------------------------------------------------------

  List<SidebarMenuItem> _projectItems(Project project) {
    final l10n = context.l10n;
    final editor = _workspace.preferredEditor;
    final multi = _workspace.workspaceOf(project);
    final pinned = _workspace.isPinnedProject(project);
    return [
      SidebarMenuItem(
        l10n.sidebarNewAgentHere,
        icon: Icons.add_rounded,
        onSelected: () => _create(project),
      ),
      if (multi != null)
        SidebarMenuItem(
          l10n.sidebarEditWorkspace,
          icon: Icons.edit_outlined,
          onSelected: () => unawaited(
            showWorkspaceDialog(context, workspace: _workspace, editing: multi),
          ),
        )
      else
        SidebarMenuItem(
          l10n.sidebarEditProject,
          icon: Icons.edit_outlined,
          onSelected: () => unawaited(
            showProjectDialog(context, workspace: _workspace, project: project),
          ),
        ),
      if (_workspace.canAddFolders(project.path) &&
          WindowControls.canPickDirectory)
        SidebarMenuItem(
          l10n.sidebarAddFolder,
          icon: Icons.create_new_folder_outlined,
          onSelected: () => unawaited(_addFolder(project)),
        ),
      SidebarMenuItem(
        l10n.sidebarRevealIn(Editor.folder.localizedPlatformLabel(l10n)),
        icon: Editor.folder.icon,
        onSelected: () =>
            unawaited(Sidebar.launch(Editor.folder, project.path)),
      ),
      if (editor != Editor.folder)
        SidebarMenuItem(
          l10n.workspaceOpenIn(editor.localizedPlatformLabel(l10n)),
          icon: editor.icon,
          onSelected: () => _openInEditor(project, editor),
        ),
      SidebarMenuItem(
        pinned ? l10n.sidebarUnpin : l10n.sidebarPin,
        icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
        onSelected: () => _workspace.setPinnedProject(project, !pinned),
      ),
      SidebarMenuItem(
        l10n.sidebarChangeIcon,
        icon: Icons.emoji_emotions_outlined,
        onSelected: () => _openIconPicker(project),
      ),
      SidebarMenuItem(
        l10n.workspaceCopyPath,
        icon: Icons.content_copy_rounded,
        onSelected: () =>
            unawaited(Clipboard.setData(ClipboardData(text: project.path))),
      ),
      if (_workspace.isManuallyOrdered(project))
        SidebarMenuItem(
          l10n.sidebarSortByTime,
          icon: Icons.schedule_rounded,
          onSelected: () => _workspace.sortByTime(project),
        ),
      SidebarMenuItem(
        l10n.sidebarArchiveAll,
        icon: Icons.inventory_2_outlined,
        onSelected: () => _workspace.archiveAll(project),
      ),
      SidebarMenuItem(
        l10n.sidebarRemoveFromList,
        icon: Icons.visibility_off_outlined,
        onSelected: () => showUndoToast(
          context,
          l10n.sidebarProjectRemoved(project.name),
          onUndo: _workspace.hideProjectLater(project),
          shown: Workspace.deleteDelay,
        ),
      ),
      if (multi != null)
        SidebarMenuItem(
          l10n.sidebarDeleteWorkspace,
          icon: Icons.delete_outline_rounded,
          onSelected: () => showUndoToast(
            context,
            l10n.sidebarWorkspaceDeleted(multi.name),
            onUndo: _workspace.deleteWorkspaceLater(multi),
            shown: Workspace.deleteDelay,
          ),
        ),
    ];
  }

  /// Adds a folder picked in the file manager to [project]: its agents
  /// work in it too from then on.
  Future<void> _addFolder(Project project) async {
    final folder = await WindowControls.pickDirectory();
    if (folder == null || !mounted) return;
    _workspace.addFolder(project.path, folder);
  }

  static Object _iconSlot(Project project) => (#icon, project.path);

  /// [project]'s icon picker, under its icon in its header.
  void _openIconPicker(Project project) {
    final box =
        _box(_iconSlot(project)) ?? _box(Workspace.projectGroup(project.path));
    if (box == null) return;
    ProjectIconPicker.toggle(
      context,
      workspace: _workspace,
      project: project,
      anchor: box.localToGlobal(Offset.zero) & box.size,
    );
  }

  /// The Fast Ide opens [project]'s folder, as the window header's button
  /// does: with the current agent's chat there when it is the project's.
  void _openInEditor(Project project, Editor editor) {
    // A remote project's files open in the IDE's own editor alone.
    if (!editor.builtIn && project.host == null) {
      unawaited(Sidebar.launch(editor, project.path));
      return;
    }
    if (_current case final thread? when thread.project == project) {
      _workspace.openInIde(thread);
    } else {
      _workspace
        ..openIdeFolder(project.path)
        ..layout = WorkspaceLayout.ide;
    }
  }

  // --- Dragging projects -----------------------------------------------------

  Project? _draggedProject;

  /// Where the dragged project would go among the projects listed (it
  /// included), as the line between them shows.
  int? _projectSpot;

  void _moveProjectDrag(Offset position, List<Project> projects) {
    _projectDragPosition = position;
    _projectDragProjects = projects;
    _updateAutoScroll(position);
    final list = _box(_listSlot);
    if (list == null || !_listScroll.hasClients) return;
    final y = list.globalToLocal(position).dy + _listScroll.offset;
    var at = projects.length;
    for (final (index, project) in projects.indexed) {
      final row = _rowIndices[ValueKey(Workspace.projectGroup(project.path))];
      if (row != null && y < _rowOffsets[row] + _listRows[row].extent / 2) {
        at = index;
        break;
      }
    }
    // Pinned ones stay on top: the dragged one moves among its kind.
    final pinned = projects.where(_workspace.isPinnedProject).length;
    at = _workspace.isPinnedProject(_draggedProject!)
        ? at.clamp(0, pinned)
        : at.clamp(pinned, projects.length);
    final from = projects.indexOf(_draggedProject!);
    final spot = at == from || at == from + 1 ? null : at;
    if (spot != _projectSpot) setState(() => _projectSpot = spot);
  }

  void _endProjectDrag(List<Project> projects) {
    _projectDragPosition = null;
    _stopAutoScroll();
    final (project, at) = (_draggedProject, _projectSpot);
    setState(() => _draggedProject = _projectSpot = null);
    if (project == null || at == null) return;
    _workspace.moveProject(project, before: projects.elementAtOrNull(at));
  }

  // --- Dragging agents within the list ---------------------------------------

  /// Where a dragged agent would go in the list, if anywhere.
  _Spot? _spot;

  /// An agent is dragged that can be pinned: an empty pinned group shows,
  /// to drop it on.
  bool _pinZone = false;

  void _attachDrag(ChatDrag? drag) {
    drag?.list = this;
    drag?.addListener(_dragChanged);
  }

  void _detachDrag(ChatDrag? drag) {
    if (drag?.list == this) drag!.list = null;
    drag?.removeListener(_dragChanged);
  }

  void _dragChanged() {
    final dragged = widget.drag?.thread;
    final threads = widget.drag?.threads ?? const <AgentThread>[];
    final pinZone =
        threads.isNotEmpty &&
        threads.every((thread) => !thread.archived) &&
        threads.any((thread) => !thread.pinned);
    if (dragged == null) {
      _dragPosition = null;
      _stopAutoScroll();
    }
    if (pinZone == _pinZone && (dragged != null || _spot == null)) return;
    setState(() {
      if (pinZone != _pinZone) _rowsDirty = true;
      _pinZone = pinZone;
      if (dragged == null) _spot = null;
    });
  }

  RenderBox? _box(Object slot) {
    final context = _slots[slot];
    final box = context != null && context.mounted
        ? context.findRenderObject()
        : null;
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  @override
  bool hover(List<AgentThread> threads, Offset position) {
    final list = _box(_listSlot);
    final over =
        list != null &&
        (Offset.zero & list.size).contains(list.globalToLocal(position));
    _dragPosition = over ? position : null;
    _updateAutoScroll(over ? position : null);
    final spot = over ? _spotAt(threads, position) : null;
    if (spot != _spot) setState(() => _spot = spot);
    return over;
  }

  @override
  void drop(List<AgentThread> threads, Offset position) {
    final spot = _spotAt(threads, position);
    _dragPosition = null;
    _stopAutoScroll();
    setState(() => _spot = null);
    if (spot == null) return;
    final group = spot.group;
    final moving = threads.toSet();
    final ordered = [
      for (final other in group.threads)
        if (!moving.contains(other)) other,
    ];
    final at = switch (spot) {
      _Spot(:final before?) => ordered.indexOf(before),
      _Spot(:final after?) => ordered.indexOf(after) + 1,
      _ => 0,
    };
    ordered.insertAll(at.clamp(0, ordered.length), threads);
    if (group.pinned) {
      _workspace.reorderPinned(ordered);
    } else if (group.project case final project?) {
      _workspace.reorder(project, ordered, unpin: true);
    }
  }

  bool _takes(_Group group, List<AgentThread> threads) =>
      threads.isNotEmpty &&
      threads.every(
        (thread) =>
            _threadLocations.containsKey(thread) &&
            !thread.archived &&
            _workspace.parentOf(thread) == null &&
            (group.pinned || group.project == thread.project),
      );

  /// Binary search over row extents, including rows not built by the viewport.
  int? _rowAt(double y) {
    if (y < 0 || y >= _rowOffsets.last) return null;
    var low = 0;
    var high = _listRows.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_rowOffsets[middle + 1] <= y) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  _Spot? _spotAt(List<AgentThread> threads, Offset position) {
    final list = _box(_listSlot);
    if (list == null || !_listScroll.hasClients) return null;
    final local = list.globalToLocal(position);
    if (!(Offset.zero & list.size).contains(local)) return null;
    final y = local.dy + _listScroll.offset;
    final index = _rowAt(y);
    if (index == null) return null;
    final row = _listRows[index];
    final group = row.group;
    if (!_takes(group, threads) || row.kind == _ListRowKind.more || row.aside) {
      return null;
    }
    if (row.kind == _ListRowKind.scrollSection) {
      final items = row.sectionRows;
      if (items == null || items.isEmpty) return null;
      final sectionScroll = _sectionScrolls[group.id];
      final innerOffset = sectionScroll != null && sectionScroll.hasClients
          ? sectionScroll.offset
          : 0.0;
      final innerY = (y - _rowOffsets[index]) + innerOffset;
      final innerIndex = (innerY / _rowHeight).floor();
      if (innerIndex < 0 || innerIndex >= items.length) return null;
      final innerRow = items[innerIndex];
      final thread = innerRow.thread;
      if (innerRow.aside || thread == null || threads.contains(thread)) {
        return null;
      }
      return innerY < innerIndex * _rowHeight + _rowHeight / 2
          ? _Spot(group, before: thread)
          : _Spot(group, after: thread);
    }
    final thread = row.thread;
    if (thread == null) return _Spot(group);
    if (threads.contains(thread)) return null;
    return y < _rowOffsets[index] + row.extent / 2
        ? _Spot(group, before: thread)
        : _Spot(group, after: thread);
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  ({ScrollController controller, double step})? _scrollStep(Offset? position) {
    final list = _box(_listSlot);
    if (position == null || list == null || !_listScroll.hasClients) {
      return null;
    }
    final at = list.globalToLocal(position);
    if (!(Offset.zero & list.size).contains(at)) return null;
    if (_projectDragPosition == null) {
      final y = at.dy + _listScroll.offset;
      final index = _rowAt(y);
      if (index != null &&
          _listRows[index].kind == _ListRowKind.scrollSection) {
        final sectionScroll = _sectionScrolls[_listRows[index].group.id];
        if (sectionScroll != null && sectionScroll.hasClients) {
          final sectionTop = _rowOffsets[index] - _listScroll.offset;
          final sectionBottom = _rowOffsets[index + 1] - _listScroll.offset;
          const innerEdge = 24.0;
          final topDist = at.dy - sectionTop;
          if (topDist >= 0 && topDist < innerEdge && sectionScroll.offset > 0) {
            return (
              controller: sectionScroll,
              step: -10 * (1 - topDist / innerEdge),
            );
          }
          final bottomDist = sectionBottom - at.dy;
          if (bottomDist >= 0 &&
              bottomDist < innerEdge &&
              sectionScroll.offset < sectionScroll.position.maxScrollExtent) {
            return (
              controller: sectionScroll,
              step: 10 * (1 - bottomDist / innerEdge),
            );
          }
        }
      }
    }
    const edge = 32.0;
    if (at.dy < edge && _listScroll.offset > 0) {
      return (controller: _listScroll, step: -12 * (1 - at.dy / edge));
    }
    final bottom = list.size.height - at.dy;
    if (bottom < edge &&
        _listScroll.offset < _listScroll.position.maxScrollExtent) {
      return (controller: _listScroll, step: 12 * (1 - bottom / edge));
    }
    return null;
  }

  void _updateAutoScroll(Offset? position) {
    if (_scrollStep(position) == null) {
      _stopAutoScroll();
      return;
    }
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted) return _stopAutoScroll();
      final move = _scrollStep(_dragPosition ?? _projectDragPosition);
      if (move == null) return _stopAutoScroll();
      final scroll = move.controller.position;
      move.controller.jumpTo(
        (scroll.pixels + move.step).clamp(0.0, scroll.maxScrollExtent),
      );
      if (_projectDragPosition case final at?) {
        _moveProjectDrag(at, _projectDragProjects);
      } else {
        widget.drag?.refresh();
      }
    });
  }

  /// Several projects in the sidebar: their groups fold.
  bool get _projectsShown => _workspace.sidebarProjectsHere.length > 1;

  /// Whether [thread] is listed where the sidebar is (this machine, or the
  /// SSH host switched to).
  bool Function(AgentThread thread) get _here {
    final workspace = _workspace;
    return (thread) => workspace.listsHost(thread.project.host);
  }

  int get _archivedCount {
    final here = _here;
    return _workspace.threads.where((t) => t.archived && here(t)).length;
  }

  /// The archived toggle, when there are archived agents, an update's
  /// button, and the settings' gear.
  Widget _buildFooter() {
    final updates = widget.updates;
    final onUpdate = widget.onUpdate;
    if (updates == null || onUpdate == null) return _buildFooterRow(null);
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) => _buildFooterRow(
        updates.pending
            ? _UpdateButton(updates: updates, onTap: onUpdate)
            : null,
      ),
    );
  }

  Widget _buildFooterRow(Widget? update) {
    final count = _archivedCount;
    final settings = widget.onOpenSettings;
    if (count == 0 &&
        settings == null &&
        update == null &&
        widget.setup == null) {
      return const SizedBox.shrink();
    }
    // No line over it: the list fades out above it instead. Equal outer
    // inset on all sides, matching [Islands.gap].
    return Padding(
      padding: const EdgeInsets.all(Islands.gap),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [?widget.setup, _buildFooterButtons(count, settings, update)],
      ),
    );
  }

  /// The footer's buttons' row: the archived toggle's height.
  static const _footerRowHeight = 26.0;

  BorderRadius _footerRowRadius(BuildContext context) =>
      BorderRadius.circular(Islands.on(context) ? Islands.rowRadius : 4);

  Widget _buildFooterButtons(
    int count,
    VoidCallback? settings,
    Widget? update,
  ) {
    if (count == 0 && update == null && settings != null) {
      return SizedBox(
        height: _footerRowHeight,
        child: _buildSettingsRow(settings),
      );
    }
    final settingsButton = settings == null
        ? null
        : SidebarIconButton(
            icon: Codicons.settingsGear,
            tooltip: context.l10n.settingsTitle,
            command: openSettingsCommandId,
            borderRadius: _footerRowRadius(context),
            onTap: settings,
          );
    return SizedBox(
      height: _footerRowHeight,
      child: Row(
        children: [
          if (count > 0) ...[
            Expanded(child: _buildArchivedToggle(count)),
            if (update != null) ...[const SizedBox(width: 4), update],
            if (settingsButton != null) ...[
              const SizedBox(width: 4),
              settingsButton,
            ],
          ] else ...[
            ?update,
            if (update != null && settingsButton != null) ...[
              const Spacer(),
              const SizedBox(width: 4),
            ],
            ?settingsButton,
          ],
        ],
      ),
    );
  }

  /// Full-width settings button shown when nothing else shares the footer
  /// row, styled to match [_buildArchivedLabel].
  Widget _buildSettingsRow(VoidCallback onTap) {
    final label = context.l10n.settingsTitle;
    return IdeHover(
      message: ChatKeys.titleWithKey(
        label,
        openSettingsCommandId,
        ChatKeys.chatLayout,
      ),
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) {
            final fg = ThemeSurfaceStyle.current != null && hovered
                ? AppColors.textPrimary
                : AppColors.textMuted;
            final radius = _footerRowRadius(context);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: OpticalControlSurface(
                tier: OpticalControlTier.row,
                hovered: hovered,
                height: _footerRowHeight,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                borderRadius: radius,
                fallbackDecoration: BoxDecoration(
                  color: hovered ? AppColors.hover : Colors.transparent,
                  borderRadius: radius,
                ),
                child: Row(
                  children: [
                    Icon(Codicons.settingsGear, size: 13, color: fg),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: fg, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Shows or hides the archived agents; its menu (a right click)
  /// unarchives them all or deletes them all.
  Widget _buildArchivedToggle(int count) {
    return SidebarMenu(
      items: () => _archivedItems(context.l10n),
      placement: (side: FloatingSide.top, align: FloatingAlign.start),
      builder: (context, menu) => HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: _toggleArchived,
          onSecondaryTapUp: (details) => menu.open(details.globalPosition),
          child: _buildArchivedLabel(count, hovered || menu.isOpen),
        ),
      ),
    );
  }

  /// The archived agents' menu: all of them, or [project]'s (a folder's
  /// group's).
  List<SidebarMenuItem> _archivedItems(
    AppLocalizations l10n, {
    Project? project,
  }) {
    bool of(AgentThread thread) =>
        _here(thread) && (project == null || thread.project == project);
    return [
      SidebarMenuItem(
        // Checked while they show, as a click on the button switches them.
        l10n.sidebarArchived,
        icon: Icons.inventory_2_outlined,
        checked: _showArchived,
        onSelected: _toggleArchived,
      ),
      SidebarMenuItem(
        l10n.sidebarUnarchiveAll,
        icon: Icons.unarchive_outlined,
        onSelected: () {
          _workspace.unarchiveAll(where: of);
          // Shown still while others are.
          if (_archivedCount == 0) _workspace.showArchived = false;
        },
      ),
      SidebarMenuItem(
        l10n.sidebarDeleteArchived,
        icon: Icons.delete_outline_rounded,
        destructive: true,
        onSelected: () => _deleteArchived(where: of),
      ),
    ];
  }

  /// Deletes the archived agents ([where] there is one, those it takes),
  /// a moment left to undo it.
  void _deleteArchived({bool Function(AgentThread thread)? where}) {
    final archived = [
      for (final thread in _workspace.threads)
        if (thread.archived && (where ?? _here)(thread)) thread,
    ];
    _delete(archived);
    if (_archivedCount == 0) _workspace.showArchived = false;
  }

  Widget _buildArchivedLabel(int count, bool active) {
    final fg = ThemeSurfaceStyle.current != null && active
        ? AppColors.textPrimary
        : AppColors.textMuted;
    final radius = _footerRowRadius(context);
    return OpticalControlSurface(
      tier: OpticalControlTier.row,
      hovered: active,
      height: _footerRowHeight,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      borderRadius: radius,
      fallbackDecoration: BoxDecoration(
        color: active ? AppColors.hover : Colors.transparent,
        borderRadius: radius,
      ),
      child: Row(
        children: [
          Icon(Icons.inventory_2_outlined, size: 13, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _showArchived
                  ? context.l10n.sidebarHideArchived
                  : context.l10n.sidebarArchivedCount(count),
              style: TextStyle(color: fg, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  /// Deletes [threads] at once, a moment left to undo it rather than a
  /// question first (see [Workspace.deleteLater]).
  void _delete(List<AgentThread> threads) {
    if (threads.isEmpty) return;
    final l10n = context.l10n;
    final message = threads.length == 1
        ? l10n.sidebarAgentDeleted(threads.single.localizedTitle(l10n))
        : l10n.sidebarAgentsDeleted(threads.length);
    showUndoToast(
      context,
      message,
      onUndo: _workspace.deleteLater(threads),
      shown: Workspace.deleteDelay,
    );
  }
}

/// Iconify `ci:chat` (Coolicons, 24x24).
const _newChatIconSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path fill="none" stroke="currentColor" stroke-linecap="round" '
    'stroke-linejoin="round" stroke-width="2" '
    'd="m5.6 19.92l1.524-1.219l.01-.008c.318-.255.479-.383.658-.474'
    'q.241-.123.508-.178C8.499 18 8.706 18 9.122 18h8.681'
    'c1.118 0 1.678 0 2.105-.218a2 2 0 0 0 .874-.874'
    'C21 16.48 21 15.92 21 14.804V7.197c0-1.118 0-1.678-.218-2.105'
    'a2 2 0 0 0-.875-.874C19.48 4 18.92 4 17.8 4H6.2'
    'c-1.12 0-1.68 0-2.108.218a2 2 0 0 0-.874.874'
    'C3 5.52 3 6.08 3 7.2v11.471c0 1.066 0 1.599.218 1.872'
    'a1 1 0 0 0 .783.377c.35 0 .766-.334 1.599-1"/></svg>';

class _NewAgentButton extends StatefulWidget {
  const _NewAgentButton({required this.onTap});

  final VoidCallback onTap;

  static const _hoverShadows = [
    BoxShadow(color: Color(0x7A000000), blurRadius: 5, offset: Offset(0, 2)),
    BoxShadow(
      color: Color(0x73000000),
      blurRadius: 14,
      spreadRadius: -4,
      offset: Offset(0, 6),
    ),
  ];

  @override
  State<_NewAgentButton> createState() => _NewAgentButtonState();
}

class _NewAgentButtonState extends State<_NewAgentButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    // 4-stop vertical gradient border with a top-only outer hairline backing
    // the top highlight — leaves the sides and bottom completely untouched.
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
    final style = ThemeSurfaceStyle.current;
    final hc = themeColors.highContrast;

    const radius = Islands.controlRadius;
    return IdeHover(
      message: ChatKeys.titleWithKey(
        context.l10n.sidebarNewAgent,
        ChatCommandIds.newChat,
        ChatKeys.chatLayout,
      ),
      excludeFromSemantics: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final surface = hovered ? hoverCard : baseCard;
          final content = Row(
            children: [
              SvgPicture.string(
                _newChatIconSvg,
                width: 16,
                height: 16,
                colorFilter: ColorFilter.mode(foreground, BlendMode.srcIn),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.l10n.sidebarNewAgent,
                  style: TextStyle(color: foreground, fontSize: 12.5),
                ),
              ),
            ],
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              transform: Matrix4.translationValues(0, _pressed ? 0.5 : 0, 0),
              child: style != null
                  ? OpticalHoverRim(
                      scale: SpecularScale.compact,
                      borderRadius: BorderRadius.circular(radius),
                      enabled: !hc,
                      showStaticRim: true,
                      staticRimTopColor: const Color(0x1EFFFFFF),
                      staticRimBottomColor: const Color(0x0BFFFFFF),
                      showInnerTopHighlight: true,
                      outsetShadows: hc
                          ? null
                          : (hovered ? _NewAgentButton._hoverShadows : null),
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      backgroundDuration: const Duration(milliseconds: 120),
                      backgroundGradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: hovered
                            ? [
                                style.glassButtonHoverTop,
                                style.glassButtonHoverBottom,
                              ]
                            : [style.glassButtonTop, style.glassButtonBottom],
                      ),
                      child: content,
                    )
                  : Container(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: ThicknessBorderDecoration.fromSurface(
                        color: surface,
                        borderRadius: radius,
                        isDark: isDark,
                        emphasized: hovered,
                      ),
                      child: content,
                    ),
            ),
          );
        },
      ),
    );
  }
}

/// A row under New Agent that opens something of the window's (Search,
/// Customize): an icon and a label, as Cursor's sidebar has them.
class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.hover,
    this.selected = false,
    this.badge = 0,
    this.badgeHover,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// How many new things it has, at its end; none when 0. [badgeHover]
  /// says what they are.
  final int badge;
  final String? badgeHover;

  /// Its hover's text, e.g. with the keys that do the same; none when null.
  final String? hover;

  /// What it opens shows.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final row = Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: IdeListRow(
            height: IdeListColors.rowHeight,
            selected: selected,
            keepSelectionActive: true,
            onTap: onTap,
            builder: (context, hovered) {
              final foreground = selected
                  ? IdeListColors.activeSelectionForeground
                  : hovered
                  ? IdeListColors.hoverForeground
                  : IdeListColors.foreground;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: ExcludeSemantics(
                  child: Row(
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: selected
                            ? themeColors.get(
                                    'list.activeSelectionIconForeground',
                                  ) ??
                                  foreground
                            : AppColors.textMuted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: foreground, fontSize: 12.5),
                        ),
                      ),
                      // As the side panel rail's badges, in its colors.
                      if (badge > 0) IdeTitleBadge(badge),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    final message = [?hover, if (badge > 0) ?badgeHover].join('\n');
    return switch (message.isEmpty ? null : message) {
      final message? => IdeHover(
        message: message,
        excludeFromSemantics: true,
        child: row,
      ),
      null => row,
    };
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.group,
    required this.collapsed,
    required this.onToggle,
    this.host,
    this.statuses = const {},
    this.light = false,
    this.showCountWhenExpanded = false,
    this.onClear,
    this.clearTooltip,
    this.onCreate,
    this.dragNew,
    this.menu,
    this.dragged = false,
    this.speedMatch,
    this.located = false,
    this.pinned = false,
    this.icon,
    this.folders,
    this.added = const [],
  });

  final _Group group;
  final bool collapsed;
  final bool showCountWhenExpanded;
  final VoidCallback? onClear;
  final String? clearTooltip;

  /// The remote project's host, where the heading does not say how it is
  /// (All): its dot after the name while it is not connected, the name
  /// dimmed while it is [SshHost.down].
  final SshHost? host;

  /// Folded, how many of its agents are at work, waiting on the user, or
  /// finished unseen (see [_SidebarState._groupStatuses]).
  final Map<ThreadIndicator, int> statuses;

  /// The characters of its name the speed search matches.
  final List<int>? speedMatch;

  /// Marked: the project the speed search found, or one folded over the
  /// agent open.
  final bool located;

  /// Null where the group does not fold.
  final VoidCallback? onToggle;

  /// The only project's: its name, nothing to fold or count.
  final bool light;
  final VoidCallback? onCreate;

  /// Dragged, [onCreate]'s button makes a new agent of the project to go
  /// beside the panes where it is let go (see [ChatNewDragSource]), not in
  /// place of the focused one. None where it does not drag.
  final ({
    ChatDrag drag,
    AgentThread Function() make,
    ValueChanged<AgentThread> onMissed,
  })?
  dragNew;

  Widget _newDragged(Widget button) => switch (dragNew) {
    final dragNew? => ChatNewDragSource(
      drag: dragNew.drag,
      make: dragNew.make,
      onMissed: dragNew.onMissed,
      child: button,
    ),
    null => button,
  };

  /// The project's menu (or the archived agents'), on a right click or its
  /// "…" button.
  final List<SidebarMenuItem> Function()? menu;

  /// Being dragged to another place among the projects.
  final bool dragged;

  /// The project is pinned on top of the others: a pin after its name.
  final bool pinned;

  /// The project's icon, before its name.
  final Widget? icon;

  /// The folders of the project, a multi-folder workspace's; null for a
  /// folder's.
  final List<String>? folders;

  /// The folders added to a folder's project, its agents working in them
  /// too.
  final List<String> added;

  @override
  Widget build(BuildContext context) {
    final menu = this.menu;
    if (menu == null) return _build(context, null);
    return SidebarMenu(
      items: menu,
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: _build,
    );
  }

  Widget _build(BuildContext context, SidebarMenuState? menu) {
    final project = group.project;
    final interactive = project != null || group.folder;
    final header = HoverBuilder(
      cursor: onToggle == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) {
        final active = hovered || (menu?.isOpen ?? false);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          onSecondaryTapUp: menu == null
              ? null
              : (details) => menu.open(details.globalPosition),
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: (active || dragged || located) && interactive,
            selected: (located || (menu?.isOpen ?? false)) && interactive,
            enabled: interactive,
            height: 26,
            margin: const EdgeInsets.only(top: 6),
            padding: EdgeInsets.only(left: light ? 6 : 4, right: 2),
            fallbackDecoration: BoxDecoration(
              color: (active || dragged || located) && interactive
                  ? AppColors.hover
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              children: [
                if (!light) ...[
                  AnimatedRotation(
                    turns: collapsed ? 0 : 0.25,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 15,
                      color: hovered
                          ? AppColors.textMuted
                          : AppColors.textFaint,
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
                if (icon case final icon?) ...[icon, const SizedBox(width: 4)],
                // The dot right after the name, the rest of the row after.
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: switch (host) {
                          final host? => ListenableBuilder(
                            listenable: host,
                            builder: (context, child) => Opacity(
                              opacity: host.down ? 0.55 : 1,
                              child: child,
                            ),
                            child: _label(project),
                          ),
                          null => _label(project),
                        },
                      ),
                      if (host case final host?)
                        ListenableBuilder(
                          listenable: host,
                          builder: (context, _) =>
                              host.state == SshHostState.connected ||
                                  host.state == SshHostState.idle
                              ? const SizedBox.shrink()
                              : Padding(
                                  padding: const EdgeInsets.only(left: 5),
                                  child: _RowHover(
                                    content: (context) => Text(
                                      _hostStateLabel(context.l10n, host),
                                    ),
                                    child: _HostDot(host),
                                  ),
                                ),
                        ),
                      if (pinned) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.push_pin,
                          size: 11,
                          color: AppColors.textFaint,
                        ),
                      ],
                      if (_hiddenStatus(context) case final status?) ...[
                        const SizedBox(width: 6),
                        status,
                      ],
                    ],
                  ),
                ),
                if ((collapsed || showCountWhenExpanded) &&
                    !light &&
                    group.summaryThreads.isNotEmpty &&
                    !(active && onClear != null))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      '${group.summaryThreads.length}',
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                if (active && onClear != null)
                  SidebarIconButton(
                    key: const ValueKey('sidebar-pending-clear-all'),
                    icon: Icons.done_all_rounded,
                    tooltip: clearTooltip ?? '',
                    size: 20,
                    onTap: onClear!,
                  ),
                if (active && menu != null)
                  SidebarIconButton(
                    icon: Icons.more_horiz_rounded,
                    tooltip: context.l10n.sidebarMoreActions,
                    size: 20,
                    onTap: menu.open,
                  ),
                if (onCreate case final onCreate? when active)
                  _newDragged(
                    SidebarIconButton(
                      icon: Icons.add_rounded,
                      tooltip: context.l10n.sidebarNewAgentIn(group.label),
                      size: 20,
                      onTap: onCreate,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    return header;
  }

  /// One activity mark and the most urgent attention dot. The hover
  /// includes separate counts for agents and background commands.
  Widget? _hiddenStatus(BuildContext context) {
    if (!collapsed || statuses.isEmpty) return null;
    final l10n = context.l10n;
    final told = [
      for (final indicator in [
        ThreadIndicator.running,
        ThreadIndicator.command,
        ThreadIndicator.needsInput,
        ThreadIndicator.unread,
        ThreadIndicator.pending,
      ])
        if (statuses[indicator] case final count?)
          '${indicator.label(l10n)} $count',
    ].join(' · ');
    final activity = const [
      ThreadIndicator.running,
      ThreadIndicator.command,
    ].where(statuses.containsKey).firstOrNull;
    final dot = const [
      ThreadIndicator.needsInput,
      ThreadIndicator.unread,
      ThreadIndicator.pending,
    ].where(statuses.containsKey).firstOrNull;
    return _RowHover(
      content: (context) => Text(told),
      child: Semantics(
        label: told,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (activity != null) StatusIndicator.from(activity),
            if (activity != null && dot != null) const SizedBox(width: 5),
            if (dot != null) StatusIndicator.from(dot),
          ],
        ),
      ),
    );
  }

  Widget _label(Project? project) {
    final directory = project != null || group.folder;
    final label = Text.rich(
      ideSpeedSpan(group.label, speedMatch ?? const []),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: directory ? AppColors.text : AppColors.textMuted,
        fontSize: directory ? 12.5 : 11.5,
        fontWeight: FontWeight.w500,
      ),
    );
    if (project == null) {
      final path = group.folderPath;
      if (path == null) return label;
      return _RowHover(
        content: (context) => Text(path),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: label,
        ),
      );
    }
    if (folders case final folders?) {
      // A workspace: how many folders after its name, which they are over
      // it.
      final color = AppColors.textFaint;
      return _RowHover(
        content: (context) => Text(
          [
            context.l10n.workspaceHover(
              folders.map(RemoteLocation.nameOf).join(', '),
            ),
            ...folders,
          ].join('\n'),
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: label),
              const SizedBox(width: 6),
              Icon(Codicons.folderLibrary, size: 11, color: color),
              const SizedBox(width: 2),
              Text(
                '${folders.length}',
                style: TextStyle(color: color, fontSize: 11),
              ),
            ],
          ),
        ),
      );
    }
    final host = project.host;
    if (host == null) {
      // Where the project is: its name says only which. Over the name
      // alone, not the buttons beside it, which come and go with the
      // pointer.
      // With folders added to it: how many after its name, which they are
      // under where it is.
      final color = AppColors.textFaint;
      return _RowHover(
        content: (context) => Text(
          [project.path, for (final folder in added) '+ $folder'].join('\n'),
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          child: added.isEmpty
              ? label
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: label),
                    const SizedBox(width: 6),
                    Text(
                      '+${added.length}',
                      style: TextStyle(color: color, fontSize: 11),
                    ),
                  ],
                ),
        ),
      );
    }
    // A remote project, listed under its host (the heading says which):
    // a red mark after its name while the host cannot be reached (a click
    // tries again).
    final ssh = SshHosts.instance[host];
    return ListenableBuilder(
      listenable: ssh,
      builder: (context, _) {
        final failed = ssh.state == SshHostState.failed;
        final (message, _) = failed
            ? sshErrorText(ssh.error, context.l10n)
            : (null, null);
        Widget? badge;
        if (failed) {
          badge = MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => ssh.reconnect().ignore(),
              child: Icon(
                Codicons.debugDisconnect,
                size: 11,
                color: themeColors['errorForeground'],
              ),
            ),
          );
        }
        return _RowHover(
          content: (context) => Text(
            [
              project.root,
              context.l10n.remoteProjectTooltip(
                RemoteLocation.reachedBy(host),
                RemoteLocation.hostName(host),
              ),
              if (failed) ...[
                context.l10n.remoteStatusTooltipLost(
                  RemoteLocation.hostName(host),
                ),
                ?message,
              ],
            ].join('\n'),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                if (badge != null) ...[const SizedBox(width: 6), badge],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The workbench hover of a row or header, placed as [IdeHover.followMouse]
/// places it, in an overlay entry of its own: an [IdeHover] (an
/// OverlayPortal) within the menu's OverlayPortal around each row leaves
/// the desktop engines' semantics tree behind as it hides.
class _RowHover extends StatefulWidget {
  const _RowHover({required this.content, required this.child});

  final WidgetBuilder content;
  final Widget child;

  @override
  State<_RowHover> createState() => _RowHoverState();
}

class _RowHoverState extends State<_RowHover> {
  Timer? _timer;
  OverlayEntry? _entry;

  /// Where the pointer last moved over the target, in the target.
  Offset _mouse = Offset.zero;

  void _enter(PointerEnterEvent event) {
    _mouse = event.localPosition;
    _timer?.cancel();
    _timer = Timer(ideHoverDelay, _show);
  }

  void _hide() {
    _timer?.cancel();
    _timer = null;
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
  }

  void _show() {
    final box = context.findRenderObject();
    final overlay = Overlay.maybeOf(context);
    final overlayBox = overlay?.context.findRenderObject();
    if (overlay == null ||
        box is! RenderBox ||
        !box.attached ||
        overlayBox is! RenderBox) {
      return;
    }
    final target =
        box.localToGlobal(Offset.zero, ancestor: overlayBox) & box.size;
    final x = target.left + _mouse.dx + 10;
    final entry = _entry = OverlayEntry(
      builder: (context) => CustomSingleChildLayout(
        delegate: _BelowMouse(target, x),
        child: IgnorePointer(
          child: ExcludeSemantics(
            // In the window's overlay, above the sidebar's Material: the
            // text style is its own.
            child: Material(
              type: MaterialType.transparency,
              child: IdeHoverBox(
                compact: false,
                child: widget.content(context),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
  }

  @override
  void dispose() {
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _hide(),
    onPointerSignal: (_) => _hide(),
    child: MouseRegion(
      onEnter: _enter,
      onHover: (event) => _mouse = event.localPosition,
      onExit: (_) => _hide(),
      child: widget.child,
    ),
  );
}

/// Below the target (above where there is no room), from [x]; inside the
/// overlay (hoverWidget.ts `layout`).
class _BelowMouse extends SingleChildLayoutDelegate {
  const _BelowMouse(this.target, this.x);

  final Rect target;
  final double x;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final y = target.bottom + childSize.height > size.height
        ? target.top - childSize.height
        : target.bottom - 2;
    return clampHoverOffset(Offset(x, y), childSize, size);
  }

  @override
  bool shouldRelayout(_BelowMouse oldDelegate) =>
      oldDelegate.target != target || oldDelegate.x != x;
}

/// A project's header dragged to another place among the projects: past a
/// few pixels, so a click still folds it.
class _ProjectDragSource extends StatefulWidget {
  const _ProjectDragSource({
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.child,
  });

  final VoidCallback onStart;

  /// Where the pointer is, globally.
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onEnd;
  final Widget child;

  @override
  State<_ProjectDragSource> createState() => _ProjectDragSourceState();
}

class _ProjectDragSourceState extends State<_ProjectDragSource>
    with AutomaticKeepAliveClientMixin {
  bool _dragging = false;

  // Scrolling the source header away must not dispose its recognizer mid-drag.
  @override
  bool get wantKeepAlive => _dragging;

  void _end() {
    _dragging = false;
    updateKeepAlive();
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RawGestureDetector(
      gestures: {
        _ProjectDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_ProjectDragRecognizer>(
              _ProjectDragRecognizer.new,
              (recognizer) {
                recognizer
                  ..onStart = ((_) {
                    _dragging = true;
                    updateKeepAlive();
                    widget.onStart();
                  })
                  ..onUpdate = ((details) =>
                      widget.onUpdate(details.globalPosition))
                  ..onEnd = ((_) => _end())
                  ..onCancel = _end;
              },
            ),
      },
      child: widget.child,
    );
  }
}

/// A vertical drag that starts past 4 pixels, mouse or not (a mouse's
/// slop is otherwise 1, which a click can move).
class _ProjectDragRecognizer extends VerticalDragGestureRecognizer {
  _ProjectDragRecognizer() : super(supportedDevices: null);

  // Two-finger scrolling must not enter project reordering.
  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) => false;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) => globalDistanceMoved.abs() > 4;
}

/// Where a dragged agent or project would go, between rows: drawn over
/// them, taking no room.
class _DropLine extends StatelessWidget {
  const _DropLine();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 0,
    child: OverflowBox(
      maxHeight: 2,
      child: Container(
        height: 2,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: themeColors['focusBorder'],
          borderRadius: BorderRadius.circular(1),
        ),
      ),
    ),
  );
}

/// The pinned group while there is none yet and an agent is dragged: a
/// place to drop it on, to pin it.
class _PinZone extends StatelessWidget {
  const _PinZone({required this.height, required this.active});

  final double height;

  /// The agent is over it.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final radius = BorderRadius.circular(5);
    if (style != null) {
      return OpticalControlSurface(
        tier: OpticalControlTier.row,
        hovered: active,
        selected: active,
        enableHoverRim: false,
        height: height,
        margin: const EdgeInsets.only(top: 2),
        alignment: Alignment.center,
        borderRadius: radius,
        child: Container(
          alignment: Alignment.center,
          decoration: active
              ? null
              : BoxDecoration(
                  border: ThemeSurfaceStyle.subtleOutlineBorder(
                    context,
                    fallback: AppColors.partBorder,
                  ),
                  borderRadius: radius,
                ),
          child: Text(
            context.l10n.sidebarDropToPin,
            style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
          ),
        ),
      );
    }
    return Container(
      height: height,
      margin: const EdgeInsets.only(top: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? AppColors.hover : Colors.transparent,
        border: Border.all(
          color: active ? themeColors['focusBorder'] : AppColors.partBorder,
        ),
        borderRadius: radius,
      ),
      child: Text(
        context.l10n.sidebarDropToPin,
        style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
      ),
    );
  }
}

/// Something in the list a drag finds by [slot]: where it is built is
/// kept in [slots] while it is.
class _Slot extends StatefulWidget {
  const _Slot({required this.slot, required this.slots, required this.child});

  final Object slot;
  final Map<Object, BuildContext> slots;
  final Widget child;

  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> {
  @override
  void initState() {
    super.initState();
    widget.slots[widget.slot] = context;
  }

  @override
  void didUpdateWidget(_Slot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _forget(oldWidget);
    widget.slots[widget.slot] = context;
  }

  @override
  void dispose() {
    _forget(widget);
    super.dispose();
  }

  void _forget(_Slot of) {
    if (identical(of.slots[of.slot], context)) of.slots.remove(of.slot);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Under a project's most recent agents: the rest, or fewer again.
class _MoreRow extends StatelessWidget {
  const _MoreRow({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: OpticalControlSurface(
        tier: OpticalControlTier.ghost,
        scale: SpecularScale.compact,
        hovered: hovered,
        height: 24,
        padding: EdgeInsets.only(
          left: 28,
          right: ThemeSurfaceStyle.current != null ? 8 : 0,
        ),
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          style: TextStyle(
            color: hovered ? AppColors.textMuted : AppColors.textFaint,
            fontSize: 11.5,
          ),
        ),
      ),
    ),
  );
}

class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    required this.thread,
    required this.indicator,
    required this.model,
    required this.height,
    this.tags = const [],
    this.allTags = const [],
    required this.hasTag,
    required this.onToggleTagAll,
    required this.onOpenTagPicker,
    this.stashes = const [],
    this.onOpenStash,
    this.pulls = const [],
    this.onOpenPull,
    required this.selected,
    this.paintSelection = true,
    required this.focusedItem,
    required this.focused,
    required this.drag,
    required this.showProject,
    this.showInlinePin = false,
    required this.showTime,
    this.projectIcon,
    this.projectIconSize = 14.0,
    required this.renaming,
    required this.onTap,
    required this.onRename,
    required this.onRenamed,
    required this.canSummarizeTitle,
    this.onSummarizeTitle,
    this.onRegenerateTitle,
    this.summarizingTitle = false,
    required this.onPin,
    required this.onTogglePending,
    required this.onArchive,
    required this.onFork,
    required this.onDelete,
    this.asideLine,
    this.onDetach,
    this.asides,
    required this.menuTargets,
    required this.onPinAll,
    required this.onPendingAll,
    required this.onArchiveAll,
    required this.onDeleteAll,
    required this.dragThreads,
  });

  static const _baseLeftPadding = 8.0;
  static const _leadingSlotWidth = 14.0;
  static const _leadingSlotGap = 6.0;
  static const _leadingTotal = _leadingSlotWidth + _leadingSlotGap;

  final AgentThread thread;

  /// The most urgent mark among this thread and its folded asides.
  final ThreadIndicator indicator;

  /// The model it runs on, as its hover shows it; none when unknown.
  final String? Function() model;
  final double height;

  /// Tags attached to this conversation, rendered after the loading/status
  /// slot and before the title.
  final List<ThreadTag> tags;

  /// All tag definitions available in the workspace (offered in the context
  /// menu).
  final List<ThreadTag> allTags;
  final bool Function(AgentThread thread, String tagId) hasTag;
  final void Function(List<AgentThread> threads, String tagId, bool applied)
  onToggleTagAll;
  final void Function(
    List<AgentThread> targets,
    Rect anchor, {
    required bool closeOnCreate,
  })
  onOpenTagPicker;

  /// The stashes it carries out: a tag on it, opened by [onOpenStash].
  final List<SidebarStash> stashes;
  final ValueChanged<int>? onOpenStash;

  /// The pull requests it opened (or worked on), by their stash: a tag
  /// on it, opened by [onOpenPull].
  final List<SidebarPull> pulls;
  final ValueChanged<String>? onOpenPull;

  final bool selected;
  final bool paintSelection;
  final bool focusedItem;
  final bool focused;

  final ChatDrag? drag;
  final bool showProject;
  final bool showInlinePin;

  /// Whether the time it last did something shows at its end (its hover
  /// shows it either way).
  final bool showTime;

  /// Before the project's name, when it shows and has an icon.
  final Widget? projectIcon;
  final double projectIconSize;
  final bool renaming;
  final VoidCallback onTap;
  final VoidCallback onRename;

  /// The new title, or null when renaming was cancelled.
  final ValueChanged<String?> onRenamed;

  /// Whether a new title can be summarized for [thread] right now, without
  /// opening a closed session.
  final bool Function() canSummarizeTitle;

  /// A new title summing the conversation up, for the rename field's button.
  final Future<String?> Function()? onSummarizeTitle;

  /// Regenerates the title in place from the menu.
  final VoidCallback? onRegenerateTitle;

  /// Whether a title is being regenerated from the menu.
  final bool summarizingTitle;
  final VoidCallback onPin;
  final VoidCallback onTogglePending;
  final VoidCallback onArchive;

  /// Copies the conversation into a new agent, shown.
  final VoidCallback onFork;
  final VoidCallback onDelete;

  /// Non-null for a nested child conversation row; drives both indentation
  /// and the tree structure line drawn beside it.
  final SidebarAsideLine? asideLine;

  /// Given, it is a conversation asked beside another (`/btw`), listed
  /// under that one: makes it one of its own. Not pinned, nor dragged.
  final VoidCallback? onDetach;

  /// Given, it has [count] asides listed under it: while hovered, an
  /// arrow in its status's place folds them, or unfolds them; folded, a
  /// tag at its end says how many and unfolds them too.
  final ({int count, bool folded, VoidCallback onToggle})? asides;
  final List<AgentThread> Function() menuTargets;
  final void Function(List<AgentThread>, bool) onPinAll;
  final void Function(List<AgentThread>, bool) onPendingAll;
  final void Function(List<AgentThread>, bool) onArchiveAll;
  final ValueChanged<List<AgentThread>> onDeleteAll;
  final List<AgentThread> Function() dragThreads;

  Rect _anchorOf(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) {
      return box.localToGlobal(Offset.zero) & box.size;
    }
    return Rect.zero;
  }

  List<SidebarMenuItem> _tagMenuItems(
    BuildContext context,
    AppLocalizations l10n,
    List<AgentThread> targets,
  ) {
    if (allTags.isEmpty) {
      return [
        SidebarMenuItem(
          l10n.sidebarAddTag,
          icon: Icons.label_outline_rounded,
          onSelected: () =>
              onOpenTagPicker(targets, _anchorOf(context), closeOnCreate: true),
        ),
      ];
    }
    return [
      const SidebarMenuItem.divider(),
      SidebarMenuItem.custom(
        builder: (menuContext, close) => ThreadTagMenuSection(
          tags: allTags,
          isSelected: (tag) => targets.every((t) => hasTag(t, tag.id)),
          isPartial: (tag) =>
              targets.length > 1 &&
              targets.any((t) => hasTag(t, tag.id)) &&
              !targets.every((t) => hasTag(t, tag.id)),
          onToggle: (tag) {
            final allHave = targets.every((t) => hasTag(t, tag.id));
            close();
            onToggleTagAll(targets, tag.id, !allHave);
          },
          onCreate: () {
            final anchor = _anchorOf(context);
            close();
            onOpenTagPicker(targets, anchor, closeOnCreate: true);
          },
          onEdit: () {
            final anchor = _anchorOf(context);
            close();
            onOpenTagPicker(targets, anchor, closeOnCreate: false);
          },
        ),
      ),
      const SidebarMenuItem.divider(),
    ];
  }

  List<SidebarMenuItem> _items(BuildContext context, AppLocalizations l10n) {
    final targets = menuTargets();
    final pinned = targets.every((thread) => thread.pinned);
    final archived = targets.every((thread) => thread.archived);
    final markableTargets = [
      for (final t in targets)
        if (t.canMarkPending) t,
    ];
    final allPending =
        markableTargets.isNotEmpty && markableTargets.every((t) => t.pending);
    final count = targets.length;
    // Several: only what is done to them all, saying how many.
    if (count > 1) {
      return [
        if (markableTargets.isNotEmpty)
          SidebarMenuItem(
            allPending
                ? l10n.sidebarUnmarkPendingCount(markableTargets.length)
                : l10n.sidebarMarkPendingCount(markableTargets.length),
            icon: allPending
                ? Icons.bookmark_rounded
                : Icons.bookmark_border_rounded,
            onSelected: () => onPendingAll(markableTargets, !allPending),
          ),
        if (targets.every((thread) => !thread.archived))
          SidebarMenuItem(
            pinned
                ? l10n.sidebarUnpinCount(count)
                : l10n.sidebarPinCount(count),
            icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
            onSelected: () => onPinAll(targets, !pinned),
          ),
        SidebarMenuItem(
          archived
              ? l10n.sidebarUnarchiveCount(count)
              : l10n.sidebarArchiveCount(count),
          icon: Icons.inventory_2_outlined,
          onSelected: () => onArchiveAll(targets, !archived),
        ),
        ..._tagMenuItems(context, l10n, targets),
        SidebarMenuItem(
          l10n.sidebarDeleteCount(count),
          icon: Icons.delete_outline_rounded,
          destructive: true,
          onSelected: () => onDeleteAll(targets),
        ),
      ];
    }
    return [
      if (onOpenStash case final open?)
        for (final stash in stashes)
          SidebarMenuItem(
            l10n.sidebarOpenStash(stash.id),
            icon: Codicons.note,
            onSelected: () => open(stash.id),
          ),
      if (onOpenPull case final open?)
        for (final pull in pulls)
          SidebarMenuItem(
            l10n.sidebarOpenPull(pull.tag),
            icon: Codicons.gitPullRequest,
            onSelected: () => open(pull.url),
          ),
      SidebarMenuItem(
        l10n.commonRename,
        icon: Icons.edit_outlined,
        onSelected: onRename,
      ),
      if (onRegenerateTitle case final regenerate? when canSummarizeTitle())
        SidebarMenuItem(
          summarizingTitle
              ? l10n.chatTitleSummarizing
              : l10n.chatTitleSummarize,
          icon: summarizingTitle ? null : Codicons.sparkle,
          leading: summarizingTitle
              ? IdeSpinning(
                  Icon(Codicons.loading, size: 14, color: AppColors.textMuted),
                )
              : null,
          onSelected: summarizingTitle ? () {} : regenerate,
        ),
      if (thread.canMarkPending)
        SidebarMenuItem(
          thread.pending ? l10n.sidebarUnmarkPending : l10n.sidebarMarkPending,
          icon: thread.pending
              ? Icons.bookmark_rounded
              : Icons.bookmark_border_rounded,
          onSelected: onTogglePending,
        ),
      if (!thread.archived && onDetach == null)
        SidebarMenuItem(
          pinned ? l10n.sidebarUnpin : l10n.sidebarPin,
          icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
          onSelected: onPin,
        ),
      SidebarMenuItem(
        archived ? l10n.sidebarUnarchive : l10n.sidebarArchive,
        icon: Icons.inventory_2_outlined,
        onSelected: onArchive,
      ),
      ..._tagMenuItems(context, l10n, [thread]),
      if (onDetach case final detach?)
        SidebarMenuItem(
          l10n.sidebarDetachAside,
          icon: Codicons.debugDisconnect,
          onSelected: detach,
        ),
      // A conversation to copy: none before the first message.
      if (thread.id != null && (!thread.isOpen || thread.session.canFork))
        SidebarMenuItem(
          l10n.sidebarFork,
          icon: Codicons.repoForked,
          onSelected: onFork,
        ),
      // Claude Code finds the conversation by it (none before the first
      // message).
      if (thread.id case final id?)
        SidebarMenuItem(
          l10n.sidebarCopySessionId,
          icon: Icons.content_copy_rounded,
          onSelected: () =>
              unawaited(Clipboard.setData(ClipboardData(text: id))),
        ),
      SidebarMenuItem(
        l10n.commonDelete,
        icon: Icons.delete_outline_rounded,
        destructive: true,
        onSelected: onDelete,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final isAside = asideLine != null;
    final row = SidebarMenu(
      width: allTags.isEmpty ? 184 : 216,
      items: () => _items(context, context.l10n),
      placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
      builder: (context, menu) {
        Widget built = IdeListRow(
          height: height,
          selected: selected,
          paintSelection: paintSelection,
          focusedItem: focusedItem,
          focused: focused,
          keepSelectionActive: true,
          highlighted: menu.isOpen,
          onTap: renaming ? null : onTap,
          onDoubleTap: renaming ? null : onRename,
          onContextMenu: menu.open,
          builder: (context, hovered) {
            final active = hovered || menu.isOpen;
            final foreground = selected
                ? IdeListColors.activeSelectionForeground
                : active
                ? IdeListColors.hoverForeground
                : IdeListColors.foreground;
            final onSolidSelection =
                selected &&
                !themeColors.dark &&
                foreground.computeLuminance() > 0.5;
            final showLeading = !isAside || indicator != ThreadIndicator.idle;
            return Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  // Parent titles start at inset + 8 + 20 = 32; nested child
                  // rows start after the tree connector at 32 + _asideIndent.
                  padding: EdgeInsets.only(
                    left: isAside
                        ? _baseLeftPadding + _leadingTotal + _asideIndent
                        : _baseLeftPadding,
                    right: 4,
                  ),
                  // Too narrow, what is beside the title gives way (its hover
                  // tells it), before the title is cut to nothing.
                  child: GiveWayRow(
                    children: [
                      GiveWay(
                        showLeading
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  right: _leadingSlotGap,
                                ),
                                child: SizedBox(
                                  width: _leadingSlotWidth,
                                  child: Center(
                                    child: switch (asides) {
                                      final asides? when active => _AsidesArrow(
                                        folded: asides.folded,
                                        tooltip: asides.folded
                                            ? context.l10n.sidebarUnfoldAsides(
                                                asides.count,
                                              )
                                            : context.l10n.sidebarFoldAsides,
                                        onTap: asides.onToggle,
                                      ),
                                      _ => StatusIndicator.from(indicator),
                                    },
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      if (!renaming && tags.isNotEmpty)
                        GiveWay(
                          priority: 5,
                          compact: ThreadTagStrip(
                            tags: tags,
                            compact: true,
                            onSolidSelection: onSolidSelection,
                          ),
                          ThreadTagStrip(
                            tags: tags,
                            onSolidSelection: onSolidSelection,
                          ),
                        ),
                      GiveWay.fill(
                        minWidth: renaming ? 0 : _titleMinWidth,
                        renaming
                            ? InlineRenameField(
                                initial: thread.localizedTitle(context.l10n),
                                onSummarize: canSummarizeTitle()
                                    ? onSummarizeTitle
                                    : null,
                                onDone: onRenamed,
                              )
                            // What the row has no room for, over the title
                            // (not the buttons that come and go beside it).
                            : _RowHover(
                                content: (context) => _buildHover(context.l10n),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: _buildTitle(
                                    context.l10n,
                                    foreground,
                                    hovered: hovered,
                                  ),
                                ),
                              ),
                      ),
                      if (!renaming)
                        ..._buildTrailing(active, context.l10n, foreground),
                    ],
                  ),
                ),
              ],
            );
          },
        );
        return CustomPaint(
          foregroundPainter: asideLine == null
              ? null
              : SidebarAsideTreeLinePainter(
                  line: asideLine!,
                  color: _asideTreeLineColor(),
                ),
          child: built,
        );
      },
    );
    // Dragged out onto the conversations, it shows beside them.
    return ChatDragSource(
      drag: renaming ? null : drag,
      thread: thread,
      threads: dragThreads,
      child: Semantics(selected: selected, child: row),
    );
  }

  static Color _asideTreeLineColor() {
    final active = themeColors['tree.indentGuidesStroke'];
    if (themeColors.highContrast) return active;
    final inactive = themeColors['tree.inactiveIndentGuidesStroke'];
    return Color.lerp(inactive, active, 0.5)!;
  }

  /// What the row has no room for: the whole title, where the agent works,
  /// what it is doing and when it last did.
  Widget _buildHover(AppLocalizations l10n) {
    final diff = thread.diff;
    final status = indicator.label(l10n);
    final faint = TextStyle(color: AppColors.textMuted, fontSize: 12);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            thread.localizedTitle(l10n),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final tag in tags)
                  ThreadTagChip(tag: tag, maxLabelWidth: 160),
              ],
            ),
            const SizedBox(height: 4),
          ] else
            const SizedBox(height: 2),
          Text(thread.project.path, style: faint),
          if (model() case final model?)
            Text(
              l10n.sidebarHoverModel(model),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: faint,
            ),
          for (final stash in stashes)
            Text(
              'Stash #${stash.id} · ${stash.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: faint,
            ),
          for (final pull in pulls)
            Text(
              [pull.tag, ?pull.title].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: faint,
            ),
          Text(
            [
              ?status,
              relativeTime(thread.updatedAt, DateTime.now(), l10n),
              if (diff != null) '+${diff.added} −${diff.removed}',
            ].join(' · '),
            style: faint,
          ),
        ],
      ),
    );
  }

  Widget _buildTitle(
    AppLocalizations l10n,
    Color foreground, {
    required bool hovered,
  }) {
    final title = thread.localizedTitle(l10n);
    final status = thread.status;
    // Hover actions change the available width. Keep the line metrics
    // stable when truncation changes which fallback fonts remain visible.
    const strutStyle = StrutStyle(
      fontSize: 12.5,
      height: 1.4,
      forceStrutHeight: true,
    );
    final style = TextStyle(
      color: foreground,
      fontSize: 12.5,
      fontWeight: switch (status) {
        ThreadStatus.unread => FontWeight.w600,
        ThreadStatus.pending => FontWeight.w500,
        _ => FontWeight.normal,
      },
    );
    if (!showProject) {
      return HoverScrollText(
        title,
        style: style,
        strutStyle: strutStyle,
        hovered: hovered,
        initialPause: Duration.zero,
      );
    }
    final icon = projectIcon;
    return HoverScrollText.rich(
      TextSpan(
        children: [
          TextSpan(text: title),
          const TextSpan(text: '  '),
          if (icon != null) ...[
            WidgetSpan(alignment: PlaceholderAlignment.middle, child: icon),
            const TextSpan(text: ' '),
          ],
          TextSpan(
            text: thread.project.name,
            style: TextStyle(
              color: selected ? foreground : AppColors.textFaint,
              fontSize: 11.5,
              fontWeight: FontWeight.normal,
            ),
          ),
        ],
      ),
      text:
          '$title\u0000${thread.project.name}\u0000${icon != null ? projectIconSize : 0}',
      placeholderDimensions: icon == null
          ? null
          : [
              PlaceholderDimensions(
                size: Size.square(projectIconSize),
                alignment: PlaceholderAlignment.middle,
              ),
            ],
      style: style,
      strutStyle: strutStyle,
      hovered: hovered,
      initialPause: Duration.zero,
    );
  }

  /// The least the title is cut to before what is beside it gives way.
  static const _titleMinWidth = 80.0;

  /// What is beside the title, each a gap before it; giving way the diff
  /// first, then the time, the pull request's tag, the stash's.
  List<GiveWay> _buildTrailing(
    bool active,
    AppLocalizations l10n,
    Color foreground,
  ) {
    final diff = thread.diff;
    Widget gap(Widget child) =>
        Padding(padding: const EdgeInsets.only(left: 6), child: child);
    return [
      if (summarizingTitle)
        GiveWay(
          gap(
            IdeHover(
              message: l10n.chatTitleSummarizing,
              child: IdeSpinning(
                Icon(
                  Codicons.loading,
                  size: 12,
                  color: selected ? foreground : AppColors.textMuted,
                ),
              ),
            ),
          ),
        ),
      // The last to give way: what is not listed under it.
      if (asides case (:final count, folded: true, :final onToggle))
        GiveWay(
          priority: 4,
          gap(
            IdeHover(
              message: l10n.sidebarUnfoldAsides(count),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onToggle,
                  child: _TagPill(
                    color: selected ? foreground : AppColors.textMuted,
                    icon: Codicons.commentDiscussion,
                    label: '$count',
                  ),
                ),
              ),
            ),
          ),
        ),
      if (stashes.isNotEmpty)
        GiveWay(
          priority: 3,
          gap(
            _StashTag(
              stashes: stashes,
              color: selected ? foreground : AppColors.textMuted,
              onOpen: onOpenStash,
            ),
          ),
        ),
      if (pulls.isNotEmpty)
        GiveWay(
          priority: 2,
          gap(
            _PullTag(
              pulls: pulls,
              color: selected ? foreground : AppColors.textMuted,
              onOpen: onOpenPull,
            ),
          ),
        ),
      if (diff != null && !active)
        GiveWay(
          priority: 0,
          gap(
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '+${diff.added}',
                    style: TextStyle(
                      color: themeColors['chat.linesAddedForeground'],
                    ),
                  ),
                  TextSpan(
                    text: ' −${diff.removed}',
                    style: TextStyle(
                      color: themeColors['chat.linesRemovedForeground'],
                    ),
                  ),
                ],
              ),
              maxLines: 1,
              style: const TextStyle(
                fontSize: 11,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      if (showInlinePin && !active)
        GiveWay(
          priority: 2,
          gap(Icon(Icons.push_pin, size: 10.5, color: AppColors.textFaint)),
        ),
      // The time; while hovered, bookmark, pin and archive in its place (the
      // rest is in the context menu), which never give way.
      if (active)
        GiveWay(
          gap(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (thread.canMarkPending)
                  SidebarIconButton(
                    icon: thread.pending
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_border_rounded,
                    tooltip: thread.pending
                        ? l10n.sidebarUnmarkPending
                        : l10n.sidebarMarkPending,
                    color: thread.pending ? AppColors.accent : null,
                    size: 20,
                    onTap: onTogglePending,
                  ),
                if (!thread.archived && onDetach == null)
                  SidebarIconButton(
                    icon: thread.pinned
                        ? Icons.push_pin
                        : Icons.push_pin_outlined,
                    tooltip: thread.pinned
                        ? l10n.sidebarUnpin
                        : l10n.sidebarPin,
                    size: 20,
                    onTap: onPin,
                  ),
                SidebarIconButton(
                  icon: thread.archived
                      ? Icons.unarchive_outlined
                      : Icons.inventory_2_outlined,
                  tooltip: thread.archived
                      ? l10n.sidebarUnarchive
                      : l10n.sidebarArchive,
                  size: 20,
                  onTap: onArchive,
                ),
              ],
            ),
          ),
        )
      else if (showTime)
        GiveWay(
          priority: 1,
          gap(
            // Wider where the language's times are.
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 26),
              child: Text(
                thread.status == ThreadStatus.needsInput
                    ? ''
                    : relativeTime(thread.updatedAt, DateTime.now(), l10n),
                textAlign: TextAlign.right,
                maxLines: 1,
                // A step under the title's, selected or not.
                style: TextStyle(
                  color: selected
                      ? ThemeSurfaceStyle.current?.selectedTimeColor ??
                            foreground.withValues(alpha: foreground.a * 0.72)
                      : AppColors.textFaint,
                  fontSize: 11,
                  fontWeight: selected && ThemeSurfaceStyle.current != null
                      ? FontWeight.w500
                      : null,
                ),
              ),
            ),
          ),
        ),
      const GiveWay(SizedBox(width: 2)),
    ];
  }
}

/// Tree connector line drawn on a nested child conversation row under its
/// parent: a vertical trunk aligned under the start of the parent's title
/// with a rounded branch (`├─` for middle children, `╰─` for the last visible
/// child).
@visibleForTesting
class SidebarAsideTreeLinePainter extends CustomPainter {
  const SidebarAsideTreeLinePainter({required this.line, required this.color});

  final SidebarAsideLine line;
  final Color color;

  /// Parent titles start at `IdeListColors.inset (4) + 8 + 14 + 6 = 32.0`.
  /// Placing the trunk at 36.5 aligns it cleanly under the parent's leading
  /// glyph on a crisp 1px grid.
  static const double trunkX = 36.5;

  /// Ends 3.5px before the child row's content at `x = 48.0`.
  static const double branchEndX = 44.5;

  /// Radius of the curved elbow joining trunk and horizontal arm.
  static const double cornerRadius = 4.5;

  @override
  void paint(Canvas canvas, Size size) {
    final midY = (size.height / 2).floorToDouble() + 0.5;
    final r = math.min(cornerRadius, math.min(midY, branchEndX - trunkX));
    final path = Path();
    if (line == SidebarAsideLine.middle) {
      path
        ..moveTo(trunkX, 0)
        ..lineTo(trunkX, size.height)
        ..moveTo(trunkX, midY - r)
        ..arcToPoint(
          Offset(trunkX + r, midY),
          radius: Radius.circular(r),
          clockwise: false,
        )
        ..lineTo(branchEndX, midY);
    } else {
      path
        ..moveTo(trunkX, 0)
        ..lineTo(trunkX, midY - r)
        ..arcToPoint(
          Offset(trunkX + r, midY),
          radius: Radius.circular(r),
          clockwise: false,
        )
        ..lineTo(branchEndX, midY);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.butt,
    );
  }

  @override
  bool shouldRepaint(SidebarAsideTreeLinePainter oldDelegate) =>
      oldDelegate.line != line || oldDelegate.color != color;
}

/// A stash a conversation carries out, as its row shows it.
typedef SidebarStash = ({int id, String title, bool done});

/// What the sidebar shows of the stashes (docs/stash.md): those each
/// conversation carries out, by its session, and how to open one; told
/// by [changes] when they may have changed.
class SidebarStashes {
  const SidebarStashes({
    required this.changes,
    required this.of,
    required this.open,
    this.pulls = _none,
    this.openPull,
    this.news = _noNews,
  });

  final Listenable changes;
  final List<SidebarStash> Function(String session) of;
  final ValueChanged<int> open;

  /// The pull requests each conversation opened, by its session; opened
  /// (in the browser) by [openPull].
  final List<SidebarPull> Function(String session) pulls;
  final ValueChanged<String>? openPull;

  /// How many stashes have news about the user not seen yet: on the
  /// Stash row.
  final int Function() news;

  static List<SidebarPull> _none(String session) => const [];
  static int _noNews() => 0;
}

/// A pull (merge) request a conversation opened, as its row shows it: its
/// link, `o/r#7`, its title and state when known.
typedef SidebarPull = ({
  String url,
  String tag,
  String? title,
  ForgeState? state,
});

/// On a conversation's row: the pull request it opened (`#7`, `+1` for
/// each other) in its state's icon and color, its title on hover; a click
/// opens it.
class _PullTag extends StatelessWidget {
  const _PullTag({
    required this.pulls,
    required this.color,
    required this.onOpen,
  });

  final List<SidebarPull> pulls;
  final Color color;
  final ValueChanged<String>? onOpen;

  @override
  Widget build(BuildContext context) {
    final first = pulls.first;
    final (icon, stateColor) = forgeStateLook(ForgeItemKind.pull, first.state);
    final number = RegExp(r'[#!]\d+$').firstMatch(first.tag)?[0] ?? first.tag;
    // In its state's color, its icon telling it from a stash's.
    final tag = _TagPill(
      color: first.state == null ? color : stateColor,
      icon: icon,
      label: '$number${pulls.length > 1 ? ' +${pulls.length - 1}' : ''}',
    );
    return IdeHover(
      message: [
        for (final pull in pulls) [pull.tag, ?pull.title].join(' · '),
      ].join('\n'),
      child: switch (onOpen) {
        final open? => MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => open(first.url),
            child: tag,
          ),
        ),
        null => tag,
      },
    );
  }
}

/// On a conversation's row: the stash it carries out (`#31`, `+1` for
/// each other) in a pill of the row's text's color, faded once done; its
/// title on hover; a click opens it.
class _StashTag extends StatelessWidget {
  const _StashTag({
    required this.stashes,
    required this.color,
    required this.onOpen,
  });

  final List<SidebarStash> stashes;
  final Color color;
  final ValueChanged<int>? onOpen;

  @override
  Widget build(BuildContext context) {
    final first = stashes.first;
    final tag = Opacity(
      opacity: first.done ? .55 : 1,
      child: _TagPill(
        color: color,
        label:
            '#${first.id}${stashes.length > 1 ? ' +${stashes.length - 1}' : ''}',
      ),
    );
    return IdeHover(
      message: [
        for (final stash in stashes) 'Stash #${stash.id} · ${stash.title}',
      ].join('\n'),
      child: switch (onOpen) {
        final open? => MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => open(first.id),
            child: tag,
          ),
        ),
        null => tag,
      },
    );
  }
}

/// On a conversation's row, hovered: the arrow that folds the asides
/// listed under it, as a group's folds its rows (see [_GroupHeader]).
class _AsidesArrow extends StatelessWidget {
  const _AsidesArrow({
    required this.folded,
    required this.tooltip,
    required this.onTap,
  });

  final bool folded;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: Semantics(
      button: true,
      expanded: !folded,
      label: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox.square(
            dimension: 14,
            child: AnimatedRotation(
              turns: folded ? 0 : 0.25,
              duration: const Duration(milliseconds: 150),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: AppColors.textMuted,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// A conversation's row's tag: [label] in [color], on a pill of it, faint.
class _TagPill extends StatelessWidget {
  const _TagPill({required this.color, required this.label, this.icon});

  final Color color;
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    height: 16,
    padding: const EdgeInsets.symmetric(horizontal: 6),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon case final icon?) ...[
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 2),
        ],
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 10.5,
            height: 1.2,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );
}

/// The leading mark in a conversation row or a folded project header.
class StatusIndicator extends StatelessWidget {
  const StatusIndicator(this.status, {super.key});

  static Widget from(ThreadIndicator indicator) {
    if (indicator == ThreadIndicator.command) {
      return Icon(Codicons.terminal, size: 12, color: AppColors.textMuted);
    }
    return StatusIndicator(indicator.status);
  }

  /// As the agent sessions list shows an agent waiting on the user.
  static Color get needsInputColor => themeColors['list.warningForeground'];

  final ThreadStatus status;

  @override
  Widget build(BuildContext context) {
    return switch (status) {
      // A little under the list's text, as its dots are.
      ThreadStatus.running => const PixelLoader.agent(size: 12),
      ThreadStatus.needsInput => _Dot(needsInputColor),
      ThreadStatus.unread => _Dot(AppColors.accent),
      ThreadStatus.pending => _Ring(ThreadStatusMark.pendingRingColor),
      ThreadStatus.idle => const SizedBox.shrink(),
    };
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 1.5),
      ),
    );
  }
}

/// Small square icon button with a hover fill.
class SidebarIconButton extends StatelessWidget {
  const SidebarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 24,
    this.iconSize,
    this.color,
    this.command,
    this.keyContext = ChatKeys.chatLayout,
    this.spinning = false,
    this.borderRadius,
  });

  final IconData icon;

  /// Its icon turning: what it started still goes on.
  final bool spinning;

  /// Optional hover surface corner radius; defaults to `BorderRadius.circular(5)`.
  final BorderRadius? borderRadius;

  /// What it does: its label, and its hover's text.
  final String tooltip;
  final VoidCallback onTap;
  final double size;

  /// Explicit glyph size; defaults to `size * 0.65`.
  final double? iconSize;

  /// Explicit resting/hover glyph color; defaults to [AppColors.textMuted] /
  /// [AppColors.text].
  final Color? color;

  /// The command it runs, if a keybinding can run it too: its hover adds
  /// the key, as the keybindings have it now (`Hide sidebar (⌘B)`).
  final String? command;

  /// The context keys where it is, which pick the keybinding shown: the
  /// chat layout's by default.
  final Map<String, Object> keyContext;

  @override
  Widget build(BuildContext context) {
    final resolvedTooltip = switch (command) {
      final command? => ChatKeys.titleWithKey(tooltip, command, keyContext),
      null => tooltip,
    };
    // When given an explicit resting color (e.g. title-bar layout toggles),
    // render IdeActionButton directly so Workspace and Fast IDE share the
    // exact same button widget, render tree, and pixel placement.
    if (color != null && !spinning && SvgIcons.assetOf(icon) == null) {
      return Semantics(
        label: tooltip,
        child: IdeActionButton(
          icon: icon,
          tooltip: resolvedTooltip,
          size: size,
          iconSize: iconSize ?? size * 0.65,
          color: color,
          onPressed: onTap,
        ),
      );
    }
    // The workbench hover, as the IDE's action buttons have, titled as
    // upstream's action bar items are (actionViewItems.ts `getTooltip`,
    // `titleAndKb`); the label without the key.
    return IdeHover(
      message: resolvedTooltip,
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
              width: size,
              height: size,
              alignment: Alignment.center,
              borderRadius: borderRadius ?? BorderRadius.circular(5),
              fallbackDecoration: BoxDecoration(
                color: hovered
                    ? themeColors['toolbar.hoverBackground']
                    : Colors.transparent,
                borderRadius: borderRadius ?? BorderRadius.circular(5),
              ),
              child: switch (AppIcon(
                icon,
                size: iconSize ?? size * 0.65,
                color:
                    color ??
                    (hovered
                        ? (ThemeSurfaceStyle.current != null
                              ? AppColors.textPrimary
                              : AppColors.text)
                        : AppColors.textMuted),
              )) {
                final icon when spinning => IdeSpinning(icon),
                final icon => icon,
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Update, beside the settings' gear while an update waits: a pill in the
/// theme's button colors; its hover says which version and what a click
/// does.
class _UpdateButton extends StatelessWidget {
  const _UpdateButton({required this.updates, required this.onTap});

  final UpdateService updates;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final release = updates.release!;
    final version = release.version.marketing;
    final message = updates.isMandatory(release)
        ? l10n.updateMandatory(version)
        : updates.status == UpdateStatus.ready
        ? l10n.updateReady(version)
        : l10n.updateAvailable(version);
    return IdeHover(
      message: message,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: '${l10n.updateButton}: $message',
        excludeSemantics: true,
        onTap: onTap,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: OpticalControlSurface(
              tier: OpticalControlTier.primary,
              hovered: hovered,
              height: 22,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              borderRadius: BorderRadius.circular(11),
              fallbackDecoration: BoxDecoration(
                color: hovered
                    ? IdeButtonColors.hoverBackground
                    : IdeButtonColors.background,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Text(
                l10n.updateButton,
                style: TextStyle(
                  color: IdeButtonColors.foreground,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConfirmDialog extends StatelessWidget {
  const _ConfirmDialog({
    required this.title,
    required this.message,
    required this.action,
  });

  final String title;
  final String message;
  final String action;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return IdeModal(
      maxWidth: 380,
      title: title,
      actions: [
        _DialogButton(
          label: context.l10n.commonCancel,
          onTap: () => Navigator.pop(context, false),
        ),
        _DialogButton(
          label: action,
          destructive: true,
          onTap: () => Navigator.pop(context, true),
        ),
      ],
      child: Text(
        message,
        style: TextStyle(
          color: colors['editorWidget.foreground'],
          fontSize: 13,
          height: 1.5,
        ),
      ),
    );
  }
}

class _DialogButton extends StatelessWidget {
  const _DialogButton({
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    // The dialog's buttons: the action primary, as upstream's.
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: destructive
              ? OpticalControlTier.destructive
              : OpticalControlTier.glass,
          hovered: hovered,
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          fallbackDecoration: BoxDecoration(
            color:
                colors[switch ((destructive, hovered)) {
                  (true, true) => 'button.hoverBackground',
                  (true, false) => 'button.background',
                  (false, true) => 'button.secondaryHoverBackground',
                  (false, false) => 'button.secondaryBackground',
                }],
            borderRadius: BorderRadius.circular(6),
            border: switch (colors.get(
              destructive ? 'button.border' : 'button.secondaryBorder',
            )) {
              final border? => Border.all(color: border),
              null => null,
            },
          ),
          child: Text(
            label,
            style: TextStyle(
              color: style != null
                  ? (destructive
                        ? const Color(0xFFFFFFFF)
                        : hovered
                        ? AppColors.textPrimary
                        : colors['button.secondaryForeground'])
                  : colors[destructive
                        ? 'button.foreground'
                        : 'button.secondaryForeground'],
              fontSize: 12.5,
              fontWeight: style != null && destructive ? FontWeight.w500 : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// A project's icon in its header (its folder, when it has none): a click
/// opens the icon picker, or closes it.
class _HeaderIcon extends StatelessWidget {
  static const extent = 24.0;
  static const iconSize = 22.0;

  const _HeaderIcon({
    required this.project,
    required this.workspace,
    required this.onTap,
  });

  final Project project;
  final Workspace workspace;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: ProjectIconPicker.tapRegion,
    child: Semantics(
      button: true,
      label: context.l10n.sidebarProjectIcon(project.name),
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered,
            width: extent,
            height: extent,
            alignment: Alignment.center,
            borderRadius: BorderRadius.circular(5),
            fallbackDecoration: BoxDecoration(
              color: hovered
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: ExcludeSemantics(
              child: ProjectIconView(
                icon: workspace.iconOf(project),
                library: workspace.icons,
                size: iconSize,
                color: AppColors.textMuted,
                fallback: workspace.workspaceOf(project) != null
                    ? Codicons.folderLibrary
                    : Icons.folder_outlined,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// This machine's icon, or an SSH host's; the dot of what most needs the
/// user elsewhere ([attention]) over its corner.
class _HostIcon extends StatelessWidget {
  const _HostIcon({
    super.key,
    required this.workspace,
    required this.host,
    required this.attention,
    this.all = false,
  });

  final Workspace workspace;
  final String? host;
  final ThreadStatus? attention;

  /// For every host together, not one.
  final bool all;

  @override
  Widget build(BuildContext context) {
    final host = this.host;
    final icon = SizedBox.square(
      dimension: 14,
      child: Center(
        child: all
            ? Icon(Codicons.layers, size: 13, color: AppColors.textMuted)
            : host == null
            ? Icon(Codicons.deviceDesktop, size: 13, color: AppColors.textMuted)
            : ProjectIconView(
                icon: workspace.iconOf(workspace.hostIconProject(host)),
                library: workspace.icons,
                size: 14,
                color: AppColors.textMuted,
                fallback: Codicons.remote,
              ),
      ),
    );
    final attention = this.attention;
    if (attention == null) return icon;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        icon,
        Positioned(
          right: -3,
          top: -2,
          child: Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: attention == ThreadStatus.needsInput
                  ? StatusIndicator.needsInputColor
                  : AppColors.accent,
              border: Border.all(color: AppColors.sidebarSurface, width: 1),
            ),
          ),
        ),
      ],
    );
  }
}

/// How [host]'s connection is, in words: lost a while ([SshHost.down]) not
/// as one just being made.
String _hostStateLabel(AppLocalizations l10n, SshHost host) =>
    switch (host.state) {
      SshHostState.connected => l10n.sidebarHostConnected,
      SshHostState.reconnecting when host.down => l10n.sidebarHostDown,
      SshHostState.connecting ||
      SshHostState.reconnecting => l10n.sidebarHostConnecting,
      SshHostState.failed => l10n.sidebarHostDisconnected,
      SshHostState.idle => l10n.sidebarHostIdle,
    };

/// How [host]'s connection is: green while connected, red once
/// [SshHost.down], yellow while being made, hollow otherwise; red alone
/// ([_HostDot.down]) for some host of All's down.
class _HostDot extends StatelessWidget {
  const _HostDot(SshHost this.host);

  const _HostDot.down() : host = null;

  final SshHost? host;

  @override
  Widget build(BuildContext context) {
    final host = this.host;
    final color = host == null || host.down
        ? themeColors['errorForeground']
        : switch (host.state) {
            SshHostState.connected => themeColors['charts.green'],
            SshHostState.connecting ||
            SshHostState.reconnecting => themeColors['charts.yellow'],
            SshHostState.failed => themeColors['errorForeground'],
            SshHostState.idle => null,
          };
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: color == null
            ? Border.all(color: AppColors.textFaint, width: 1)
            : null,
      ),
    );
  }
}
