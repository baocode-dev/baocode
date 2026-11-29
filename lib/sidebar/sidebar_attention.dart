import 'package:flutter/material.dart';

import '../chat/floating/floating_layer.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../icons/project_icon_view.dart';
import '../ide/ide_hover.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/svg_icons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/workspace.dart';
import 'sidebar.dart' show StatusIndicator, relativeTime;

/// How long an idle thread completed in this run stays in "Recently completed".
const sidebarAttentionRecentWindow = Duration(hours: 2);

/// Cold-start fallback window when no thread has completed yet in this run.
const sidebarAttentionColdStartWindow = Duration(hours: 24);

/// Maximum number of entries in "Recently completed".
const sidebarAttentionMaxRecent = 8;

/// Which bucket an entry falls into inside the attention popover.
enum AttentionBucket {
  /// Waiting on the user: approval, question, or a plan to start.
  needsInput,

  /// Finished unseen since the user last looked.
  unread,

  /// Recently completed and already idle.
  recentCompleted,
}

/// Specific reason shown on the row's subtitle.
enum AttentionReason { approval, question, plan, unread, completed }

@immutable
class AttentionEntry {
  const AttentionEntry({
    required this.thread,
    required this.bucket,
    required this.reason,
    required this.at,
  });

  final AgentThread thread;
  final AttentionBucket bucket;
  final AttentionReason reason;
  final DateTime at;
}

/// The snapshot rendered by the bell button and its popover.
@immutable
class SidebarAttentionSnapshot {
  const SidebarAttentionSnapshot({
    required this.needsAttention,
    required this.recentCompleted,
  });

  /// P0 ([AttentionBucket.needsInput]) followed by P1 ([AttentionBucket.unread]).
  final List<AttentionEntry> needsAttention;

  /// Idle threads recently completed, capped at [sidebarAttentionMaxRecent].
  final List<AttentionEntry> recentCompleted;

  bool get isEmpty => needsAttention.isEmpty && recentCompleted.isEmpty;

  bool get hasUnread =>
      needsAttention.any((entry) => entry.bucket == AttentionBucket.unread);

  /// The badge dot on the bell button: amber when any conversation waits on
  /// the user, accent when any is unread, null otherwise. Intentionally
  /// includes conversations currently visible on screen.
  ThreadStatus? get badge =>
      needsAttention.any((entry) => entry.bucket == AttentionBucket.needsInput)
      ? ThreadStatus.needsInput
      : hasUnread
      ? ThreadStatus.unread
      : null;
}

/// Collects and orders conversations for the sidebar attention popover across
/// all hosts (local + SSH). Each conversation appears at most once, in its
/// highest-priority bucket.
SidebarAttentionSnapshot collectSidebarAttention(
  Workspace workspace, {
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final needsInput = <AttentionEntry>[];
  final unread = <AttentionEntry>[];
  final runCompleted = <AttentionEntry>[];
  final idleCandidates = <AgentThread>[];

  for (final thread in workspace.threads) {
    if (thread.archived ||
        workspace.isHidden(thread.project) ||
        !workspace.listsInSidebar(thread) ||
        thread.untouched) {
      continue;
    }

    switch (thread.shownStatus) {
      case ThreadStatus.needsInput:
        needsInput.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.needsInput,
            reason: _needsInputReason(thread),
            at: thread.needsInputSince ?? thread.updatedAt,
          ),
        );
      case ThreadStatus.unread:
        unread.add(
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.unread,
            reason: AttentionReason.unread,
            at: thread.lastCompletedAt ?? thread.updatedAt,
          ),
        );
      case ThreadStatus.idle:
        idleCandidates.add(thread);
        final completedAt = thread.lastCompletedAt;
        if (completedAt != null &&
            clock.difference(completedAt) <= sidebarAttentionRecentWindow) {
          runCompleted.add(
            AttentionEntry(
              thread: thread,
              bucket: AttentionBucket.recentCompleted,
              reason: AttentionReason.completed,
              at: completedAt,
            ),
          );
        }
      case ThreadStatus.running:
        break;
    }
  }

  int newestFirst(AttentionEntry a, AttentionEntry b) => b.at.compareTo(a.at);
  needsInput.sort(newestFirst);
  unread.sort(newestFirst);

  final List<AttentionEntry> recent;
  if (runCompleted.isNotEmpty) {
    runCompleted.sort(newestFirst);
    recent = runCompleted.take(sidebarAttentionMaxRecent).toList();
  } else {
    // Cold-start fallback before any turn completes in this run.
    final fallback = <AttentionEntry>[
      for (final thread in idleCandidates)
        if (clock.difference(thread.updatedAt) <=
            sidebarAttentionColdStartWindow)
          AttentionEntry(
            thread: thread,
            bucket: AttentionBucket.recentCompleted,
            reason: AttentionReason.completed,
            at: thread.updatedAt,
          ),
    ]..sort(newestFirst);
    recent = fallback.take(sidebarAttentionMaxRecent).toList();
  }

  return SidebarAttentionSnapshot(
    needsAttention: [...needsInput, ...unread],
    recentCompleted: recent,
  );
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
/// listing conversations needing attention and recently completed.
class SidebarAttentionButton extends StatefulWidget {
  const SidebarAttentionButton({
    super.key,
    required this.workspace,
    required this.onSelect,
    this.surface,
    this.now,
  });

  final Workspace workspace;
  final ValueChanged<AgentThread> onSelect;

  /// Background color behind the button, used to outline the badge dot.
  final Color? surface;

  /// Optional clock override for deterministic tests.
  final DateTime Function()? now;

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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final clock = widget.now?.call() ?? DateTime.now();
    final snapshot = collectSidebarAttention(widget.workspace, now: clock);
    final badge = snapshot.badge;
    final dotBorder = widget.surface ?? AppColors.sidebarSurface;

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
        ),
        child: TapRegion(
          groupId: _tapRegion,
          child: IdeHover(
            message: l10n.sidebarAttentionTitle,
            excludeFromSemantics: true,
            child: Semantics(
              button: true,
              label: l10n.sidebarAttentionTitle,
              child: HoverBuilder(
                cursor: SystemMouseCursors.click,
                builder: (context, hovered) => GestureDetector(
                  key: sidebarAttentionButtonKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggle,
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: hovered || _open
                          ? themeColors['toolbar.hoverBackground']
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        AppIcon(
                          SvgIcons.bell,
                          size: 13,
                          color: hovered || _open
                              ? AppColors.text
                              : AppColors.textMuted,
                        ),
                        if (badge != null)
                          Positioned(
                            right: 1,
                            top: 1,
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
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Widget key for the open attention popover, useful for testing.
const sidebarAttentionPopoverKey = Key('sidebar-attention-popover');

class _AttentionPopover extends StatelessWidget {
  const _AttentionPopover({
    required this.workspace,
    required this.onSelect,
    this.now,
  });

  final Workspace workspace;
  final ValueChanged<AgentThread> onSelect;
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: workspace,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = themeColors;
        final clock = now?.call() ?? DateTime.now();
        final snapshot = collectSidebarAttention(workspace, now: clock);

        return Container(
          key: sidebarAttentionPopoverKey,
          width: 312,
          constraints: const BoxConstraints(maxHeight: 420),
          decoration: BoxDecoration(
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
          child: snapshot.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 20,
                  ),
                  child: Text(
                    l10n.sidebarAttentionEmpty,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (snapshot.needsAttention.isNotEmpty) ...[
                        _SectionHeader(
                          label: l10n.sidebarAttentionNeedsYou,
                          count: snapshot.needsAttention.length,
                          trailing: snapshot.hasUnread
                              ? _MarkAllReadButton(
                                  label: l10n.sidebarAttentionMarkAllRead,
                                  onTap: workspace.markAllUnreadSeen,
                                )
                              : null,
                        ),
                        for (final entry in snapshot.needsAttention)
                          _AttentionRow(
                            workspace: workspace,
                            entry: entry,
                            now: clock,
                            onTap: () => onSelect(entry.thread),
                          ),
                      ],
                      if (snapshot.needsAttention.isNotEmpty &&
                          snapshot.recentCompleted.isNotEmpty)
                        Container(
                          height: 1,
                          margin: const EdgeInsets.symmetric(
                            vertical: 4,
                            horizontal: 6,
                          ),
                          color: colors['menu.separatorBackground'],
                        ),
                      if (snapshot.recentCompleted.isNotEmpty) ...[
                        _SectionHeader(
                          label: l10n.sidebarAttentionRecentCompleted,
                        ),
                        for (final entry in snapshot.recentCompleted)
                          _AttentionRow(
                            workspace: workspace,
                            entry: entry,
                            now: clock,
                            onTap: () => onSelect(entry.thread),
                          ),
                      ],
                    ],
                  ),
                ),
        );
      },
    );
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
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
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

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label, this.count, this.trailing});

  final String label;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count == null ? label : '$label · $count',
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _AttentionRow extends StatefulWidget {
  const _AttentionRow({
    required this.workspace,
    required this.entry,
    required this.now,
    required this.onTap,
  });

  final Workspace workspace;
  final AttentionEntry entry;
  final DateTime now;
  final VoidCallback onTap;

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
    AttentionReason.completed => null,
  };

  Color _reasonColor() => switch (widget.entry.reason) {
    AttentionReason.approval ||
    AttentionReason.question ||
    AttentionReason.plan => StatusIndicator.needsInputColor,
    AttentionReason.unread => AppColors.accent,
    AttentionReason.completed => AppColors.textFaint,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = themeColors;
    final entry = widget.entry;
    final thread = entry.thread;
    final project = thread.project;
    final titleColor =
        colors[_hovered ? 'menu.selectionForeground' : 'menu.foreground'];
    final outline = _hovered ? colors.get('menu.selectionBorder') : null;
    final host = project.host;
    final hostLabel = host == null ? null : widget.workspace.hostLabel(host);
    final reason = _reasonLabel(l10n);
    final reasonColor = _reasonColor();
    final diff = thread.diff;
    final hasDot = entry.bucket != AttentionBucket.recentCompleted;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: _hovered
                ? colors['menu.selectionBackground']
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          foregroundDecoration: outline == null
              ? null
              : BoxDecoration(
                  border: Border.all(color: outline),
                  borderRadius: BorderRadius.circular(5),
                ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (hasDot) ...[
                    StatusIndicator(
                      entry.bucket == AttentionBucket.needsInput
                          ? ThreadStatus.needsInput
                          : ThreadStatus.unread,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      thread.localizedTitle(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontSize: 12.5,
                        fontWeight: hasDot ? FontWeight.w500 : FontWeight.w400,
                      ),
                    ),
                  ),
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
  }
}
