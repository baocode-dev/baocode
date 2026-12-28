import 'dart:async';

import 'package:flutter/material.dart';

import '../../chat/panels/context_usage_panel.dart' show resetsIn;
import '../../chat/panels/interaction_panel.dart' show PanelButton;
import '../../chat/panels/panel_card.dart' show DockAction, DockRadius;
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_board.dart';

/// Compact warning banner shown above the composer when the orchestrator
/// coordinator's latest turn ended due to a quota/rate-limit error or an
/// authentication/login failure.
///
/// Mirrors [SwarmStallBanner]'s compact visual grammar and intentionally avoids
/// auto-switching the user's model: it surfaces who stopped, why, and any
/// parsed reset time, with manual switch-model and retry actions.
class OrchestratorCoordinatorBlockedBanner extends StatefulWidget {
  const OrchestratorCoordinatorBlockedBanner({
    super.key,
    required this.block,
    required this.canSend,
    required this.onRetry,
    this.onSwitchModel,
    this.clock,
  });

  final OrchestratorCoordinatorBlock block;
  final bool canSend;
  final VoidCallback onRetry;
  final VoidCallback? onSwitchModel;

  /// Clock override for deterministic tests; defaults to [DateTime.now].
  final DateTime Function()? clock;

  /// Returns `true` when the banner should be mounted for [snapshot].
  static bool shows(
    OrchestratorSnapshot? snapshot, {
    required bool isRunning,
  }) =>
      !isRunning &&
      snapshot != null &&
      !snapshot.closed &&
      !snapshot.coordinatorPaused &&
      snapshot.coordinatorBlock != null;

  @override
  State<OrchestratorCoordinatorBlockedBanner> createState() =>
      _OrchestratorCoordinatorBlockedBannerState();
}

class _OrchestratorCoordinatorBlockedBannerState
    extends State<OrchestratorCoordinatorBlockedBanner> {
  Timer? _resetTimer;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  void _scheduleResetRefresh() {
    _resetTimer?.cancel();
    _resetTimer = null;
    final resetsAt = widget.block.resetsAt;
    if (resetsAt == null) return;
    final remaining = resetsAt.difference(_now());
    if (remaining <= Duration.zero) return;
    _resetTimer = Timer(remaining, () {
      _resetTimer = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _scheduleResetRefresh();
  }

  @override
  void didUpdateWidget(OrchestratorCoordinatorBlockedBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.block != widget.block || oldWidget.clock != widget.clock) {
      _scheduleResetRefresh();
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  String _title(AppLocalizations l10n) {
    final block = widget.block;
    if (block.isAuth) {
      return l10n.orchestratorCoordinatorBlockedAuth;
    }
    final now = _now();
    final resetsAt = block.resetsAt;
    if (resetsAt != null && resetsAt.isAfter(now)) {
      return l10n.orchestratorCoordinatorBlockedQuotaWithReset(
        resetsIn(resetsAt, now: now, l10n: l10n),
      );
    }
    return l10n.orchestratorCoordinatorBlockedQuota;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isAuth = widget.block.isAuth;
    final accent = isAuth ? AppColors.removed : AppColors.caution;
    final borderRadius = BorderRadius.circular(DockRadius.interactive);
    final reason = widget.block.reason.trim();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: const ValueKey('orchestrator-coordinator-blocked-banner'),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: .08),
          borderRadius: borderRadius,
          border: Border.all(color: accent.withValues(alpha: .35)),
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
                  Icon(
                    isAuth ? Codicons.error : Codicons.warning,
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _title(l10n),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: DockAction.fontSize,
                          ),
                        ),
                        if (reason.isNotEmpty)
                          Text(
                            reason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (widget.onSwitchModel case final onSwitchModel?) ...[
                    const SizedBox(width: 8),
                    PanelButton(
                      label: l10n.orchestratorCoordinatorSwitchModel,
                      onTap: onSwitchModel,
                    ),
                  ],
                  const SizedBox(width: 6),
                  PanelButton(
                    label: l10n.orchestratorCoordinatorRetry,
                    primary: true,
                    onTap: widget.canSend ? widget.onRetry : null,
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
