import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../chat/panels/panel_card.dart' show DockBar, DockRadius;
import '../../chat/session_links.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_board_feed.dart';
import 'orchestrator_graph_view.dart';
import 'pixel_bee_avatar.dart';

/// Remembers each conversation's collapse choice across switches, matching
/// [TodoDock].
final Expando<bool> _rememberedOpen = Expando('orchestrator board dock open');

enum _BoardDockTab { overview, board, graph }

/// Swarm-inspired, high-density Orchestrator board dock sitting directly above
/// the composer.
///
/// Mirrors [TodoDock]'s visual grammar ([OpticalHoverRim.card],
/// [DockBar.innerHeight], [DockBar.fontSize], [DockRadius.pill] /
/// [DockRadius.card], [AnimatedSize], [AnimatedSwitcher], and [Expando]
/// per-session open memory) while expanding into a bounded 3-tab panel
/// (`总览` / `消息板` / `关系图`).
class OrchestratorBoardDock extends StatefulWidget {
  const OrchestratorBoardDock({
    super.key,
    required this.runtime,
    this.stateKey,
    this.onOpenMember,
    this.onStopAll,
  });

  final OrchestratorRuntime? runtime;
  final Object? stateKey;
  final ValueChanged<OrchestratorMemberView>? onOpenMember;
  final VoidCallback? onStopAll;

  /// Bounded expanded body height so the dock never hijacks the chat viewport.
  static const double maxExpandedHeight = 340.0;

  @override
  State<OrchestratorBoardDock> createState() => _OrchestratorBoardDockState();
}

class _OrchestratorBoardDockState extends State<OrchestratorBoardDock> {
  late bool _open;

  bool _savedOpenFor(Object? key) =>
      key == null ? false : (_rememberedOpen[key] ?? false);

  @override
  void initState() {
    super.initState();
    _open = _savedOpenFor(widget.stateKey);
  }

  @override
  void didUpdateWidget(covariant OrchestratorBoardDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _open = _savedOpenFor(widget.stateKey);
    }
  }

  void _toggle() {
    setState(() {
      _open = !_open;
      if (widget.stateKey case final key?) {
        _rememberedOpen[key] = _open;
      }
    });
  }

  bool _shouldShow(OrchestratorSnapshot snapshot) =>
      snapshot.members.isNotEmpty || snapshot.messages.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    if (runtime == null) {
      return _wrapVisibility(shown: false, child: null);
    }
    return ListenableBuilder(
      listenable: runtime,
      builder: (context, _) {
        final snapshot = runtime.snapshot;
        final visible = _shouldShow(snapshot);
        return _wrapVisibility(
          shown: visible,
          child: visible
              ? _OrchestratorBoardCard(
                  runtime: runtime,
                  snapshot: snapshot,
                  open: _open,
                  onToggle: _toggle,
                  onOpenMember: widget.onOpenMember,
                  onStopAll: widget.onStopAll,
                )
              : null,
        );
      },
    );
  }

  Widget _wrapVisibility({required bool shown, required Widget? child}) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: (current, gone) => Stack(
          fit: StackFit.passthrough,
          alignment: Alignment.bottomCenter,
          children: [
            for (final panel in gone)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(child: panel),
              ),
            ?current,
          ],
        ),
        child: !shown || child == null
            ? const SizedBox(
                width: double.infinity,
                key: ValueKey('orchestrator-board-dock-none'),
              )
            : Padding(
                key: const ValueKey('orchestrator-board-dock'),
                padding: const EdgeInsets.only(bottom: 8),
                child: child,
              ),
      ),
    );
  }
}

class _OrchestratorBoardCard extends StatefulWidget {
  const _OrchestratorBoardCard({
    required this.runtime,
    required this.snapshot,
    required this.open,
    required this.onToggle,
    this.onOpenMember,
    this.onStopAll,
  });

  final OrchestratorRuntime runtime;
  final OrchestratorSnapshot snapshot;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<OrchestratorMemberView>? onOpenMember;
  final VoidCallback? onStopAll;

  @override
  State<_OrchestratorBoardCard> createState() => _OrchestratorBoardCardState();
}

class _OrchestratorBoardCardState extends State<_OrchestratorBoardCard>
    with SingleTickerProviderStateMixin {
  static const _headerHeight = DockBar.innerHeight;
  static const _collapsedRadius = DockRadius.pill;
  static const _expandedRadius = DockRadius.card;
  static const _titleStyle = TextStyle(
    fontSize: DockBar.fontSize,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 200),
    value: widget.open ? 1.0 : 0.0,
  );
  late final Animation<double> _sizeCurve = CurvedAnimation(
    parent: _expand,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _fadeCurve = CurvedAnimation(
    parent: _expand,
    curve: const Interval(0.15, 1.0, curve: Curves.easeOut),
    reverseCurve: const Interval(0.0, 0.7, curve: Curves.easeIn),
  );
  late final Animation<double> _chevronTurns = Tween<double>(
    begin: 0.0,
    end: 0.5,
  ).animate(_sizeCurve);

  _BoardDockTab _activeTab = _BoardDockTab.overview;
  bool _showKilled = false;

  @override
  void didUpdateWidget(covariant _OrchestratorBoardCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _expand.forward();
      } else {
        _expand.reverse();
      }
    }
  }

  @override
  void dispose() {
    _expand.dispose();
    super.dispose();
  }

  void _openMember(BuildContext context, OrchestratorMemberView member) {
    if (widget.onOpenMember case final cb?) {
      cb(member);
      return;
    }
    final sid = member.sessionId?.trim();
    final target = (sid != null && sid.isNotEmpty) ? sid : member.name;
    SessionLinks.of(context)?.open(target);
  }

  void _openByName(BuildContext context, String name) {
    final match = widget.snapshot.memberByNameOrSession(name);
    if (match != null) {
      _openMember(context, match);
      return;
    }
    if (!isCoordinatorMemberName(name)) {
      SessionLinks.of(context)?.open(name);
    }
  }

  void _handlePauseAll() {
    if (widget.onStopAll case final cb?) {
      cb();
      return;
    }
    unawaited(widget.runtime.pauseAll());
  }

  void _handleResumeAll() {
    unawaited(widget.runtime.resumeAll());
  }

  void _handlePauseMember(String name) {
    unawaited(widget.runtime.pauseMember(name));
  }

  void _handleResumeMember(String name) {
    unawaited(widget.runtime.resumeMember(name));
  }

  String _headerTitle(OrchestratorSnapshot snapshot) {
    final t = snapshot.title.trim();
    return t.isNotEmpty ? t : '编排协作';
  }

  String _headerCounts(OrchestratorSnapshot snapshot) {
    final working = snapshot.runningCount;
    final waiting = snapshot.waitingCount;
    final paused = snapshot.pausedCount;
    final coordPaused = snapshot.coordinatorPaused;
    final activeMembers = snapshot.activeMemberCount;
    final msgCount = snapshot.messages.length;

    if (working > 0) {
      if (paused > 0) return '$working 工作中 · $paused 已暂停';
      if (waiting > 0) return '$working 工作中 · $waiting 等待';
      return '$working 工作中';
    }
    if (paused > 0) {
      return activeMembers > 0
          ? '$paused 已暂停 · $activeMembers 成员'
          : '$paused 已暂停';
    }
    if (coordPaused) {
      return activeMembers > 0
          ? '主控已暂停 · $activeMembers 成员'
          : '主控已暂停 · $msgCount 条消息';
    }
    if (activeMembers > 0 && msgCount > 0) {
      return '$activeMembers 成员 · $msgCount 条消息';
    }
    if (activeMembers > 0) {
      return '$activeMembers 成员';
    }
    if (snapshot.members.isNotEmpty && msgCount > 0) {
      return '${snapshot.members.length} 成员 · $msgCount 条消息';
    }
    return '$msgCount 条消息';
  }

  String? _headerWarning(OrchestratorSnapshot snapshot) {
    if (snapshot.stallAlert != null) {
      return '停滞';
    }
    final failed = snapshot.members
        .where(
          (m) =>
              m.status != OrchestratorLiveStatus.killed &&
              m.failure != null &&
              m.failure!.trim().isNotEmpty,
        )
        .toList();
    if (failed.isEmpty) return null;
    if (failed.any((m) => m.failureIsQuota)) return '额度告警';
    return '${failed.length} 异常';
  }

  BeeAvatarState _beeStateOf(OrchestratorMemberView m) {
    if (m.status == OrchestratorLiveStatus.killed) {
      return BeeAvatarState.killed;
    }
    if (m.paused) {
      return BeeAvatarState.stopped;
    }
    return switch (m.status) {
      OrchestratorLiveStatus.working => BeeAvatarState.working,
      OrchestratorLiveStatus.waiting => BeeAvatarState.waiting,
      OrchestratorLiveStatus.stopped => BeeAvatarState.stopped,
      OrchestratorLiveStatus.killed => BeeAvatarState.killed,
    };
  }

  String _memberActivitySummary(
    OrchestratorMemberView m,
    Map<String, String> latestPostByMember,
  ) {
    if (m.paused && m.status != OrchestratorLiveStatus.killed) {
      final failure = m.failure?.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (failure != null && failure.isNotEmpty) {
        return '已暂停 · $failure';
      }
      return '已暂停';
    }
    if (m.failure != null && m.failure!.trim().isNotEmpty) {
      return m.failure!.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    final activity = m.currentActivity.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (activity.isNotEmpty) return activity;
    final latestPost = latestPostByMember[m.name.toLowerCase()];
    if (latestPost != null && latestPost.isNotEmpty) return latestPost;
    if (m.taskDone && m.status != OrchestratorLiveStatus.killed) {
      return m.merged ? '已完成 · 已合并' : '已完成';
    }
    return switch (m.status) {
      OrchestratorLiveStatus.working => '工作中',
      OrchestratorLiveStatus.waiting => '等待中',
      OrchestratorLiveStatus.stopped => '已休眠',
      OrchestratorLiveStatus.killed => '已终止',
    };
  }

  String _memberCounters(OrchestratorMemberView m) {
    final parts = <String>[];
    if (m.stepsCount > 0) parts.add('${m.stepsCount} 步');
    if (m.postsCount > 0) parts.add('${m.postsCount} 帖');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final title = _headerTitle(snapshot);
    final counts = _headerCounts(snapshot);
    final warning = _headerWarning(snapshot);

    return AnimatedBuilder(
      animation: _sizeCurve,
      builder: (context, child) {
        final radius = BorderRadius.circular(
          lerpDouble(_collapsedRadius, _expandedRadius, _sizeCurve.value)!,
        );
        return OpticalHoverRim.card(
          borderRadius: radius,
          margin: const EdgeInsets.symmetric(horizontal: 10),
          showInnerTopHighlight: true,
          enabled: true,
          clipBehavior: Clip.antiAlias,
          fallbackDecoration: BoxDecoration(
            color: AppColors.bubbleFill,
            borderRadius: radius,
            border: Border.all(color: AppColors.bubbleBorder()),
          ),
          child: child!,
        );
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, title: title, counts: counts, warning: warning),
          AnimatedBuilder(
            animation: _expand,
            builder: (context, child) {
              if (_expand.isDismissed) return const SizedBox.shrink();
              return SizeTransition(
                sizeFactor: _sizeCurve,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: _fadeCurve, child: child),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxHeight: OrchestratorBoardDock.maxExpandedHeight,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(
                    height: 1,
                    thickness: 0.5,
                    color: AppColors.partBorder.withValues(alpha: 0.7),
                  ),
                  _buildTabStrip(context, snapshot),
                  Flexible(child: _buildActiveTabBody(context, snapshot)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required String title,
    required String counts,
    required String? warning,
  }) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => Semantics(
        button: true,
        label: widget.open ? '收起编排协作面板' : '展开编排协作面板',
        child: GestureDetector(
          key: const ValueKey('orchestrator-board-dock-header'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onToggle,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            hovered: hovered,
            enableHoverRim: false,
            showSelectedOutline: false,
            height: _headerHeight,
            padding: const EdgeInsets.only(left: 11, right: 12),
            borderRadius: BorderRadius.zero,
            fallbackDecoration: hovered
                ? BoxDecoration(color: AppColors.bubbleHover)
                : null,
            child: Row(
              children: [
                Icon(
                  Codicons.typeHierarchySub,
                  size: 14,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    key: const ValueKey('orchestrator-board-dock-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _titleStyle.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (warning != null) ...[
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    key: const ValueKey('orchestrator-board-dock-warning'),
                    children: [
                      Icon(
                        Codicons.warning,
                        size: 12,
                        color: AppColors.caution,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        warning,
                        style: TextStyle(
                          color: AppColors.caution,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(width: 8),
                Text(
                  counts,
                  key: const ValueKey('orchestrator-board-dock-counts'),
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
                RotationTransition(
                  turns: _chevronTurns,
                  child: Icon(
                    Codicons.chevronUp,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabStrip(BuildContext context, OrchestratorSnapshot snapshot) {
    final activeCount = snapshot.activeMemberCount;
    final msgCount = snapshot.messages.length;
    final edgeCount = snapshot.edges.length;
    final hasRunning = snapshot.runningCount > 0;
    final anyPaused = snapshot.coordinatorPaused || snapshot.hasPausedMembers;
    final hasResumable =
        anyPaused ||
        snapshot.members.any(
          (m) =>
              m.status != OrchestratorLiveStatus.killed &&
              !m.taskDone &&
              m.status != OrchestratorLiveStatus.working,
        );
    final showCoordControl =
        snapshot.coordinatorPaused ||
        (!snapshot.closed && (hasRunning || activeCount > 0));

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: AppColors.partBorder.withValues(alpha: 0.6),
            width: 0.5,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              constraints.maxWidth.isFinite && constraints.maxWidth < 400;
          return Row(
            children: [
              _TabPill(
                key: const ValueKey('orchestrator-tab-overview'),
                label: '总览',
                count: activeCount > 0 ? activeCount : snapshot.members.length,
                selected: _activeTab == _BoardDockTab.overview,
                onTap: () =>
                    setState(() => _activeTab = _BoardDockTab.overview),
              ),
              const SizedBox(width: 4),
              _TabPill(
                key: const ValueKey('orchestrator-tab-board'),
                label: '消息板',
                count: msgCount,
                selected: _activeTab == _BoardDockTab.board,
                onTap: () => setState(() => _activeTab = _BoardDockTab.board),
              ),
              const SizedBox(width: 4),
              _TabPill(
                key: const ValueKey('orchestrator-tab-graph'),
                label: '关系图',
                count: edgeCount > 0 ? edgeCount : null,
                selected: _activeTab == _BoardDockTab.graph,
                onTap: () => setState(() => _activeTab = _BoardDockTab.graph),
              ),
              const Spacer(),
              if (showCoordControl) ...[
                _CompactActionButton(
                  key: ValueKey(
                    snapshot.coordinatorPaused
                        ? 'orchestrator-coordinator-resume'
                        : 'orchestrator-coordinator-pause',
                  ),
                  icon: snapshot.coordinatorPaused
                      ? Codicons.debugStart
                      : Codicons.debugPause,
                  label: compact
                      ? null
                      : (snapshot.coordinatorPaused ? '恢复主控' : '暂停主控'),
                  tooltip: snapshot.coordinatorPaused ? '恢复主控对话' : '暂停主控对话',
                  accentColor: snapshot.coordinatorPaused
                      ? AppColors.added
                      : AppColors.caution,
                  onTap: () => snapshot.coordinatorPaused
                      ? _handleResumeMember(orchestratorCoordinatorName)
                      : _handlePauseMember(orchestratorCoordinatorName),
                ),
                const SizedBox(width: 4),
              ],
              if (hasRunning)
                _CompactActionButton(
                  key: const ValueKey('orchestrator-dock-pause-all'),
                  icon: Codicons.debugPause,
                  label: compact ? '暂停' : '暂停全部',
                  tooltip: '暂停全部成员',
                  accentColor: AppColors.caution,
                  onTap: _handlePauseAll,
                )
              else if (hasResumable)
                _CompactActionButton(
                  key: const ValueKey('orchestrator-dock-resume-all'),
                  icon: Codicons.debugStart,
                  label: compact ? '恢复' : '恢复全部',
                  tooltip: '恢复全部成员',
                  accentColor: AppColors.added,
                  onTap: _handleResumeAll,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildActiveTabBody(
    BuildContext context,
    OrchestratorSnapshot snapshot,
  ) {
    return switch (_activeTab) {
      _BoardDockTab.overview => _buildOverviewTab(context, snapshot),
      _BoardDockTab.board => OrchestratorBoardFeed(
        key: const ValueKey('orchestrator-board-feed-view'),
        messages: snapshot.messages,
        members: snapshot.members,
        onOpenSender: (name) => _openByName(context, name),
      ),
      _BoardDockTab.graph => OrchestratorGraphView(
        key: const ValueKey('orchestrator-graph-tab-view'),
        snapshot: snapshot,
        onTapNode: (name) => _openByName(context, name),
      ),
    };
  }

  Widget _buildOverviewTab(
    BuildContext context,
    OrchestratorSnapshot snapshot,
  ) {
    final latestPostByMember = <String, String>{};
    for (final msg in snapshot.messages) {
      final snippet = msg.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (snippet.isNotEmpty) {
        latestPostByMember[msg.from.toLowerCase()] = snippet;
      }
    }

    final working = <OrchestratorMemberView>[];
    final waitingOrStopped = <OrchestratorMemberView>[];
    final killed = <OrchestratorMemberView>[];

    for (final m in snapshot.members) {
      if (m.status == OrchestratorLiveStatus.killed) {
        killed.add(m);
      } else if (m.status == OrchestratorLiveStatus.working && !m.paused) {
        working.add(m);
      } else {
        waitingOrStopped.add(m);
      }
    }

    final liveOrdered = <OrchestratorMemberView>[
      ...working,
      ...waitingOrStopped,
    ];
    final alerts = _collectAlerts(snapshot);

    return SingleChildScrollView(
      key: const ValueKey('orchestrator-overview-scroll'),
      padding: const EdgeInsets.only(top: 3, bottom: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (alerts.isNotEmpty) _buildAlertStrip(alerts),
          if (snapshot.coordinatorPaused) _buildCoordinatorPausedStrip(),
          if (liveOrdered.isEmpty && killed.isEmpty && !snapshot.coordinatorPaused)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              child: Text(
                '暂无已派发成员',
                style: TextStyle(color: AppColors.textFaint, fontSize: 12),
              ),
            ),
          for (final member in liveOrdered)
            _buildMemberRow(context, member, latestPostByMember),
          if (killed.isNotEmpty) ...[
            _buildKilledToggle(killed.length),
            if (_showKilled)
              for (final member in killed)
                _buildMemberRow(context, member, latestPostByMember),
          ],
        ],
      ),
    );
  }

  Widget _buildCoordinatorPausedStrip() {
    return Container(
      key: const ValueKey('orchestrator-coordinator-paused-row'),
      margin: const EdgeInsets.fromLTRB(10, 3, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
      decoration: BoxDecoration(
        color: AppColors.caution.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: AppColors.caution.withValues(alpha: 0.30),
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          const PixelBeeAvatar(
            name: orchestratorCoordinatorName,
            isCoordinator: true,
            state: BeeAvatarState.stopped,
            width: 18,
            height: 14,
            animate: false,
          ),
          const SizedBox(width: 7),
          Text(
            orchestratorCoordinatorName,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '已暂停',
              style: TextStyle(
                color: AppColors.caution,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          _CompactActionButton(
            key: const ValueKey('orchestrator-coordinator-resume-inline'),
            icon: Codicons.debugStart,
            label: '恢复',
            tooltip: '恢复主控对话',
            accentColor: AppColors.added,
            onTap: () => _handleResumeMember(orchestratorCoordinatorName),
          ),
        ],
      ),
    );
  }

  List<_AlertEntry> _collectAlerts(OrchestratorSnapshot snapshot) {
    final list = <_AlertEntry>[];
    if (snapshot.stallAlert case final stall?) {
      final target = stall.targetName?.trim();
      final prefix = (target != null && target.isNotEmpty)
          ? '停滞 ($target)'
          : '停滞';
      list.add(
        _AlertEntry(
          text: '$prefix：${stall.reason}',
          isSevere: false,
        ),
      );
    }
    for (final m in snapshot.members) {
      if (m.status == OrchestratorLiveStatus.killed) continue;
      final failure = m.failure?.trim();
      if (failure == null || failure.isEmpty) continue;
      final tag = m.failureIsQuota ? '额度受限' : '错误';
      list.add(
        _AlertEntry(
          text: '${m.name} $tag：$failure',
          isSevere: !m.failureIsQuota,
        ),
      );
    }
    return list;
  }

  Widget _buildAlertStrip(List<_AlertEntry> alerts) {
    final severe = alerts.any((a) => a.isSevere);
    final accent = severe ? AppColors.removed : AppColors.caution;
    return Container(
      key: const ValueKey('orchestrator-dock-alert'),
      margin: const EdgeInsets.fromLTRB(10, 3, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: accent.withValues(alpha: 0.35),
          width: 0.75,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < alerts.length; i++) ...[
            if (i > 0) const SizedBox(height: 2),
            Row(
              children: [
                Icon(
                  alerts[i].isSevere ? Codicons.error : Codicons.warning,
                  size: 12,
                  color: alerts[i].isSevere
                      ? AppColors.removed
                      : AppColors.caution,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    alerts[i].text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMemberRow(
    BuildContext context,
    OrchestratorMemberView member,
    Map<String, String> latestPostByMember,
  ) {
    final modelText = formatOrchestratorModelAndEffort(
      member.model,
      member.effort,
    );
    final modelLabel = modelText.isNotEmpty ? modelText : member.agentLabel;
    final activity = _memberActivitySummary(member, latestPostByMember);
    final counters = _memberCounters(member);
    final killed = member.status == OrchestratorLiveStatus.killed;
    final hasFailure =
        member.failure != null && member.failure!.trim().isNotEmpty;
    final canPause =
        !killed &&
        member.status == OrchestratorLiveStatus.working &&
        !member.paused;
    final canResume =
        !killed &&
        !canPause &&
        (member.paused ||
            (!member.taskDone &&
                (member.status == OrchestratorLiveStatus.stopped ||
                    member.status == OrchestratorLiveStatus.waiting)));

    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: ValueKey('orchestrator-member-${member.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _openMember(context, member),
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          enableHoverRim: false,
          showSelectedOutline: false,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          borderRadius: BorderRadius.zero,
          fallbackDecoration: hovered
              ? BoxDecoration(color: AppColors.bubbleHover)
              : null,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 520.0;
              final nameMaxW = (maxW * 0.22).clamp(46.0, 110.0);
              final modelMaxW = (maxW * 0.22).clamp(46.0, 120.0);
              return Row(
                children: [
                  PixelBeeAvatar(
                    name: member.name,
                    state: _beeStateOf(member),
                    width: 18,
                    height: 14,
                  ),
                  const SizedBox(width: 7),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: nameMaxW),
                    child: Text(
                      member.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: killed
                            ? AppColors.textFaint
                            : AppColors.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        decoration: killed ? TextDecoration.lineThrough : null,
                      ),
                    ),
                  ),
                  if (modelLabel.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: modelMaxW),
                      child: Text(
                        modelLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      activity,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: member.paused && !killed
                            ? AppColors.caution
                            : hasFailure
                            ? (member.failureIsQuota
                                  ? AppColors.caution
                                  : AppColors.removed)
                            : member.status == OrchestratorLiveStatus.working
                            ? AppColors.textMuted
                            : AppColors.textFaint,
                        fontSize: 11.5,
                        fontWeight: member.paused && !killed
                            ? FontWeight.w500
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  if (counters.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      counters,
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 10.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                  if (canPause) ...[
                    const SizedBox(width: 6),
                    _InlineMemberActionIcon(
                      key: ValueKey('orchestrator-member-pause-${member.name}'),
                      icon: Codicons.debugPause,
                      tooltip: '暂停 ${member.name}',
                      accentColor: AppColors.caution,
                      onTap: () => _handlePauseMember(member.name),
                    ),
                  ] else if (canResume) ...[
                    const SizedBox(width: 6),
                    _InlineMemberActionIcon(
                      key: ValueKey(
                        'orchestrator-member-resume-${member.name}',
                      ),
                      icon: Codicons.debugStart,
                      tooltip: '恢复 ${member.name}',
                      accentColor: AppColors.added,
                      onTap: () => _handleResumeMember(member.name),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Codicons.chevronRight,
                    size: 12,
                    color: hovered ? AppColors.textMuted : AppColors.textFaint,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildKilledToggle(int count) {
    final label = _showKilled ? '隐藏已终止 ($count)' : '显示已终止 ($count)';
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: const ValueKey('orchestrator-toggle-killed'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _showKilled = !_showKilled),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 5, 12, 3),
          child: Row(
            children: [
              Icon(
                _showKilled ? Codicons.chevronDown : Codicons.chevronRight,
                size: 11,
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: hovered ? AppColors.textMuted : AppColors.textFaint,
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
}

class _AlertEntry {
  const _AlertEntry({required this.text, required this.isSevere});
  final String text;
  final bool isSevere;
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.bubbleHover
                : hovered
                ? AppColors.bubbleHover.withValues(alpha: 0.55)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected ? AppColors.bubbleBorder() : Colors.transparent,
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppColors.textPrimary : AppColors.textMuted,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 4),
                Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? AppColors.textMuted : AppColors.textFaint,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactActionButton extends StatelessWidget {
  const _CompactActionButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.accentColor,
    required this.onTap,
    this.label,
  });

  final IconData icon;
  final String? label;
  final String tooltip;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: label == null ? 5 : 7,
              vertical: 2.5,
            ),
            decoration: BoxDecoration(
              color: hovered
                  ? accentColor.withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: hovered
                    ? accentColor.withValues(alpha: 0.45)
                    : AppColors.partBorder,
                width: 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 11.5,
                  color: hovered ? accentColor : AppColors.textMuted,
                ),
                if (label != null) ...[
                  const SizedBox(width: 3),
                  Text(
                    label!,
                    style: TextStyle(
                      color: hovered ? accentColor : AppColors.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InlineMemberActionIcon extends StatelessWidget {
  const _InlineMemberActionIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.accentColor,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered
                  ? accentColor.withValues(alpha: 0.16)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: hovered
                    ? accentColor.withValues(alpha: 0.45)
                    : Colors.transparent,
                width: 0.75,
              ),
            ),
            child: Icon(
              icon,
              size: 11.5,
              color: hovered ? accentColor : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
