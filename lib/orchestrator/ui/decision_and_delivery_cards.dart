import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/selection/chat_selection.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart' show formatOrchestratorShortModel;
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

/// Final Delivery & Change Ledger step row styled in BaoCode's native
/// plain-text `StepHeader` grammar (Scheme B — zero card frame):
///
/// Collapsed (1 line): `已完成  <headline / meta>  ›  查看拓扑`
/// Expanded: highlights, changed file pills, and compact role ledger beneath
/// a subtle 1.5px left hairline.
class OrchestratorDeliveryCard extends StatefulWidget {
  const OrchestratorDeliveryCard({
    super.key,
    required this.summary,
    this.onOpenFileDiff,
    this.onInspectTopology,
  });

  final OrchestratorDeliverySummary summary;
  final ValueChanged<String>? onOpenFileDiff;
  final VoidCallback? onInspectTopology;

  @override
  State<OrchestratorDeliveryCard> createState() =>
      _OrchestratorDeliveryCardState();
}

class _OrchestratorDeliveryCardState extends State<OrchestratorDeliveryCard> {
  bool _expanded = false;
  Offset? _pointerDown;

  String _metaLine() {
    final summary = widget.summary;
    final parts = <String>[];
    if (summary.testsPassed != null && summary.testsTotal != null) {
      parts.add('${summary.testsPassed}/${summary.testsTotal} tests');
    } else if (summary.testsPassed != null) {
      parts.add('${summary.testsPassed} tests');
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

  static String _cleanLedgerModel(String raw) {
    if (raw.contains('→')) {
      return raw
          .split('→')
          .map((s) {
            final cleaned = formatOrchestratorShortModel(s);
            return cleaned.isEmpty ? s.trim() : cleaned;
          })
          .join('→');
    }
    final cleaned = formatOrchestratorShortModel(raw);
    return cleaned.isEmpty ? raw.trim() : cleaned;
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final summary = widget.summary;
    final meta = _metaLine();
    final headline = summary.headline.trim();
    final primaryObject = headline.isNotEmpty
        ? headline
        : (meta.isNotEmpty ? meta : '已完成并合并到当前分支');
    final trailingDetail = headline.isNotEmpty ? meta : '';
    final hasDetails =
        summary.highlights.isNotEmpty ||
        summary.files.isNotEmpty ||
        summary.ledger.isNotEmpty ||
        widget.onInspectTopology != null;

    final header = HoverBuilder(
      cursor: hasDetails ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, rowHovered) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Listener(
          key: ValueKey('delivery-header-${summary.id}'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: !hasDetails
              ? null
              : (event) {
                  _pointerDown =
                      event.buttons == kPrimaryButton &&
                          !HardwareKeyboard.instance.isShiftPressed
                      ? event.position
                      : null;
                },
          onPointerMove: !hasDetails
              ? null
              : (event) {
                  final down = _pointerDown;
                  if (down != null && (event.position - down).distance > 4) {
                    _pointerDown = null;
                  }
                },
          onPointerUp: !hasDetails
              ? null
              : (_) {
                  if (_pointerDown == null) return;
                  _pointerDown = null;
                  setState(() => _expanded = !_expanded);
                },
          onPointerCancel: !hasDetails ? null : (_) => _pointerDown = null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '已完成',
                        style: TextStyle(color: AppColors.text),
                      ),
                      TextSpan(text: ' $primaryObject'),
                      if (trailingDetail.isNotEmpty)
                        TextSpan(
                          text: '  $trailingDetail',
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                ),
              ),
              if (hasDetails) ...[
                const SizedBox(width: 2),
                ChatUnselectable(
                  child: Opacity(
                    opacity: rowHovered || _expanded ? 1 : 0,
                    child: AnimatedRotation(
                      turns: _expanded ? 0.25 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 15,
                        color: rowHovered ? AppColors.text : AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          header,
          if (_expanded && hasDetails)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 3, bottom: 7, left: 1),
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AppColors.textPrimary.withValues(alpha: 0.10),
                    width: 1.5,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < summary.highlights.length; i++) ...[
                    if (i > 0) const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '· ',
                          style: TextStyle(
                            color: p.textFaint,
                            fontSize: 12.5,
                            height: 1.55,
                          ),
                        ),
                        Expanded(
                          child: OrchestratorInlineText(
                            summary.highlights[i],
                            style: TextStyle(
                              color: p.textMuted,
                              fontSize: 12.5,
                              height: 1.55,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (summary.files.isNotEmpty) ...[
                    if (summary.highlights.isNotEmpty)
                      const SizedBox(height: 6),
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
                            onOpenFileDiff: widget.onOpenFileDiff,
                          ),
                      ],
                    ),
                  ],
                  if (summary.ledger.isNotEmpty ||
                      widget.onInspectTopology != null) ...[
                    if (summary.highlights.isNotEmpty ||
                        summary.files.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Divider(height: 1, thickness: 1, color: p.border),
                      const SizedBox(height: 6),
                    ],
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final entry in summary.ledger)
                          Text(
                            '${entry.memberName}: '
                            '${_cleanLedgerModel(entry.modelSummary)} · '
                            '${formatOrchestratorDuration(entry.duration)}',
                            style: AppFonts.uiCodeStyle(11).copyWith(
                              color: p.textFaint,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        if (widget.onInspectTopology != null)
                          ChatUnselectable(
                            child: HoverBuilder(
                              cursor: SystemMouseCursors.click,
                              builder: (context, hovered) => GestureDetector(
                                key: ValueKey(
                                  'delivery-inspect-topology-${summary.id}',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: widget.onInspectTopology,
                                child: Text(
                                  '查看拓扑',
                                  style: TextStyle(
                                    color: hovered
                                        ? AppColors.textPrimary
                                        : AppColors.textMuted,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
