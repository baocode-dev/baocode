import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../swarm/swarm_model.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import 'interaction_panel.dart';
import 'panel_card.dart' show DockAction, DockRadius;

/// Remembers the `(swarmId, headSeq)` last dismissed for each conversation so
/// switching away and back does not resurface the same stall alert, while a
/// later stall after new board activity still alerts.
final Expando<({String swarmId, int headSeq})> _dismissedSwarmStalls = Expando(
  'dismissed swarm stalls',
);

/// Builds a targeted prompt to wake a stalled swarm's coordinator.
String swarmStallResumePrompt(SwarmStall stall) {
  final primary = stall.primaryMember;
  return switch (stall.kind) {
    SwarmStallKind.unansweredMention => () {
      final mentions = stall.members.map((m) => '@$m').join(', ');
      final seq = stall.refSeq ?? 0;
      return 'The swarm appears stalled: $mentions did not reply to #$seq and all members are waiting. '
          'Please read the latest board posts and wake @$primary (or the next owner) to proceed or conclude.';
    }(),
    SwarmStallKind.unreadByCoordinator =>
      'The swarm appears stalled: there are ${stall.unreadCount} unread board post(s) through #${stall.refSeq ?? 0} while all members are waiting. '
          'Please read the board and either assign the next step or summarize the final result.',
    SwarmStallKind.explicitStall =>
      'The swarm monitor reported a stall at #${stall.refSeq ?? 0}. '
          'Please read the board and unblock the swarm.',
    SwarmStallKind.memberFailed when stall.isQuota =>
      'The swarm appears stalled because @$primary ran out of quota. '
          'Please check swarm status, switch @$primary to an available model, and resume the swarm.',
    SwarmStallKind.memberFailed =>
      'The swarm appears stalled because @$primary stopped with an error. '
          'Please check swarm status, recover or reassign @$primary\'s work, and resume the swarm.',
  };
}

/// Warning banner over the composer when an Antigravity native swarm has
/// deadlocked or parked mid-task with every live member waiting.
class SwarmStallBanner extends StatefulWidget {
  const SwarmStallBanner({
    super.key,
    required this.swarm,
    required this.canSend,
    required this.onResume,
    this.stateKey,
    this.gracePeriod = SwarmSnapshot.defaultStallGracePeriod,
    this.clock,
  });

  final SwarmSnapshot swarm;
  final bool canSend;
  final ValueChanged<String> onResume;

  /// Conversation object used to remember dismissal across pane switches.
  final Object? stateKey;

  /// Quiet period after the latest board timestamp before showing inferred
  /// stall warnings.
  final Duration gracePeriod;

  /// Clock override for deterministic tests; defaults to [DateTime.now].
  final DateTime Function()? clock;

  /// Returns `true` when the banner should be mounted for [swarm]. It stays
  /// invisible until [SwarmSnapshot.stallAt] crosses its grace period.
  static bool shows(SwarmSnapshot? swarm, {required bool isRunning}) =>
      !isRunning &&
      swarm != null &&
      swarm.stallAt(gracePeriod: Duration.zero) != null;

  @override
  State<SwarmStallBanner> createState() => _SwarmStallBannerState();
}

class _SwarmStallBannerState extends State<SwarmStallBanner> {
  bool _dismissed = false;
  bool _resuming = false;
  Timer? _graceTimer;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  bool _isDismissedForCurrent() {
    final saved = switch (widget.stateKey) {
      final key? => _dismissedSwarmStalls[key],
      null => null,
    };
    return saved != null &&
        saved.swarmId == widget.swarm.swarmId &&
        saved.headSeq == widget.swarm.headSeq;
  }

  void _syncDismissed() {
    _dismissed = _isDismissedForCurrent();
  }

  void _scheduleGraceCheck() {
    _graceTimer?.cancel();
    _graceTimer = null;
    if (_dismissed || widget.gracePeriod <= Duration.zero) return;
    final now = _now();
    if (widget.swarm.stallAt(now: now, gracePeriod: widget.gracePeriod) !=
        null) {
      return;
    }
    final latestTime = widget.swarm.latestMessageTime;
    if (latestTime == null) return;
    final remaining = widget.gracePeriod - now.difference(latestTime);
    if (remaining <= Duration.zero) return;
    _graceTimer = Timer(remaining, () {
      _graceTimer = null;
      if (mounted) setState(() {});
    });
  }

  void _dismiss() {
    _graceTimer?.cancel();
    _graceTimer = null;
    if (widget.stateKey case final key?) {
      _dismissedSwarmStalls[key] = (
        swarmId: widget.swarm.swarmId,
        headSeq: widget.swarm.headSeq,
      );
    }
    setState(() => _dismissed = true);
  }

  void _resume(SwarmStall stall) {
    if (_resuming || !widget.canSend) return;
    setState(() => _resuming = true);
    widget.onResume(swarmStallResumePrompt(stall));
  }

  @override
  void initState() {
    super.initState();
    _syncDismissed();
    _scheduleGraceCheck();
  }

  @override
  void didUpdateWidget(SwarmStallBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    final targetChanged =
        !identical(oldWidget.stateKey, widget.stateKey) ||
        oldWidget.swarm.swarmId != widget.swarm.swarmId ||
        oldWidget.swarm.headSeq != widget.swarm.headSeq;
    if (targetChanged) {
      _syncDismissed();
      _resuming = false;
    } else if (!oldWidget.canSend && widget.canSend) {
      _resuming = false;
    }
    if (targetChanged ||
        oldWidget.swarm.messages.length != widget.swarm.messages.length ||
        oldWidget.gracePeriod != widget.gracePeriod ||
        oldWidget.clock != widget.clock) {
      _scheduleGraceCheck();
    }
  }

  @override
  void dispose() {
    _graceTimer?.cancel();
    super.dispose();
  }

  static String _formatMembers(List<String> members) {
    if (members.isEmpty) return '@worker';
    if (members.length <= 2) {
      return members.map((m) => '@$m').join(', ');
    }
    return '@${members[0]}, @${members[1]} +${members.length - 2}';
  }

  static String _message(AppLocalizations l10n, SwarmStall stall) =>
      switch (stall.kind) {
        SwarmStallKind.unansweredMention => l10n.swarmStallUnanswered(
          _formatMembers(stall.members),
          stall.refSeq ?? 0,
        ),
        SwarmStallKind.unreadByCoordinator => l10n.swarmStallUnread(
          stall.unreadCount,
        ),
        SwarmStallKind.explicitStall => l10n.swarmStallReported(
          stall.refSeq ?? 0,
        ),
        SwarmStallKind.memberFailed when stall.isQuota =>
          l10n.swarmStallMemberQuota(stall.primaryMember ?? 'worker'),
        SwarmStallKind.memberFailed => l10n.swarmStallMemberFailed(
          stall.primaryMember ?? 'worker',
        ),
      };

  @override
  Widget build(BuildContext context) {
    final stall = widget.swarm.stallAt(
      now: _now(),
      gracePeriod: widget.gracePeriod,
    );
    if (stall == null || _dismissed) return const SizedBox.shrink();
    final l10n = context.l10n;
    final caution = AppColors.caution;
    final borderRadius = BorderRadius.circular(DockRadius.interactive);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: const ValueKey('swarm-stall-banner'),
        decoration: BoxDecoration(
          color: caution.withValues(alpha: .08),
          borderRadius: borderRadius,
          border: Border.all(color: caution.withValues(alpha: .35)),
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: DockAction.headerRowMinHeight,
              ),
              child: Row(
                children: [
                  Icon(Codicons.warning, size: 15, color: caution),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _message(l10n, stall),
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: DockAction.fontSize,
                      ),
                    ),
                  ),
                  PanelButton(label: l10n.swarmStallDismiss, onTap: _dismiss),
                  const SizedBox(width: 6),
                  PanelButton(
                    label: l10n.swarmStallResume,
                    primary: true,
                    onTap: widget.canSend && !_resuming
                        ? () => _resume(stall)
                        : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
