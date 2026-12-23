import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../base/smooth_scroll.dart';
import '../chat/composer/composer_files.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../customize/agent_plugins_pane.dart'
    show PluginDetailFrame, PluginPillButton, PluginSectionHeading;
import '../customize/plugins_view.dart' show CompactSearchField;
import '../icons/brand_logos.dart' show BaoCodeLogo;
import '../ide/file_views.dart';
import '../ide/ide_dialog.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_spinning.dart';
import '../l10n/l10n.dart';
import '../models/auxiliary_model_menu.dart';
import '../models/model_providers.dart';
import '../platform/app_platform.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors, SettingsSegmented, SettingsText;
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/editor_launcher.dart' show openExternal;
import '../workspace/islands.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/window_controls.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_page_header.dart'
    show SearchQueryDebouncer, WorkspaceWidthBuilder;
import 'stash_actions.dart';
import 'stash_ai.dart';
import 'stash_controller.dart';
import 'stash_editor.dart' show StashRefs;
import 'stash_forge.dart';
import 'stash_forge_view.dart';
import 'stash_issue_view.dart';
import 'stash_note.dart';
import 'stash_note_editor.dart';
import 'stash_settings.dart';
import 'stash_thread_view.dart';
import 'stash_welcome.dart';

/// The stashes, in place of the conversations (see docs/stash.md): a centered
/// single-column inbox grouped into borderless [SettingsCard] time buckets that
/// drills into a focused editorial [StashDetail] view.
class StashView extends StatefulWidget {
  const StashView({
    super.key,
    required this.controller,
    required this.onClose,
    required this.onOpenAgent,
    this.showTitleBar = true,
    this.leading,
    this.titleBarInset = 12,
    this.initial,
    this.onHotkeySettings,
    this.island,
  });

  /// Given, what is under the title bar is on a card of this color (see
  /// [Island]), the title bar on the window's.
  final Color? island;

  /// Whether to render the top chrome title bar (false when hosted under the
  /// workbench's unified macOS title bar, matching `CustomizeView`).
  final bool showTitleBar;

  final StashController controller;
  final VoidCallback onClose;

  /// Settings → Stash, where its shortcut is changed.
  final VoidCallback? onHotkeySettings;

  /// Shows [thread] (a stash carried out in it, or about to be).
  final ValueChanged<AgentThread> onOpenAgent;

  /// The title bar's first widget, right of [titleBarInset]: the
  /// sidebar's toggle.
  final Widget? leading;

  /// From the window's left edge to the title bar's first widget: clear of
  /// the native traffic lights on macOS, which the leading sits after.
  final double titleBarInset;

  /// The stash shown first.
  final int? initial;

  @override
  State<StashView> createState() => StashViewState();
}

enum _Time { all, today, week, month }

enum _IssueFilter { all, issue, local, news }

enum _StashScope { open, all, done }

class StashViewState extends State<StashView> with _StashActions {
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final SearchQueryDebouncer _search;
  final _scroll = SmoothScrollController();

  @override
  StashController get _controller => widget.controller;

  /// The note currently open in the secondary detail view; null while browsing.
  int? _open;

  /// Those picked with ⌘ (Ctrl) for batch actions.
  final Set<int> _picked = {};

  _Time _time = _Time.all;
  _IssueFilter _issueFilter = _IssueFilter.all;

  /// The projects shown, by their paths ('' for none); all when empty.
  final Set<String> _projects = {};

  /// The statuses shown; all when empty. Those not done at first.
  final Set<StashStatus> _statuses = {..._notDone};

  static const _notDone = {
    StashStatus.collected,
    StashStatus.requirement,
    StashStatus.implementing,
  };

  final Map<int, GlobalKey> _cardKeys = {};

  List<int>? _aiResults;
  String? _aiQuery;
  bool _aiSearching = false;
  String? _aiError;

  bool _browseScrolled = false;
  double _savedScrollTop = 0;

  /// The stash just made with New, whose editor has the keyboard as it shows.
  int? _writing;

  @override
  void initState() {
    super.initState();
    _open = widget.initial;
    _search = SearchQueryDebouncer(
      _query,
      onChanged: () {
        if (!mounted) return;
        setState(() {
          _aiResults = null;
          _aiError = null;
          _prunePicked();
        });
      },
    );
    _restoreFilters();
    _scroll.addListener(_onBrowseScroll);
    HardwareKeyboard.instance.addHandler(_handleKey);
    _controller.addListener(_changed);
    _controller.store.addListener(_changed);
    _controller.forge?.addListener(_changed);
    unawaited(
      _controller.store.load().then((_) {
        if (!mounted) return;
        if (widget.initial case final id?) {
          reveal(id);
        } else {
          setState(_prunePicked);
        }
      }),
    );
    unawaited(_controller.suggestMerges());
    WidgetsBinding.instance.addPostFrameCallback((_) => _welcome());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _controller.removeListener(_changed);
    _controller.store.removeListener(_changed);
    _controller.forge?.removeListener(_changed);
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
    if (!mounted || _open != null || event is! KeyDownEvent) return false;
    if (FloatingRegistry.isPopoverOpen) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape && _picked.isNotEmpty) {
      setState(_picked.clear);
      return true;
    }
    if (event.logicalKey != LogicalKeyboardKey.slash) return false;
    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed ||
        hw.isMetaPressed ||
        hw.isAltPressed ||
        hw.isShiftPressed) {
      return false;
    }
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    _searchFocus.requestFocus();
    return true;
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_open case final id? when _controller.store.byId(id) == null) {
        _open = null;
      }
      _prunePicked();
    });
  }

  void _prunePicked() {
    if (_picked.isEmpty) return;
    final visible = {for (final note in _filtered) note.id};
    _picked.removeWhere((id) => !visible.contains(id));
  }

  Future<void> _welcome() async {
    if (!mounted || _controller.welcomed) return;
    _controller.welcomed = true;
    await showStashWelcome(context, controller: _controller);
  }

  /// Shows [id]'s stash, widening active filters if they would hide it.
  void show(int id) {
    if (_open == null && _scroll.hasClients) {
      _savedScrollTop = _scroll.offset;
    }
    setState(() {
      _open = _controller.store.byId(id)?.id;
      _picked.clear();
    });
    reveal(id);
  }

  /// Widens active filters when they hide [id] and scrolls it into view once
  /// the browse list is mounted.
  void reveal(int id) {
    final note = _controller.store.byId(id);
    if (note == null) return;
    setState(() {
      if (_statuses.isNotEmpty && !_statuses.contains(note.status)) {
        _statuses.add(note.status);
      }
      if (_projects.isNotEmpty &&
          !_projects.contains(note.project ?? '') &&
          !_projects.any((project) => _controller.isAbout(note, project))) {
        _projects.clear();
      }
      if (!_timeOk(note, DateTime.now())) _time = _Time.all;
      _issueFilter = _IssueFilter.all;
      if (!_filtered.any((shown) => shown.id == id)) {
        _search.clear();
        _aiResults = null;
      }
    });
    if (_open == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(id, 0));
    }
  }

  void _scrollTo(int id, int attempt) {
    if (!mounted || _open != null) return;
    final card = _cardKeys[id]?.currentContext;
    if (card != null && card.mounted) {
      unawaited(
        Scrollable.ensureVisible(
          card,
          alignment: .2,
          duration: const Duration(milliseconds: 360),
          curve: Curves.easeOutCubic,
        ),
      );
      return;
    }
    if (attempt >= 4 || !_scroll.hasClients) return;
    final order = [
      for (final (_, notes) in _grouped(_filtered, context.l10n)) ...notes,
    ];
    final index = order.indexWhere((note) => note.id == id);
    if (index < 0) return;
    final position = _scroll.position;
    position.jumpTo(
      (position.maxScrollExtent * index / math.max(1, order.length - 1)).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollTo(id, attempt + 1),
    );
  }

  void _closeDetail() {
    setState(() {
      _open = null;
      _writing = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      _scroll.jumpTo(_savedScrollTop.clamp(0.0, max));
    });
  }

  Future<void> _new() async {
    final id = await _controller.draft(project: _singleProject);
    if (!mounted) return;
    if (_open == null && _scroll.hasClients) {
      _savedScrollTop = _scroll.offset;
    }
    setState(() {
      _writing = id;
      _open = id;
      _picked.clear();
    });
  }

  String? get _singleProject =>
      _projects.length == 1 && _projects.single.isNotEmpty
      ? _projects.single
      : null;

  Future<void> _import() async {
    final forge = _controller.forge;
    if (forge == null) return;
    final notes = await showStashImportDialog(
      context,
      forge: forge,
      project: _singleProject,
    );
    if (notes != null && notes.length == 1 && mounted) show(notes.single.id);
  }

  // --- Filtering --------------------------------------------------------------

  bool get _isOpenPreset =>
      _statuses.length == _notDone.length && _statuses.containsAll(_notDone);

  bool get _isAllPreset =>
      _statuses.isEmpty || _statuses.length == StashStatus.values.length;

  bool get _isDonePreset =>
      _statuses.length == 1 && _statuses.contains(StashStatus.done);

  _StashScope? get _activeScope => _isOpenPreset
      ? _StashScope.open
      : _isAllPreset
      ? _StashScope.all
      : _isDonePreset
      ? _StashScope.done
      : null;

  bool get _hasSecondaryFilter =>
      _projects.isNotEmpty ||
      _time != _Time.all ||
      _activeScope == null ||
      _issueFilter != _IssueFilter.all;

  void _setScope(_StashScope? scope) {
    if (scope == null) return;
    _filter(() {
      _statuses.clear();
      switch (scope) {
        case _StashScope.open:
          _statuses.addAll(_notDone);
        case _StashScope.all:
          break;
        case _StashScope.done:
          _statuses.add(StashStatus.done);
      }
      _aiResults = null;
      _aiError = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _resetFilters() {
    _filter(() {
      _projects.clear();
      _time = _Time.all;
      _issueFilter = _IssueFilter.all;
      if (_activeScope == null) {
        _statuses
          ..clear()
          ..addAll(_notDone);
      }
      _aiResults = null;
      _aiError = null;
    });
    _search.clear();
  }

  void _restoreFilters() {
    final kept = _controller.filters;
    if (kept == null) return;
    _time = _Time.values.asNameMap()[kept['time']] ?? _Time.all;
    _issueFilter =
        _IssueFilter.values.asNameMap()[kept['issue']] ?? _IssueFilter.all;
    if (kept['projects'] case final List<Object?> projects) {
      _projects.addAll(projects.whereType<String>());
    }
    if (kept['statuses'] case final List<Object?> statuses) {
      final byName = StashStatus.values.asNameMap();
      _statuses
        ..clear()
        ..addAll([for (final name in statuses) ?byName[name]]);
    }
    _widenForNews();
  }

  void _filter(VoidCallback change) {
    setState(() {
      change();
      _prunePicked();
    });
    _controller.filters = {
      'time': _time.name,
      'issue': _issueFilter.name,
      'projects': [..._projects],
      'statuses': [for (final status in _statuses) status.name],
    };
  }

  bool _timeOk(StashNote note, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    return switch (_time) {
      _Time.all => true,
      _Time.today => !note.updated.isBefore(today),
      _Time.week => now.difference(note.updated) < const Duration(days: 7),
      _Time.month => now.difference(note.updated) < const Duration(days: 30),
    };
  }

  List<StashNote> get _news => [
    if (_controller.forge != null)
      for (final note in _controller.store.notes)
        if (note.news != null && !note.isBlank) note,
  ];

  bool _statusOk(StashNote note) =>
      _statuses.isEmpty || _statuses.contains(note.status);

  bool _projectOk(StashNote note) =>
      _projects.isEmpty ||
      _projects.contains(note.project ?? '') ||
      _projects.any(
        (project) => project.isNotEmpty && _controller.isAbout(note, project),
      );

  void _showNews() {
    _filter(() {
      _issueFilter = _IssueFilter.news;
      _widenForNews();
    });
  }

  void _widenForNews() {
    if (_issueFilter != _IssueFilter.news) return;
    final news = _news;
    if (news.isEmpty) return;
    final now = DateTime.now();
    if (news.any((note) => !_timeOk(note, now))) _time = _Time.all;
    if (_statuses.isNotEmpty) {
      _statuses.addAll([for (final note in news) note.status]);
    }
    if (news.any((note) => !_projectOk(note))) _projects.clear();
    if (_searching &&
        _controller.store.search(_search.text, among: news).length <
            news.length) {
      _search.clear();
      _aiResults = null;
    }
  }

  Future<void> _seenAll() async {
    final forge = _controller.forge;
    if (forge == null) return;
    for (final note in _news) {
      await forge.seen(note.id);
    }
    if (mounted && _issueFilter == _IssueFilter.news) {
      _filter(() => _issueFilter = _IssueFilter.all);
    }
  }

  List<StashNote> get _filtered {
    final store = _controller.store;
    final now = DateTime.now();
    bool issueOk(StashNote note) => switch (_issueFilter) {
      _IssueFilter.all => true,
      _IssueFilter.issue => note.ownIssue != null,
      _IssueFilter.local => note.ownIssue == null,
      _IssueFilter.news => note.news != null,
    };
    final among = store.notes.where(
      (note) =>
          !note.isBlank &&
          _timeOk(note, now) &&
          _statusOk(note) &&
          _projectOk(note) &&
          issueOk(note),
    );
    final ai = _aiResults;
    if (ai != null && _aiQuery == _search.text.trim()) {
      final byId = {for (final note in among) note.id: note};
      return [for (final id in ai) ?byId[id]];
    }
    return store.search(_search.text, among: among);
  }

  bool get _searching => _search.text.trim().isNotEmpty;

  /// Groups [notes] into Pinned, chronological time buckets (Today, Yesterday,
  /// Past 7 days, Past 30 days, Earlier), and Done; newest number first inside
  /// each bucket.
  List<(String, List<StashNote>)> _grouped(
    List<StashNote> notes,
    AppLocalizations l10n,
  ) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final pinned = <StashNote>[];
    final todayList = <StashNote>[];
    final yesterdayList = <StashNote>[];
    final weekList = <StashNote>[];
    final monthList = <StashNote>[];
    final earlierList = <StashNote>[];
    final done = <StashNote>[];

    final sorted = [...notes]..sort((a, b) => b.id.compareTo(a.id));
    for (final note in sorted) {
      if (note.pinned && note.status != StashStatus.done) {
        pinned.add(note);
      } else if (note.status == StashStatus.done) {
        done.add(note);
      } else if (!note.updated.isBefore(today)) {
        todayList.add(note);
      } else if (!note.updated.isBefore(yesterday)) {
        yesterdayList.add(note);
      } else if (now.difference(note.updated) < const Duration(days: 7)) {
        weekList.add(note);
      } else if (now.difference(note.updated) < const Duration(days: 30)) {
        monthList.add(note);
      } else {
        earlierList.add(note);
      }
    }
    return [
      if (pinned.isNotEmpty) (l10n.stashGroupPinned, pinned),
      if (todayList.isNotEmpty) (l10n.stashGroupToday, todayList),
      if (yesterdayList.isNotEmpty) (l10n.stashGroupYesterday, yesterdayList),
      if (weekList.isNotEmpty) (l10n.stashGroupWeek, weekList),
      if (monthList.isNotEmpty) (l10n.stashGroupMonth, monthList),
      if (earlierList.isNotEmpty) (l10n.stashGroupEarlier, earlierList),
      if (done.isNotEmpty) (l10n.stashGroupDone, done),
    ];
  }

  // --- Actions ----------------------------------------------------------------

  Future<void> _aiSearch() async {
    final query = _query.text.trim();
    if (query.isEmpty || _aiSearching) return;
    setState(() => _aiSearching = true);
    final l10n = context.l10n;
    final store = _controller.store;
    List<int> results;
    String? error;
    try {
      results = await searchStashes(
        query,
        store.notes.where((note) => !note.isBlank).toList(),
        extra: (note) => [
          for (final image in note.images)
            ?store.pictureText[store.absolute(image)],
        ].join('\n'),
      );
    } on StashAiException catch (failure) {
      results = const [];
      error = failure.message ?? l10n.stashAiNoAnswer;
    }
    if (!mounted) return;
    setState(() {
      _aiSearching = false;
      _aiResults = results;
      _aiError = error;
      _aiQuery = query;
      _prunePicked();
    });
  }

  void _tap(StashNote note) {
    final keyboard = HardwareKeyboard.instance;
    final toggle = AppPlatform.isMacOS
        ? keyboard.isMetaPressed
        : keyboard.isControlPressed;
    if (toggle || _picked.isNotEmpty) {
      setState(() {
        if (!_picked.remove(note.id)) _picked.add(note.id);
      });
      return;
    }
    if (_scroll.hasClients) _savedScrollTop = _scroll.offset;
    setState(() {
      _writing = null;
      _open = note.id;
    });
  }

  @override
  List<int> _idsFor(StashNote note) =>
      _picked.contains(note.id) ? [..._picked] : [note.id];

  @override
  void _deleted(List<int> ids) => setState(() {
    _picked.removeAll(ids);
    if (ids.contains(_open)) _open = null;
  });

  @override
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
    if (choice != 0) return;
    final kept = await _controller.store.merge(sorted);
    if (!mounted) return;
    setState(() {
      _picked.clear();
      _open = kept?.id;
    });
  }

  void _openLink(String href) {
    if (StashRefs.stashOf(href) case final id?) {
      show(id);
    } else if (StashRefs.projectOf(href) case final project?) {
      setState(() {
        _open = null;
        _projects
          ..clear()
          ..add(project);
      });
    }
  }

  Future<void> _implementFromRow(StashNote note, Rect anchor) async {
    final thread = await implementStash(
      context,
      _controller,
      note.id,
      anchor: anchor,
    );
    if (thread != null) widget.onOpenAgent(thread);
  }

  String _hotkeyLabel() => StashSettings.label(
    _controller.settings.hotkey,
    mac: AppPlatform.isMacOS,
  );

  // --- Building ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final openId = _open;
    final openNote = openId == null ? null : _controller.store.byId(openId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitleBar) _buildTitleBar(l10n),
        Expanded(
          child: _onIsland(
            openNote != null
                ? StashDetail(
                    key: ValueKey(openNote.id),
                    controller: _controller,
                    id: openNote.id,
                    autofocus: openNote.id == _writing,
                    markSeen: true,
                    onOpenAgent: widget.onOpenAgent,
                    onOpenLink: _openLink,
                    onClose: _closeDetail,
                  )
                : _buildBrowse(l10n),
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
            l10n.stashTitle,
            style: TextStyle(
              color: AppColors.textMuted,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          SidebarIconButton(
            icon: Codicons.close,
            tooltip: l10n.stashClose,
            onTap: widget.onClose,
          ),
          const SizedBox(width: 8),
        ],
      ),
    ),
  );

  Widget _buildBrowse(AppLocalizations l10n) {
    final notes = _filtered;
    final ai = _aiResults != null && _aiQuery == _search.text.trim();
    final merges = _controller.mergeSuggestions;
    final syncBanners = _syncStatus(l10n);
    final modifier = AppPlatform.isMacOS ? '⌘' : 'Ctrl';

    return WorkspaceWidthBuilder(
      builder: (context, side, width) {
        final contentWidth = width - side * 2;
        return Stack(
          fit: StackFit.expand,
          children: [
            Column(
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
                        if (syncBanners.isNotEmpty ||
                            ai ||
                            (!_searching && merges.isNotEmpty))
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(side, 4, side, 6),
                            sliver: SliverList.list(
                              children: [
                                ...syncBanners,
                                if (ai)
                                  StashBanner(
                                    icon: Codicons.sparkle,
                                    iconColor: _aiError == null
                                        ? AppColors.accent
                                        : themeColors['errorForeground'],
                                    text: switch (_aiError) {
                                      final error? => l10n.stashAiSearchFailed(
                                        error,
                                      ),
                                      null => l10n.stashAiResults(notes.length),
                                    },
                                    actions: [
                                      (
                                        l10n.stashAiClear,
                                        () => setState(() {
                                          _aiResults = null;
                                          _aiError = null;
                                        }),
                                      ),
                                    ],
                                  ),
                                if (!_searching && !ai)
                                  for (final group in merges)
                                    StashBanner(
                                      icon: Codicons.merge,
                                      iconColor: AppColors.accent,
                                      text: l10n.stashMergeSuggestion(
                                        group.map((id) => '#$id').join(', '),
                                      ),
                                      actions: [
                                        (
                                          l10n.stashDismiss,
                                          () => _controller.dismissMerge(group),
                                        ),
                                        (
                                          l10n.stashMerge,
                                          () => unawaited(_merge(group)),
                                        ),
                                      ],
                                    ),
                              ],
                            ),
                          ),
                        if (notes.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _controller.store.notes.isEmpty &&
                                              (_controller.forge?.syncing ??
                                                  false)
                                          ? l10n.stashSyncingEmpty
                                          : _controller.store.notes.isEmpty
                                          ? switch (_hotkeyLabel()) {
                                              '' => l10n.stashEmptyNoHotkey,
                                              final hotkey => l10n.stashEmpty(
                                                hotkey,
                                              ),
                                            }
                                          : l10n.stashNoMatch,
                                      textAlign: TextAlign.center,
                                      style: SettingsText.description.copyWith(
                                        color: SettingsColors.textTertiary,
                                        fontSize: 13,
                                        height: 1.55,
                                      ),
                                    ),
                                    if (_controller.store.notes.isNotEmpty &&
                                        (_searching ||
                                            ai ||
                                            _hasSecondaryFilter)) ...[
                                      const SizedBox(height: 10),
                                      _LinkText(
                                        l10n.pluginsClearSearch,
                                        onTap: _resetFilters,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          )
                        else if (_searching || ai)
                          ..._buildSection(null, notes, side: side)
                        else ...[
                          for (final (heading, group) in _grouped(notes, l10n))
                            ..._buildSection(heading, group, side: side),
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(side, 24, side, 0),
                            sliver: SliverToBoxAdapter(
                              child: Text(
                                l10n.stashListHint(modifier),
                                textAlign: TextAlign.center,
                                style: SettingsText.description.copyWith(
                                  color: SettingsColors.textQuaternary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                        SliverToBoxAdapter(
                          child: SizedBox(height: _picked.isNotEmpty ? 96 : 64),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (_picked.isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                bottom: 22,
                child: Center(child: _buildBatchBar(l10n)),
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
    final compact = width < 748;
    final narrow = width < 464;

    final title = Text(
      l10n.stashTitle,
      style: SettingsText.title.copyWith(
        fontSize: 20,
        letterSpacing: -0.4,
        height: 1.2,
      ),
    );

    final scopeSeg = SettingsSegmented<_StashScope?>(
      value: _activeScope,
      options: [
        (value: _StashScope.open, label: l10n.stashFilterOpen),
        (value: _StashScope.all, label: l10n.pluginsFilterAll),
        (value: _StashScope.done, label: l10n.stashStatusDone),
      ],
      onChanged: _setScope,
    );

    final Widget? aiButton = _searching
        ? Builder(
            builder: (context) => _AiSearchPill(
              label: l10n.stashAiSearch,
              tooltip: l10n.stashAiSearchHint,
              spinning: _aiSearching,
              onTap: _aiSearching ? null : () => _withModel(context, _aiSearch),
              onPickModel: () {
                final anchor = anchorOf(context);
                if (anchor != null) {
                  unawaited(pickActionsModel(context, anchor));
                }
              },
            ),
          )
        : null;

    final search = CompactSearchField(
      controller: _query,
      focusNode: _searchFocus,
      placeholder: l10n.stashSearchPlaceholder,
      expand: compact,
      width: 280,
      inlineTrailing: aiButton,
      onSubmit: _search.flush,
      onClear: () {
        _search.clear();
        setState(() {
          _aiResults = null;
          _aiError = null;
        });
      },
    );

    final newBtn = PluginPillButton(
      label: l10n.stashNewButton,
      icon: Codicons.add,
      primary: true,
      iconOnly: narrow,
      tooltip: l10n.stashNewTooltip,
      onTap: () => unawaited(_new()),
    );

    final moreBtn = Builder(
      builder: (context) => SidebarIconButton(
        icon: Codicons.ellipsis,
        tooltip: switch (_controller.forge) {
          final forge? when forge.syncing => _syncTooltip(l10n, forge),
          _ => l10n.stashMore,
        },
        size: 30,
        iconSize: 16,
        onTap: () => unawaited(_toolbarMenu(context, l10n)),
      ),
    );

    final leftGroup = Wrap(
      spacing: 14,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [title, scopeSeg],
    );

    final topRow = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [title, scopeSeg],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: search),
                  const SizedBox(width: 8),
                  newBtn,
                  const SizedBox(width: 4),
                  moreBtn,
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
                children: [search, newBtn, moreBtn],
              ),
            ],
          );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: EdgeInsets.fromLTRB(side, 20, side, 10),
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
          const SizedBox(height: 8),
          Transform.translate(
            offset: const Offset(-8, 0),
            child: _buildFilters(l10n),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters(AppLocalizations l10n) {
    final projectLabel = switch ([..._projects]) {
      [] => l10n.stashFilterAnyProject,
      [''] => l10n.stashNoProject,
      [final path] => _projectName(path) ?? path,
      final paths => l10n.stashFilterProjects(paths.length),
    };
    final timeLabel = switch (_time) {
      _Time.all => l10n.stashFilterAnyTime,
      _Time.today => l10n.stashGroupToday,
      _Time.week => l10n.stashGroupWeek,
      _Time.month => l10n.stashGroupMonth,
    };
    final customStatus = _activeScope == null;
    final statusLabel = !customStatus
        ? l10n.stashFilterAnyStatus
        : [
            for (final status in StashStatus.values)
              if (_statuses.contains(status)) stashStatusLabel(l10n, status),
          ].join(l10n.stashFilterJoiner);

    void toggle<T>(Set<T> set, T value) => _filter(() {
      if (!set.remove(value)) set.add(value);
    });

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _FilterButton(
          label: projectLabel,
          active: _projects.isNotEmpty,
          onTap: (anchor) => unawaited(
            _filterMenu(anchor, [
              IdeMenuAction(
                l10n.stashFilterAnyProject,
                checkedNow: () => _projects.isEmpty,
                onSelected: () => _filter(_projects.clear),
              ),
              const IdeMenuSeparator(),
              IdeMenuAction(
                l10n.stashNoProject,
                keepOpen: true,
                checkedNow: () => _projects.contains(''),
                onSelected: () => toggle(_projects, ''),
              ),
              for (final project in _controller.workspace.projects)
                IdeMenuAction(
                  stashProjectLabel(_controller.workspace, project),
                  icon: stashProjectIcon(_controller.workspace, project),
                  keepOpen: true,
                  checkedNow: () => _projects.contains(project.path),
                  onSelected: () => toggle(_projects, project.path),
                ),
            ], projects: true),
          ),
        ),
        _FilterButton(
          label: timeLabel,
          active: _time != _Time.all,
          onTap: (anchor) => unawaited(
            _filterMenu(anchor, [
              for (final (time, label) in [
                (_Time.all, l10n.stashFilterAnyTime),
                (_Time.today, l10n.stashGroupToday),
                (_Time.week, l10n.stashGroupWeek),
                (_Time.month, l10n.stashGroupMonth),
              ])
                IdeMenuAction(
                  label,
                  checked: _time == time,
                  onSelected: () => _filter(() => _time = time),
                ),
            ]),
          ),
        ),
        _FilterButton(
          label: statusLabel,
          active: customStatus,
          onTap: (anchor) => unawaited(
            _filterMenu(anchor, [
              IdeMenuAction(
                l10n.stashFilterAnyStatus,
                checkedNow: () => _isAllPreset,
                onSelected: () => _filter(_statuses.clear),
              ),
              const IdeMenuSeparator(),
              for (final status in StashStatus.values)
                IdeMenuAction(
                  stashStatusLabel(l10n, status),
                  keepOpen: true,
                  checkedNow: () =>
                      _statuses.isEmpty || _statuses.contains(status),
                  onSelected: () => _filter(() {
                    if (_statuses.isEmpty) {
                      _statuses.addAll(StashStatus.values);
                    }
                    if (!_statuses.remove(status)) _statuses.add(status);
                  }),
                ),
            ]),
          ),
        ),
        if (_controller.forge != null)
          _FilterButton(
            label: _issueFilterLabel(l10n, _issueFilter),
            active: _issueFilter != _IssueFilter.all,
            onTap: (anchor) => unawaited(
              _filterMenu(anchor, [
                for (final filter in _IssueFilter.values)
                  IdeMenuAction(
                    _issueFilterLabel(l10n, filter),
                    checked: _issueFilter == filter,
                    onSelected: () => switch (filter) {
                      _IssueFilter.news => _showNews(),
                      _ => _filter(() => _issueFilter = filter),
                    },
                  ),
                if (_news.isNotEmpty) ...[
                  const IdeMenuSeparator(),
                  IdeMenuAction(
                    l10n.stashMarkAllSeen,
                    onSelected: () => unawaited(_seenAll()),
                  ),
                ],
              ]),
            ),
          ),
        if (_news case final news when news.isNotEmpty)
          _NewsPill(
            count: news.length,
            on: _issueFilter == _IssueFilter.news,
            onTap: () => _issueFilter == _IssueFilter.news
                ? _filter(() => _issueFilter = _IssueFilter.all)
                : _showNews(),
          ),
        if (_hasSecondaryFilter)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: _LinkText(l10n.stashResetFilters, onTap: _resetFilters),
          ),
      ],
    );
  }

  static String _issueFilterLabel(AppLocalizations l10n, _IssueFilter filter) =>
      switch (filter) {
        _IssueFilter.all => l10n.stashFilterAnyIssue,
        _IssueFilter.issue => l10n.stashFilterIssue,
        _IssueFilter.local => l10n.stashFilterNotIssue,
        _IssueFilter.news => l10n.stashFilterNews,
      };

  List<Widget> _buildSection(
    String? heading,
    List<StashNote> notes, {
    required double side,
  }) => [
    if (heading != null)
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side + 6, 20, side, 8),
        sliver: SliverToBoxAdapter(
          child: PluginSectionHeading(title: heading, count: notes.length),
        ),
      )
    else
      const SliverToBoxAdapter(child: SizedBox(height: 10)),
    SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: side),
      sliver: SliverToBoxAdapter(
        child: SettingsCard(
          children: [
            for (final (i, note) in notes.indexed)
              _StashRow(
                key: _cardKeys.putIfAbsent(note.id, GlobalKey.new),
                note: note,
                store: _controller,
                selected: _picked.contains(note.id),
                isFirst: i == 0,
                isLast: i == notes.length - 1,
                projectName: _projectName(note.project),
                onTap: () => _tap(note),
                onMenu: (position) => unawaited(_cardMenu(note, position)),
                onImplement: (anchor) =>
                    unawaited(_implementFromRow(note, anchor)),
                onToggleDone: () =>
                    unawaited(_setStatus([note.id], _toggledStatus(note))),
              ),
          ],
        ),
      ),
    ),
  ];

  Widget _buildBatchBar(AppLocalizations l10n) {
    final ids = [..._picked];
    final radius = BorderRadius.circular(999);
    return OpticalDialogSurface.wrap(
      padding: const EdgeInsets.fromLTRB(14, 5, 6, 5),
      borderRadius: radius,
      showTopHighlight: false,
      showTopAura: false,
      withMaterial: true,
      shadows: ThemeSurfaceStyle.current?.elev2Shadows,
      fallbackDecoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: radius,
        border: Border.all(color: SettingsColors.stroke),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: themeColors.dark ? 0.5 : 0.16,
            ),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.stashPicked(ids.length),
              style: SettingsText.label.copyWith(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            Container(
              width: 1,
              height: 16,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              color: SettingsColors.divider,
            ),
            if (ids.length >= 2)
              _BatchAction(
                label: l10n.stashMerge,
                onTap: () => unawaited(_merge(ids)),
              ),
            Builder(
              builder: (context) => _BatchAction(
                label: l10n.stashLinkProject,
                onTap: () {
                  final anchor = anchorOf(context);
                  if (anchor == null) return;
                  unawaited(
                    _filterMenu(
                      anchor,
                      _projectEntries((project) {
                        setState(_picked.clear);
                        unawaited(_setProject(ids, project));
                      }),
                      projects: true,
                    ),
                  );
                },
              ),
            ),
            _BatchAction(
              label: l10n.stashMarkDone,
              onTap: () {
                setState(_picked.clear);
                unawaited(_setStatus(ids, StashStatus.done));
              },
            ),
            _BatchAction(
              label: l10n.stashDelete,
              destructive: true,
              onTap: () => unawaited(_delete(ids)),
            ),
            const SizedBox(width: 2),
            SidebarIconButton(
              icon: Codicons.close,
              tooltip: l10n.stashClearPicked,
              size: 26,
              borderRadius: ThemeSurfaceStyle.current != null
                  ? BorderRadius.circular(13)
                  : null,
              onTap: () => setState(_picked.clear),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toolbarMenu(
    BuildContext buttonContext,
    AppLocalizations l10n,
  ) async {
    final anchor = anchorOf(buttonContext);
    if (anchor == null) return;
    final store = _controller.store;
    final hotkey = _hotkeyLabel();
    await showIdeMenu(
      context,
      anchor: anchor,
      alignRight: true,
      iconsInCheckColumn: true,
      entries: ideMenuGroups([
        if (_controller.forge case final forge?)
          [
            IdeMenuAction(
              _syncTooltip(l10n, forge),
              icon: forge.syncing
                  ? const IdeSpinning(Icon(Codicons.sync))
                  : const Icon(Codicons.sync),
              onSelected: () => unawaited(forge.sync(full: true)),
            ),
            IdeMenuAction(
              l10n.stashImport,
              icon: const Icon(Codicons.issues),
              onSelected: () => unawaited(_import()),
            ),
          ],
        [
          IdeMenuAction(
            l10n.revealInFileManager,
            icon: const Icon(Codicons.folderOpened),
            onSelected: () => unawaited(openExternal(store.root)),
          ),
          if (widget.onHotkeySettings case final onTap?)
            IdeMenuAction(
              l10n.stashHotkeyGlobal,
              icon: const Icon(Codicons.keyboard),
              keybinding: hotkey.isEmpty ? null : hotkey,
              onSelected: onTap,
            ),
        ],
      ]),
    );
  }

  String _syncTooltip(AppLocalizations l10n, StashForge forge) {
    if (forge.syncProgress case (:final done, :final total, :final repo?)) {
      return l10n.stashSyncingRepo(repo.path, done + 1, total);
    }
    if (forge.syncing) return l10n.stashSyncing;
    return switch (forge.lastSynced) {
      final at? => l10n.stashSyncTooltipLast(stashDateText(at)),
      null => l10n.stashSyncTooltip,
    };
  }

  List<Widget> _syncStatus(AppLocalizations l10n) {
    final forge = _controller.forge;
    if (forge == null) return const [];
    final openSettings = accountsOpener(context);
    final unsigned = forge.unsignedRepos;
    final unsignedHosts = unsigned.map((r) => r.host).toSet().toList()..sort();
    final unsignedKey = 'unsigned ${unsignedHosts.join(',')}';
    return [
      for (final MapEntry(key: repo, value: error)
          in forge.syncFailures.entries)
        if (!_controller.isSyncDismissed('${repo.path} ${error.message}'))
          StashBanner(
            icon: Codicons.warning,
            iconColor: themeColors['charts.yellow'],
            text: l10n.stashSyncFailed(repo.path, error.message),
            actions: [
              (
                l10n.stashDismiss,
                () => _controller.dismissSync('${repo.path} ${error.message}'),
              ),
              (l10n.stashRetry, () => unawaited(forge.sync())),
            ],
          ),
      if (unsigned.isNotEmpty && !_controller.isSyncDismissed(unsignedKey))
        StashBanner(
          icon: Codicons.account,
          text: l10n.stashSyncSignIn(
            unsigned.first.kind.label,
            unsigned.first.path,
            unsigned.length,
          ),
          actions: [
            (l10n.stashDismiss, () => _controller.dismissSync(unsignedKey)),
            if (openSettings != null) (l10n.stashIssueSignIn, openSettings),
          ],
        ),
    ];
  }
}

// =============================================================================
// Shared actions mixin
// =============================================================================

mixin _StashActions<T extends StatefulWidget> on State<T> {
  StashController get _controller;

  Future<void> _setStatus(Iterable<int> ids, StashStatus status) async {
    for (final id in [...ids]) {
      await _controller.store.update(id, (note) {
        note.status = status;
        if (status == StashStatus.done) note.pinned = false;
      });
    }
  }

  Future<void> _togglePin(StashNote note) => _controller.store.update(
    note.id,
    (note) => note.pinned = !note.pinned,
    touch: false,
  );

  Future<void> _setProject(Iterable<int> ids, String? project) async {
    for (final id in [...ids]) {
      await _controller.store.update(id, (note) {
        note.project = project;
        note.suggestedProject = '';
      }, touch: false);
      await _controller.forge?.projectChanged(id);
    }
  }

  Future<void> _delete(List<int> ids) async {
    final l10n = context.l10n;
    final forge = _controller.forge;
    final open = <(StashNote, StashIssueLink)>[
      if (forge != null)
        for (final id in ids)
          if (_controller.store.byId(id) case final note?)
            if (note.ownIssue case final own?)
              if (note.issueOf(own) case final link?
                  when forge.canAsk(link.url) &&
                      (forge.stateOf(link)?.isOpen ?? false))
                (note, link),
    ];
    final tags = [
      for (final (_, link) in open) forge?.refOf(link.url)?.fullTag ?? link.url,
    ];
    final choice = await showIdeDialog(
      context,
      message: ids.length == 1
          ? l10n.stashDeleteOne('#${ids.single}')
          : l10n.stashDeleteMany(ids.length),
      detail: [
        l10n.stashDeleteDetail,
        if (tags.length == 1)
          l10n.stashDeleteOpenIssue(tags.single)
        else if (tags.isNotEmpty)
          l10n.stashDeleteOpenIssues(tags.length, tags.join(', ')),
      ].join('\n\n'),
      buttons: [
        l10n.stashDelete,
        if (tags.length == 1)
          l10n.stashDeleteAndClose(tags.single)
        else if (tags.isNotEmpty)
          l10n.stashDeleteAndCloseMany(tags.length),
      ],
    );
    if (choice == 1 && open.isNotEmpty && forge != null && mounted) {
      final (note, link) = open.first;
      final closed = await showStashWriteDialog(
        context,
        forge: forge,
        note: note,
        link: link,
        others: open.sublist(1),
        close: true,
      );
      if (!closed) return;
    } else if (choice != 0) {
      return;
    }
    for (final id in ids) {
      await _controller.store.delete(id);
    }
    if (mounted) _deleted(ids);
  }

  void _deleted(List<int> ids) {}
  Future<void> _merge(List<int> ids) async {}
  List<int> _idsFor(StashNote note) => [note.id];

  List<IdeMenuEntry> _projectEntries(
    void Function(String? project) pick, {
    String? current,
  }) {
    final l10n = context.l10n;
    return [
      IdeMenuAction(
        l10n.stashNoProject,
        checked: current == null,
        onSelected: () => pick(null),
      ),
      const IdeMenuSeparator(),
      for (final project in _controller.workspace.projects)
        IdeMenuAction(
          stashProjectLabel(_controller.workspace, project),
          icon: stashProjectIcon(_controller.workspace, project),
          checked: project.path == current,
          onSelected: () => pick(project.path),
        ),
    ];
  }

  List<IdeMenuEntry> _statusEntries(Iterable<int> ids, {StashStatus? current}) {
    final l10n = context.l10n;
    return [
      for (final status in StashStatus.values)
        IdeMenuAction(
          stashStatusLabel(l10n, status),
          checked: status == current,
          onSelected: () => unawaited(_setStatus(ids, status)),
        ),
    ];
  }

  Future<void> _cardMenu(StashNote note, Offset position) async {
    final l10n = context.l10n;
    final ids = _idsFor(note);
    final several = ids.length > 1;
    final done = note.status == StashStatus.done;
    await showIdeMenu(
      context,
      position: position,
      entries: [
        if (!several) ...[
          IdeMenuAction(
            done ? l10n.stashReopen : l10n.stashMarkDone,
            onSelected: () =>
                unawaited(_setStatus([note.id], _toggledStatus(note))),
          ),
          if (!done)
            IdeMenuAction(
              note.pinned ? l10n.stashUnpin : l10n.stashPin,
              onSelected: () => unawaited(_togglePin(note)),
            ),
          IdeMenuAction(
            l10n.stashOpenInPanel,
            onSelected: () => unawaited(_controller.open(note.id)),
          ),
        ],
        if (_controller.forge case final forge?)
          if (ids.any((id) => _controller.store.byId(id)?.news != null))
            IdeMenuAction(
              l10n.stashMarkSeen,
              onSelected: () => unawaited(
                Future.wait([for (final id in ids) forge.seen(id)]),
              ),
            )
          else
            IdeMenuAction(
              l10n.stashMarkUnseen,
              onSelected: () => unawaited(
                Future.wait([for (final id in ids) forge.markUnseen(id)]),
              ),
            ),
        IdeMenuAction(
          l10n.stashStatus,
          submenu: _statusEntries(ids, current: several ? null : note.status),
        ),
        IdeMenuAction(
          l10n.stashLinkProject,
          submenu: _projectEntries(
            (project) => unawaited(_setProject(ids, project)),
            current: several ? null : note.project,
          ),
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
          l10n.stashDelete,
          onSelected: () => unawaited(_delete(ids)),
        ),
      ],
    );
  }

  Future<void> _filterMenu(
    Rect anchor,
    List<IdeMenuEntry> entries, {
    bool projects = false,
  }) => showIdeMenu(
    context,
    anchor: anchor,
    speedSearch: projects,
    iconsInCheckColumn: projects,
    entries: entries,
  );

  String? _projectName(String? path) {
    if (path == null || path.isEmpty) return null;
    for (final project in _controller.workspace.projects) {
      if (project.path == path) {
        return stashProjectLabel(_controller.workspace, project);
      }
    }
    return p.basename(path);
  }

  void _withModel(BuildContext context, Future<void> Function() action) {
    final anchor = anchorOf(context);
    if (anchor == null) return;
    unawaited(withActionsModel(context, anchor, action));
  }

  String _modelTooltip(AppLocalizations l10n) => l10n.aiModelTooltip(
    actionsModelName(l10n, ModelProviders.current) ?? l10n.aiModelNone,
  );

  String _sourceText(StashNote note) {
    final source = note.source;
    final when = stashDateText(note.created);
    return switch (source.branch) {
      final branch? => '$when · ⎇ $branch',
      null => when,
    };
  }
}

/// A stash's file (`<root>/12.md`) where it opens, in the side panel or
/// the IDE: as the Stash page shows it ([StashDetail]), not its text.
FileView stashFileView(
  StashController controller, {
  ValueChanged<AgentThread>? onOpenAgent,
}) => FileView(
  id: 'stash',
  matches: (path) => controller.store.idOfFile(path) != null,
  build: (context, path) => switch (controller.store.idOfFile(path)) {
    final id? => KeptScrolling(
      identifier: ('stash', id),
      builder: (context, scroll) => StashDetail(
        controller: controller,
        id: id,
        onOpenAgent: onOpenAgent,
        scrollController: scroll,
      ),
    ),
    null => const SizedBox.shrink(),
  },
);

// =============================================================================
// Detail View — Centered editorial canvas
// =============================================================================

/// A stash whole, to read, edit, say clearly and carry out: on the Stash
/// page or inside a side-panel / IDE tab ([stashFileView]).
class StashDetail extends StatefulWidget {
  const StashDetail({
    super.key,
    required this.controller,
    required this.id,
    this.onOpenAgent,
    this.onOpenLink,
    this.onClose,
    this.autofocus = false,
    this.markSeen = true,
    this.scrollController,
  });

  final StashController controller;
  final int id;
  final bool markSeen;
  final ScrollController? scrollController;
  final bool autofocus;
  final ValueChanged<AgentThread>? onOpenAgent;
  final ValueChanged<String>? onOpenLink;
  final VoidCallback? onClose;

  @override
  State<StashDetail> createState() => _StashDetailState();
}

class _StashDetailState extends State<StashDetail> with _StashActions {
  final GlobalKey<StashNoteEditorState> _editor = GlobalKey();
  ScrollController? _ownScroll;
  bool _scrolled = false;
  bool _showMini = false;
  StashNews? _news;
  int? _seenOf;

  @override
  StashController get _controller => widget.controller;

  ScrollController get _scroll =>
      widget.scrollController ?? (_ownScroll ??= SmoothScrollController());

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _controller.addListener(_changed);
    _controller.store.addListener(_changed);
  }

  @override
  void didUpdateWidget(StashDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) _news = null;
    if (oldWidget.scrollController != widget.scrollController) {
      (oldWidget.scrollController ?? _ownScroll)?.removeListener(_onScroll);
      if (widget.scrollController != null) {
        _ownScroll?.dispose();
        _ownScroll = null;
      }
      _scroll.addListener(_onScroll);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      oldWidget.controller.store.removeListener(_changed);
      widget.controller.addListener(_changed);
      widget.controller.store.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _ownScroll?.dispose();
    _controller.removeListener(_changed);
    _controller.store.removeListener(_changed);
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final y = _scroll.offset;
    final scrolled = y > 6;
    final showMini = y > 68;
    if ((scrolled != _scrolled || showMini != _showMini) && mounted) {
      setState(() {
        _scrolled = scrolled;
        _showMini = showMini;
      });
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void _deleted(List<int> ids) {
    if (ids.contains(widget.id)) widget.onClose?.call();
  }

  void _openLink(String href) {
    if (widget.onOpenLink case final open?) return open(href);
    if (StashRefs.stashOf(href) case final id?) _controller.showPage?.call(id);
  }

  Future<void> _clarify(StashNote note) async {
    await _editor.currentState?.flush();
    await _controller.clarify(note.id);
  }

  Future<void> _implement(StashNote note, Rect anchor) async {
    await _editor.currentState?.flush();
    if (!mounted) return;
    final thread = await implementStash(
      context,
      _controller,
      note.id,
      anchor: anchor,
    );
    if (thread != null) widget.onOpenAgent?.call(thread);
  }

  Widget _buildBarTrailing(
    AppLocalizations l10n,
    StashNote note,
    bool clarifying, {
    required bool compact,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Builder(
        builder: (context) => PluginPillButton(
          label: clarifying ? l10n.stashCancelClarify : l10n.stashExpand,
          icon: clarifying ? Codicons.stop : Codicons.sparkle,
          compact: true,
          iconOnly: compact,
          tooltip: clarifying ? l10n.stashCancelClarify : l10n.stashExpandHint,
          onTap: clarifying
              ? () => _controller.cancelClarify(note.id)
              : () => _withModel(context, () => _clarify(note)),
        ),
      ),
      if (!compact && !clarifying)
        Builder(
          builder: (context) => SidebarIconButton(
            icon: Codicons.chevronDown,
            tooltip: _modelTooltip(l10n),
            size: 22,
            iconSize: 12,
            onTap: () {
              final anchor = anchorOf(context);
              if (anchor != null) {
                unawaited(pickActionsModel(context, anchor));
              }
            },
          ),
        ),
      const SizedBox(width: 6),
      Builder(
        builder: (context) => PluginPillButton(
          label: compact ? l10n.stashImplementShort : l10n.stashImplement,
          trailingIcon: Codicons.chevronDown,
          primary: true,
          compact: true,
          tooltip: l10n.stashImplement,
          onTap: () {
            final anchor = anchorOf(context);
            if (anchor == null) return;
            unawaited(_implement(note, anchor));
          },
        ),
      ),
      if (_controller.forge case final forge? when !compact) ...[
        const SizedBox(width: 6),
        StashIssueButton(forge: forge, note: note),
      ],
      const SizedBox(width: 6),
      SidebarIconButton(
        icon: note.pinned ? Codicons.pinned : Codicons.pin,
        color: note.pinned ? AppColors.accent : null,
        tooltip: note.pinned ? l10n.stashUnpin : l10n.stashPin,
        size: 28,
        onTap: () => unawaited(_togglePin(note)),
      ),
      Builder(
        builder: (context) => SidebarIconButton(
          icon: Codicons.ellipsis,
          tooltip: l10n.stashMore,
          size: 28,
          onTap: () {
            final box = context.findRenderObject() as RenderBox?;
            if (box == null) return;
            unawaited(
              _cardMenu(
                note,
                box.localToGlobal(box.size.bottomLeft(Offset.zero)),
              ),
            );
          },
        ),
      ),
    ],
  );

  Widget _buildBody(
    AppLocalizations l10n,
    StashNote note, {
    required double side,
  }) {
    final suggested = note.suggestedProject;
    final failure = _controller.clarifyFailure(note.id);
    final forge = _controller.forge;
    final hasThreads = note.threads.isNotEmpty || note.source.thread != null;
    final hasIssues = forge != null && note.issues.isNotEmpty;
    final hasDiscussion = forge != null && note.ownIssue != null;
    final hasFooter = hasThreads || hasIssues || hasDiscussion;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(side, 12, side, 0),
          child: Text(
            '${note.tag} · ${_sourceText(note)}',
            style: SettingsText.description.copyWith(
              color: SettingsColors.textTertiary,
              fontSize: 12,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(side, 8, side, 0),
          child: _TitleField(
            key: ValueKey(('title', note.id)),
            title: note.title,
            placeholder: note.displayTitle,
            onChanged: (title) => unawaited(
              _controller.store.update(
                note.id,
                (note) => note.title = title,
                touch: false,
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(side, 10, side, 0),
          child: Transform.translate(
            offset: const Offset(-8, 0),
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                StashChip(
                  icon: _statusIcon(note.status),
                  leading: StashStatusIcon(note.status, size: 13.5),
                  label: stashStatusLabel(l10n, note.status),
                  active: true,
                  onTap: (anchor) => unawaited(
                    _filterMenu(
                      anchor,
                      _statusEntries([note.id], current: note.status),
                    ),
                  ),
                ),
                StashChip(
                  icon: Codicons.folder,
                  label: _projectName(note.project) ?? l10n.stashNoProject,
                  active: note.project != null,
                  onTap: (anchor) => unawaited(
                    _filterMenu(
                      anchor,
                      _projectEntries(
                        (project) => unawaited(_setProject([note.id], project)),
                        current: note.project,
                      ),
                      projects: true,
                    ),
                  ),
                ),
                if (forge != null)
                  StashIssueChip(
                    key: ValueKey(('issue', note.id)),
                    forge: forge,
                    note: note,
                  ),
                if (_news case final news? when note.ownIssue != null)
                  StashBadge(
                    icon: Codicons.bell,
                    label: stashNewsLabel(l10n, news),
                    color: AppColors.accent,
                  ),
              ],
            ),
          ),
        ),
        Container(
          height: 1,
          margin: EdgeInsets.fromLTRB(side, 14, side, 0),
          color: SettingsColors.divider,
        ),
        if (forge != null && note.ownIssue != null)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 4, side, 0),
            child: StashIssueSyncBanner(forge: forge, note: note),
          ),
        if (note.project == null && suggested != null && suggested.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 4, side, 0),
            child: StashBanner(
              icon: Codicons.sparkle,
              iconColor: AppColors.accent,
              text: l10n.stashProjectSuggestion(
                _projectName(suggested) ?? suggested,
              ),
              actions: [
                (
                  l10n.stashDismiss,
                  () => unawaited(
                    _controller.answerProject(note.id, accept: false),
                  ),
                ),
                (
                  l10n.stashLinkIt,
                  () => unawaited(
                    _controller.answerProject(note.id, accept: true),
                  ),
                ),
              ],
            ),
          ),
        if (failure != null)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 4, side, 0),
            child: StashBanner(
              icon: Codicons.error,
              iconColor: themeColors['errorForeground'],
              text: failure.changed
                  ? l10n.stashClarifyChanged
                  : l10n.stashExpandFailed(
                      failure.message ?? l10n.stashAiNoAnswer,
                    ),
              actions: [
                (
                  l10n.stashDismiss,
                  () => _controller.dismissClarifyFailure(note.id),
                ),
                (l10n.stashRetry, () => unawaited(_clarify(note))),
              ],
            ),
          ),
        Expanded(
          child: StashNoteEditor(
            key: _editor,
            store: _controller.store,
            id: note.id,
            create: (body) async => note.id,
            autofocus: widget.autofocus,
            refs: _controller.refs(_openLink),
            placeholder: l10n.stashPlaceholder,
            padding: EdgeInsets.fromLTRB(side, 18, side, 28),
            scrollController: _scroll,
          ),
        ),
        if (hasFooter) ...[
          Container(
            height: 1,
            margin: EdgeInsets.symmetric(horizontal: side),
            color: SettingsColors.divider,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(side, 12, side, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasThreads)
                    StashThreadList(
                      controller: _controller,
                      note: note,
                      onOpen: widget.onOpenAgent,
                    ),
                  if (hasIssues)
                    StashIssueSection(
                      key: ValueKey(('issues', note.id)),
                      forge: forge,
                      note: note,
                      onOpenAgent: widget.onOpenAgent,
                    ),
                  if (hasDiscussion)
                    StashIssueDiscussion(
                      key: ValueKey(('discussion', note.id)),
                      forge: forge,
                      note: note,
                      open: _news == StashNews.commented,
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final note = _controller.store.byId(widget.id);
    if (note == null) return const SizedBox.shrink();
    if (widget.markSeen &&
        note.news != null &&
        _controller.forge != null &&
        !(note.news == StashNews.marked && _seenOf == note.id)) {
      final news = note.news!;
      if (news != StashNews.marked) _news = news;
      final id = note.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_controller.forge?.seen(id));
      });
    }
    if (widget.markSeen) _seenOf = note.id;
    final clarifying = _controller.clarifying(note.id);

    if (widget.onClose case final close?) {
      return WorkspaceWidthBuilder(
        builder: (context, side, width) {
          final compact = width - side * 2 < 524;
          return PluginDetailFrame(
            title: '${note.tag} ${note.displayTitle}',
            backLabel: l10n.stashTitle,
            showMiniIcon: false,
            scrolled: _scrolled,
            showMini: _showMini,
            onBack: close,
            trailing: _buildBarTrailing(
              l10n,
              note,
              clarifying,
              compact: compact,
            ),
            body: (context, side) => _buildBody(l10n, note, side: side),
          );
        },
      );
    }

    return WorkspaceWidthBuilder(
      builder: (context, side, width) {
        final compact = width - side * 2 < 484;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              height: 48,
              padding: EdgeInsets.symmetric(horizontal: side),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: _scrolled
                        ? SettingsColors.divider
                        : Colors.transparent,
                  ),
                ),
              ),
              alignment: AlignmentDirectional.centerEnd,
              child: _buildBarTrailing(
                l10n,
                note,
                clarifying,
                compact: compact,
              ),
            ),
            Expanded(child: _buildBody(l10n, note, side: side)),
          ],
        );
      },
    );
  }
}

// =============================================================================
// Rows, Controls & Shared Public Widgets
// =============================================================================

StashStatus _toggledStatus(StashNote note) => note.status != StashStatus.done
    ? StashStatus.done
    : note.threads.isNotEmpty
    ? StashStatus.implementing
    : note.requirement != null
    ? StashStatus.requirement
    : StashStatus.collected;

/// A status's name, as the rows and menus show it.
String stashStatusLabel(AppLocalizations l10n, StashStatus status) =>
    switch (status) {
      StashStatus.collected => l10n.stashStatusCollected,
      StashStatus.requirement => l10n.stashStatusRequirement,
      StashStatus.implementing => l10n.stashStatusImplementing,
      StashStatus.done => l10n.stashStatusDone,
    };

/// What [news] says of a stash's issue, as the user reads it.
String stashNewsLabel(AppLocalizations l10n, StashNews news) => switch (news) {
  StashNews.opened => l10n.stashNewsOpened,
  StashNews.changed => l10n.stashNewsChanged,
  StashNews.commented => l10n.stashNewsCommented,
  StashNews.closed => l10n.stashNewsClosed,
  StashNews.reopened => l10n.stashNewsReopened,
  StashNews.merged => l10n.stashNewsMerged,
  StashNews.changesRequested => l10n.stashNewsChangesRequested,
  StashNews.checksFailed => l10n.stashNewsChecksFailed,
  StashNews.marked => l10n.stashNewsMarked,
};

IconData _statusIcon(StashStatus status) => switch (status) {
  StashStatus.collected => Codicons.inbox,
  StashStatus.requirement => Codicons.checklist,
  StashStatus.implementing => Codicons.play,
  StashStatus.done => Codicons.check,
};

class _StashRow extends StatelessWidget {
  const _StashRow({
    super.key,
    required this.note,
    required this.store,
    required this.selected,
    required this.isFirst,
    required this.isLast,
    required this.projectName,
    required this.onTap,
    required this.onMenu,
    required this.onImplement,
    required this.onToggleDone,
  });

  final StashNote note;
  final StashController store;
  final bool selected;
  final bool isFirst;
  final bool isLast;
  final String? projectName;
  final VoidCallback onTap;
  final ValueChanged<Offset> onMenu;
  final ValueChanged<Rect> onImplement;
  final VoidCallback onToggleDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final done = note.status == StashStatus.done;
    final forge = store.forge;
    final clarifying = store.clarifying(note.id);
    final failure = store.clarifyFailure(note.id);
    final radius = BorderRadius.vertical(
      top: isFirst ? const Radius.circular(12) : Radius.zero,
      bottom: isLast ? const Radius.circular(12) : Radius.zero,
    );

    final String? issueTag = switch ((forge, note.ownIssue)) {
      (final f?, final own?) => f.refOf(own)?.tag ?? '#${own.split('/').last}',
      _ => null,
    };
    final int commentCount = switch ((forge, note.ownIssue)) {
      (final _?, final own?) => note.issueOf(own)?.comments ?? 0,
      _ => 0,
    };
    final latestSaid = note.threads
        .map((t) => t.said?.trim() ?? '')
        .lastWhere((s) => s.isNotEmpty, orElse: () => '');

    final restingMeta = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (clarifying) ...[
          IdeSpinning(
            Icon(Codicons.sync, size: 12, color: SettingsColors.textTertiary),
          ),
          const SizedBox(width: 4),
          Text(
            l10n.stashClarifying,
            style: SettingsText.description.copyWith(
              color: SettingsColors.textTertiary,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(width: 12),
        ] else if (failure != null) ...[
          IdeHover(
            message: l10n.stashClarifyFailedShort,
            child: Icon(
              Codicons.error,
              size: 13,
              color: themeColors['errorForeground'],
            ),
          ),
          const SizedBox(width: 12),
        ],
        if (note.threads.isNotEmpty) ...[
          () {
            final badge = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Codicons.comment,
                  size: 12,
                  color: SettingsColors.textQuaternary,
                ),
                const SizedBox(width: 3),
                Text(
                  '${note.threads.length}',
                  style: SettingsText.description.copyWith(
                    color: SettingsColors.textQuaternary,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            );
            return latestSaid.isNotEmpty
                ? IdeHover(message: latestSaid, child: badge)
                : badge;
          }(),
          const SizedBox(width: 12),
        ],
        if (issueTag != null) ...[
          () {
            final hasNews = note.news != null;
            final label = Text(
              issueTag,
              style: AppFonts.uiCodeStyle(11.5).copyWith(
                color: hasNews
                    ? AppColors.accent
                    : SettingsColors.textQuaternary,
                fontWeight: hasNews ? FontWeight.w500 : FontWeight.normal,
              ),
            );
            final parts = [
              if (note.news case final news?) stashNewsLabel(l10n, news),
              if (commentCount > 0) l10n.stashIssueComments(commentCount),
            ];
            return parts.isNotEmpty
                ? IdeHover(message: parts.join(' · '), child: label)
                : label;
          }(),
          const SizedBox(width: 12),
        ],
        if (projectName case final name?) ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 112),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SettingsText.description.copyWith(
                color: SettingsColors.textTertiary,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
        SizedBox(
          width: 34,
          child: Text(
            note.tag,
            textAlign: TextAlign.end,
            style: AppFonts.uiCodeStyle(11.2)
                .copyWith(color: SettingsColors.textQuaternary),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 66,
          child: Text(
            stashDateText(note.updated),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SettingsText.description.copyWith(
              color: SettingsColors.textTertiary.withValues(
                alpha: SettingsColors.textTertiary.a * 0.85,
              ),
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );

    final row = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) {
        final bg = selected
            ? AppColors.accent.withValues(alpha: themeColors.dark ? 0.14 : 0.10)
            : hovered
            ? SettingsColors.hover
            : Colors.transparent;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          onSecondaryTapUp: (details) => onMenu(details.globalPosition),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 110),
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  color: bg,
                  child: Row(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onToggleDone,
                        child: IdeHover(
                          message: stashStatusLabel(l10n, note.status),
                          child: SizedBox.square(
                            dimension: 20,
                            child: Center(
                              child: StashStatusIcon(note.status, size: 15),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          note.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsText.label.copyWith(
                            fontSize: 13.5,
                            color: done
                                ? SettingsColors.textTertiary
                                : SettingsColors.textPrimary,
                            decoration: done
                                ? TextDecoration.lineThrough
                                : null,
                            decorationColor: SettingsColors.textQuaternary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (hovered)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {},
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!done)
                                Builder(
                                  builder: (context) => _RowAction(
                                    tooltip: l10n.stashImplement,
                                    onTap: () {
                                      final anchor = anchorOf(context);
                                      if (anchor != null) onImplement(anchor);
                                    },
                                    child: const BaoCodeLogo(size: 13.5),
                                  ),
                                ),
                              _RowAction(
                                tooltip: done
                                    ? l10n.stashReopen
                                    : l10n.stashMarkDone,
                                onTap: onToggleDone,
                                child: Icon(
                                  done ? Codicons.discard : Codicons.check,
                                  size: 15,
                                ),
                              ),
                              Builder(
                                builder: (context) => _RowAction(
                                  tooltip: l10n.stashMore,
                                  onTap: () {
                                    final box =
                                        context.findRenderObject()
                                            as RenderBox?;
                                    if (box == null) return;
                                    onMenu(
                                      box.localToGlobal(
                                        box.size.bottomLeft(Offset.zero),
                                      ),
                                    );
                                  },
                                  child: const Icon(
                                    Codicons.ellipsis,
                                    size: 15,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        restingMeta,
                    ],
                  ),
                ),
                if (selected)
                  Positioned(
                    left: 0,
                    top: 8,
                    bottom: 8,
                    width: 2.5,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );

    final reference = stashReferenceOf(store.store, note);
    return Draggable<StashDragData>(
      data: StashDragData([reference]),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _DragFeedback(label: '${note.tag} ${note.displayTitle}'),
      child: row,
    );
  }
}

class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hovered ? SettingsColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: IconTheme.merge(
            data: IconThemeData(
              color: hovered
                  ? SettingsColors.textPrimary
                  : SettingsColors.textSecondary,
            ),
            child: child,
          ),
        ),
      ),
    ),
  );
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final void Function(Rect anchor) onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final anchor = anchorOf(context);
        if (anchor != null) onTap(anchor);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.14)
              : hovered
              ? SettingsColors.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                  color: active
                      ? AppColors.accent
                      : hovered
                      ? SettingsColors.textPrimary
                      : SettingsColors.textTertiary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Codicons.chevronDown,
              size: 11,
              color: active ? AppColors.accent : SettingsColors.textQuaternary,
            ),
          ],
        ),
      ),
    ),
  );
}

class _AiSearchPill extends StatelessWidget {
  const _AiSearchPill({
    required this.label,
    required this.tooltip,
    required this.spinning,
    required this.onTap,
    required this.onPickModel,
  });

  final String label;
  final String tooltip;
  final bool spinning;
  final VoidCallback? onTap;
  final VoidCallback onPickModel;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: HoverBuilder(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onSecondaryTap: onPickModel,
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: AppColors.accent.withValues(alpha: hovered ? 0.24 : 0.15),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (spinning)
                IdeSpinning(
                  Icon(Codicons.loading, size: 11, color: AppColors.accent),
                )
              else
                Icon(Codicons.sparkle, size: 11, color: AppColors.accent),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _BatchAction extends StatelessWidget {
  const _BatchAction({
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final danger = themeColors['errorForeground'];
    final optical = ThemeSurfaceStyle.current != null;
    final radius = BorderRadius.circular(optical ? 999 : 7);
    return Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            scale: SpecularScale.compact,
            hovered: hovered,
            softPillHover: true,
            semanticTint: destructive ? danger : null,
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            borderRadius: radius,
            fallbackDecoration: BoxDecoration(
              color: hovered
                  ? (destructive
                        ? danger.withValues(alpha: 0.14)
                        : SettingsColors.hover)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: destructive
                    ? danger
                    : hovered
                    ? SettingsColors.textPrimary
                    : SettingsColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A stash's status as its row and detail mark it.
class StashStatusIcon extends StatelessWidget {
  const StashStatusIcon(this.status, {super.key, this.size = 15});

  final StashStatus status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (status) {
      StashStatus.collected => (
        Codicons.circleLargeOutline,
        SettingsColors.textTertiary,
      ),
      StashStatus.requirement => (
        Codicons.checklist,
        themeColors['charts.yellow'],
      ),
      StashStatus.implementing => (Codicons.play, AppColors.accent),
      StashStatus.done => (
        Codicons.passFilled,
        AppColors.added.withValues(alpha: 0.78),
      ),
    };
    return Icon(icon, size: size, color: color);
  }
}

class _DragFeedback extends StatelessWidget {
  const _DragFeedback({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(6);
    return OpticalDialogSurface.wrap(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      borderRadius: radius,
      showTopHighlight: false,
      showTopAura: false,
      enableHoverRim: false,
      withMaterial: true,
      shadows: ThemeSurfaceStyle.current?.elev2Shadows,
      fallbackDecoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: radius,
        border: Border.all(color: SettingsColors.stroke),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Codicons.note, size: 13, color: SettingsColors.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SettingsText.label.copyWith(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

/// A card's small mark: an icon and a word (reused by forge sub-views).
class StashBadge extends StatelessWidget {
  const StashBadge({
    super.key,
    required this.icon,
    required this.label,
    this.spinning = false,
    this.color,
  });

  final IconData icon;
  final String label;
  final bool spinning;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: (color ?? SettingsColors.textTertiary).withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (spinning)
          IdeSpinning(
            Icon(
              icon,
              size: 10.5,
              color: color ?? SettingsColors.textSecondary,
            ),
          )
        else
          Icon(icon, size: 10.5, color: color ?? SettingsColors.textSecondary),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color ?? SettingsColors.textSecondary,
              fontSize: 11,
            ),
          ),
        ),
      ],
    ),
  );
}

class _NewsPill extends StatelessWidget {
  const _NewsPill({required this.count, required this.on, required this.onTap});

  final int count;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IdeHover(
      message: on ? l10n.stashNewsCountTooltipOn : l10n.stashNewsCountTooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on
                  ? AppColors.accent.withValues(alpha: 0.18)
                  : hovered
                  ? SettingsColors.hover
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              l10n.stashNewsCount(count),
              style: TextStyle(
                color: on
                    ? AppColors.accent
                    : hovered
                    ? SettingsColors.textPrimary
                    : SettingsColors.textTertiary,
                fontSize: 12,
                fontWeight: on ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A subtle borderless inline chip that opens a menu (reused by
/// `StashIssueChip`).
class StashChip extends StatelessWidget {
  const StashChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.leading,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final void Function(Rect anchor) onTap;
  final bool active;
  final Widget? leading;
  final String? tooltip;

  @override
  Widget build(BuildContext context) => switch (tooltip) {
    final message? => IdeHover(message: message, child: _build(context)),
    null => _build(context),
  };

  Widget _build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final anchor = anchorOf(context);
        if (anchor != null) onTap(anchor);
      },
      child: OpticalControlSurface(
        tier: OpticalControlTier.ghost,
        hovered: hovered,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        borderRadius: BorderRadius.circular(7),
        fallbackDecoration: BoxDecoration(
          color: hovered ? SettingsColors.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading ??
                Icon(
                  icon,
                  size: 13,
                  color:
                      active || (ThemeSurfaceStyle.current != null && hovered)
                      ? SettingsColors.textSecondary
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
                  color: active || hovered
                      ? SettingsColors.textPrimary
                      : SettingsColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Codicons.chevronDown,
              size: 11,
              color: SettingsColors.textQuaternary,
            ),
          ],
        ),
      ),
    ),
  );
}

/// Borderless tonal banner over the list or inside a stash detail (reused by
/// issue/forge sub-views).
class StashBanner extends StatelessWidget {
  const StashBanner({
    super.key,
    required this.icon,
    required this.text,
    required this.actions,
    this.iconColor,
  });

  final IconData icon;
  final Color? iconColor;
  final String text;
  final List<(String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) => OpticalHoverRim.card(
    borderRadius: BorderRadius.circular(10),
    frosted: true,
    showInnerTopHighlight: true,
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
    fallbackDecoration: BoxDecoration(
      color: SettingsColors.card,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      children: [
        Icon(icon, size: 14, color: iconColor ?? SettingsColors.textSecondary),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: SettingsText.description.copyWith(
              color: SettingsColors.textSecondary,
              fontSize: 12.5,
            ),
          ),
        ),
        for (final (i, (label, onTap)) in actions.indexed) ...[
          const SizedBox(width: 6),
          if (i == actions.length - 1 && actions.length > 1)
            PluginPillButton(label: label, compact: true, onTap: onTap)
          else
            _LinkText(label, onTap: onTap, muted: actions.length > 1),
        ],
      ],
    ),
  );
}

class _LinkText extends StatelessWidget {
  const _LinkText(this.label, {required this.onTap, this.muted = false});

  final String label;
  final VoidCallback onTap;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final linkColor = themeColors['textLink.foreground'];
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Text(
            label,
            style: TextStyle(
              color: muted
                  ? (hovered
                        ? SettingsColors.textPrimary
                        : SettingsColors.textSecondary)
                  : linkColor,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              decoration: !muted && hovered ? TextDecoration.underline : null,
              decorationColor: linkColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _TitleField extends StatefulWidget {
  const _TitleField({
    super.key,
    required this.title,
    required this.placeholder,
    required this.onChanged,
  });

  final String title;
  final String placeholder;
  final ValueChanged<String> onChanged;

  @override
  State<_TitleField> createState() => _TitleFieldState();
}

class _TitleFieldState extends State<_TitleField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.title,
  );
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(_TitleField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && widget.title != _text.text) {
      _text.text = widget.title;
    }
  }

  void _commit() {
    final title = _text.text.trim();
    if (title != widget.title) widget.onChanged(title);
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _text,
    focusNode: _focus,
    maxLines: null,
    textInputAction: TextInputAction.done,
    onSubmitted: (_) => _commit(),
    cursorColor: AppColors.text,
    style: SettingsText.title.copyWith(
      fontSize: 23,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.5,
      height: 1.3,
    ),
    decoration: InputDecoration.collapsed(
      hintText: widget.placeholder,
      hintStyle: SettingsText.title.copyWith(
        color: SettingsColors.textQuaternary,
        fontSize: 23,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.5,
        height: 1.3,
      ),
    ),
  );
}
