import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Opening Split Contract card posted by the coordinator at kickoff.
///
/// Renders a compact table-like breakdown of each role's duty, code-styled
/// owned file scope, assigned `Agent · Model`, and an inline "调整分工"
/// action that inserts `@指挥官 ` into the composer.
class OrchestratorContractCard extends StatelessWidget {
  const OrchestratorContractCard({
    super.key,
    required this.contract,
    this.onAdjustContract,
    this.onOpenFileDiff,
  });

  final OrchestratorContract contract;
  final VoidCallback? onAdjustContract;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 7,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '指挥官',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (contract.coordinatorLabel.isNotEmpty)
              Text(
                contract.coordinatorLabel,
                style: TextStyle(color: p.textFaint, fontSize: 11.5),
              ),
            if (contract.modeName.isNotEmpty)
              Text(
                '· 按「${contract.modeName}」拆解任务',
                style: TextStyle(color: p.textFaint, fontSize: 11.5),
              ),
          ],
        ),
        const SizedBox(height: 6),
        OrchestratorCardFrame(
          borderRadius: 8,
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      contract.title,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OrchestratorCompactButton(
                    key: const ValueKey('contract-adjust-btn'),
                    label: '调整分工',
                    tone: OrchestratorButtonTone.ghost,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    fontSize: 11,
                    onTap: onAdjustContract,
                  ),
                ],
              ),
              for (final entry in contract.entries) ...[
                const SizedBox(height: 7),
                Divider(height: 1, thickness: 1, color: p.border),
                const SizedBox(height: 7),
                _ContractEntryRow(
                  entry: entry,
                  onOpenFileDiff: onOpenFileDiff,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ContractEntryRow extends StatelessWidget {
  const _ContractEntryRow({required this.entry, this.onOpenFileDiff});

  final OrchestratorContractEntry entry;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final agentLine = entry.model.isEmpty
        ? entry.agentLabel
        : '${entry.agentLabel} · ${entry.model}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 460;
        final scopeWidget = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (entry.scopeSummary.isNotEmpty)
              OrchestratorInlineText(
                entry.scopeSummary,
                style: TextStyle(color: p.textMuted, fontSize: 12, height: 1.45),
              ),
            if (entry.filesOwned.isNotEmpty) ...[
              if (entry.scopeSummary.isNotEmpty) const SizedBox(height: 4),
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

        if (compact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      entry.roleName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      agentLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: AppFonts.uiCodeStyle(
                        11,
                      ).copyWith(color: p.textFaint),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              scopeWidget,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 112,
              child: Text(
                entry.roleName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.45,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: scopeWidget),
            const SizedBox(width: 10),
            Text(
              agentLine,
              style: AppFonts.uiCodeStyle(
                11,
              ).copyWith(color: p.textFaint, height: 1.5),
            ),
          ],
        );
      },
    );
  }
}
