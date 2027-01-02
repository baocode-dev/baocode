import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/floating/floating_layer.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/hover_scroll_text.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../chat/widgets/undo_toast.dart';
import '../icons/project_icon_view.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart' show IdeMenuColors;
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/svg_icons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/thread_status_mark.dart' show ThreadStatusMark;
import '../workspace/workspace.dart';
import 'sidebar.dart' show SidebarIconButton, StatusIndicator, relativeTime;
import 'thread_tag_view.dart';

/// How long an idle thread completed in this run gets the live-completion boost.
const sidebarAttentionRecentWindow = Duration(hours: 2);

/// Window for idle unpinned threads to appear based on their last update time.
const sidebarAttentionColdStartWindow = Duration(hours: 24);

/// Maximum number of non-active (pinned-idle / recently completed) entries.
const sidebarAttentionMaxRecent = 30;

/// Width of the open attention popover.
const sidebarAttentionPopoverWidth = 440.0;

/// Recency half-life used by the attention ranking formula.
const _recencyHalfLifeMinutes = 30.0;

/// Maximum recency points added to a conversation's rank score.
const _maxRecencyScore = 120.0;

/// Base scores by conversation state.
///
/// The gaps guarantee that any conversation blocked on user input always ranks
/// above non-blocking states, while allowing pinned running/completed threads
/// to rise naturally above older unpinned threads.
const _baseNeedsInput = 1200.0;
const _baseUnread = 700.0;
const _basePending = 600.0;
const _baseRunning = 550.0;
const _baseRunCompleted = 260.0;
const _baseRecentIdle = 120.0;
const _basePinnedIdle = 40.0;

/// Additive focus boosts.
const _boostPinnedThread = 220.0;
const _boostPinnedProject = 40.0;
const _boostPendingDiff = 30.0;

/// Which category an entry falls into inside the attention popover.
enum AttentionBucket {
  /// Waiting on the user: approval, question, or a plan to start.
  needsInput,

  /// Finished unseen since the user last looked.
  unread,

  /// Explicitly marked by the user as unfinished.
  pending,

  /// Actively streaming or running background tasks.
  running,

  /// Pinned by the user and currently idle.
  pinned,

  /// Recently completed or active and currently idle.
  recentCompleted,
}

/// Specific reason shown on the row's subtitle badge.
enum AttentionReason {
  approval,
  question,
  plan,
  unread,
  pending,
  running,
  completed,
}

@immutable
class AttentionEntry {
  const AttentionEntry({
    required this.thread,
    required this.bucket,
    required this.reason,
    required this.at,
    required this.score,
    required this.pinned,
  });

  final AgentThread thread;
  final AttentionBucket bucket;
  final AttentionReason reason;
  final DateTime at;
  final double score;
  final bool pinned;

  bool get isActive =>
      bucket == AttentionBucket.needsInput ||
      bucket == AttentionBucket.unread ||
      bucket == AttentionBucket.pending ||
      bucket == AttentionBucket.running;
}

/// Project group chip metadata aggregated from attention candidates.
@immutable
class AttentionProjectGroup {
  const AttentionProjectGroup({
    required this.project,
    required this.activity,
    required this.badge,
  });

  final Project project;

  /// Active agents take priority over background commands in the same chip.
  final ThreadIndicator? activity;

  /// Highest-priority attention dot for this project (`needsInput` > `unread`).
  final ThreadStatus? badge;
}

/// The snapshot rendered by the bell button and its popover.
@immutable
class SidebarAttentionSnapshot {
  const SidebarAttentionSnapshot({
    required this.entries,
    this.projects = const [],
  });

  /// All selected conversations in descending rank order.
  final List<AttentionEntry> entries;

  /// Distinct project groups with candidate conversations, ordered by highest
  /// candidate rank and carrying each project's aggregated attention status.
  final List<AttentionProjectGroup> projects;

  bool get isEmpty => entries.isEmpty;

  /// Whether there is at least one candidate conversation before filtering.
  bool get hasAny => projects.isNotEmpty || entries.isNotEmpty;

  bool get hasUnread =>
      entries.any((entry) => entry.bucket == AttentionBucket.unread);

  bool get hasPending =>
      entries.any((entry) => entry.bucket == AttentionBucket.pending);

  bool get hasClearable => hasUnread || hasPending;

  /// The badge dot on the bell button: amber when any conversation waits on
  /// the user, accent when any is unread, null otherwise. Intentionally
  /// includes conversations currently visible on screen.
  ThreadStatus? get badge =>
      entries.any((entry) => entry.bucket == AttentionBucket.needsInput)
      ? ThreadStatus.needsInput
      : hasUnread
      ? ThreadStatus.unread
      : null;
}

double _recencyScore(DateTime at, DateTime clock) {
  final ageMinutes = math.max(0.0, clock.difference(at).inSeconds / 60.0);
  return _maxRecencyScore / (1.0 + ageMinutes / _recencyHalfLifeMinutes);
}

int _compareEntries(AttentionEntry a, AttentionEntry b) {
  final byScore = b.score.compareTo(a.score);
  if (byScore != 0) return byScore;
  return b.at.compareTo(a.at);
}

/// Collects and ranks conversations for the sidebar attention popover across
/// all hosts (local + SSH).
///
/// Ranking combines three signals:
/// - **State base weight**: `needsInput` (1200) > `unread` (700) >
///   `running` (550) > live-completed within 2h (260) > recent idle within
///   24h (120) > older pinned idle (40).
/// - **Focus boosts**: pinned thread (+220), pinned project (+40), pending
///   code diff (+30).
/// - **Smooth recency decay**: `120 / (1 + ageMinutes / 30)` (30-minute
///   half-life).
///
/// Active items (`needsInput`, `unread`, `running`) are always kept; idle
/// candidates (pinned or recent) are capped at [sidebarAttentionMaxRecent],
/// and the combined list is ordered by descending score.
SidebarAttentionSnapshot collectSidebarAttention(
  Workspace workspace, {
  DateTime? now,
  Set<String>? projects,
  String query = '',
  AppLocalizations? l10n,
}) {
  final clock = now ?? DateTime.now();
  final active = <AttentionEntry>[];
  final passive = <AttentionEntry>[];

  for (final thread in workspace.threads) {
    if (thread.archived ||
        workspace.isHidden(thread.project) ||
        !workspace.listsInSidebar(thread) ||
        thread.untouched ||
        !workspace.matchesSidebarTagFilter(thread)) {
      continue;
    }

    final pinned = thread.pinned;
    final boosts =
        (pinned ? _boostPinnedThread : 0.0) +
        (workspace.isPinnedProject(thread.project)
            ? _boostPinnedProject
            : 0.0) +
        (thread.diff != null ? _boostPendingDiff : 0.0);

    switch (thread.indicator) {
      case ThreadIndicator.needsInput:
        final at = thread.needsInputSince ?? thread.updatedAt;
        active.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.needsInput,
            reason: _needsInputReason(thread),
            at: at,
            score: _baseNeedsInput + boosts + _recencyScore(at, clock),
            pinned: pinned,
          ),
        );
      case ThreadIndicator.unread:
        final at = thread.lastCompletedAt ?? thread.updatedAt;
        active.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.unread,
            reason: AttentionReason.unread,
            at: at,
            score: _baseUnread + boosts + _recencyScore(at, clock),
            pinned: pinned,
          ),
        );
      case ThreadIndicator.pending:
        final at = thread.pendingSince ?? thread.updatedAt;
        active.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.pending,
            reason: AttentionReason.pending,
            at: at,
            score: _basePending + boosts + _recencyScore(at, clock),
            pinned: pinned,
          ),
        );
      case ThreadIndicator.running || ThreadIndicator.command:
        final at = thread.runningSince ?? thread.updatedAt;
        active.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.running,
            reason: AttentionReason.running,
            at: at,
            score: _baseRunning + boosts + _recencyScore(at, clock),
            pinned: pinned,
          ),
        );
      case ThreadIndicator.idle:
        final completedAt = thread.lastCompletedAt;
        final isLiveCompleted =
            completedAt != null &&
            clock.difference(completedAt) <= sidebarAttentionRecentWindow;
        final isRecent =
            clock.difference(thread.updatedAt) <=
            sidebarAttentionColdStartWindow;
        if (!isLiveCompleted && !isRecent && !pinned) continue;

        final at = isLiveCompleted ? completedAt : thread.updatedAt;
        final base = isLiveCompleted
            ? _baseRunCompleted
            : isRecent
            ? _baseRecentIdle
            : _basePinnedIdle;
        passive.add(
          AttentionEntry(
            thread: thread,
            bucket: pinned
                ? AttentionBucket.pinned
                : AttentionBucket.recentCompleted,
            reason: AttentionReason.completed,
            at: at,
            score: base + boosts + _recencyScore(at, clock),
            pinned: pinned,
          ),
        );
    }
  }

  passive.sort(_compareEntries);
  final baseEntries = [...active, ...passive.take(sidebarAttentionMaxRecent)]
    ..sort(_compareEntries);

  // Aggregate project groups strictly from the capped attention list so only
  // projects present in the total attention list appear as filter chips,
  // preserving rank order and each project's attention indicators.
  final projectOrder = <String, Project>{};
  final projectActivity = <String, ThreadIndicator>{};
  final projectBadge = <String, ThreadStatus>{};
  for (final entry in baseEntries) {
    final project = entry.thread.project;
    final path = project.path;
    projectOrder.putIfAbsent(path, () => project);
    switch (entry.bucket) {
      case AttentionBucket.needsInput:
        projectBadge[path] = ThreadStatus.needsInput;
      case AttentionBucket.unread:
        if (projectBadge[path] != ThreadStatus.needsInput) {
          projectBadge[path] = ThreadStatus.unread;
        }
      case AttentionBucket.pending:
        projectBadge.putIfAbsent(path, () => ThreadStatus.pending);
      case AttentionBucket.running:
        final indicator = entry.thread.indicator;
        if (indicator == ThreadIndicator.running) {
          projectActivity[path] = ThreadIndicator.running;
        } else {
          projectActivity.putIfAbsent(path, () => ThreadIndicator.command);
        }
      case AttentionBucket.pinned:
      case AttentionBucket.recentCompleted:
        break;
    }
  }
  final projectGroups = [
    for (final MapEntry(key: path, value: project) in projectOrder.entries)
      AttentionProjectGroup(
        project: project,
        activity: projectActivity[path],
        badge: projectBadge[path],
      ),
  ];

  final tokens = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList(growable: false);

  bool matches(AttentionEntry entry) {
    if (projects != null && !projects.contains(entry.thread.project.path)) {
      return false;
    }
    if (tokens.isEmpty) return true;
    final thread = entry.thread;
    final project = thread.project;
    final title = (l10n != null ? thread.localizedTitle(l10n) : thread.title)
        .toLowerCase();
    final preview = thread.lastUserMessage?.toLowerCase() ?? '';
    final projectName = project.name.toLowerCase();
    final host = project.host;
    final hostLabel = host == null
        ? ''
        : workspace.hostLabel(host).toLowerCase();
    return tokens.every(
      (token) =>
          title.contains(token) ||
          preview.contains(token) ||
          projectName.contains(token) ||
          hostLabel.contains(token),
    );
  }

  final combined = [
    for (final entry in baseEntries)
      if (matches(entry)) entry,
  ];

  return SidebarAttentionSnapshot(entries: combined, projects: projectGroups);
}

AttentionReason _needsInputReason(AgentThread thread) {
  final interaction = thread.pendingInteraction;
  if (interaction is ApprovalRequest) return AttentionReason.approval;
  if (interaction is QuestionRequest) return AttentionReason.question;
  if (thread.canStartPlan) return AttentionReason.plan;
  return AttentionReason.question;
}

/// Widget key for the bell trigger button, useful for testing.
const sidebarAttentionButtonKey = Key('sidebar-attention-button');

/// Bell button in the sidebar heading with a status dot badge and a popover
/// listing ranked conversations needing attention, running, pinned, or
/// recently completed.
class SidebarAttentionButton extends StatefulWidget {
  const SidebarAttentionButton({
    super.key,
    required this.workspace,
    required this.onSelect,
    this.surface,
    this.now,
    this.compact = false,
  });

  final Workspace workspace;
  final ValueChanged<AgentThread> onSelect;

  /// Background color behind the button, used to outline the badge dot.
  final Color? surface;

  /// Optional clock override for deterministic tests.
  final DateTime Function()? now;

  /// When true, renders only the bell icon (for narrow sidebars).
  final bool compact;

  @override
  State<SidebarAttentionButton> createState() => _SidebarAttentionButtonState();
}

class _SidebarAttentionButtonState extends State<SidebarAttentionButton> {
  final Object _tapRegion = Object();
  bool _open = false;

  @override
  void dispose() {
    if (_open) FloatingRegistry.closePopover(this);
    super.dispose();
  }

  void _toggle() {
    if (_open) {
      _close();
    } else {
      setState(() => _open = true);
      FloatingRegistry.openPopover(this, () {
        if (mounted) _close();
      });
    }
  }

  void _close() {
    if (!_open) return;
    setState(() => _open = false);
    FloatingRegistry.closePopover(this);
  }

  void _select(AgentThread thread) {
    _close();
    widget.onSelect(thread);
  }

  void _delete(AgentThread thread) {
    final l10n = context.l10n;
    showUndoToast(
      context,
      l10n.sidebarAgentDeleted(thread.localizedTitle(l10n)),
      onUndo: widget.workspace.deleteLater([thread]),
      shown: Workspace.deleteDelay,
      tapRegionGroupId: _tapRegion,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final clock = widget.now?.call() ?? DateTime.now();
    final snapshot = collectSidebarAttention(widget.workspace, now: clock);
    final badge = snapshot.badge;
    final dotBorder = widget.surface ?? AppColors.sidebarSurface;

    final trigger = Semantics(
      button: true,
      label: l10n.sidebarAttentionTitle,
      excludeSemantics: !widget.compact,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final fg = hovered || _open
              ? (ThemeSurfaceStyle.current != null
                    ? AppColors.textPrimary
                    : AppColors.text)
              : AppColors.textMuted;
          final bell = Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              AppIcon(SvgIcons.bell, size: 13, color: fg),
              if (badge != null)
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: badge == ThreadStatus.needsInput
                          ? StatusIndicator.needsInputColor
                          : AppColors.accent,
                      border: Border.all(color: dotBorder, width: 1),
                    ),
                  ),
                ),
            ],
          );
          return GestureDetector(
            key: sidebarAttentionButtonKey,
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: OpticalControlSurface(
              tier: OpticalControlTier.ghost,
              hovered: hovered,
              selected: _open,
              width: widget.compact ? 20 : null,
              height: 20,
              padding: widget.compact
                  ? null
                  : const EdgeInsets.symmetric(horizontal: 5),
              borderRadius: BorderRadius.circular(5),
              fallbackDecoration: BoxDecoration(
                color: hovered || _open
                    ? themeColors['toolbar.hoverBackground']
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: widget.compact
                  ? Center(child: bell)
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        bell,
                        const SizedBox(width: 4),
                        Text(
                          l10n.sidebarAttentionTitle,
                          maxLines: 1,
                          style: TextStyle(color: fg, fontSize: 11.5),
                        ),
                      ],
                    ),
            ),
          );
        },
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: FloatingLayer(
        visible: _open,
        placement: (side: FloatingSide.bottom, align: FloatingAlign.end),
        gap: 4,
        tapRegionGroupId: _tapRegion,
        onTapOutside: _close,
        builder: (context) => _AttentionPopover(
          workspace: widget.workspace,
          now: widget.now,
          onSelect: _select,
          onDelete: _delete,
          onClose: _close,
          tapRegionGroupId: _tapRegion,
        ),
        child: TapRegion(
          groupId: _tapRegion,
          child: widget.compact
              ? IdeHover(
                  message: l10n.sidebarAttentionTitle,
                  excludeFromSemantics: true,
                  child: trigger,
                )
              : trigger,
        ),
      ),
    );
  }
}

/// Widget key for the open attention popover, useful for testing.
const sidebarAttentionPopoverKey = Key('sidebar-attention-popover');

/// Widget key for the search input inside the attention popover.
const sidebarAttentionSearchFieldKey = Key('sidebar-attention-search');

/// Widget key for the "All" project filter button inside the attention popover.
const sidebarAttentionFilterAllKey = Key('sidebar-attention-filter-all');

class _AttentionPopover extends StatefulWidget {
  const _AttentionPopover({
    required this.workspace,
    required this.onSelect,
    required this.onDelete,
    required this.onClose,
    required this.tapRegionGroupId,
    this.now,
  });

  final Workspace workspace;
  final ValueChanged<AgentThread> onSelect;
  final ValueChanged<AgentThread> onDelete;
  final VoidCallback onClose;
  final Object tapRegionGroupId;
  final DateTime Function()? now;

  @override
  State<_AttentionPopover> createState() => _AttentionPopoverState();
}

class _AttentionPopoverState extends State<_AttentionPopover> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _listScroll = ScrollController();

  /// Null means "All" (no project filter); non-null shows only that project.
  String? _selectedProject;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onQueryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchFocus.canRequestFocus) {
        _searchFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _searchController.removeListener(_onQueryChanged);
    _searchController.dispose();
    _searchFocus.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    _resetScroll();
    setState(() {});
  }

  void _resetScroll() {
    if (_listScroll.hasClients && _listScroll.offset > 0) {
      _listScroll.jumpTo(0);
    }
  }

  void _selectAll() {
    if (_selectedProject == null) return;
    _resetScroll();
    setState(() => _selectedProject = null);
  }

  void _selectProject(String path) {
    _resetScroll();
    setState(() {
      _selectedProject = _selectedProject == path ? null : path;
    });
  }

  KeyEventResult _handleSearchKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchController.text.isNotEmpty) {
        _searchController.clear();
      } else {
        widget.onClose();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.workspace,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = themeColors;
        final clock = widget.now?.call() ?? DateTime.now();
        var activeProject = _selectedProject;
        var snapshot = collectSidebarAttention(
          widget.workspace,
          now: clock,
          projects: activeProject == null ? null : {activeProject},
          query: _searchController.text,
          l10n: l10n,
        );
        if (activeProject != null &&
            !snapshot.projects.any((g) => g.project.path == activeProject)) {
          activeProject = null;
          snapshot = collectSidebarAttention(
            widget.workspace,
            now: clock,
            query: _searchController.text,
            l10n: l10n,
          );
        }

        final Widget body;
        if (!snapshot.hasAny) {
          final tagFiltering = widget.workspace.hasSidebarTagFilter;
          body = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tagFiltering
                      ? l10n.sidebarTagFilterEmpty
                      : l10n.sidebarAttentionEmpty,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                ),
                if (tagFiltering) ...[
                  const SizedBox(height: 10),
                  Semantics(
                    button: true,
                    label: l10n.sidebarTagFilterClear,
                    child: HoverBuilder(
                      cursor: SystemMouseCursors.click,
                      builder: (context, hovered) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.workspace.clearSidebarTagFilter,
                        child: OpticalControlSurface(
                          tier: OpticalControlTier.glass,
                          hovered: hovered,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          fallbackDecoration: BoxDecoration(
                            color: hovered
                                ? AppColors.hover
                                : Colors.transparent,
                            border: Border.all(color: AppColors.border),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            l10n.sidebarTagFilterClear,
                            style: TextStyle(
                              color: hovered
                                  ? AppColors.text
                                  : AppColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        } else {
          body = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Fixed header: search bar + multi-select project filter chips,
              // intentionally with no bottom border so the scroll area below
              // fades smoothly beneath it via ScrollEdgeFade.
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _AttentionSearchField(
                            controller: _searchController,
                            focusNode: _searchFocus,
                            tapRegionGroupId: widget.tapRegionGroupId,
                            placeholder: l10n.sidebarAttentionSearchPlaceholder,
                            onKeyEvent: _handleSearchKey,
                          ),
                        ),
                        if (snapshot.hasClearable) ...[
                          const SizedBox(width: 6),
                          _MarkAllReadButton(
                            label: snapshot.hasPending && !snapshot.hasUnread
                                ? l10n.sidebarPendingClearAll
                                : l10n.sidebarAttentionMarkAllRead,
                            onTap: () => widget.workspace.markAllPendingHandled(
                              only: [
                                for (final entry in snapshot.entries)
                                  if (entry.bucket == AttentionBucket.unread ||
                                      entry.bucket == AttentionBucket.pending)
                                    entry.thread,
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (snapshot.projects.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: [
                          _AllProjectsChip(
                            key: sidebarAttentionFilterAllKey,
                            selected: activeProject == null,
                            label: l10n.sidebarAttentionFilterAll,
                            onTap: _selectAll,
                          ),
                          for (final group in snapshot.projects)
                            _ProjectFilterChip(
                              key: ValueKey(
                                'sidebar-attention-project-${group.project.path}',
                              ),
                              workspace: widget.workspace,
                              group: group,
                              selected: activeProject == group.project.path,
                              onTap: () => _selectProject(group.project.path),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (snapshot.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 24,
                  ),
                  child: Text(
                    l10n.sidebarAttentionNoMatch,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                  ),
                )
              else
                Flexible(
                  child: ScrollEdgeFade(
                    fadeLength: 24,
                    repaint: _listScroll,
                    child: SingleChildScrollView(
                      controller: _listScroll,
                      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final entry in snapshot.entries)
                            _AttentionRow(
                              key: ValueKey(entry.thread),
                              workspace: widget.workspace,
                              entry: entry,
                              now: clock,
                              onTap: () => widget.onSelect(entry.thread),
                              onDelete: () => widget.onDelete(entry.thread),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        }

        final popover = OpticalDialogSurface.wrap(
          width: sidebarAttentionPopoverWidth,
          constraints: const BoxConstraints(maxHeight: 540),
          borderRadius: BorderRadius.circular(10),
          showTopAura: false,
          shadows: ThemeSurfaceStyle.current?.menuShadows,
          fallbackDecoration: BoxDecoration(
            color: colors['menu.background'],
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors['menu.border']),
            boxShadow: [
              BoxShadow(
                color: colors['widget.shadow'],
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Material(type: MaterialType.transparency, child: body),
        );
        return KeyedSubtree(key: sidebarAttentionPopoverKey, child: popover);
      },
    );
  }
}

class _AttentionSearchField extends StatelessWidget {
  const _AttentionSearchField({
    required this.controller,
    required this.focusNode,
    required this.tapRegionGroupId,
    required this.placeholder,
    required this.onKeyEvent,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final Object tapRegionGroupId;
  final String placeholder;
  final FocusOnKeyEventCallback onKeyEvent;

  static const _radius = 7.0;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = AppColors.bubbleFill;
    final emphasizedFill = Color.alphaBlend(AppColors.bubbleHover, fill);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, focusNode]),
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        final hasText = controller.text.isNotEmpty;
        return Focus(
          onKeyEvent: onKeyEvent,
          child: HoverBuilder(
            cursor: SystemMouseCursors.text,
            builder: (context, hovered) {
              final lit = focused || hovered;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: focusNode.requestFocus,
                child: OpticalControlSurface(
                  tier: OpticalControlTier.glass,
                  hovered: lit,
                  selected: false,
                  height: 28,
                  borderRadius: BorderRadius.circular(_radius),
                  fallbackDecoration: ThicknessBorderDecoration.fromSurface(
                    color: lit ? emphasizedFill : fill,
                    borderRadius: _radius,
                    isDark: isDark,
                    emphasized: lit,
                  ),
                  child: Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 8, right: 6),
                        child: Icon(
                          Codicons.search,
                          size: 13,
                          color: focused
                              ? AppColors.textMuted
                              : AppColors.textFaint,
                        ),
                      ),
                      Expanded(
                        child: TextField(
                          key: sidebarAttentionSearchFieldKey,
                          controller: controller,
                          focusNode: focusNode,
                          autofocus: true,
                          groupId: tapRegionGroupId,
                          maxLines: 1,
                          style: TextStyle(
                            color: AppColors.text,
                            fontSize: 12,
                            height: 1.2,
                          ),
                          cursorColor: AppColors.text,
                          cursorHeight: 13,
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 6,
                            ),
                            hintText: placeholder,
                            hintStyle: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                      if (hasText)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: HoverBuilder(
                            cursor: SystemMouseCursors.click,
                            builder: (context, closeHovered) => GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                controller.clear();
                                focusNode.requestFocus();
                              },
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: Center(
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 13,
                                    color: closeHovered
                                        ? AppColors.text
                                        : AppColors.textFaint,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// Pill surface styled after BaoCode's reply-suggestion pills: raised glass
/// capsule with thickness border when selected, flat hairline capsule when off.
class _FilterPillSurface extends StatelessWidget {
  const _FilterPillSurface({
    required this.selected,
    required this.hovered,
    required this.padding,
    required this.child,
  });

  final bool selected;
  final bool hovered;
  final EdgeInsetsGeometry padding;
  final Widget child;

  static const _radius = 13.0;

  @override
  Widget build(BuildContext context) {
    if (selected) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final fill = AppColors.bubbleFill;
      final hoveredFill = Color.alphaBlend(AppColors.bubbleHover, fill);
      return OpticalControlSurface(
        tier: OpticalControlTier.glass,
        hovered: hovered,
        selected: false,
        height: 26,
        padding: padding,
        borderRadius: BorderRadius.circular(_radius),
        fallbackDecoration: ThicknessBorderDecoration.fromSurface(
          color: hovered ? hoveredFill : fill,
          borderRadius: _radius,
          isDark: isDark,
          emphasized: hovered,
        ),
        child: child,
      );
    }
    return Container(
      height: 26,
      padding: padding,
      decoration: BoxDecoration(
        color: hovered
            ? AppColors.text.withValues(alpha: 0.06)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(_radius),
      ),
      child: child,
    );
  }
}

class _AllProjectsChip extends StatelessWidget {
  const _AllProjectsChip({
    super.key,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: _FilterPillSurface(
            selected: selected,
            hovered: hovered,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Codicons.layers,
                  size: 14,
                  color: selected
                      ? (style != null && hovered
                            ? AppColors.textPrimary
                            : AppColors.text)
                      : hovered
                      ? AppColors.textMuted
                      : AppColors.textFaint,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: selected
                        ? (style != null && hovered
                              ? AppColors.textPrimary
                              : AppColors.text)
                        : hovered
                        ? AppColors.textMuted
                        : AppColors.textFaint,
                    fontSize: 12,
                    height: 1.0,
                    leadingDistribution: TextLeadingDistribution.even,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProjectFilterChip extends StatelessWidget {
  const _ProjectFilterChip({
    super.key,
    required this.workspace,
    required this.group,
    required this.selected,
    required this.onTap,
  });

  final Workspace workspace;
  final AttentionProjectGroup group;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final project = group.project;
    final host = project.host;
    final tooltip = host == null
        ? project.name
        : '${project.name} · ${workspace.hostLabel(host)}';
    final badge = group.badge;
    final style = ThemeSurfaceStyle.current;
    final chip = Semantics(
      button: true,
      selected: selected,
      label: project.name,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: _FilterPillSurface(
            selected: selected,
            hovered: hovered,
            padding: const EdgeInsets.only(left: 8, right: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Opacity(
                  opacity: selected || hovered ? 1.0 : 0.48,
                  child: ProjectIconView(
                    icon: workspace.iconOf(project),
                    library: workspace.icons,
                    size: 17,
                    color: selected ? AppColors.text : AppColors.textMuted,
                    fallback: workspace.workspaceOf(project) != null
                        ? Codicons.folderLibrary
                        : Icons.folder_outlined,
                  ),
                ),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 118),
                  child: Text(
                    project.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected
                          ? (style != null && hovered
                                ? AppColors.textPrimary
                                : AppColors.text)
                          : hovered
                          ? AppColors.textMuted
                          : AppColors.textFaint,
                      fontSize: 12,
                      height: 1.0,
                      leadingDistribution: TextLeadingDistribution.even,
                      fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ),
                if (group.activity case final activity?) ...[
                  const SizedBox(width: 5),
                  StatusIndicator.from(activity),
                ],
                if (badge != null) ...[
                  const SizedBox(width: 5),
                  StatusIndicator(badge),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return host == null
        ? chip
        : IdeHover(message: tooltip, excludeFromSemantics: true, child: chip);
  }
}

class _MarkAllReadButton extends StatelessWidget {
  const _MarkAllReadButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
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
            color: hovered
                ? themeColors['toolbar.hoverBackground']
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: hovered ? AppColors.text : AppColors.textMuted,
              fontSize: 11,
            ),
          ),
        ),
      ),
    );
  }
}

class _AttentionRow extends StatefulWidget {
  const _AttentionRow({
    super.key,
    required this.workspace,
    required this.entry,
    required this.now,
    required this.onTap,
    required this.onDelete,
  });

  final Workspace workspace;
  final AttentionEntry entry;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_AttentionRow> createState() => _AttentionRowState();
}

class _AttentionRowState extends State<_AttentionRow> {
  bool _hovered = false;

  String? _reasonLabel(AppLocalizations l10n) => switch (widget.entry.reason) {
    AttentionReason.approval => l10n.sidebarAttentionApproval,
    AttentionReason.question => l10n.sidebarAttentionQuestion,
    AttentionReason.plan => l10n.sidebarAttentionPlan,
    AttentionReason.unread => l10n.sidebarAttentionNewReply,
    AttentionReason.pending => l10n.sidebarPending,
    AttentionReason.running => widget.entry.thread.indicator.label(l10n),
    AttentionReason.completed => null,
  };

  Color _reasonColor() => switch (widget.entry.reason) {
    AttentionReason.approval ||
    AttentionReason.question ||
    AttentionReason.plan => StatusIndicator.needsInputColor,
    AttentionReason.unread => AppColors.accent,
    AttentionReason.pending => ThreadStatusMark.pendingRingColor,
    AttentionReason.running => AppColors.textMuted,
    AttentionReason.completed => AppColors.textFaint,
  };

  Widget? _leadingIndicator() => switch (widget.entry.bucket) {
    AttentionBucket.needsInput => const StatusIndicator(
      ThreadStatus.needsInput,
    ),
    AttentionBucket.unread => const StatusIndicator(ThreadStatus.unread),
    AttentionBucket.pending => const StatusIndicator(ThreadStatus.pending),
    AttentionBucket.running => StatusIndicator.from(
      widget.entry.thread.indicator,
    ),
    AttentionBucket.pinned => Icon(
      Icons.push_pin,
      size: 11,
      color: AppColors.textMuted,
    ),
    AttentionBucket.recentCompleted => null,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final entry = widget.entry;
    final thread = entry.thread;
    final project = thread.project;
    final titleColor = _hovered
        ? IdeMenuColors.selectionForeground
        : IdeMenuColors.foreground;
    final outline = _hovered && colors.highContrast
        ? IdeMenuColors.selectionBorder
        : null;
    final host = project.host;
    final hostLabel = host == null ? null : widget.workspace.hostLabel(host);
    final reason = _reasonLabel(l10n);
    final reasonColor = _reasonColor();
    final diff = thread.diff;
    final leading = _leadingIndicator();
    final tags = widget.workspace.tagsOf(thread);
    final emphasized = entry.isActive || entry.pinned;
    final showInlinePin = entry.pinned && entry.isActive;
    final canPin =
        !thread.archived && widget.workspace.parentOf(thread) == null;
    final lastUserMessage = thread.lastUserMessage;

    Widget row = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: _hovered,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          borderRadius: BorderRadius.circular(6),
          fallbackDecoration: BoxDecoration(
            color: _hovered
                ? IdeMenuColors.selectionBackground
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 20,
                child: Row(
                  children: [
                    if (leading != null) ...[leading, const SizedBox(width: 6)],
                    if (tags.isNotEmpty) ThreadTagStrip(tags: tags),
                    Expanded(
                      child: Text(
                        thread.localizedTitle(l10n),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 12.5,
                          fontWeight: emphasized
                              ? FontWeight.w500
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    if (showInlinePin && !(_hovered && canPin)) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.push_pin,
                        size: 10.5,
                        color: AppColors.textFaint,
                      ),
                    ],
                    if (diff != null) ...[
                      const SizedBox(width: 6),
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '+${diff.added}',
                              style: TextStyle(
                                color: colors['chat.linesAddedForeground'],
                              ),
                            ),
                            TextSpan(
                              text: ' −${diff.removed}',
                              style: TextStyle(
                                color: colors['chat.linesRemovedForeground'],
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
                    ],
                    const SizedBox(width: 6),
                    if (_hovered)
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
                              onTap: () => widget.workspace.setPending(
                                thread,
                                !thread.pending,
                              ),
                            ),
                          if (canPin)
                            SidebarIconButton(
                              icon: thread.pinned
                                  ? Icons.push_pin
                                  : Icons.push_pin_outlined,
                              tooltip: thread.pinned
                                  ? l10n.sidebarUnpin
                                  : l10n.sidebarPin,
                              size: 20,
                              onTap: () => widget.workspace.setPinned(
                                thread,
                                !thread.pinned,
                              ),
                            ),
                          SidebarIconButton(
                            icon: Icons.delete_outline_rounded,
                            tooltip: l10n.commonDelete,
                            size: 20,
                            onTap: widget.onDelete,
                          ),
                        ],
                      )
                    else
                      Text(
                        relativeTime(entry.at, widget.now, l10n),
                        maxLines: 1,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        ProjectIconView(
                          icon: widget.workspace.iconOf(project),
                          library: widget.workspace.icons,
                          size: 13,
                          color: AppColors.textFaint,
                          fallback:
                              widget.workspace.workspaceOf(project) != null
                              ? Codicons.folderLibrary
                              : Icons.folder_outlined,
                        ),
                        const SizedBox(width: 4),
                        if (lastUserMessage == null)
                          Flexible(
                            child: Text(
                              project.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: 11,
                              ),
                            ),
                          )
                        else
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 110),
                            child: Text(
                              project.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        if (host != null && hostLabel != null) ...[
                          const SizedBox(width: 8),
                          ProjectIconView(
                            icon: widget.workspace.iconOf(
                              widget.workspace.hostIconProject(host),
                            ),
                            library: widget.workspace.icons,
                            size: 12,
                            color: AppColors.textFaint,
                            fallback: Codicons.remote,
                          ),
                          const SizedBox(width: 3),
                          if (lastUserMessage == null)
                            Flexible(
                              child: Text(
                                hostLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textFaint,
                                  fontSize: 11,
                                ),
                              ),
                            )
                          else
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 76),
                              child: Text(
                                hostLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textFaint,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                        if (lastUserMessage != null) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: Text(
                              '·',
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          Expanded(
                            child: HoverScrollText(
                              lastUserMessage,
                              hovered: _hovered,
                              initialPause: Duration.zero,
                              style: TextStyle(
                                color: _hovered
                                    ? IdeMenuColors.selectionForeground
                                          .withValues(alpha: 0.78)
                                    : AppColors.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (reason != null)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: reasonColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        reason,
                        maxLines: 1,
                        style: TextStyle(
                          color: reasonColor,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (outline != null && ThemeSurfaceStyle.current == null) {
      row = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(color: outline),
          borderRadius: BorderRadius.circular(5),
        ),
        child: row,
      );
    }
    return row;
  }
}
