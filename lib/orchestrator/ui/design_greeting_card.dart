import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Conversational onboarding greeting for the Orchestrator Mode designer,
/// displaying the detected-agent prompt and clickable quick-intent chips.
class OrchestratorDesignGreetingCard extends StatelessWidget {
  const OrchestratorDesignGreetingCard({
    super.key,
    required this.item,
    this.onPickIntent,
  });

  final OrchestratorDesignGreetingItem item;
  final ValueChanged<String>? onPickIntent;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final agentCount = item.availableAgents.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              '编排助手',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (agentCount > 0) ...[
              const SizedBox(width: 7),
              Text(
                '已识别本机 $agentCount 个 Agent',
                style: TextStyle(color: p.textFaint, fontSize: 11.5),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        OrchestratorInlineText(
          item.message,
          style: TextStyle(color: p.text, fontSize: 13, height: 1.55),
        ),
        if (item.quickIntents.isNotEmpty) ...[
          const SizedBox(height: 9),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final intent in item.quickIntents)
                _QuickIntentChip(
                  label: intent,
                  onTap: onPickIntent == null
                      ? null
                      : () => onPickIntent!(intent),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _QuickIntentChip extends StatelessWidget {
  const _QuickIntentChip({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Semantics(
      button: true,
      label: label,
      child: HoverBuilder(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
            decoration: BoxDecoration(
              color: hovered ? p.violetSoft : p.cardBg,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: hovered ? p.violetBorder : p.borderStrong,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: hovered ? p.textPrimary : p.text,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
