import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat/session_links.dart';
import '../chat/side_panel/side_panel_pages.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/markdown_view.dart';
import '../ide/ide_button.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'swarm_board.dart';
import 'swarm_launch_card.dart';
import 'swarm_runtime.dart';

enum _FeedFilter { all, updates, briefs }

/// The side panel's Swarm page: a structured team feed showing who is doing
/// what, collapsible assignment briefs, member filtering, and quick jumps into
/// each worker's conversation.
class SwarmPanel extends StatefulWidget {
  const SwarmPanel({super.key, required this.runtime, required this.host});

  final SwarmRuntime runtime;
  final SidePanelPageHost host;

  @override
  State<SwarmPanel> createState() => _SwarmPanelState();
}

class _SwarmPanelState extends State<SwarmPanel> {
  String? _swarmId;
  String? _selectedMember;
  String? _menuMember;
  _FeedFilter _filter = _FeedFilter.all;
  final Set<int> _expandedBriefs = {};
  final TextEditingController _bossController = TextEditingController();
  List<({KernelOption option, String? refusal})> _models = const [];

  @override
  void dispose() {
    _bossController.dispose();
    super.dispose();
  }

  void _syncSwarm(Swarm swarm) {
    if (_swarmId == swarm.id) {
      if (_selectedMember != null &&
          !swarm.board.members.containsKey(_selectedMember)) {
        _selectedMember = null;
      }
      if (_menuMember != null &&
          (swarm.board.members[_menuMember]?.killed ?? true)) {
        _menuMember = null;
      }
      return;
    }
    _swarmId = swarm.id;
    _selectedMember = null;
    _menuMember = null;
    _filter = _FeedFilter.all;
    _expandedBriefs.clear();
    _models = const [];
  }

  Future<void> _toggleWorkerMenu(Swarm swarm, String name) async {
    if (_menuMember == name) {
      setState(() => _menuMember = null);
      return;
    }
    setState(() => _menuMember = name);
    final options = await widget.runtime.workerModelOptions(swarm);
    if (!mounted || _swarmId != swarm.id) return;
    setState(() => _models = options);
  }

  void _togglePause(Swarm swarm, String name) => swarm.board.members[name]!.held
      ? widget.runtime.goOn(swarm, only: name)
      : widget.runtime.pause(swarm, name);

  void _submitBossPost(Swarm swarm) {
    final text = _bossController.text.trim();
    if (text.isEmpty) return;
    widget.runtime.postFromUser(swarm, text);
    _bossController.clear();
  }

  void _openMember(BuildContext context, AgentThread thread) {
    // Still on the swarm there, to go on from one to the next.
    widget.host.showBeside(thread.session);
    SessionLinks.of(context)?.open(SessionTools.idOf(thread));
  }

  void _toggleMember(String? name) {
    setState(() {
      _selectedMember = _selectedMember == name ? null : name;
    });
  }

  void _toggleBrief(int seq) {
    setState(() {
      if (!_expandedBriefs.remove(seq)) _expandedBriefs.add(seq);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.runtime, widget.runtime.workspace]),
    builder: (context, _) =>
        switch (widget.runtime.memberOf(widget.host.session.sessionId)) {
          // One named but never manned (and with no pending draft) is none.
          (final swarm, final member)
              when swarm.board.members.length > 1 || swarm.draft != null =>
            _shown(context, swarm, member),
          _ => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  context.l10n.swarmEmpty,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                    height: 1.6,
                  ),
                ),
              ),
            ),
          ),
        },
  );

  Widget _shown(BuildContext context, Swarm swarm, SwarmBoardMember here) {
    _syncSwarm(swarm);
    final board = swarm.board;
    if (board.members.length <= 1 &&
        swarm.draft != null &&
        !swarm.draft!.launched) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: SwarmLaunchCard(runtime: widget.runtime, swarm: swarm),
      );
    }
    final line = ColoredBox(color: AppColors.partBorder);
    final feed = _Feed(
      runtime: widget.runtime,
      swarm: swarm,
      here: here,
      selectedMember: _selectedMember,
      filter: _filter,
      expandedBriefs: _expandedBriefs,
      bossController: _bossController,
      onFilterChanged: (value) => setState(() => _filter = value),
      onSelectMember: (name) => setState(() => _selectedMember = name),
      onClearFilters: () => setState(() {
        _selectedMember = null;
        _filter = _FeedFilter.all;
      }),
      onToggleBrief: _toggleBrief,
      onOpen: (thread) => _openMember(context, thread),
      onSubmitBossPost: () => _submitBossPost(swarm),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
          child: _header(context, swarm),
        ),
        if (board.held) _heldBanner(context),
        SizedBox(height: 1, child: line),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth < 640
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _MemberRibbon(
                        runtime: widget.runtime,
                        swarm: swarm,
                        here: here,
                        selectedMember: _selectedMember,
                        menuMember: _menuMember,
                        models: _models,
                        onSelect: _toggleMember,
                        onOpen: (thread) => _openMember(context, thread),
                        onToggleMenu: (name) => _toggleWorkerMenu(swarm, name),
                        onSwitchModel: (name, option) {
                          widget.runtime.switchWorkerModel(swarm, name, option);
                          setState(() => _menuMember = null);
                        },
                        onTogglePause: (name) => _togglePause(swarm, name),
                        onKillWorker: (name) {
                          widget.runtime.kill(swarm, name);
                          setState(() => _menuMember = null);
                        },
                      ),
                      SizedBox(height: 1, child: line),
                      Expanded(child: feed),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 236,
                        child: _MembersRail(
                          runtime: widget.runtime,
                          swarm: swarm,
                          here: here,
                          selectedMember: _selectedMember,
                          menuMember: _menuMember,
                          models: _models,
                          onSelect: (name) =>
                              setState(() => _selectedMember = name),
                          onOpen: (thread) => _openMember(context, thread),
                          onToggleMenu: (name) =>
                              _toggleWorkerMenu(swarm, name),
                          onSwitchModel: (name, option) {
                            widget.runtime.switchWorkerModel(
                              swarm,
                              name,
                              option,
                            );
                            setState(() => _menuMember = null);
                          },
                          onTogglePause: (name) => _togglePause(swarm, name),
                          onKillWorker: (name) {
                            widget.runtime.kill(swarm, name);
                            setState(() => _menuMember = null);
                          },
                        ),
                      ),
                      SizedBox(width: 1, child: line),
                      Expanded(child: feed),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context, Swarm swarm) {
    final l10n = context.l10n;
    final board = swarm.board;
    final workers = board.liveWorkers.toList();
    final working = workers.where((member) => !member.asleep).length;
    final waiting = board.live
        .where((member) => widget.runtime.waitsOnUser(swarm, member.name))
        .length;
    final paused = workers.where((member) => member.held).length;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                board.title.isEmpty ? l10n.swarmUntitled : board.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    workers.isEmpty
                        ? l10n.swarmEnded
                        : l10n.swarmAlive(workers.length, working),
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  if (waiting > 0)
                    _TagPill(
                      label: l10n.swarmWaitingCount(waiting),
                      color: AppColors.caution,
                      icon: Codicons.warning,
                    ),
                  if (paused > 0)
                    _TagPill(
                      label: l10n.swarmPausedCount(paused),
                      color: AppColors.caution,
                      icon: Codicons.debugPause,
                    ),
                ],
              ),
            ],
          ),
        ),
        if (workers.isNotEmpty) ...[
          const SizedBox(width: 8),
          board.paused
              ? IdeButton(
                  label: l10n.swarmGoOn,
                  icon: Codicons.debugContinue,
                  onPressed: () => widget.runtime.goOn(swarm),
                )
              : IdeButton(
                  label: l10n.swarmStopAll,
                  icon: Codicons.debugStop,
                  secondary: true,
                  onPressed: () => widget.runtime.stopAll(swarm),
                ),
        ],
      ],
    );
  }

  Widget _heldBanner(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
    decoration: BoxDecoration(
      color: AppColors.caution.withValues(alpha: 0.12),
      border: Border(
        top: BorderSide(color: AppColors.caution.withValues(alpha: 0.28)),
      ),
    ),
    child: Row(
      children: [
        Icon(Codicons.warning, size: 14, color: AppColors.caution),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            context.l10n.swarmHeld,
            style: TextStyle(color: AppColors.caution, fontSize: 12),
          ),
        ),
      ],
    ),
  );
}

// =============================================================================
// Shared Member Helpers
// =============================================================================

(String, Color) _memberStatus(
  AppLocalizations l10n,
  SwarmRuntime runtime,
  Swarm swarm,
  SwarmBoardMember member,
  AgentThread? thread,
) => switch (member) {
  SwarmBoardMember(killed: true) => (l10n.swarmEnded, AppColors.textFaint),
  _ when thread == null => (l10n.swarmGone, AppColors.removed),
  SwarmBoardMember(held: true) => (l10n.swarmPaused, AppColors.caution),
  _ when runtime.waitsOnUser(swarm, member.name) => (
    l10n.swarmWaitsOnYou,
    AppColors.caution,
  ),
  SwarmBoardMember(asleep: false) => (l10n.swarmWorks, AppColors.added),
  SwarmBoardMember(failedOn: SwarmTurnEnd.outOfQuota) => (
    l10n.swarmOutOfQuota,
    AppColors.caution,
  ),
  SwarmBoardMember(failedOn: _?) => (l10n.swarmFailed, AppColors.removed),
  SwarmBoardMember(cutOff: true) => (l10n.swarmCutOff, AppColors.textMuted),
  _ => (l10n.swarmAsleep, AppColors.textFaint),
};

String _memberSubtitle(
  AppLocalizations l10n,
  SwarmBoardMember member,
  String does,
) => [
  does,
  // Without who serves it, there to tell models of one name apart.
  if (member.isCoordinator)
    l10n.swarmLead
  else
    ?member.model?.split(' · ').first,
].join(' · ');

Color _memberColor(String name) {
  if (name == SwarmBoard.coordinator) return AppColors.syntaxString;
  final palette = [
    AppColors.accent,
    AppColors.syntaxOption,
    AppColors.claude,
    AppColors.added,
    AppColors.syntaxCommand,
    AppColors.syntaxString,
  ];
  var hash = 0;
  for (final code in name.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

String _initials(String name) {
  final clean = name.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fff]'), '');
  if (clean.isEmpty) return '?';
  return clean.substring(0, math.min(2, clean.length)).toUpperCase();
}

// =============================================================================
// Wide Left Rail: Members + Filter + Quick Chat Jump
// =============================================================================

class _MembersRail extends StatelessWidget {
  const _MembersRail({
    required this.runtime,
    required this.swarm,
    required this.here,
    required this.selectedMember,
    required this.menuMember,
    required this.models,
    required this.onSelect,
    required this.onOpen,
    required this.onToggleMenu,
    required this.onSwitchModel,
    required this.onTogglePause,
    required this.onKillWorker,
  });

  final SwarmRuntime runtime;
  final Swarm swarm;
  final SwarmBoardMember here;
  final String? selectedMember, menuMember;
  final List<({KernelOption option, String? refusal})> models;
  final ValueChanged<String?> onSelect;
  final ValueChanged<AgentThread> onOpen;
  final ValueChanged<String> onToggleMenu;
  final void Function(String name, KernelOption option) onSwitchModel;
  final ValueChanged<String> onTogglePause, onKillWorker;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final board = swarm.board;
    final ended = [
      for (final member in board.members.values)
        if (member.killed) member,
    ];

    Widget memberTile(SwarmBoardMember member) {
      final thread = runtime.threadOf(swarm, member.name);
      final (does, dot) = _memberStatus(l10n, runtime, swarm, member, thread);
      final unread = board.unread(member.name);
      final waiting = !member.killed && runtime.waitsOnUser(swarm, member.name);
      final canOpen = thread != null && member != here;
      final canControl = !member.isCoordinator && !member.killed;
      final menuOpen = canControl && menuMember == member.name;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MemberTile(
            name: member.name,
            avatarColor: member.killed
                ? AppColors.textFaint
                : _memberColor(member.name),
            statusColor: dot,
            subtitle: _memberSubtitle(l10n, member, does),
            branch: member.branch,
            hereLabel: member == here ? l10n.swarmHere : null,
            unreadLabel: unread == 0 ? null : l10n.swarmUnread(unread),
            waiting: waiting,
            selected: selectedMember == member.name,
            muted: member.killed,
            tooltip: member.failure,
            openTooltip: l10n.swarmOpenChat,
            menuTooltip: l10n.swarmWorkerActions,
            menuOpen: menuOpen,
            onTap: () =>
                onSelect(selectedMember == member.name ? null : member.name),
            onOpen: canOpen ? () => onOpen(thread) : null,
            onToggleMenu: canControl ? () => onToggleMenu(member.name) : null,
          ),
          if (menuOpen)
            _WorkerControlDrawer(
              name: member.name,
              currentModel: member.model?.split(' · ').first,
              models: models,
              canSwitchModel: thread != null && !board.held,
              onSwitchModel: (option) => onSwitchModel(member.name, option),
              paused: member.held,
              onTogglePause: thread == null
                  ? null
                  : () => onTogglePause(member.name),
              onKill: () => onKillWorker(member.name),
            ),
        ],
      );
    }

    return ColoredBox(
      color: AppColors.background,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
            child: Row(
              children: [
                Text(
                  l10n.swarmMembers,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const Spacer(),
                Text(
                  '${board.members.length}',
                  style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
                ),
              ],
            ),
          ),
          _AllMembersTile(
            label: l10n.swarmAllMembers,
            postCount: board.posts.length,
            selected: selectedMember == null,
            onTap: () => onSelect(null),
          ),
          const SizedBox(height: 4),
          for (final member in board.live) memberTile(member),
          if (ended.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
              child: Text(
                l10n.swarmEndedGroup(ended.length),
                style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
              ),
            ),
            for (final member in ended) memberTile(member),
          ],
        ],
      ),
    );
  }
}

class _AllMembersTile extends StatelessWidget {
  const _AllMembersTile({
    required this.label,
    required this.postCount,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int postCount;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withValues(alpha: 0.14)
              : hovered
              ? AppColors.hover
              : null,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.32)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: AppColors.border),
              ),
              alignment: Alignment.center,
              child: Icon(
                Codicons.organization,
                size: 13,
                color: selected ? AppColors.accent : AppColors.textMuted,
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            Text(
              '$postCount',
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: 11,
                fontFamily: AppFonts.mono,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _MemberTile extends StatelessWidget {
  const _MemberTile({
    required this.name,
    required this.avatarColor,
    required this.statusColor,
    required this.subtitle,
    required this.selected,
    required this.muted,
    required this.waiting,
    required this.openTooltip,
    required this.menuTooltip,
    required this.menuOpen,
    required this.onTap,
    this.branch,
    this.hereLabel,
    this.unreadLabel,
    this.tooltip,
    this.onOpen,
    this.onToggleMenu,
  });

  final String name, subtitle, openTooltip, menuTooltip;
  final Color avatarColor, statusColor;
  final bool selected, muted, waiting, menuOpen;
  final String? branch, hereLabel, unreadLabel, tooltip;
  final VoidCallback onTap;
  final VoidCallback? onOpen, onToggleMenu;

  @override
  Widget build(BuildContext context) {
    final tile = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.14)
                : hovered
                ? AppColors.hover
                : null,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.32)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              _AvatarBadge(
                initials: _initials(name),
                color: avatarColor,
                statusColor: statusColor,
                ringColor: AppColors.background,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 5,
                      runSpacing: 3,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: muted
                                ? AppColors.textMuted
                                : AppColors.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (hereLabel case final hereLabel?)
                          _TagPill(label: hereLabel, color: AppColors.accent),
                        if (waiting)
                          Icon(
                            Codicons.warning,
                            size: 12,
                            color: AppColors.caution,
                          ),
                        if (unreadLabel case final unreadLabel?)
                          _TagPill(label: unreadLabel, color: AppColors.accent),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      branch == null ? subtitle : '$subtitle · $branch',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: waiting
                            ? AppColors.caution
                            : AppColors.textFaint,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (onToggleMenu case final onToggleMenu?) ...[
                const SizedBox(width: 2),
                _IconActionButton(
                  key: ValueKey('swarm-menu-$name'),
                  icon: Codicons.ellipsis,
                  tooltip: menuTooltip,
                  emphasized: hovered || menuOpen,
                  onPressed: onToggleMenu,
                ),
              ],
              if (onOpen case final onOpen?) ...[
                const SizedBox(width: 2),
                _IconActionButton(
                  key: ValueKey('swarm-open-$name'),
                  icon: Codicons.linkExternal,
                  tooltip: openTooltip,
                  emphasized: hovered || selected || waiting,
                  onPressed: onOpen,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return tooltip == null ? tile : Tooltip(message: tooltip, child: tile);
  }
}

class _AvatarBadge extends StatelessWidget {
  const _AvatarBadge({
    required this.initials,
    required this.color,
    required this.statusColor,
    required this.ringColor,
  });

  final String initials;
  final Color color, statusColor, ringColor;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 28,
    height: 28,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: color.withValues(alpha: 0.34)),
          ),
          alignment: Alignment.center,
          child: Text(
            initials,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              color: statusColor,
              shape: BoxShape.circle,
              border: Border.all(color: ringColor, width: 1.5),
            ),
          ),
        ),
      ],
    ),
  );
}

// =============================================================================
// Narrow Top Ribbon (< 640px): Horizontal Member Chips
// =============================================================================

class _MemberRibbon extends StatelessWidget {
  const _MemberRibbon({
    required this.runtime,
    required this.swarm,
    required this.here,
    required this.selectedMember,
    required this.menuMember,
    required this.models,
    required this.onSelect,
    required this.onOpen,
    required this.onToggleMenu,
    required this.onSwitchModel,
    required this.onTogglePause,
    required this.onKillWorker,
  });

  final SwarmRuntime runtime;
  final Swarm swarm;
  final SwarmBoardMember here;
  final String? selectedMember, menuMember;
  final List<({KernelOption option, String? refusal})> models;
  final ValueChanged<String?> onSelect;
  final ValueChanged<AgentThread> onOpen;
  final ValueChanged<String> onToggleMenu;
  final void Function(String name, KernelOption option) onSwitchModel;
  final ValueChanged<String> onTogglePause, onKillWorker;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final board = swarm.board;
    final members = [
      ...board.live,
      for (final member in board.members.values)
        if (member.killed) member,
    ];
    final active = selectedMember == null
        ? null
        : board.members[selectedMember];
    final activeThread = active == null
        ? null
        : runtime.threadOf(swarm, active.name);

    return ColoredBox(
      color: AppColors.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              children: [
                _RibbonChip(
                  label: l10n.swarmAllMembers,
                  selected: selectedMember == null,
                  onTap: () => onSelect(null),
                ),
                const SizedBox(width: 6),
                for (final member in members) ...[
                  Builder(
                    builder: (context) {
                      final thread = runtime.threadOf(swarm, member.name);
                      final (does, dot) = _memberStatus(
                        l10n,
                        runtime,
                        swarm,
                        member,
                        thread,
                      );
                      final subtitle = _memberSubtitle(l10n, member, does);
                      final unread = board.unread(member.name);
                      return Tooltip(
                        message: [
                          if (member == here) l10n.swarmHere,
                          subtitle,
                          ?member.failure,
                        ].join('\n'),
                        child: _RibbonChip(
                          label: member.name,
                          trailing: unread > 0 ? '$unread' : null,
                          dotColor: dot,
                          isHere: member == here,
                          muted: member.killed,
                          selected: selectedMember == member.name,
                          onTap: () => onSelect(member.name),
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          if (active != null)
            Builder(
              builder: (context) {
                final canControl = !active.isCoordinator && !active.killed;
                final menuOpen = canControl && menuMember == active.name;
                return Container(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _memberSubtitle(
                                l10n,
                                active,
                                _memberStatus(
                                  l10n,
                                  runtime,
                                  swarm,
                                  active,
                                  activeThread,
                                ).$1,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                          if (canControl) ...[
                            const SizedBox(width: 6),
                            _IconActionButton(
                              key: ValueKey('swarm-ribbon-menu-${active.name}'),
                              icon: Codicons.ellipsis,
                              tooltip: l10n.swarmWorkerActions,
                              emphasized: menuOpen,
                              onPressed: () => onToggleMenu(active.name),
                            ),
                          ],
                          if (activeThread != null && active != here) ...[
                            const SizedBox(width: 6),
                            _CompactAction(
                              label: l10n.swarmOpenChat,
                              icon: Codicons.linkExternal,
                              color: AppColors.accent,
                              onTap: () => onOpen(activeThread),
                            ),
                          ],
                        ],
                      ),
                      if (menuOpen)
                        _WorkerControlDrawer(
                          name: active.name,
                          currentModel: active.model?.split(' · ').first,
                          models: models,
                          canSwitchModel: activeThread != null && !board.held,
                          onSwitchModel: (option) =>
                              onSwitchModel(active.name, option),
                          paused: active.held,
                          onTogglePause: activeThread == null
                              ? null
                              : () => onTogglePause(active.name),
                          onKill: () => onKillWorker(active.name),
                        ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _RibbonChip extends StatelessWidget {
  const _RibbonChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.dotColor,
    this.trailing,
    this.isHere = false,
    this.muted = false,
  });

  final String label;
  final bool selected, isHere, muted;
  final VoidCallback onTap;
  final Color? dotColor;
  final String? trailing;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withValues(alpha: 0.15)
              : hovered
              ? AppColors.hover
              : AppColors.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? AppColors.accent.withValues(alpha: 0.45)
                : isHere
                ? AppColors.accent.withValues(alpha: 0.3)
                : AppColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dotColor case final dotColor?) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                color: muted
                    ? AppColors.textMuted
                    : selected
                    ? AppColors.textPrimary
                    : AppColors.text,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            if (trailing case final trailing?) ...[
              const SizedBox(width: 5),
              Text(
                trailing,
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

// =============================================================================
// Feed Pane: Filter Toolbar + Structured Cards & Collapsible Briefs
// =============================================================================

class _Feed extends StatelessWidget {
  const _Feed({
    required this.runtime,
    required this.swarm,
    required this.here,
    required this.selectedMember,
    required this.filter,
    required this.expandedBriefs,
    required this.bossController,
    required this.onFilterChanged,
    required this.onSelectMember,
    required this.onClearFilters,
    required this.onToggleBrief,
    required this.onOpen,
    required this.onSubmitBossPost,
  });

  final SwarmRuntime runtime;
  final Swarm swarm;
  final SwarmBoardMember here;
  final String? selectedMember;
  final _FeedFilter filter;
  final Set<int> expandedBriefs;
  final TextEditingController bossController;
  final ValueChanged<_FeedFilter> onFilterChanged;
  final ValueChanged<String?> onSelectMember;
  final VoidCallback onClearFilters;
  final ValueChanged<int> onToggleBrief;
  final ValueChanged<AgentThread> onOpen;
  final VoidCallback onSubmitBossPost;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final board = swarm.board;
    final allPosts = board.posts;
    final briefCount = allPosts.where((p) => p.isBrief).length;
    final updateCount = allPosts.length - briefCount;

    final visible = [
      for (final post in allPosts)
        if (_matches(board, post)) post,
    ];

    // Latest non-brief post per member so we only attach "waiting on you" CTA once.
    final latestUpdateByAgent = <String, int>{};
    for (final post in allPosts) {
      if (!post.isBrief) latestUpdateByAgent[post.agent] = post.seq;
    }

    final selectedThread = selectedMember == null
        ? null
        : runtime.threadOf(swarm, selectedMember!);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.partBorder)),
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  _FilterPill(
                    label: l10n.swarmFilterAll(allPosts.length),
                    active: filter == _FeedFilter.all,
                    onTap: () => onFilterChanged(_FeedFilter.all),
                  ),
                  _FilterPill(
                    label: l10n.swarmFilterUpdates(updateCount),
                    active: filter == _FeedFilter.updates,
                    onTap: () => onFilterChanged(_FeedFilter.updates),
                  ),
                  _FilterPill(
                    label: l10n.swarmFilterBriefs(briefCount),
                    active: filter == _FeedFilter.briefs,
                    onTap: () => onFilterChanged(_FeedFilter.briefs),
                  ),
                ],
              ),
              if (selectedMember case final selected?)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _FilterChipClear(
                      label: '@$selected',
                      onClear: () => onSelectMember(null),
                    ),
                    if (selectedThread != null && selected != here.name) ...[
                      const SizedBox(width: 6),
                      _CompactAction(
                        label: l10n.swarmOpenChat,
                        icon: Codicons.linkExternal,
                        color: AppColors.accent,
                        onTap: () => onOpen(selectedThread),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.swarmNoPostsFiltered,
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12.5,
                          ),
                        ),
                        const SizedBox(height: 10),
                        IdeButton(
                          label: l10n.swarmClearFilter,
                          secondary: true,
                          onPressed: onClearFilters,
                        ),
                      ],
                    ),
                  ),
                )
              : SelectionArea(
                  child: ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final post = visible[visible.length - 1 - index];
                      if (post.isBrief) {
                        return _BriefCard(
                          key: ValueKey(post.seq),
                          post: post,
                          targets: _briefTargets(board, post),
                          expanded: expandedBriefs.contains(post.seq),
                          onToggle: () => onToggleBrief(post.seq),
                          onSelectAgent: onSelectMember,
                        );
                      }
                      final waiting =
                          latestUpdateByAgent[post.agent] == post.seq &&
                          runtime.waitsOnUser(swarm, post.agent);
                      final authorThread = waiting
                          ? runtime.threadOf(swarm, post.agent)
                          : null;
                      return _PostCard(
                        key: ValueKey(post.seq),
                        post: post,
                        to: board.calledOn(post),
                        waiting: waiting,
                        onSelectAgent: onSelectMember,
                        onOpenAuthor:
                            authorThread != null && post.agent != here.name
                            ? () => onOpen(authorThread)
                            : null,
                      );
                    },
                  ),
                ),
        ),
        if (board.liveWorkers.isNotEmpty)
          _BossComposer(controller: bossController, onSubmit: onSubmitBossPost),
      ],
    );
  }

  bool _matches(SwarmBoard board, SwarmPost post) {
    if (filter == _FeedFilter.updates && post.isBrief) return false;
    if (filter == _FeedFilter.briefs && !post.isBrief) return false;
    if (selectedMember case final selected?) {
      if (post.agent == selected) return true;
      final targets = post.isBrief
          ? _briefTargets(board, post)
          : board.calledOn(post);
      return targets.contains(selected);
    }
    return true;
  }

  static List<String> _briefTargets(SwarmBoard board, SwarmPost post) {
    final match = _leadingMention.firstMatch(post.text);
    if (match != null) {
      final target = match.group(1)!;
      if (board.members.containsKey(target)) return [target];
    }
    return board.calledOn(post);
  }

  static final _leadingMention = RegExp(r'^\s*@([a-z0-9][a-z0-9_-]*)\b');
}

class _BriefCard extends StatelessWidget {
  const _BriefCard({
    super.key,
    required this.post,
    required this.targets,
    required this.expanded,
    required this.onToggle,
    required this.onSelectAgent,
  });

  final SwarmPost post;
  final List<String> targets;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<String?> onSelectAgent;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final senderColor = _memberColor(post.agent);
    final summary = _briefSummary(post.text);

    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggle,
              child: Container(
                padding: const EdgeInsets.fromLTRB(11, 8, 10, 8),
                decoration: BoxDecoration(
                  color: hovered ? AppColors.hover : null,
                  borderRadius: expanded
                      ? const BorderRadius.vertical(top: Radius.circular(7))
                      : BorderRadius.circular(7),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _TagPill(
                                label: l10n.swarmBrief,
                                color: AppColors.syntaxString,
                                icon: Codicons.tasklist,
                              ),
                              Text(
                                '#${post.seq}',
                                style: TextStyle(
                                  color: AppColors.textFaint,
                                  fontSize: 11.5,
                                  fontFamily: AppFonts.mono,
                                ),
                              ),
                              GestureDetector(
                                onTap: () => onSelectAgent(post.agent),
                                child: Text(
                                  post.agent,
                                  style: TextStyle(
                                    color: senderColor,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (targets.isNotEmpty) ...[
                                Text(
                                  '→',
                                  style: TextStyle(
                                    color: AppColors.textFaint,
                                    fontSize: 12,
                                  ),
                                ),
                                for (final target in targets)
                                  _MentionChip(
                                    name: target,
                                    onTap: () => onSelectAgent(target),
                                  ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _formatTime(post.at),
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 11.5,
                            fontFamily: AppFonts.mono,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              expanded
                                  ? l10n.swarmCollapseBrief
                                  : l10n.swarmExpandBrief,
                              style: TextStyle(
                                color: AppColors.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              expanded
                                  ? Codicons.chevronUp
                                  : Codicons.chevronDown,
                              size: 13,
                              color: AppColors.accent,
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (!expanded && summary.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, thickness: 1, color: AppColors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: MarkdownView(post.text),
            ),
          ],
        ],
      ),
    );
  }
}

class _PostCard extends StatelessWidget {
  const _PostCard({
    super.key,
    required this.post,
    required this.to,
    required this.waiting,
    required this.onSelectAgent,
    this.onOpenAuthor,
  });

  final SwarmPost post;
  final List<String> to;
  final bool waiting;
  final ValueChanged<String?> onSelectAgent;
  final VoidCallback? onOpenAuthor;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isUser = post.agent == SwarmBoard.user;
    final senderColor = isUser ? AppColors.accent : _memberColor(post.agent);
    final senderLabel = isUser ? l10n.swarmYou : post.agent;
    final accentBorder = waiting
        ? AppColors.caution.withValues(alpha: 0.45)
        : isUser
        ? AppColors.accent.withValues(alpha: 0.42)
        : post.isDone
        ? AppColors.added.withValues(alpha: 0.38)
        : AppColors.bubbleBorder();

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
      decoration: BoxDecoration(
        color: waiting
            ? AppColors.caution.withValues(alpha: 0.06)
            : isUser
            ? AppColors.accent.withValues(alpha: 0.07)
            : post.isDone
            ? AppColors.added.withValues(alpha: 0.05)
            : AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: accentBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '#${post.seq}',
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 11.5,
                        fontFamily: AppFonts.mono,
                      ),
                    ),
                    MouseRegion(
                      cursor: isUser
                          ? MouseCursor.defer
                          : SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: isUser ? null : () => onSelectAgent(post.agent),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              margin: const EdgeInsets.only(right: 5),
                              decoration: BoxDecoration(
                                color: senderColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            Text(
                              senderLabel,
                              style: TextStyle(
                                color: senderColor,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (to.isNotEmpty) ...[
                      Text(
                        '→',
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 12,
                        ),
                      ),
                      for (final target in to)
                        _MentionChip(
                          name: target,
                          onTap: target == 'all'
                              ? null
                              : () => onSelectAgent(target),
                        ),
                    ],
                    if (post.isDone)
                      _TagPill(
                        label: l10n.swarmDone,
                        color: AppColors.added,
                        icon: Codicons.passFilled,
                      ),
                    if (waiting)
                      _TagPill(
                        label: l10n.swarmWaitsOnYou,
                        color: AppColors.caution,
                        icon: Codicons.warning,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatTime(post.at),
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 11.5,
                  fontFamily: AppFonts.mono,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          MarkdownView(post.text),
          if (waiting && onOpenAuthor != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: _CompactAction(
                label: l10n.swarmOpenChat,
                icon: Codicons.linkExternal,
                color: AppColors.caution,
                onTap: onOpenAuthor!,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// =============================================================================
// Small Reusable Pieces
// =============================================================================

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.16)
              : hovered
              ? AppColors.hover
              : null,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? AppColors.textPrimary : AppColors.textMuted,
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    ),
  );
}

class _FilterChipClear extends StatelessWidget {
  const _FilterChipClear({required this.label, required this.onClear});

  final String label;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onClear,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: hovered ? 0.22 : 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: AppColors.accent.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                color: AppColors.accent,
                fontSize: 11.5,
                fontFamily: AppFonts.mono,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Codicons.close, size: 11, color: AppColors.accent),
          ],
        ),
      ),
    ),
  );
}

class _MentionChip extends StatelessWidget {
  const _MentionChip({required this.name, this.onTap});

  final String name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '@$name',
        style: TextStyle(
          color: AppColors.accent,
          fontSize: 11.5,
          fontFamily: AppFonts.mono,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    if (onTap == null) return chip;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: onTap, child: chip),
    );
  }
}

class _TagPill extends StatelessWidget {
  const _TagPill({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon case final icon?) ...[
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 3),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}

class _IconActionButton extends StatelessWidget {
  const _IconActionButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.emphasized,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final bool emphasized;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: hovered
                ? AppColors.accent.withValues(alpha: 0.18)
                : emphasized
                ? AppColors.accent.withValues(alpha: 0.1)
                : null,
            borderRadius: BorderRadius.circular(5),
          ),
          alignment: Alignment.center,
          child: Icon(
            icon,
            size: 13,
            color: hovered || emphasized
                ? AppColors.accent
                : AppColors.textFaint,
          ),
        ),
      ),
    ),
  );
}

class _WorkerControlDrawer extends StatelessWidget {
  const _WorkerControlDrawer({
    required this.name,
    required this.currentModel,
    required this.models,
    required this.canSwitchModel,
    required this.onSwitchModel,
    required this.paused,
    required this.onTogglePause,
    required this.onKill,
  });

  final String name;
  final String? currentModel;
  final List<({KernelOption option, String? refusal})> models;
  final bool canSwitchModel;
  final ValueChanged<KernelOption> onSwitchModel;
  final bool paused;
  final VoidCallback? onTogglePause;
  final VoidCallback onKill;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final allowed = [
      for (final m in models)
        if (m.refusal == null) m.option,
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(4, 2, 4, 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (canSwitchModel && allowed.isNotEmpty) ...[
            PopupMenuButton<KernelOption>(
              tooltip: '',
              padding: EdgeInsets.zero,
              color: AppColors.surfaceRaised,
              onSelected: onSwitchModel,
              itemBuilder: (context) => [
                for (final entry in models)
                  PopupMenuItem<KernelOption>(
                    value: entry.option,
                    enabled: entry.refusal == null,
                    height: 30,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.option.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: entry.refusal == null
                                  ? AppColors.textPrimary
                                  : AppColors.textFaint,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        if (entry.refusal != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            l10n.swarmDraftPolicyDenied,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        currentModel ?? l10n.swarmSwitchModel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                    Icon(
                      Codicons.chevronDown,
                      size: 11,
                      color: AppColors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 6,
            runSpacing: 6,
            children: [
              if (onTogglePause case final onTogglePause?)
                _CompactAction(
                  key: ValueKey('swarm-pause-$name'),
                  label: paused ? l10n.swarmGoOn : l10n.swarmPause,
                  icon: paused ? Codicons.debugContinue : Codicons.debugPause,
                  color: AppColors.accent,
                  onTap: onTogglePause,
                ),
              _CompactAction(
                key: ValueKey('swarm-kill-$name'),
                label: l10n.swarmEndWorker,
                icon: Codicons.trash,
                color: AppColors.removed,
                onTap: onKill,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BossComposer extends StatefulWidget {
  const _BossComposer({required this.controller, required this.onSubmit});

  final TextEditingController controller;
  final VoidCallback onSubmit;

  @override
  State<_BossComposer> createState() => _BossComposerState();
}

class _BossComposerState extends State<_BossComposer> {
  String? _error;

  void _submit() {
    try {
      widget.onSubmit();
      if (_error != null) setState(() => _error = null);
    } on SwarmRefusal catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
      decoration: BoxDecoration(
        color: AppColors.background,
        border: Border(top: BorderSide(color: AppColors.partBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('swarm-boss-input'),
              controller: widget.controller,
              onSubmitted: (_) => _submit(),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              style: TextStyle(color: AppColors.textPrimary, fontSize: 12),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.swarmBossInputHint,
                errorText: _error,
                errorMaxLines: 3,
                hintStyle: TextStyle(color: AppColors.textFaint, fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                filled: true,
                fillColor: AppColors.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(color: AppColors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(color: AppColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(color: AppColors.accent),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IdeButton(
            key: const ValueKey('swarm-boss-send'),
            label: l10n.swarmSend,
            icon: Codicons.send,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }
}

class _CompactAction extends StatelessWidget {
  const _CompactAction({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HoverBuilder(
    cursor: SystemMouseCursors.click,
    builder: (context, hovered) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: hovered ? 0.22 : 0.13),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.34)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            Icon(icon, size: 12, color: color),
          ],
        ),
      ),
    ),
  );
}

/// Short plain-text preview for a collapsed brief card.
String _briefSummary(String raw) {
  final stripped = raw
      .replaceFirst(RegExp(r'^\s*@[a-z0-9][a-z0-9_-]*\s*'), '')
      .replaceAll(RegExp(r'(^|\n)\s*(?:#{1,6}\s+|[-*•]\s+|\d+\.\s+)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return stripped;
}

/// [at] in short: its time today, else its day too.
String _formatTime(DateTime at) {
  String two(int n) => '$n'.padLeft(2, '0');
  final time = '${two(at.hour)}:${two(at.minute)}';
  return DateUtils.isSameDay(at, DateTime.now())
      ? time
      : '${at.month}/${at.day} $time';
}
