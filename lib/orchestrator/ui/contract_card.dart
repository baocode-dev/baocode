import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/selection/chat_selection.dart';
import '../../chat/widgets/agent_message_block.dart' show ChatKernelAvatar;
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart' show formatOrchestratorModelAndEffort;
import 'orchestrator_card_primitives.dart';
import 'orchestrator_chat_actions.dart';

/// Opening Split Contract step row styled in BaoCode's native plain-text
/// `StepHeader` grammar (Scheme B — zero card frame):
///
/// Collapsed (1 line): `已分工  2 个角色 · 左搏·出招、右搏·拆招  ›  调整分工`
/// Expanded: compact role breakdown beneath a subtle 1.5px left hairline.
class OrchestratorContractCard extends StatefulWidget {
  const OrchestratorContractCard({
    super.key,
    required this.contract,
    this.resolveMemberMeta,
    this.onAdjustContract,
    this.onOpenFileDiff,
  });

  final OrchestratorContract contract;
  final OrchestratorMemberMeta? Function(String idOrName)? resolveMemberMeta;
  final VoidCallback? onAdjustContract;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  State<OrchestratorContractCard> createState() =>
      _OrchestratorContractCardState();
}

class _OrchestratorContractCardState extends State<OrchestratorContractCard> {
  bool _expanded = false;
  Offset? _pointerDown;

  @override
  Widget build(BuildContext context) {
    final contract = widget.contract;
    final entries = contract.entries;
    final roleNames = [
      for (final e in entries)
        if (e.roleName.trim().isNotEmpty) e.roleName.trim(),
    ].join('、');
    final summaryText = entries.isNotEmpty
        ? '${entries.length} 个角色${roleNames.isNotEmpty ? ' · $roleNames' : ''}'
        : contract.title;
    final hasDetails = entries.isNotEmpty;

    final header = HoverBuilder(
      cursor: hasDetails ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, rowHovered) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Listener(
            key: ValueKey('contract-header-${contract.id}'),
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
                          text: '已分工',
                          style: TextStyle(color: AppColors.text),
                        ),
                        if (summaryText.isNotEmpty)
                          TextSpan(text: ' $summaryText'),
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
                          color: rowHovered
                              ? AppColors.text
                              : AppColors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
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
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    _ContractEntryRow(
                      entry: entries[i],
                      resolveMemberMeta: widget.resolveMemberMeta,
                      onOpenFileDiff: widget.onOpenFileDiff,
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

class _ContractEntryRow extends StatelessWidget {
  const _ContractEntryRow({
    required this.entry,
    this.resolveMemberMeta,
    this.onOpenFileDiff,
  });

  final OrchestratorContractEntry entry;
  final OrchestratorMemberMeta? Function(String idOrName)? resolveMemberMeta;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final live =
        resolveMemberMeta?.call(entry.memberId) ??
        resolveMemberMeta?.call(entry.roleName);
    final kernelId = entry.agentLabel.isNotEmpty
        ? entry.agentLabel
        : (live?.agentId ?? entry.model);
    final model = entry.model.isNotEmpty ? entry.model : (live?.model ?? '');
    final effort = entry.effort.isNotEmpty
        ? entry.effort
        : (live?.effort ?? '');
    final badge = formatOrchestratorModelAndEffort(model, effort);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ChatKernelAvatar(
              kernelId: kernelId,
              outbound: true,
              size: 13,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                entry.roleName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.text,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (badge.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                badge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.uiCodeStyle(11).copyWith(color: p.textFaint),
              ),
            ],
          ],
        ),
        if (entry.scopeSummary.isNotEmpty) ...[
          const SizedBox(height: 2),
          OrchestratorInlineText(
            entry.scopeSummary,
            style: TextStyle(color: p.textMuted, fontSize: 12.5, height: 1.5),
          ),
        ],
        if (entry.filesOwned.isNotEmpty) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              for (final path in entry.filesOwned)
                OrchestratorFilePill(
                  path: path,
                  onOpenFileDiff: onOpenFileDiff,
                ),
            ],
          ),
        ],
      ],
    );
  }
}
