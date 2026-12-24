import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Restrained borderless notice row matching BaoCode's native `NoticeRow` when
/// a team member hits rate-limit / quota and hands over to its fallback model.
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

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.warning_amber_rounded, size: 13.5, color: p.warn),
          ),
          const SizedBox(width: 7),
          Text(
            '自动替补已接力',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.45,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OrchestratorInlineText(
              '「${event.memberName}」原模型 ${event.fromAgent} (${event.fromModel}) '
              '$reason，已按模式配置无缝切为 **$targetLabel** 接手$branchNote继续执行，无需重述上下文。',
              style: TextStyle(color: p.textMuted, fontSize: 12, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

/// Restrained Human Decision block when the team needs a product or tie-breaker
/// call. Uses BaoCode's neutral surface and crisp border without loud washes.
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

    return OrchestratorCardFrame(
      borderRadius: 8,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                resolved ? Codicons.check : Codicons.question,
                size: 13.5,
                color: resolved ? p.textMuted : p.accent,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  resolved
                      ? '✓ 已拍板 · 团队继续推进'
                      : (request.title.isEmpty ? '需要你拍板' : request.title),
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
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
                color: p.textMuted,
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
          final bg = hovered ? AppColors.bubbleHover : AppColors.bubbleFill;
          final borderColor = hovered || option.recommended
              ? p.borderStrong
              : p.border;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: borderColor),
              ),
              child: Text(
                label,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontWeight: option.recommended
                      ? FontWeight.w500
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: hovered ? p.hoverBg : Colors.transparent,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: hovered ? p.borderStrong : p.border),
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

/// Final Delivery & Change Ledger block matching BaoCode's restrained neutral
/// card tone (no colored border wash or loud green header).
class OrchestratorDeliveryCard extends StatelessWidget {
  const OrchestratorDeliveryCard({
    super.key,
    required this.summary,
    this.onOpenFileDiff,
    this.onInspectTopology,
  });

  final OrchestratorDeliverySummary summary;
  final ValueChanged<String>? onOpenFileDiff;
  final VoidCallback? onInspectTopology;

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
      borderRadius: 8,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Codicons.check, size: 13.5, color: p.textMuted),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  summary.headline.isEmpty
                      ? '已完成并合并到当前分支'
                      : summary.headline,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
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
              if (onInspectTopology != null) ...[
                const SizedBox(width: 10),
                HoverBuilder(
                  cursor: SystemMouseCursors.click,
                  builder: (context, hovered) => GestureDetector(
                    key: ValueKey('delivery-inspect-topology-${summary.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onInspectTopology,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Codicons.typeHierarchySub,
                            size: 11.5,
                            color: hovered ? p.accent : p.textMuted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '查看拓扑',
                            style: TextStyle(
                              color: hovered ? p.textPrimary : p.textMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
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
