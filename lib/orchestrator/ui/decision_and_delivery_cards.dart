import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Subtle single-line amber notice when a team member hits rate-limit / quota
/// and seamlessly hands over to its configured fallback model.
class OrchestratorAutoHealStrip extends StatelessWidget {
  const OrchestratorAutoHealStrip({super.key, required this.event});

  final OrchestratorAutoHealEvent event;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final reason = event.reason.trim().isEmpty ? '触发限流' : event.reason.trim();
    final targetLabel = '${event.toAgent} / ${event.toModel}';
    final branchNote =
        event.worktreeBranch != null && event.worktreeBranch!.isNotEmpty
        ? '同一分支 (${event.worktreeBranch}) '
        : '同一分支';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: p.warnSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.warnBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '自动替补已接力',
            style: TextStyle(
              color: p.warn,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.45,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OrchestratorInlineText(
              '「${event.memberName}」原模型 ${event.fromAgent} (${event.fromModel}) '
              '$reason，已按模式配置无缝切为 **$targetLabel** 接手$branchNote继续执行，无需重述上下文。',
              style: TextStyle(color: p.warnText, fontSize: 12, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

/// Highlighted Human Decision Card when the team needs a product or
/// tie-breaker call. Turns into a compact resolved card once decided.
class OrchestratorDecisionCard extends StatelessWidget {
  const OrchestratorDecisionCard({
    super.key,
    required this.request,
    this.onSelectOption,
    this.onCustomReply,
  });

  final OrchestratorDecisionRequest request;
  final ValueChanged<OrchestratorDecisionOption>? onSelectOption;
  final ValueChanged<String>? onCustomReply;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final resolved = request.isResolved;
    final mentionTarget =
        (request.customMentionTarget?.trim().isNotEmpty ?? false)
        ? request.customMentionTarget!.trim()
        : (request.requestedBy.trim().isNotEmpty
              ? request.requestedBy.trim()
              : '指挥官');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      decoration: BoxDecoration(
        color: resolved ? p.passSoft : p.violetSoft,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: resolved ? p.passBorder : p.violetBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  resolved
                      ? '✓ 已拍板 · 团队继续推进'
                      : (request.title.isEmpty ? '需要你拍板' : request.title),
                  style: TextStyle(
                    color: resolved ? p.pass : p.violetText,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (request.topic.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  request.topic,
                  style: TextStyle(color: p.textFaint, fontSize: 11),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          OrchestratorInlineText(
            request.question,
            style: TextStyle(color: p.text, fontSize: 12.5, height: 1.5),
          ),
          const SizedBox(height: 8),
          if (resolved)
            Text(
              '你的决定：${request.resolvedAnswer}',
              key: ValueKey('decision-resolved-${request.id}'),
              style: TextStyle(
                color: p.pass,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            )
          else
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final option in request.options)
                  _DecisionOptionButton(
                    key: ValueKey('decision-opt-${request.id}-${option.id}'),
                    option: option,
                    onTap: onSelectOption == null
                        ? null
                        : () => onSelectOption!(option),
                  ),
                if (onCustomReply != null)
                  _CustomDecisionButton(
                    key: ValueKey('decision-custom-${request.id}'),
                    label: '我自己打字补充…',
                    onTap: () => onCustomReply!(mentionTarget),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _DecisionOptionButton extends StatelessWidget {
  const _DecisionOptionButton({
    super.key,
    required this.option,
    this.onTap,
  });

  final OrchestratorDecisionOption option;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final label =
        option.recommended &&
            !option.label.contains('推荐') &&
            !option.label.toLowerCase().contains('recommended')
        ? '${option.label}（推荐）'
        : option.label;
    return Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) {
          final bg = hovered
              ? p.violetSoft
              : option.recommended
              ? p.violet.withValues(alpha: p.isDark ? 0.16 : 0.12)
              : p.cardBg;
          final borderColor = hovered || option.recommended
              ? p.violetBorder
              : p.borderStrong;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: borderColor),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontWeight: option.recommended
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CustomDecisionButton extends StatelessWidget {
  const _CustomDecisionButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: hovered ? p.hoverBg : p.cardBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: hovered ? p.violet : p.borderStrong),
            ),
            child: Text(
              label,
              style: TextStyle(color: p.textMuted, fontSize: 12),
            ),
          ),
        ),
      ),
    );
  }
}

/// Final Delivery & Change Ledger Card showing merged summary, test count,
/// clickable changed-file pills, and 1-line per-role model/duration ledger.
class OrchestratorDeliveryCard extends StatelessWidget {
  const OrchestratorDeliveryCard({
    super.key,
    required this.summary,
    this.onOpenFileDiff,
  });

  final OrchestratorDeliverySummary summary;
  final ValueChanged<String>? onOpenFileDiff;

  String _metaLine() {
    final parts = <String>[];
    if (summary.testsPassed != null && summary.testsTotal != null) {
      parts.add('${summary.testsPassed}/${summary.testsTotal} tests passed');
    } else if (summary.testsPassed != null) {
      parts.add('${summary.testsPassed} tests passed');
    }
    if (summary.branchesCleaned) {
      parts.add('临时分支已清理');
    }
    return parts.join(' · ');
  }

  static String _shortName(String path) {
    final idx = path.lastIndexOf(RegExp(r'[/\\]'));
    return idx >= 0 && idx + 1 < path.length ? path.substring(idx + 1) : path;
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final meta = _metaLine();

    return OrchestratorCardFrame(
      borderRadius: 11,
      borderColor: p.passBorder,
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  summary.headline.isEmpty
                      ? '已完成并合并到当前分支'
                      : summary.headline,
                  style: TextStyle(
                    color: p.pass,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  meta,
                  style: AppFonts.uiCodeStyle(11).copyWith(color: p.textFaint),
                ),
              ],
            ],
          ),
          if (summary.highlights.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (var i = 0; i < summary.highlights.length; i++) ...[
              if (i > 0) const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '• ',
                    style: TextStyle(
                      color: p.textMuted,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                  Expanded(
                    child: OrchestratorInlineText(
                      summary.highlights[i],
                      style: TextStyle(
                        color: p.text,
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
          if (summary.files.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: [
                for (final file in summary.files)
                  OrchestratorFilePill(
                    path: file.path,
                    displayLabel: _shortName(file.path),
                    added: file.added,
                    removed: file.removed,
                    onOpenFileDiff: onOpenFileDiff,
                  ),
              ],
            ),
          ],
          if (summary.ledger.isNotEmpty) ...[
            const SizedBox(height: 9),
            Divider(height: 1, thickness: 1, color: p.border),
            const SizedBox(height: 7),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final entry in summary.ledger)
                  Text(
                    '${entry.memberName}: ${entry.modelSummary} · '
                    '${formatOrchestratorDuration(entry.duration)}',
                    style: AppFonts.uiCodeStyle(11).copyWith(
                      color: p.textFaint,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
