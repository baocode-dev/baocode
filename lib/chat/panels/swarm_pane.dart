import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../swarm/swarm_model.dart';
import '../../swarm/swarm_presentation.dart';
import '../../swarm/swarm_timeline.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../widgets/markdown_view.dart';
import '../widgets/swarm_avatar.dart';
import 'swarm_graph_view.dart';

/// Native Antigravity Swarm pane: goal, threads, board, roster and graph.
///
/// The pane keeps its tab, searches and expansions across snapshot updates so
/// a live watcher refreshing the board never yanks the user back to Overview.
/// One [SwarmTimeline] is kept per pane instance: snapshots update it in place
/// and its head frame is computed once per build rather than replaying every
/// post in every subwidget.
class SwarmPane extends StatefulWidget {
  const SwarmPane({super.key, required this.snapshot, this.onOpenMember});

  final SwarmSnapshot snapshot;

  /// Opens a member's worker conversation. Null when the host cannot open one.
  final ValueChanged<SwarmMember>? onOpenMember;

  @override
  State<SwarmPane> createState() => _SwarmPaneState();
}

enum _SwarmTab { overview, board, members, graph }

class _SwarmPaneState extends State<SwarmPane>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: _SwarmTab.values.length,
    vsync: this,
  );
  late final SwarmTimeline _timeline = SwarmTimeline(widget.snapshot);
  SwarmSnapshot? _timelineSource;

  final TextEditingController _boardSearch = TextEditingController();
  final TextEditingController _memberSearch = TextEditingController();

  /// Null means "all channels"/"all members" in the board filters.
  String? _channelFilter;
  String? _memberFilter;

  /// Expanded thread ids, shared by the overview and the members tab.
  final Set<String> _expandedThreads = <String>{};
  final Set<String> _expandedMembers = <String>{};

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_tabChanged);
    // A controller does not rebuild its ancestor: without this the board and
    // member lists stay on their pre-search snapshot.
    _boardSearch.addListener(_searchChanged);
    _memberSearch.addListener(_searchChanged);
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging && mounted) setState(() {});
  }

  void _searchChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant SwarmPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.snapshot, widget.snapshot)) return;
    _timeline.update(widget.snapshot);
    _timelineSource = widget.snapshot;
    // Drop filters that no longer exist in the live snapshot.
    final channels = widget.snapshot.channels.map((c) => c.name).toSet();
    if (_channelFilter != null && !channels.contains(_channelFilter)) {
      _channelFilter = null;
    }
    final names = widget.snapshot.members.map((m) => m.name).toSet();
    if (_memberFilter != null && !names.contains(_memberFilter)) {
      _memberFilter = null;
    }
  }

  @override
  void dispose() {
    _tabs.removeListener(_tabChanged);
    _boardSearch.removeListener(_searchChanged);
    _memberSearch.removeListener(_searchChanged);
    _tabs.dispose();
    _boardSearch.dispose();
    _memberSearch.dispose();
    super.dispose();
  }

  void _showBoard({String? worker, int? seq}) {
    setState(() {
      if (seq != null) {
        _boardSearch.text = '#$seq';
        _channelFilter = null;
        _memberFilter = null;
      } else if (worker != null) {
        _memberFilter = worker;
        _boardSearch.text = '';
      } else {
        _boardSearch.text = '';
      }
    });
    _tabs.animateTo(_SwarmTab.board.index);
  }

  void _showMember(String name) {
    final member = widget.snapshot.members
        .where((m) => m.name == name)
        .firstOrNull;
    if (member == null) return;
    setState(() {
      _memberSearch.text = name;
      _expandedMembers.add(name);
    });
    _tabs.animateTo(_SwarmTab.members.index);
  }

  void _toggleThread(String key) {
    setState(() {
      if (!_expandedThreads.add(key)) _expandedThreads.remove(key);
    });
  }

  void _toggleMember(String key) {
    setState(() {
      if (!_expandedMembers.add(key)) _expandedMembers.remove(key);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // The timeline replays once per snapshot, not once per tab.
    if (!identical(_timelineSource, widget.snapshot)) {
      _timeline.update(widget.snapshot);
      _timelineSource = widget.snapshot;
    }
    final snapshot = _timeline.snapshot;
    final frame = _timeline.frameAt(snapshot.headSeq);
    final completion = frame.completion;
    final memberCount = snapshot.members
        .where(
          (m) =>
              !m.role.isAuxiliary &&
              !m.isKilled &&
              (m.role == SwarmMemberRole.coordinator ||
                  m.status != SwarmMemberStatus.stopped),
        )
        .length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(context, l10n, snapshot, frame),
        TabBar(
          controller: _tabs,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorSize: TabBarIndicatorSize.label,
          labelPadding: const EdgeInsets.symmetric(horizontal: 8),
          tabs: [
            Tab(text: l10n.swarmPaneOverview),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.swarmPaneBoard),
                  const SizedBox(width: 4),
                  _TabCount(
                    label: l10n.swarmPaneBoardCount(snapshot.messages.length),
                  ),
                ],
              ),
            ),
            Tab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.swarmPaneMembers),
                  const SizedBox(width: 4),
                  _TabCount(
                    label: l10n.swarmPaneActiveMembers(memberCount),
                    tone: snapshot.hasActiveWorkers
                        ? _TabTone.live
                        : _TabTone.idle,
                  ),
                ],
              ),
            ),
            Tab(text: l10n.swarmPaneGraph),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _OverviewTab(
                snapshot: snapshot,
                completion: completion,
                expanded: _expandedThreads,
                onToggleThread: _toggleThread,
                onShowBoard: _showBoard,
                onShowMember: _showMember,
              ),
              _BoardTab(
                snapshot: snapshot,
                query: _boardSearch,
                channelFilter: _channelFilter,
                memberFilter: _memberFilter,
                onChannelChanged: (value) =>
                    setState(() => _channelFilter = value),
                onMemberChanged: (value) =>
                    setState(() => _memberFilter = value),
                onShowMember: _showMember,
                onOpenSeq: (seq) => _showBoard(seq: seq),
              ),
              _MembersTab(
                snapshot: snapshot,
                completion: completion,
                query: _memberSearch,
                expanded: _expandedMembers,
                onToggle: _toggleMember,
                onOpenMember: widget.onOpenMember,
                onShowMember: _showMember,
              ),
              SwarmGraphView(
                snapshot: snapshot,
                onOpenMember: widget.onOpenMember,
                timeline: _timeline,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppLocalizations l10n,
    SwarmSnapshot snapshot,
    SwarmFrame frame,
  ) {
    // A swarm is complete only when the board's own evidence says so: all
    // tasks have credible [done] posts and the coordinator's last post is
    // [done]. Otherwise no active workers means Idle, never Done.
    final completed =
        frame.completion.isComplete &&
        snapshot.messages.isNotEmpty &&
        snapshot.messages.last.isDone &&
        snapshot.messages.last.agent == 'coordinator';
    final live = snapshot.hasActiveWorkers;
    final icon = completed
        ? Codicons.check
        : live
        ? Codicons.sync
        : Codicons.clock;
    final label = completed
        ? l10n.swarmPaneDone
        : live
        ? l10n.swarmPaneLive
        : l10n.swarmPaneIdle;
    final color = completed
        ? _swarmGreen
        : live
        ? _swarmGreen
        : AppColors.textFaint;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              snapshot.title.isEmpty ? l10n.swarmTeam : snapshot.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          _HeaderStatus(icon: icon, label: label, color: color),
        ],
      ),
    );
  }
}

Color get _swarmGreen => themeColors['charts.green'];

enum _TabTone { normal, live, idle }

class _TabCount extends StatelessWidget {
  const _TabCount({required this.label, this.tone = _TabTone.normal});

  final String label;
  final _TabTone tone;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      _TabTone.live => _swarmGreen,
      _TabTone.idle => AppColors.textFaint,
      _TabTone.normal => AppColors.textMuted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 10.5)),
    );
  }
}

class _HeaderStatus extends StatelessWidget {
  const _HeaderStatus({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 12, color: color),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: color, fontSize: 11)),
    ],
  );
}

IconData _statusIcon(SwarmMemberStatus status) => switch (status) {
  SwarmMemberStatus.working => Codicons.sync,
  SwarmMemberStatus.waiting => Codicons.clock,
  SwarmMemberStatus.stopped => Codicons.check,
  SwarmMemberStatus.killed => Codicons.close,
};

Color _statusColor(SwarmMemberStatus status) => switch (status) {
  SwarmMemberStatus.working => _swarmGreen,
  SwarmMemberStatus.waiting => themeColors['charts.yellow'],
  SwarmMemberStatus.stopped => AppColors.textFaint,
  SwarmMemberStatus.killed => AppColors.removed,
};

String _statusLabel(SwarmMemberStatus status, AppLocalizations l10n) =>
    switch (status) {
      SwarmMemberStatus.working => l10n.swarmStatusWorking,
      SwarmMemberStatus.waiting => l10n.swarmStatusWaiting,
      SwarmMemberStatus.stopped => l10n.swarmStatusStopped,
      SwarmMemberStatus.killed => l10n.swarmStatusKilled,
    };

String _roleLabel(SwarmMemberRole role, AppLocalizations l10n) =>
    switch (role) {
      SwarmMemberRole.coordinator => l10n.swarmPaneRoleCoordinator,
      SwarmMemberRole.worker => l10n.swarmPaneRoleWorker,
      SwarmMemberRole.narrator => l10n.swarmPaneRoleNarrator,
      SwarmMemberRole.monitor => l10n.swarmPaneRoleMonitor,
    };

IconData _outcomeIcon(SwarmThreadOutcome outcome) => switch (outcome) {
  SwarmThreadOutcome.done => Codicons.check,
  SwarmThreadOutcome.stalled => Codicons.warning,
  SwarmThreadOutcome.pending => Codicons.clock,
};

Color _outcomeColor(SwarmThreadOutcome outcome) => switch (outcome) {
  SwarmThreadOutcome.done => _swarmGreen,
  SwarmThreadOutcome.stalled => themeColors['charts.yellow'],
  SwarmThreadOutcome.pending => AppColors.textFaint,
};

String _outcomeLabel(SwarmThreadOutcome outcome, AppLocalizations l10n) =>
    switch (outcome) {
      SwarmThreadOutcome.done => l10n.swarmOutcomeDone,
      SwarmThreadOutcome.stalled => l10n.swarmOutcomeStalled,
      SwarmThreadOutcome.pending => l10n.swarmOutcomePending,
    };

SwarmThreadOutcome _groupOutcome(SwarmThreadGroup group) {
  if (group.assignments.isEmpty) return SwarmThreadOutcome.pending;
  if (group.assignments.every((a) => a.isDone)) return SwarmThreadOutcome.done;
  if (group.assignments.any((a) => a.outcome == SwarmThreadOutcome.stalled)) {
    return SwarmThreadOutcome.stalled;
  }
  return SwarmThreadOutcome.pending;
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? AppColors.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: ink),
          const SizedBox(width: 3),
          Text(label, style: TextStyle(color: ink, fontSize: 10.5)),
        ],
      ),
    );
  }
}

class _OverviewTab extends StatelessWidget {
  const _OverviewTab({
    required this.snapshot,
    required this.completion,
    required this.expanded,
    required this.onToggleThread,
    required this.onShowBoard,
    required this.onShowMember,
  });

  final SwarmSnapshot snapshot;
  final SwarmTaskCompletion completion;
  final Set<String> expanded;
  final void Function(String key) onToggleThread;
  final void Function({String? worker, int? seq}) onShowBoard;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListView(
      key: const PageStorageKey('swarm-overview'),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
      children: [
        _GoalCard(
          plan: snapshot.plan,
          completion: completion,
          expanded: expanded.contains('__goal'),
          onToggle: () => onToggleThread('__goal'),
        ),
        const SizedBox(height: 14),
        _SectionLabel(
          label: l10n.swarmThreads,
          key: const ValueKey('swarm-threads-heading'),
        ),
        const SizedBox(height: 6),
        if (completion.groups.isEmpty)
          _EmptyHint(label: l10n.swarmNoThreads)
        else
          for (final group in completion.groups)
            _ThreadGroupCard(
              group: group,
              snapshot: snapshot,
              expanded: expanded.contains(group.id),
              onToggle: () => onToggleThread(group.id),
              onShowBoard: onShowBoard,
              onShowMember: onShowMember,
            ),
        const SizedBox(height: 12),
        _SectionLabel(
          label: l10n.swarmTeam,
          key: const ValueKey('swarm-team-heading'),
        ),
        const SizedBox(height: 6),
        _OverviewTeam(snapshot: snapshot, onShowMember: onShowMember),
      ],
    );
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard({
    required this.plan,
    required this.completion,
    required this.expanded,
    required this.onToggle,
  });

  final SwarmPlan? plan;
  final SwarmTaskCompletion completion;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final goal = plan?.goalTitle?.trim() ?? '';
    final line = plan?.goalLine?.trim() ?? '';
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.swarmGoal.toUpperCase(),
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 9.5,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  goal.isEmpty ? l10n.swarmNoGoal : goal,
                  key: const ValueKey('swarm-goal-title'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: goal.isEmpty ? AppColors.textFaint : AppColors.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (line.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    line,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 11,
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
          InkWell(
            key: const ValueKey('swarm-progress-toggle'),
            onTap: onToggle,
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.swarmPaneProgressSummary(
                            completion.done,
                            completion.total,
                          ),
                          style: TextStyle(
                            color: completion.isComplete
                                ? _swarmGreen
                                : AppColors.text,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        expanded ? Codicons.chevronDown : Codicons.chevronRight,
                        size: 14,
                        color: AppColors.textFaint,
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: SizedBox(
                      height: 4,
                      child: LinearProgressIndicator(
                        value: completion.progress.clamp(0.0, 1.0),
                        color: _swarmGreen,
                        backgroundColor: themeColors['editorWidget.border'],
                      ),
                    ),
                  ),
                  if (expanded) ...[
                    const SizedBox(height: 9),
                    Text(
                      l10n.swarmTasksCompleted(
                        completion.done,
                        completion.total,
                      ),
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 11,
                      ),
                    ),
                    for (final group in completion.groups) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              group.id.isEmpty
                                  ? l10n.swarmOtherThread
                                  : group.title,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          Text(
                            l10n.swarmPaneThreadProgress(
                              group.doneCount,
                              group.totalCount,
                            ),
                            style: TextStyle(
                              color: _outcomeColor(_groupOutcome(group)),
                              fontFamily: AppFonts.mono,
                              fontFamilyFallback: AppFonts.monoFallbacks,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreadGroupCard extends StatelessWidget {
  const _ThreadGroupCard({
    required this.group,
    required this.snapshot,
    required this.expanded,
    required this.onToggle,
    required this.onShowBoard,
    required this.onShowMember,
  });

  final SwarmThreadGroup group;
  final SwarmSnapshot snapshot;
  final bool expanded;
  final VoidCallback onToggle;
  final void Function({String? worker, int? seq}) onShowBoard;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final outcome = _groupOutcome(group);
    final subtitle = group.goal?.trim() ?? '';
    final title = group.id.isEmpty ? l10n.swarmOtherThread : group.title;
    final key = ValueKey(
      'swarm-thread-group-${group.id.isEmpty ? "other" : group.id}',
    );
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey(
              'swarm-thread-toggle-${group.id.isEmpty ? "other" : group.id}',
            ),
            onTap: onToggle,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(11, 9, 9, 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      _outcomeIcon(outcome),
                      size: 12,
                      color: _outcomeColor(outcome),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _outcomeLabel(outcome, l10n),
                              style: TextStyle(
                                color: _outcomeColor(outcome),
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 11,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 22,
                            height: 3,
                            decoration: BoxDecoration(
                              color: _outcomeColor(outcome),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            l10n.swarmPaneThreadProgress(
                              group.doneCount,
                              group.totalCount,
                            ),
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontFamily: AppFonts.mono,
                              fontFamilyFallback: AppFonts.monoFallbacks,
                              fontSize: 10.5,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            expanded
                                ? Codicons.chevronDown
                                : Codicons.chevronRight,
                            size: 13,
                            color: AppColors.textFaint,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: AppColors.bubbleBorder()),
            if (group.assignments.isEmpty)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  l10n.swarmPaneThreadNoGoal,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 11),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 9),
                child: Column(
                  children: [
                    for (final assignment in group.assignments)
                      _WorkerTile(
                        assignment: assignment,
                        member: snapshot.memberNamed(assignment.worker),
                        onShowBoard: onShowBoard,
                        onShowMember: onShowMember,
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _WorkerTile extends StatelessWidget {
  const _WorkerTile({
    required this.assignment,
    required this.member,
    required this.onShowBoard,
    required this.onShowMember,
  });

  final SwarmThreadAssignment assignment;
  final SwarmMember? member;
  final void Function({String? worker, int? seq}) onShowBoard;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final outcome = assignment.outcome;
    final title = assignment.task.trim().isEmpty
        ? l10n.swarmPaneNoTask
        : assignment.task.trim();
    final seq =
        assignment.doneSeq ?? assignment.stallSeq ?? assignment.assignedSeq;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwarmAvatar(
            name: assignment.worker,
            size: 19,
            coordinator: member?.role == SwarmMemberRole.coordinator,
            inactive: member?.isKilled ?? false,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '@${assignment.worker}',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      TextSpan(
                        text: ' · ${_outcomeLabel(outcome, l10n)}',
                        style: TextStyle(color: _outcomeColor(outcome)),
                      ),
                    ],
                  ),
                  style: TextStyle(fontSize: 11),
                ),
                const SizedBox(height: 2),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          if (seq > 0)
            InkWell(
              key: ValueKey('swarm-thread-seq-${assignment.worker}'),
              onTap: () => onShowBoard(seq: seq),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                child: Text(
                  '#$seq',
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontFamily: AppFonts.mono,
                    fontFamilyFallback: AppFonts.monoFallbacks,
                    fontSize: 10,
                  ),
                ),
              ),
            ),
          const SizedBox(width: 2),
          Tooltip(
            message: l10n.swarmOpenMember(assignment.worker),
            child: Semantics(
              button: true,
              label: l10n.swarmOpenMember(assignment.worker),
              child: IconButton(
                key: ValueKey('swarm-open-${assignment.worker}'),
                icon: const Icon(Codicons.linkExternal, size: 12),
                color: AppColors.textMuted,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                onPressed: () => onShowMember(assignment.worker),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverviewTeam extends StatelessWidget {
  const _OverviewTeam({required this.snapshot, required this.onShowMember});

  final SwarmSnapshot snapshot;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final members = snapshot.members;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: members.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(12),
              child: _EmptyHint(label: l10n.swarmNoMembers),
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 8, 8),
              child: Column(
                children: [
                  for (final member in members)
                    InkWell(
                      key: ValueKey('swarm-team-member-${member.name}'),
                      onTap: () => onShowMember(member.name),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            SwarmAvatar(
                              name: member.name,
                              size: 22,
                              coordinator:
                                  member.role == SwarmMemberRole.coordinator,
                              inactive: member.isKilled,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '@${member.name}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppColors.text,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                  if (member.currentActivity
                                      case final activity?
                                      when activity.isNotEmpty)
                                    Text(
                                      activity,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AppColors.textFaint,
                                        fontSize: 10,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            _StatusChip(
                              icon: _statusIcon(member.status),
                              label: _statusLabel(member.status, l10n),
                              color: _statusColor(member.status),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label, super.key});

  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label,
    style: TextStyle(
      color: AppColors.textPrimary,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    ),
  );
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      label,
      style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
    ),
  );
}

class _BoardTab extends StatelessWidget {
  const _BoardTab({
    required this.snapshot,
    required this.query,
    required this.channelFilter,
    required this.memberFilter,
    required this.onChannelChanged,
    required this.onMemberChanged,
    required this.onShowMember,
    required this.onOpenSeq,
  });

  final SwarmSnapshot snapshot;
  final TextEditingController query;
  final String? channelFilter;
  final String? memberFilter;
  final ValueChanged<String?> onChannelChanged;
  final ValueChanged<String?> onMemberChanged;
  final ValueChanged<String> onShowMember;
  final ValueChanged<int> onOpenSeq;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final messages =
        snapshot.messages.where((m) => _matches(m, query.text)).toList()
          ..sort((a, b) => a.seq.compareTo(b.seq));
    final channels = snapshot.channels.map((c) => c.name).toSet()
      ..addAll(snapshot.messages.map((m) => m.channel));
    final names = snapshot.members.map((m) => m.name).toSet()
      ..addAll(snapshot.messages.map((m) => m.agent));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SearchField(controller: query, placeholder: l10n.swarmSearchBoard),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final filters = [
                _DropdownFilter<String?>(
                  key: const ValueKey('swarm-channel-filter'),
                  value: channelFilter,
                  hint: l10n.swarmPaneSearchChannel,
                  items: [
                    (null, l10n.swarmPaneSearchChannel),
                    for (final c in channels) (c, c),
                  ],
                  onChanged: onChannelChanged,
                  semanticLabel: l10n.swarmPaneFilterChannel,
                ),
                _DropdownFilter<String?>(
                  key: const ValueKey('swarm-member-filter'),
                  value: memberFilter,
                  hint: l10n.swarmPaneSearchMember,
                  items: [
                    (null, l10n.swarmPaneSearchMember),
                    for (final n in names) (n, '@$n'),
                  ],
                  onChanged: onMemberChanged,
                  semanticLabel: l10n.swarmPaneFilterMember,
                ),
              ];
              if (constraints.maxWidth < 460) {
                return Column(
                  children: [
                    for (final filter in filters) ...[
                      filter,
                      const SizedBox(height: 5),
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: filters[0]),
                  const SizedBox(width: 8),
                  Expanded(child: filters[1]),
                ],
              );
            },
          ),
        ),
        Expanded(
          child: messages.isEmpty
              ? _EmptyState(
                  label: snapshot.messages.isEmpty
                      ? l10n.swarmNoMessages
                      : l10n.swarmBoardEmpty,
                )
              : ListView.builder(
                  key: const PageStorageKey('swarm-board'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  itemCount: messages.length,
                  itemBuilder: (context, index) => _MessageRow(
                    message: messages[index],
                    onShowMember: onShowMember,
                    onOpenSeq: onOpenSeq,
                  ),
                ),
        ),
      ],
    );
  }

  bool _matches(SwarmMessage message, String raw) {
    if (channelFilter != null && message.channel != channelFilter) return false;
    if (memberFilter != null &&
        message.agent != memberFilter &&
        !message.mentions.contains(memberFilter)) {
      return false;
    }
    final q = raw.trim().toLowerCase();
    if (q.isEmpty) return true;
    final fields = <String>[
      '#${message.seq}',
      '${message.seq}',
      message.time ?? '',
      message.agent,
      message.channel,
      message.kind ?? '',
      message.text,
      ...message.mentions,
      ...message.channelMentions,
    ];
    return fields.any((field) => field.toLowerCase().contains(q));
  }
}

class _DropdownFilter<T> extends StatelessWidget {
  const _DropdownFilter({
    super.key,
    required this.value,
    required this.hint,
    required this.items,
    required this.onChanged,
    required this.semanticLabel,
  });

  final T? value;
  final String hint;
  final List<(T?, String)> items;
  final ValueChanged<T?> onChanged;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: AppColors.bubbleBorder()),
    );
    return Semantics(
      label: semanticLabel,
      child: DropdownButtonFormField<T?>(
        key: ValueKey('swarm-filter-$semanticLabel'),
        initialValue: value,
        isDense: true,
        isExpanded: true,
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 6,
          ),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: themeColors['focusBorder']),
          ),
        ),
        items: [
          for (final entry in items)
            DropdownMenuItem<T?>(
              value: entry.$1,
              child: Text(
                entry.$2,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.text, fontSize: 11),
              ),
            ),
        ],
        onChanged: onChanged,
        hint: Text(
          hint,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppColors.textFaint, fontSize: 11),
        ),
      ),
    );
  }
}

class _MessageRow extends StatefulWidget {
  const _MessageRow({
    required this.message,
    required this.onShowMember,
    required this.onOpenSeq,
  });

  final SwarmMessage message;
  final ValueChanged<String> onShowMember;

  /// Jumps to a board post referenced as `#seq` in the message body.
  final ValueChanged<int> onOpenSeq;

  @override
  State<_MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<_MessageRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final message = widget.message;
    final recipients = message.mentions
        .where((m) => m != message.agent)
        .toList();
    final channelMentions = message.channelMentions;
    final hasChannel = message.channel.isNotEmpty && message.channel != 'main';
    // The raw body is long enough to earn a per-row expansion; collapsed rows
    // show a compact Markdown preview rather than a flat SelectableText dump.
    final long =
        message.text.length > 220 || message.text.split('\n').length > 5;
    final body = hasOutcomePrefix(message.text)
        ? message.text.replaceFirst(
            RegExp(r'^\[(?:done|stall)\]\s*', caseSensitive: false),
            '',
          )
        : message.text;

    return Container(
      key: ValueKey('swarm-message-${message.seq}'),
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final seq = Text(
                '#${message.seq}',
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: 10.5,
                ),
              );
              final time = Text(
                message.time ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 10.5),
              );
              final channel = hasChannel
                  ? Text(
                      '#${message.channel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 10,
                      ),
                    )
                  : const SizedBox.shrink();
              final sender = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwarmAvatar(
                    name: message.agent,
                    size: 20,
                    coordinator: message.agent == 'coordinator',
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.45,
                    ),
                    child: InkWell(
                      key: ValueKey('swarm-board-member-${message.seq}'),
                      onTap: () => widget.onShowMember(message.agent),
                      child: Text(
                        '@${message.agent}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              );
              final recipientsWrap = recipients.isEmpty
                  ? const SizedBox.shrink()
                  : Wrap(
                      spacing: 5,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          l10n.swarmPaneTo,
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 10.5,
                          ),
                        ),
                        for (final recipient in recipients.take(4))
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth - 12,
                            ),
                            child: InkWell(
                              onTap: () => widget.onShowMember(recipient),
                              child: Text(
                                '@$recipient',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.accent,
                                  fontSize: 10.5,
                                ),
                              ),
                            ),
                          ),
                        if (recipients.length > 4)
                          Text(
                            '+${recipients.length - 4}',
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 10.5,
                            ),
                          ),
                      ],
                    );
              final recipientsRow = recipients.isEmpty
                  ? const SizedBox.shrink()
                  : Flexible(child: recipientsWrap);
              final channelMentionsRow = channelMentions.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Text(
                        channelMentions.map((c) => '#$c').join(' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 10,
                        ),
                      ),
                    );
              if (constraints.maxWidth < 380) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    sender,
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [channelMentionsRow, channel, time, seq],
                    ),
                    if (recipients.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      recipientsWrap,
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  sender,
                  recipientsRow,
                  const Spacer(),
                  channelMentionsRow,
                  channel,
                  const SizedBox(width: 6),
                  time,
                  const SizedBox(width: 6),
                  seq,
                ],
              );
            },
          ),
          const SizedBox(height: 5),
          if (message.isDone || message.isStall)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _StatusChip(
                icon: message.isDone ? Codicons.check : Codicons.warning,
                label: message.isDone
                    ? l10n.swarmOutcomeDone
                    : l10n.swarmOutcomeStalled,
                color: message.isDone
                    ? _swarmGreen
                    : themeColors['charts.yellow'],
              ),
            ),
          SelectionArea(
            child: Container(
              constraints: long && !_expanded
                  ? const BoxConstraints(maxHeight: 96)
                  : null,
              clipBehavior: long && !_expanded ? Clip.hardEdge : Clip.none,
              decoration: const BoxDecoration(),
              child: _BoardBody(
                body: body,
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 11.5,
                  height: 1.45,
                ),
                onOpenSeq: widget.onOpenSeq,
              ),
            ),
          ),
          if (long)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: ValueKey('swarm-message-expand-${message.seq}'),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(
                  _expanded ? l10n.swarmPaneHideBody : l10n.swarmPaneShortBody,
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Renders a board body with MarkdownView while making `#seq` references
/// tappable. MarkdownView itself only opens web/mail links, so references are
/// split out as inline widgets; everything else goes through the standard
/// renderer (no external images are fetched by this pane).
class _BoardBody extends StatelessWidget {
  const _BoardBody({
    required this.body,
    required this.style,
    required this.onOpenSeq,
  });

  final String body;
  final TextStyle style;
  final ValueChanged<int> onOpenSeq;

  static final _seqPattern = RegExp(r'(?<![\w`])#(\d{1,4})\b');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parts = <Widget>[];
    var start = 0;
    for (final match in _seqPattern.allMatches(body)) {
      if (match.start > start) {
        parts.add(
          MarkdownView(body.substring(start, match.start), style: style),
        );
      }
      final seq = int.parse(match.group(1)!);
      parts.add(
        Semantics(
          button: true,
          label: l10n.swarmPaneOpenBoardSeq(seq),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey('swarm-seq-ref-$seq'),
              onTap: () => onOpenSeq(seq),
              child: Text(
                '#$seq',
                style: style.copyWith(
                  color: AppColors.accent,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ),
      );
      start = match.end;
    }
    if (start < body.length) {
      parts.add(MarkdownView(body.substring(start), style: style));
    }
    if (parts.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 0,
      runSpacing: 0,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: parts,
    );
  }
}

bool hasOutcomePrefix(String text) =>
    RegExp(r'^\[(?:done|stall)\]', caseSensitive: false).hasMatch(text.trim());

class _MembersTab extends StatelessWidget {
  const _MembersTab({
    required this.snapshot,
    required this.completion,
    required this.query,
    required this.expanded,
    required this.onToggle,
    required this.onOpenMember,
    required this.onShowMember,
  });

  final SwarmSnapshot snapshot;
  final SwarmTaskCompletion completion;
  final TextEditingController query;
  final Set<String> expanded;
  final void Function(String key) onToggle;
  final ValueChanged<SwarmMember>? onOpenMember;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final members = snapshot.members.where(_matches).toList();
    final current = members
        .where(
          (m) =>
              !m.role.isAuxiliary &&
              (m.status == SwarmMemberStatus.working ||
                  m.status == SwarmMemberStatus.waiting),
        )
        .toList();
    final exited = members
        .where(
          (m) =>
              !m.role.isAuxiliary &&
              (m.status == SwarmMemberStatus.stopped ||
                  m.status == SwarmMemberStatus.killed),
        )
        .toList();
    final allExited =
        snapshot.members.isNotEmpty &&
        snapshot.members.every(
          (m) =>
              m.role.isAuxiliary ||
              m.isKilled ||
              m.status == SwarmMemberStatus.stopped,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SearchField(controller: query, placeholder: l10n.swarmSearchMembers),
        Expanded(
          child: members.isEmpty
              ? _EmptyState(
                  label: snapshot.members.isEmpty
                      ? l10n.swarmNoMembers
                      : l10n.swarmMembersEmpty,
                )
              : ListView.builder(
                  key: const PageStorageKey('swarm-members'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  itemCount:
                      current.length +
                      (allExited ? 0 : (exited.isEmpty ? 0 : 1)) +
                      exited.length,
                  itemBuilder: (context, index) {
                    if (index < current.length) {
                      return _MemberRow(
                        member: current[index],
                        assignment: _assignmentFor(current[index]),
                        snapshot: snapshot,
                        expanded: expanded.contains(current[index].name),
                        onToggle: () => onToggle(current[index].name),
                        onOpen: onOpenMember,
                        onShowMember: onShowMember,
                      );
                    }
                    final exitedIndex = index - current.length;
                    if (exitedIndex == 0 && exited.isNotEmpty) {
                      return _ExitedHeader(
                        key: const ValueKey('swarm-exited-divider'),
                        label: l10n.swarmPaneExited(exited.length),
                        expanded: expanded.contains('__exited'),
                        onToggle: () => onToggle('__exited'),
                      );
                    }
                    final memberIndex = exitedIndex - (exited.isEmpty ? 0 : 1);
                    if (expanded.contains('__exited') || exited.isEmpty) {
                      final member = exited[memberIndex];
                      return _MemberRow(
                        member: member,
                        assignment: _assignmentFor(member),
                        snapshot: snapshot,
                        expanded: expanded.contains(member.name),
                        onToggle: () => onToggle(member.name),
                        onOpen: onOpenMember,
                        onShowMember: onShowMember,
                      );
                    }
                    // Keep keys stable even while the section is collapsed.
                    return const SizedBox.shrink(
                      key: ValueKey('swarm-exited-hidden'),
                    );
                  },
                ),
        ),
      ],
    );
  }

  SwarmThreadAssignment? _assignmentFor(SwarmMember member) {
    for (final assignment in completion.assignments) {
      if (assignment.worker == member.name) return assignment;
    }
    return null;
  }

  bool _matches(SwarmMember member) {
    final q = query.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    final fields = <String>[
      member.name,
      member.conversationId,
      _statusLabel(member.status, englishLocalizations),
      member.model ?? '',
      member.workspaceMode,
      ...member.channels,
      _roleLabel(member.role, englishLocalizations),
      member.currentActivity ?? '',
      member.parent ?? '',
      member.fork ?? '',
    ];
    return fields.any((field) => field.toLowerCase().contains(q));
  }
}

class _ExitedHeader extends StatelessWidget {
  const _ExitedHeader({
    super.key,
    required this.label,
    required this.expanded,
    required this.onToggle,
  });

  final String label;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) => InkWell(
    key: const ValueKey('swarm-exited-toggle'),
    onTap: onToggle,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
      child: Row(
        children: [
          Icon(
            expanded ? Codicons.chevronDown : Codicons.chevronRight,
            size: 13,
            color: AppColors.textFaint,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(color: AppColors.textMuted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.member,
    required this.assignment,
    required this.snapshot,
    required this.expanded,
    required this.onToggle,
    required this.onOpen,
    required this.onShowMember,
  });

  final SwarmMember member;
  final SwarmThreadAssignment? assignment;
  final SwarmSnapshot snapshot;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<SwarmMember>? onOpen;
  final ValueChanged<String> onShowMember;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final task = assignment?.task.trim() ?? '';
    final seq = member.lastPostSeq;
    final activity = member.currentActivity?.trim() ?? '';
    final summary = activity.isNotEmpty
        ? activity
        : task.isNotEmpty
        ? task
        : l10n.swarmPaneNoActivity;
    return Container(
      key: ValueKey('swarm-member-${member.name}'),
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('swarm-member-toggle-${member.name}'),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(9, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwarmAvatar(
                    name: member.name,
                    size: 26,
                    coordinator: member.role == SwarmMemberRole.coordinator,
                    inactive: member.isKilled,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                '@${member.name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _roleLabel(member.role, l10n),
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          summary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 11,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 108),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (member.model case final model?
                            when model.isNotEmpty)
                          Text(
                            model,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 9.5,
                            ),
                          ),
                        const SizedBox(height: 3),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (seq != null && seq > 0)
                              InkWell(
                                onTap: () => onShowMember(member.name),
                                child: Text(
                                  '#$seq',
                                  style: TextStyle(
                                    color: AppColors.textFaint,
                                    fontFamily: AppFonts.mono,
                                    fontFamilyFallback: AppFonts.monoFallbacks,
                                    fontSize: 10,
                                  ),
                                ),
                              ),
                            const SizedBox(width: 3),
                            Tooltip(
                              message: l10n.swarmOpenMember(member.name),
                              child: Semantics(
                                button: true,
                                enabled: onOpen != null,
                                label: l10n.swarmOpenMember(member.name),
                                child: IconButton(
                                  key: ValueKey('swarm-open-${member.name}'),
                                  icon: const Icon(
                                    Codicons.linkExternal,
                                    size: 13,
                                  ),
                                  color: AppColors.textMuted,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 24,
                                    minHeight: 24,
                                  ),
                                  onPressed: onOpen == null
                                      ? null
                                      : () => onOpen!(member),
                                ),
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              expanded
                                  ? Codicons.chevronDown
                                  : Codicons.chevronRight,
                              size: 13,
                              color: AppColors.textFaint,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: AppColors.bubbleBorder()),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _StatusChip(
                        icon: _statusIcon(member.status),
                        label: _statusLabel(member.status, l10n),
                        color: _statusColor(member.status),
                      ),
                      const SizedBox(width: 6),
                      if (assignment case final a?)
                        _StatusChip(
                          icon: _outcomeIcon(a.outcome),
                          label: _outcomeLabel(a.outcome, l10n),
                          color: _outcomeColor(a.outcome),
                        ),
                      const Spacer(),
                      Tooltip(
                        message: l10n.swarmOpenMember(member.name),
                        child: Semantics(
                          button: true,
                          enabled: onOpen != null,
                          label: l10n.swarmOpenMember(member.name),
                          child: IconButton(
                            key: ValueKey('swarm-open-expanded-${member.name}'),
                            icon: const Icon(Codicons.linkExternal, size: 14),
                            color: AppColors.textMuted,
                            padding: const EdgeInsets.all(4),
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            onPressed: onOpen == null
                                ? null
                                : () => onOpen!(member),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (task.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    _Detail(label: l10n.swarmGraphCurrentTask, value: task),
                  ],
                  if (member.parent case final parent? when parent.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: InkWell(
                        onTap: () => onShowMember(parent),
                        child: _Detail(
                          label: l10n.swarmParent,
                          value: '@$parent',
                        ),
                      ),
                    ),
                  if (member.fork case final fork? when fork.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: _Detail(label: l10n.swarmFork, value: fork),
                    ),
                  if (member.mode case final mode? when mode.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: _Detail(label: l10n.swarmMode, value: mode),
                    ),
                  if (member.effort case final effort? when effort.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: _Detail(label: l10n.swarmEffort, value: effort),
                    ),
                  const SizedBox(height: 8),
                  _StepDetails(member: member, l10n: l10n),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepDetails extends StatelessWidget {
  const _StepDetails({required this.member, required this.l10n});

  final SwarmMember member;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    if (member.steps.isEmpty) {
      return Text(
        l10n.swarmPaneNoSteps,
        style: TextStyle(color: AppColors.textFaint, fontSize: 10.5),
      );
    }
    final cacheRead = member.steps.fold<int>(
      0,
      (sum, step) => sum + step.cacheReadTokens,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.swarmPaneWorkerSteps(member.steps.length),
          style: TextStyle(color: AppColors.textMuted, fontSize: 10.5),
        ),
        if (cacheRead > 0)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: _Detail(
              label: l10n.swarmCacheRead,
              value: _compact(cacheRead),
            ),
          ),
        for (final step in member.steps.take(5))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  step.isError ? Codicons.warning : Codicons.check,
                  size: 10,
                  color: step.isError ? AppColors.removed : AppColors.textFaint,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    step.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 10.5,
                    ),
                  ),
                ),
                if (step.time case final time? when time.isNotEmpty)
                  Text(
                    time,
                    style: TextStyle(color: AppColors.textFaint, fontSize: 9.5),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  static String _compact(int value) =>
      value >= 1000 ? '${(value / 1000).toStringAsFixed(1)}k' : '$value';
}

class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      children: [
        TextSpan(
          text: '$label ',
          style: TextStyle(color: AppColors.textFaint, fontSize: 10.5),
        ),
        TextSpan(
          text: value,
          style: TextStyle(color: AppColors.text, fontSize: 10.5),
        ),
      ],
    ),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
  );
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.placeholder});

  final TextEditingController controller;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: AppColors.borderStrong),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: TextField(
        controller: controller,
        key: ValueKey('swarm-search-$placeholder'),
        style: TextStyle(color: AppColors.text, fontSize: 12),
        decoration: InputDecoration(
          isDense: true,
          hintText: placeholder,
          hintStyle: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
          prefixIcon: Icon(
            Codicons.search,
            size: 14,
            color: AppColors.textFaint,
          ),
          filled: true,
          fillColor: themeColors['input.background'],
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: themeColors['focusBorder']),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: TextStyle(color: AppColors.textFaint, fontSize: 12),
      ),
    ),
  );
}
