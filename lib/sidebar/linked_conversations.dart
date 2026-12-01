part of 'sidebar.dart';

class _LinkedConversations extends StatefulWidget {
  const _LinkedConversations({
    super.key,
    required this.link,
    required this.workspace,
    required this.hostSwitcher,
    this.onNewChat,
    this.onOpened,
  });

  final DesktopLink link;
  final Workspace workspace;
  final Widget hostSwitcher;
  final ValueChanged<ProjectInfo?>? onNewChat;
  final VoidCallback? onOpened;

  @override
  State<_LinkedConversations> createState() => _LinkedConversationsState();
}

class _LinkedConversationsState extends State<_LinkedConversations> {
  final _scroll = SmoothScrollController();
  bool _searching = false;
  String _query = '';

  Workspace get _workspace => widget.workspace;

  String _groupId(ProjectInfo project) =>
      'linkedDesktop:${widget.link.host!.id}:${project.id}';

  void _closeSearch() => setState(() {
    _searching = false;
    _query = '';
  });

  void _filter(String text) {
    final query = text.trim().toLowerCase();
    if (query == _query) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _query = query);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final snapshot = widget.link.state;
    final newChat = widget.link.canCreateSession ? widget.onNewChat : null;
    final sessionsByProject = <String, List<SessionSummary>>{};
    // The host sends sessions in descending order of activity.
    for (final session in snapshot?.sessions ?? const <SessionSummary>[]) {
      (sessionsByProject[session.project] ??= []).add(session);
    }
    final projects = <(ProjectInfo, List<SessionSummary>)>[];
    for (final project in snapshot?.projects ?? const <ProjectInfo>[]) {
      final sessions =
          sessionsByProject[project.id] ?? const <SessionSummary>[];
      if (project.name.toLowerCase().contains(_query)) {
        projects.add((project, sessions));
      } else {
        final matches = sessions
            .where((s) => s.title.toLowerCase().contains(_query))
            .toList();
        if (matches.isNotEmpty) projects.add((project, matches));
      }
    }
    final groups = [
      for (final (project, sessions) in projects)
        if (sessions.isNotEmpty) _groupId(project),
    ];
    final expand = groups.every(_workspace.isCollapsed);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, AppMetrics.contentInset, 8, 6),
          child: _NewAgentButton(
            onTap: newChat == null ? null : () => newChat(null),
          ),
        ),
        if (_searching)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
              },
              child: TextField(
                autofocus: true,
                style: const TextStyle(fontSize: 12.5),
                onChanged: _filter,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l10n.sidebarSearch,
                  prefixIcon: const Icon(Codicons.search, size: 14),
                  suffixIcon: SidebarIconButton(
                    icon: Codicons.close,
                    tooltip: l10n.sidePanelCloseSearch,
                    onTap: _closeSearch,
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          )
        else
          _NavRow(
            icon: Codicons.search,
            label: l10n.sidebarSearch,
            onTap: () => setState(() => _searching = true),
          ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 2),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: widget.hostSwitcher,
                ),
              ),
              if (_query.isEmpty && groups.length > 1)
                _CollapseGroupsButton(
                  expand: expand,
                  onTap: () => _workspace.setCollapsed(groups, !expand),
                ),
            ],
          ),
        ),
        if (snapshot != null && projects.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _query.isEmpty
                  ? l10n.sidebarNoProjectsOn(widget.link.host!.name)
                  : l10n.findNoResults,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textFaint, fontSize: 12),
            ),
          ),
        if (projects.isNotEmpty)
          Expanded(
            child: ScrollEdgeFade(
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  for (final (project, sessions) in projects)
                    ..._projectRows(project, sessions, newChat),
                  const SliverToBoxAdapter(child: SizedBox(height: 12)),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Iterable<Widget> _projectRows(
    ProjectInfo project,
    List<SessionSummary> sessions,
    ValueChanged<ProjectInfo?>? newChat,
  ) sync* {
    final id = _groupId(project);
    final filtering = _query.isNotEmpty;
    final collapsed =
        sessions.isNotEmpty && !filtering && _workspace.isCollapsed(id);
    final selected = widget.link.session?.id;
    final statuses = <ThreadStatus, int>{};
    if (collapsed) {
      for (final session in sessions) {
        final status = _status(session);
        if (status != ThreadStatus.idle) {
          statuses.update(status, (count) => count + 1, ifAbsent: () => 1);
        }
      }
    }
    final icon = ProjectIcon.fromJson(project.icon);
    yield SliverToBoxAdapter(
      key: ValueKey(id),
      child: _GroupHeader(
        label: project.name,
        projectPath: project.path,
        count: sessions.length,
        collapsed: collapsed,
        statuses: statuses,
        located: collapsed && sessions.any((session) => session.id == selected),
        pinned: project.pinned == true,
        light: sessions.isEmpty,
        onToggle: filtering || sessions.isEmpty
            ? null
            : () => _workspace.toggleCollapsed(id),
        onCreate: newChat == null ? null : () => newChat(project),
        icon: SizedBox.square(
          dimension: 24,
          child: Center(
            child: ProjectIconView(
              icon: icon is LibraryIcon ? null : icon,
              library: _workspace.icons,
              size: 22,
              color: AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
    if (collapsed || sessions.isEmpty) return;
    final expanded = _workspace.isExpanded(id);
    final recent = filtering || sessions.length <= _recentSessions
        ? sessions
        : [
            for (final (index, session) in sessions.indexed)
              if (index < _recentSessions ||
                  session.id == selected ||
                  session.pinned ||
                  session.status != LinkSessionStatus.idle)
                session,
          ];
    final shown = expanded ? sessions : recent;
    yield SliverFixedExtentList.builder(
      key: ValueKey('$id.sessions'),
      itemExtent: IdeListColors.rowHeight,
      itemCount: shown.length,
      itemBuilder: (context, index) {
        final session = shown[index];
        return _LinkedSessionRow(
          key: ValueKey(session.id),
          session: session,
          selected: session.id == selected,
          status: _status(session),
          onTap: () {
            widget.link.openSession(session.id);
            widget.onOpened?.call();
          },
        );
      },
    );
    final more = sessions.length - recent.length;
    if (more > 0 ||
        (!filtering && expanded && sessions.length > _recentSessions)) {
      yield SliverToBoxAdapter(
        key: ValueKey('$id.more'),
        child: _MoreRow(
          label: expanded
              ? context.l10n.sidebarShowLess
              : context.l10n.sidebarShowMore(more),
          onTap: () => _workspace.toggleExpanded(id),
        ),
      );
    }
  }

  static ThreadStatus _status(SessionSummary session) =>
      switch (session.status) {
        LinkSessionStatus.running => ThreadStatus.running,
        LinkSessionStatus.needsInput => ThreadStatus.needsInput,
        LinkSessionStatus.idle =>
          session.unread ? ThreadStatus.unread : ThreadStatus.idle,
      };
}

class _LinkedSessionRow extends StatelessWidget {
  const _LinkedSessionRow({
    super.key,
    required this.session,
    required this.selected,
    required this.status,
    required this.onTap,
  });

  final SessionSummary session;
  final bool selected;
  final ThreadStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final time = relativeTime(session.updatedAt, DateTime.now(), l10n);
    final statusLabel = switch (status) {
      ThreadStatus.needsInput => l10n.sidebarNeedsInput,
      ThreadStatus.running => l10n.sidebarRunning,
      ThreadStatus.unread => l10n.sidebarUnread,
      ThreadStatus.idle => null,
    };
    return Semantics(
      button: true,
      selected: selected,
      child: IdeListRow(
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
            padding: const EdgeInsets.only(left: 8, right: 6),
            child: GiveWayRow(
              children: [
                GiveWay(
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: SizedBox(
                      width: 14,
                      child: Center(
                        child: Semantics(
                          label: statusLabel,
                          child: StatusIndicator(status),
                        ),
                      ),
                    ),
                  ),
                ),
                GiveWay.fill(
                  minWidth: _ThreadRow._titleMinWidth,
                  _RowHover(
                    content: (context) =>
                        Text([session.title, ?statusLabel, time].join('\n')),
                    child: Text(
                      session.title,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontSize: 12.5,
                        fontWeight: session.unread
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
                if (SidebarTimes.shown.value &&
                    status != ThreadStatus.needsInput)
                  GiveWay(
                    priority: 1,
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        time,
                        maxLines: 1,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
