import 'dart:math' as math;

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
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/workspace.dart';
import 'sidebar.dart' show StatusIndicator, relativeTime;

/// How long an idle thread completed in this run gets the live-completion boost.
const sidebarAttentionRecentWindow = Duration(hours: 2);

/// Window for idle unpinned threads to appear based on their last update time.
const sidebarAttentionColdStartWindow = Duration(hours: 24);

/// Maximum number of non-active (pinned-idle / recently completed) entries.
const sidebarAttentionMaxRecent = 8;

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

  /// Actively streaming or running background tasks.
  running,

  /// Pinned by the user and currently idle.
  pinned,

  /// Recently completed or active and currently idle.
  recentCompleted,
}

/// Specific reason shown on the row's subtitle badge.
enum AttentionReason { approval, question, plan, unread, running, completed }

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
      bucket == AttentionBucket.running;
}

/// The snapshot rendered by the bell button and its popover.
@immutable
class SidebarAttentionSnapshot {
  const SidebarAttentionSnapshot({required this.entries});

  /// All selected conversations in descending rank order.
  final List<AttentionEntry> entries;

  bool get isEmpty => entries.isEmpty;

  bool get hasUnread =>
      entries.any((entry) => entry.bucket == AttentionBucket.unread);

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
}) {
  final clock = now ?? DateTime.now();
  final active = <AttentionEntry>[];
  final passive = <AttentionEntry>[];

  for (final thread in workspace.threads) {
    if (thread.archived ||
        workspace.isHidden(thread.project) ||
        !workspace.listsInSidebar(thread) ||
        thread.untouched) {
      continue;
    }

    final pinned = thread.pinned;
    final boosts =
        (pinned ? _boostPinnedThread : 0.0) +
        (workspace.isPinnedProject(thread.project)
            ? _boostPinnedProject
            : 0.0) +
        (thread.diff != null ? _boostPendingDiff : 0.0);

    switch (thread.shownStatus) {
      case ThreadStatus.needsInput:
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
      case ThreadStatus.unread:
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
      case ThreadStatus.running:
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
      case ThreadStatus.idle:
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
  final combined = [...active, ...passive.take(sidebarAttentionMaxRecent)]
    ..sort(_compareEntries);

  return SidebarAttentionSnapshot(entries: combined);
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
                builder: (context, hovered) {
                  final style = ThemeSurfaceStyle.current;
                  final iconStack = Stack(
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
                  );
                  return GestureDetector(
                    key: sidebarAttentionButtonKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggle,
                    child: style != null
                        ? OpticalControlSurface(
                            tier: OpticalControlTier.ghost,
                            hovered: hovered,
                            selected: _open,
                            width: 20,
                            height: 20,
                            borderRadius: BorderRadius.circular(5),
                            child: iconStack,
                          )
                        : Container(
                            width: 20,
                            height: 20,
                            decoration: BoxDecoration(
                              color: hovered || _open
                                  ? themeColors['toolbar.hoverBackground']
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: iconStack,
                          ),
                  );
                },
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

        final body = snapshot.isEmpty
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
                    if (snapshot.hasUnread)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 2, 4, 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            _MarkAllReadButton(
                              label: l10n.sidebarAttentionMarkAllRead,
                              onTap: workspace.markAllUnreadSeen,
                            ),
                          ],
                        ),
                      ),
                    for (final entry in snapshot.entries)
                      _AttentionRow(
                        workspace: workspace,
                        entry: entry,
                        now: clock,
                        onTap: () => onSelect(entry.thread),
                      ),
                  ],
                ),
              );
        return KeyedSubtree(
          key: sidebarAttentionPopoverKey,
          child: OpticalDialogSurface.wrap(
            width: 312,
            constraints: const BoxConstraints(maxHeight: 420),
            borderRadius: BorderRadius.circular(10),
            blurSigma: 18,
            showTopAura: false,
            fallback: (child) => Container(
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
              child: child,
            ),
            child: body,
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
      builder: (context, hovered) {
        final style = ThemeSurfaceStyle.current;
        final text = Text(
          label,
          style: TextStyle(
            color: hovered ? AppColors.text : AppColors.textMuted,
            fontSize: 11,
          ),
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: style != null
              ? OpticalControlSurface(
                  tier: OpticalControlTier.ghost,
                  hovered: hovered,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  borderRadius: BorderRadius.circular(4),
                  child: text,
                )
              : Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: hovered
                        ? themeColors['toolbar.hoverBackground']
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: text,
                ),
        );
      },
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
    AttentionReason.running => l10n.sidebarRunning,
    AttentionReason.completed => null,
  };

  Color _reasonColor() => switch (widget.entry.reason) {
    AttentionReason.approval ||
    AttentionReason.question ||
    AttentionReason.plan => StatusIndicator.needsInputColor,
    AttentionReason.unread => AppColors.accent,
    AttentionReason.running => AppColors.textMuted,
    AttentionReason.completed => AppColors.textFaint,
  };

  Widget? _leadingIndicator() => switch (widget.entry.bucket) {
    AttentionBucket.needsInput => const StatusIndicator(
      ThreadStatus.needsInput,
    ),
    AttentionBucket.unread => const StatusIndicator(ThreadStatus.unread),
    AttentionBucket.running => const StatusIndicator(ThreadStatus.running),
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
    final titleColor =
        colors[_hovered ? 'menu.selectionForeground' : 'menu.foreground'];
    final outline = _hovered ? colors.get('menu.selectionBorder') : null;
    final host = project.host;
    final hostLabel = host == null ? null : widget.workspace.hostLabel(host);
    final reason = _reasonLabel(l10n);
    final reasonColor = _reasonColor();
    final diff = thread.diff;
    final leading = _leadingIndicator();
    final emphasized = entry.isActive || entry.pinned;
    final showInlinePin = entry.pinned && entry.isActive;

    final style = ThemeSurfaceStyle.current;
    final rowContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (leading != null) ...[leading, const SizedBox(width: 6)],
            Expanded(
              child: Text(
                thread.localizedTitle(l10n),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: titleColor,
                  fontSize: 12.5,
                  fontWeight: emphasized ? FontWeight.w500 : FontWeight.w400,
                ),
              ),
            ),
            if (showInlinePin) ...[
              const SizedBox(width: 4),
              Icon(Icons.push_pin, size: 10.5, color: AppColors.textFaint),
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
                    fallback: widget.workspace.workspaceOf(project) != null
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
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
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
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: style != null
            ? OpticalControlSurface(
                tier: OpticalControlTier.row,
                hovered: _hovered,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                borderRadius: BorderRadius.circular(6),
                child: rowContent,
              )
            : Container(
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
                child: rowContent,
              ),
      ),
    );
  }
}
