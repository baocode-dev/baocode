import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../usage/usage_prices.dart';
import '../../usage/usage_query.dart';
import '../chat_models.dart';
import '../message_times.dart';
import 'agent_step.dart';
import 'copy_button.dart';
import 'hover_builder.dart';
import 'message_time.dart';
import 'reply_image.dart';
import 'rolling_text.dart';
import '../selection/chat_selection.dart';

/// Lucide's icons the footer uses.
const _zapIcon = 'assets/icons/lucide-zap.svg';
const _arrowDownIcon = 'assets/icons/lucide-arrow-down.svg';
const _forkIcon = 'assets/icons/lucide-split.svg';

/// Whether the turn under way has its line of figures (`chat.liveTurnStats`),
/// on unless set to false. A finished turn's figures always show.
abstract final class LiveTurnStatsSetting {
  static const settingKey = 'chat.liveTurnStats';

  /// Written when off; on, the setting is left out.
  static const off = false;

  /// On unless set to false.
  static bool enabled(Object? setting) => setting != false;

  /// The setting as it is now, and what tells it changed; main() points
  /// them at settings.json.
  static bool Function() current = () => true;
  static Listenable? changes;
}

/// Under a finished turn: a button to copy its answer, one to run it again
/// (the last, stopped or failed) and one to fork the conversation from
/// there, then, faint, how long the turn took, how fast
/// the model wrote, what it cost and the tokens it used, as far as known.
/// Out of the history's selection.
///
/// Under a turn under way ([live]), the last of all: how long the turn has
/// taken ([since] its start), how fast the model writes (as last sampled)
/// and the tokens it has written so far, from the line's start, its
/// figures rolling as they change.
///
/// The time first and the tokens last, either way.
class TurnFooter extends StatelessWidget {
  const TurnFooter({
    super.key,
    this.answer,
    this.onRetry,
    this.onFork,
    this.at,
    this.worked,
    this.usage,
    this.cost,
    this.ledgerUsage,
    this.live,
    this.since,
  });

  /// What the copy button copies; no button when null.
  final String? answer;

  /// Runs the turn again from its message, as sent (#1251): the last turn,
  /// stopped or failed, perhaps on another model now; no button when null.
  final VoidCallback? onRetry;

  /// Copies the conversation up to the end of this turn into a new one;
  /// no button when null.
  final VoidCallback? onFork;

  /// When this turn's reply finished, shown when [MessageTimes.shown] is on.
  final DateTime? at;
  final Duration? worked;
  final TurnUsage? usage;

  /// What this turn's kept calls cost at the current model prices
  /// ([UsagePrices]). Takes precedence over [TurnUsage.costUsd] when present.
  final UsageCost? cost;

  /// Same-source per-turn ledger aggregate (cost + tokens + worker breakdown +
  /// unpriced count). When present with recorded usage, drives both the cost
  /// and token figures so they always come from the exact same calls.
  final TurnUsageSummary? ledgerUsage;

  /// What the turn under way has written so far, and how fast.
  final TurnOutput? live;

  /// When the turn under way began.
  final DateTime? since;

  /// "$0.42", "$0.0031": two figures past the first that is not 0, at
  /// least two decimals.
  static String formatCost(double usd) {
    if (usd >= 1 || usd == 0) return '\$${usd.toStringAsFixed(2)}';
    var digits = 2;
    while (digits < 6 && usd < math.pow(10, 1 - digits)) {
      digits++;
    }
    return '\$${usd.toStringAsFixed(digits)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final live = this.live;
    if (live == null) {
      final onRetry = this.onRetry;
      final onFork = this.onFork;
      final at = this.at;
      Widget buildFinished(bool showTime) {
        final items = [
          if (answer != null || onRetry != null || onFork != null)
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                if (answer case final answer?) ...[
                  CopyButton(text: answer, tooltip: l10n.turnCopy),
                  CopyImageButton(
                    tooltip: l10n.turnCopyAsImage,
                    onCopy: (buttonContext) =>
                        copyMarkdownReplyAsImage(buttonContext, answer),
                  ),
                ],
                if (onRetry != null) _RetryButton(onTap: onRetry),
                if (onFork != null) _ForkButton(onTap: onFork),
              ],
            ),
          if (showTime && at != null) MessageTimeLabel(at: at, fontSize: 12),
          ..._stats(l10n),
        ];
        if (items.isEmpty) return const SizedBox.shrink();
        return _padded(_line(items));
      }

      if (at == null) return buildFinished(false);
      return ListenableBuilder(
        listenable: MessageTimes.shown,
        builder: (context, _) => buildFinished(MessageTimes.shown.value),
      );
    }
    // Turned off in settings: no line at all.
    return ListenableBuilder(
      listenable: LiveTurnStatsSetting.changes ?? Listenable.merge(const []),
      builder: (context, _) => LiveTurnStatsSetting.current()
          ? _padded(
              _LiveStats(
                output: live,
                since: since,
                costText: _costText(),
                costHint: _costHint(l10n),
                ledgerUsage: ledgerUsage,
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  static Widget _padded(Widget line) => ChatUnselectable(
    child: Padding(padding: const EdgeInsets.only(top: 6), child: line),
  );

  /// [items] in a line, going on to the next where a narrow conversation
  /// (beside the side panel) has not the room.
  static Widget _line(List<Widget> items) => Wrap(
    spacing: 12,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: items,
  );

  UsageCost? get _effectiveCost => ledgerUsage?.cost ?? cost;

  String? _costText() {
    final effective = _effectiveCost;
    if (effective case final priced?) {
      if (priced.text case final text?) {
        return priced.unpriced > 0 ? '$text (+${priced.unpriced})' : text;
      }
      // Calls were recorded for this turn but none are priced yet: avoid
      // showing a misleading $0.00 from a CLI unfamiliar with the model.
      if (usage?.costUsd case final usd? when usd > 0) {
        return priced.unpriced > 0
            ? '${formatCost(usd)} (+${priced.unpriced})'
            : formatCost(usd);
      }
      if (priced.unpriced > 0) {
        return '— (${priced.unpriced})';
      }
      return null;
    }
    if (usage?.costUsd case final usd?) return formatCost(usd);
    return null;
  }

  String _costHint(AppLocalizations l10n) {
    final parts = <String>[l10n.turnCostHint];
    if (ledgerUsage case final summary?) {
      if (summary.workerCalls > 0) {
        parts.add(
          l10n.turnUsageBreakdownCost(
            summary.coordinatorCost.text ?? '—',
            summary.workerCost.text ?? '—',
          ),
        );
      }
      if (summary.cost.unpriced > 0) {
        final models = summary.unpricedModels.toList()..sort();
        final modelList = models.isEmpty ? '' : ' (${models.join(', ')})';
        parts.add('${l10n.turnUsageUnpriced(summary.cost.unpriced)}$modelList');
      }
    } else if (cost case final priced? when priced.unpriced > 0) {
      parts.add(l10n.turnUsageUnpriced(priced.unpriced));
    }
    return parts.join(' · ');
  }

  List<Widget> _stats(AppLocalizations l10n) {
    final speed = usage?.tokensPerSecond;
    final costText = _costText();
    final summary = ledgerUsage;
    final useLedgerTokens = summary != null && summary.total > 0;
    final tokens = useLedgerTokens ? summary.total : usage?.totalTokens;
    final tokensHint = useLedgerTokens
        ? () {
            final base = l10n.turnTokensHint(
              AgentStep.formatTokens(summary.prompt),
              AgentStep.formatTokens(summary.output),
            );
            final extras = <String>[
              if (summary.unclassified > 0)
                l10n.turnUsageUnclassified(
                  AgentStep.formatTokens(summary.unclassified),
                ),
              if (summary.workerCalls > 0)
                l10n.turnUsageBreakdownTokens(
                  AgentStep.formatTokens(summary.coordinatorTokens),
                  AgentStep.formatTokens(summary.workerTokens),
                ),
            ];
            return extras.isEmpty ? base : '$base · ${extras.join(' · ')}';
          }()
        : l10n.turnTokensHint(
            AgentStep.formatTokens(usage?.inputTokens ?? 0),
            AgentStep.formatTokens(usage?.outputTokens ?? 0),
          );
    return [
      if (worked case final worked?)
        _Stat(
          text: AgentStep.formatDuration(worked, l10n: l10n),
          hint: l10n.turnDurationHint,
        ),
      if (speed != null)
        _Stat(
          icon: _zapIcon,
          text: l10n.turnSpeed(speed.toStringAsFixed(2)),
          hint: l10n.turnSpeedHint,
        ),
      if (costText != null) _Stat(text: costText, hint: _costHint(l10n)),
      if (tokens != null && tokens > 0)
        _Stat(
          text: l10n.turnTokens(AgentStep.formatTokens(tokens, decimals: 2)),
          hint: tokensHint,
        ),
    ];
  }
}

/// The turn under way's figures, changing as it goes, all as wide and
/// rolling: the line keeps still. The speed to two decimals; the time
/// counted on each second; live cost and combined tokens updated as each API
/// call lands and as output streams.
class _LiveStats extends StatefulWidget {
  const _LiveStats({
    required this.output,
    this.since,
    this.costText,
    required this.costHint,
    this.ledgerUsage,
  });

  final TurnOutput output;
  final DateTime? since;
  final String? costText;
  final String costHint;
  final TurnUsageSummary? ledgerUsage;

  @override
  State<_LiveStats> createState() => _LiveStatsState();
}

class _LiveStatsState extends State<_LiveStats> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_LiveStats oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.since != oldWidget.since) _follow();
  }

  /// Rebuilt as each second of the turn's comes.
  void _follow() {
    _ticker?.cancel();
    _ticker = null;
    final since = widget.since;
    if (since == null) return;
    final past = DateTime.now().difference(since).inMilliseconds % 1000;
    _ticker = Timer(Duration(milliseconds: 1000 - past), () {
      if (!mounted) return;
      setState(() {});
      _follow();
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final output = widget.output;
    final speed = output.tokensPerSecond;
    final estimated = speed == null ? output.estimatedTokensPerSecond : null;
    final since = widget.since;
    final summary = widget.ledgerUsage;
    final hasLedgerTokens = summary != null && summary.total > 0;
    final liveOutputDelta = hasLedgerTokens
        ? math.max(0, output.tokens - summary.output)
        : 0;
    final totalTokens = hasLedgerTokens
        ? summary.total + liveOutputDelta
        : output.tokens;
    final tokensHint = hasLedgerTokens
        ? () {
            final base = l10n.turnTokensHint(
              AgentStep.formatTokens(summary.prompt),
              AgentStep.formatTokens(summary.output + liveOutputDelta),
            );
            final extras = <String>[
              if (summary.unclassified > 0)
                l10n.turnUsageUnclassified(
                  AgentStep.formatTokens(summary.unclassified),
                ),
              if (summary.workerCalls > 0)
                l10n.turnUsageBreakdownTokens(
                  AgentStep.formatTokens(summary.coordinatorTokens),
                  AgentStep.formatTokens(summary.workerTokens),
                ),
            ];
            return extras.isEmpty ? base : '$base · ${extras.join(' · ')}';
          }()
        : l10n.turnOutputTokensHint;

    return TurnFooter._line([
      if (since != null)
        _Stat(
          key: const ValueKey(#duration),
          text: AgentStep.formatDuration(
            _nonNegative(DateTime.now().difference(since)),
            l10n: l10n,
          ),
          hint: l10n.turnDurationHint,
          live: true,
        ),
      if (speed != null)
        _Stat(
          key: const ValueKey(#speed),
          icon: _zapIcon,
          text: l10n.turnSpeed(speed.toStringAsFixed(2)),
          hint: l10n.turnSpeedLiveHint,
          live: true,
        )
      else if (estimated != null)
        _Stat(
          key: const ValueKey(#speed),
          icon: _zapIcon,
          text: l10n.turnSpeed('~${estimated.toStringAsFixed(1)}'),
          hint: l10n.turnSpeedEstimatedHint,
          live: true,
        ),
      if (widget.costText case final costText?)
        _Stat(
          key: const ValueKey(#cost),
          text: costText,
          hint: widget.costHint,
          live: true,
        ),
      if (totalTokens > 0)
        _Stat(
          key: const ValueKey(#tokens),
          icon: hasLedgerTokens ? null : _arrowDownIcon,
          text: l10n.turnTokens(
            AgentStep.formatTokens(totalTokens, decimals: 2),
          ),
          hint: tokensHint,
          live: true,
        ),
    ]);
  }

  static Duration _nonNegative(Duration time) =>
      time.isNegative ? Duration.zero : time;
}

/// A faint icon beside the copy button, as it is: forks the conversation
/// from the end of the turn.
class _ForkButton extends StatelessWidget {
  const _ForkButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: context.l10n.turnFork,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered,
            borderRadius: BorderRadius.circular(5),
            padding: const EdgeInsets.all(3),
            fallbackDecoration: BoxDecoration(
              color: hovered ? AppColors.hover : null,
              borderRadius: BorderRadius.circular(4),
            ),
            child: SvgPicture.asset(
              _forkIcon,
              width: 13,
              height: 13,
              colorFilter: ColorFilter.mode(
                hovered
                    ? (ThemeSurfaceStyle.current != null
                          ? AppColors.textPrimary
                          : AppColors.text)
                    : AppColors.textFaint,
                BlendMode.srcIn,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A faint icon beside the copy button, as the fork's: runs the turn again.
class _RetryButton extends StatelessWidget {
  const _RetryButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: context.l10n.turnRetry,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered,
            borderRadius: BorderRadius.circular(5),
            padding: const EdgeInsets.all(3),
            fallbackDecoration: BoxDecoration(
              color: hovered ? AppColors.hover : null,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Icon(
              Codicons.refresh,
              size: 13,
              color: hovered
                  ? (ThemeSurfaceStyle.current != null
                        ? AppColors.textPrimary
                        : AppColors.text)
                  : AppColors.textFaint,
            ),
          ),
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    super.key,
    this.icon,
    required this.text,
    required this.hint,
    this.live = false,
  });

  final String? icon;
  final String text;
  final String hint;

  /// Changing as one looks: its figures as wide, and rolling.
  final bool live;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.textFaint;
    return IdeHover(
      message: hint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon case final icon?) ...[
            SvgPicture.asset(
              icon,
              width: 12,
              height: 12,
              colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
            ),
            const SizedBox(width: 4),
          ],
          // Not monospaced: its 1 would stand apart from the icon.
          if (live)
            RollingText(
              text,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          else
            Text(text, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }
}
