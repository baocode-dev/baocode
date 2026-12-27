import 'package:flutter/material.dart';

import '../chat/session_links.dart';
import '../chat/side_panel/side_panel_pages.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/markdown_view.dart';
import '../ide/ide_button.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../workspace/session_tools.dart';
import '../workspace/workspace.dart';
import 'swarm_board.dart';
import 'swarm_runtime.dart';

/// The side panel's Swarm page: the swarm its conversation is in, as the
/// lead or a worker of it: who does what, and what was said on the board.
/// How to start one where there is none.
class SwarmPanel extends StatelessWidget {
  const SwarmPanel({super.key, required this.runtime, required this.host});

  final SwarmRuntime runtime;
  final SidePanelPageHost host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([runtime, runtime.workspace]),
    builder: (context, _) => switch (runtime.memberOf(host.session.sessionId)) {
      // One named but never manned is none.
      (final swarm, final member) when swarm.board.members.length > 1 => _shown(
        context,
        swarm,
        member,
      ),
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
    final members = _Members(
      runtime: runtime,
      swarm: swarm,
      here: here,
      onOpen: (thread) {
        // Still on the swarm there, to go on from one to the next.
        host.showBeside(thread.session);
        SessionLinks.of(context)?.open(SessionTools.idOf(thread));
      },
    );
    final feed = _Feed(swarm);
    final line = ColoredBox(color: AppColors.partBorder);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
          child: _header(context, swarm),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth < 720
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(child: members),
                      SizedBox(height: 1, child: line),
                      Expanded(flex: 2, child: feed),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: 260, child: members),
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
    final workers = board.liveWorkers;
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
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                board.held
                    ? l10n.swarmHeld
                    : workers.isEmpty
                    ? l10n.swarmEnded
                    : l10n.swarmAlive(
                        workers.length,
                        workers.where((member) => !member.asleep).length,
                      ),
                style: TextStyle(
                  color: board.held ? AppColors.caution : AppColors.textFaint,
                  fontSize: 12,
                ),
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
                  onPressed: () => runtime.goOn(swarm),
                )
              : IdeButton(
                  label: l10n.swarmStopAll,
                  icon: Codicons.debugStop,
                  secondary: true,
                  onPressed: () => runtime.stopAll(swarm),
                ),
        ],
      ],
    );
  }
}

class _Members extends StatelessWidget {
  const _Members({
    required this.runtime,
    required this.swarm,
    required this.here,
    required this.onOpen,
  });

  final SwarmRuntime runtime;
  final Swarm swarm;

  /// The one whose conversation this is beside.
  final SwarmBoardMember here;
  final ValueChanged<AgentThread> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final board = swarm.board;
    final ended = [
      for (final member in board.members.values)
        if (member.killed) member,
    ];
    Widget row(SwarmBoardMember member) {
      final thread = runtime.threadOf(swarm, member.name);
      final (does, color) = _does(l10n, member, thread);
      final unread = board.unread(member.name);
      return _Row(
        dot: color,
        title: member.name,
        note: member == here ? l10n.swarmHere : null,
        subtitle: [
          does,
          // Without who serves it, there to tell models of one name apart.
          if (member.isCoordinator)
            l10n.swarmLead
          else
            ?member.model?.split(' · ').first,
        ].join(' · '),
        // Why, in the words its lead was told.
        tooltip: member.failure,
        trailing: unread == 0 ? null : l10n.swarmUnread(unread),
        onTap: thread == null || member == here ? null : () => onOpen(thread),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      shrinkWrap: true,
      children: [
        _GroupLabel(l10n.swarmMembers),
        for (final member in board.live) row(member),
        if (ended.isNotEmpty) ...[
          _GroupLabel(l10n.swarmEndedGroup(ended.length)),
          for (final member in ended) row(member),
        ],
      ],
    );
  }

  (String, Color) _does(
    AppLocalizations l10n,
    SwarmBoardMember member,
    AgentThread? thread,
  ) => switch (member) {
    SwarmBoardMember(killed: true) => (l10n.swarmEnded, AppColors.textFaint),
    _ when thread == null => (l10n.swarmGone, AppColors.removed),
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
}

/// The posts, the newest at the bottom, where it opens.
class _Feed extends StatelessWidget {
  const _Feed(this.swarm);

  final Swarm swarm;

  @override
  Widget build(BuildContext context) {
    final posts = swarm.board.posts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: _GroupLabel(context.l10n.swarmBoard),
        ),
        Expanded(
          child: SelectionArea(
            child: ListView.builder(
              reverse: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              itemCount: posts.length,
              itemBuilder: (context, index) =>
                  _post(context, posts[posts.length - 1 - index]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _post(BuildContext context, SwarmPost post) {
    final to = post.isBrief ? const <String>[] : swarm.board.calledOn(post);
    final muted = TextStyle(color: AppColors.textFaint, fontSize: 12);
    return Padding(
      key: ValueKey(post.seq),
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '#${post.seq}  ', style: muted),
                      TextSpan(
                        text: post.agent,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (post.isBrief)
                        TextSpan(
                          text: '  ${context.l10n.swarmBrief}',
                          style: muted,
                        ),
                      if (to.isNotEmpty)
                        TextSpan(text: '  → ${to.join(', ')}', style: muted),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(_when(post.at), style: muted),
            ],
          ),
          const SizedBox(height: 4),
          MarkdownView(post.text),
        ],
      ),
    );
  }

  /// [at] in short: its time today, else its day too.
  static String _when(DateTime at) {
    String two(int n) => '$n'.padLeft(2, '0');
    final time = '${two(at.hour)}:${two(at.minute)}';
    return DateUtils.isSameDay(at, DateTime.now())
        ? time
        : '${at.month}/${at.day} $time';
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
    child: Text(
      label,
      style: TextStyle(color: AppColors.textMuted, fontSize: 12),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.dot,
    required this.title,
    required this.subtitle,
    this.note,
    this.trailing,
    this.tooltip,
    this.onTap,
  });

  final Color dot;
  final String title, subtitle;
  final String? note, trailing, tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final faint = TextStyle(color: AppColors.textFaint, fontSize: 12);
    final row = HoverBuilder(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
          decoration: BoxDecoration(
            color: hovered && onTap != null ? AppColors.hover : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: title,
                        style: TextStyle(color: AppColors.text, fontSize: 13),
                        children: [
                          if (note case final note?)
                            TextSpan(text: '  $note', style: faint),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: faint,
                    ),
                  ],
                ),
              ),
              if (trailing case final trailing?)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    trailing,
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return tooltip == null ? row : Tooltip(message: tooltip, child: row);
  }
}
