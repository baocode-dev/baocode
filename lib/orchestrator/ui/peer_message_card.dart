import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Peer-to-peer team dialogue bubble rendered in the main chat stream.
///
/// Features a semantic left accent bar by [OrchestratorBoardPostKind], compact
/// `From (Agent · Model) → To` routing header, timestamp, subtle `回复` button,
/// inline-code prose body, and clickable file-diff pills.
class OrchestratorPeerMessageCard extends StatelessWidget {
  const OrchestratorPeerMessageCard({
    super.key,
    required this.post,
    this.onReply,
    this.onOpenFileDiff,
  });

  final OrchestratorBoardPost post;
  final ValueChanged<String>? onReply;
  final ValueChanged<String>? onOpenFileDiff;

  static String kindLabel(OrchestratorBoardPostKind kind) => switch (kind) {
    OrchestratorBoardPostKind.align => '接口对齐',
    OrchestratorBoardPostKind.reply => '对齐答复',
    OrchestratorBoardPostKind.handoff => '交接验收',
    OrchestratorBoardPostKind.reviewReject => '打回修改',
    OrchestratorBoardPostKind.reviewPass => '验收放行',
    OrchestratorBoardPostKind.blocker => '阻塞求助',
    OrchestratorBoardPostKind.decision => '待拍板',
    OrchestratorBoardPostKind.done => '已完成',
  };

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final (accentBar, surfaceBg, tagBg, tagFg) = switch (post.kind) {
      OrchestratorBoardPostKind.reviewReject ||
      OrchestratorBoardPostKind.blocker => (
        p.reject,
        Color.alphaBlend(
          p.reject.withValues(alpha: p.isDark ? 0.055 : 0.04),
          p.cardBg,
        ),
        p.rejectSoft,
        p.isDark ? const Color(0xFFF3A6AC) : p.reject,
      ),
      OrchestratorBoardPostKind.reviewPass ||
      OrchestratorBoardPostKind.done => (
        p.pass,
        Color.alphaBlend(
          p.pass.withValues(alpha: p.isDark ? 0.05 : 0.04),
          p.cardBg,
        ),
        p.passSoft,
        p.pass,
      ),
      OrchestratorBoardPostKind.handoff ||
      OrchestratorBoardPostKind.decision => (
        p.violet,
        p.cardBg,
        p.violetSoft,
        p.violetText,
      ),
      OrchestratorBoardPostKind.align || OrchestratorBoardPostKind.reply => (
        p.accent,
        p.cardBg,
        p.nestedBg,
        p.textMuted,
      ),
    };

    final modelLine = post.fallbackNote != null &&
            post.fallbackNote!.trim().isNotEmpty
        ? post.fallbackNote!
        : post.fromModel.isEmpty
        ? post.fromAgent
        : '${post.fromAgent} · ${post.fromModel}';

    const radius = BorderRadius.only(
      topRight: Radius.circular(10),
      bottomRight: Radius.circular(10),
    );

    return ClipRRect(
      borderRadius: radius,
      child: Stack(
        children: [
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: surfaceBg,
              borderRadius: radius,
              border: Border.all(color: p.border),
            ),
            padding: const EdgeInsets.fromLTRB(13, 9, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            post.from,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (modelLine.isNotEmpty)
                            Text(
                              modelLine,
                              style: AppFonts.uiCodeStyle(
                                10.5,
                              ).copyWith(color: p.textFaint),
                            ),
                          Text(
                            '→',
                            style: TextStyle(color: p.textFaint, fontSize: 11.5),
                          ),
                          Text(
                            post.to,
                            style: TextStyle(
                              color: p.isDark
                                  ? const Color(0xFFC7D7FF)
                                  : p.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          OrchestratorTag(
                            label: kindLabel(post.kind),
                            backgroundColor: tagBg,
                            foregroundColor: tagFg,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatOrchestratorTime(post.timestamp),
                      style: TextStyle(color: p.textFaint, fontSize: 11),
                    ),
                    if (onReply != null) ...[
                      const SizedBox(width: 4),
                      OrchestratorCompactButton(
                        key: ValueKey('peer-reply-${post.seq}'),
                        label: '回复',
                        tone: OrchestratorButtonTone.ghost,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        fontSize: 11,
                        onTap: () => onReply!(post.from),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                OrchestratorInlineText(
                  post.body,
                  style: TextStyle(color: p.text, fontSize: 12.5, height: 1.56),
                ),
                if (post.files.isNotEmpty) ...[
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    children: [
                      for (final file in post.files)
                        OrchestratorFilePill(
                          path: file.path,
                          added: file.added,
                          removed: file.removed,
                          onOpenFileDiff: onOpenFileDiff,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 2.5,
            child: ColoredBox(color: accentBar),
          ),
        ],
      ),
    );
  }
}
