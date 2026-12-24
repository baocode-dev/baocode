import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Peer-to-peer team dialogue block rendered in the main chat stream.
///
/// Follows BaoCode's restrained `AgentMessageCard` aesthetic: neutral surface,
/// crisp 1px border, zero loud quote bars or colored background washes, quiet
/// routing metadata, inline-code prose body, and clickable file-diff pills.
class OrchestratorPeerMessageCard extends StatelessWidget {
  const OrchestratorPeerMessageCard({
    super.key,
    required this.post,
    this.onReply,
    this.onOpenMember,
    this.onOpenFileDiff,
  });

  final OrchestratorBoardPost post;
  final ValueChanged<String>? onReply;
  final ValueChanged<String>? onOpenMember;
  final ValueChanged<String>? onOpenFileDiff;

  static String kindLabel(OrchestratorBoardPostKind kind) => switch (kind) {
    OrchestratorBoardPostKind.align => '接口对齐',
    OrchestratorBoardPostKind.reply => '对齐答复',
    OrchestratorBoardPostKind.handoff => '交接验收',
    OrchestratorBoardPostKind.reviewReject => '打回修改',
    OrchestratorBoardPostKind.reviewPass => '验收放行',
    OrchestratorBoardPostKind.blocker => '阻塞求助',
    OrchestratorBoardPostKind.decision => '待拍板',
    OrchestratorBoardPostKind.humanIntervention => '人工介入',
    OrchestratorBoardPostKind.done => '已完成',
  };

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final kindColor = switch (post.kind) {
      OrchestratorBoardPostKind.reviewReject ||
      OrchestratorBoardPostKind.blocker => p.reject,
      OrchestratorBoardPostKind.humanIntervention => p.warnText,
      _ => p.textFaint,
    };

    final modelLine =
        post.fallbackNote != null && post.fallbackNote!.trim().isNotEmpty
        ? post.fallbackNote!
        : post.fromModel.isEmpty
        ? post.fromAgent
        : '${post.fromAgent} · ${post.fromModel}';

    return OrchestratorCardFrame(
      borderRadius: 8,
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Codicons.reply, size: 13, color: p.textMuted),
              const SizedBox(width: 7),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      post.from,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '→',
                      style: TextStyle(color: p.textFaint, fontSize: 11.5),
                    ),
                    Text(
                      post.to,
                      style: TextStyle(
                        color: p.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      '·',
                      style: TextStyle(color: p.textFaint, fontSize: 11),
                    ),
                    Text(
                      kindLabel(post.kind),
                      style: TextStyle(
                        color: kindColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (modelLine.isNotEmpty)
                      Text(
                        modelLine,
                        style: AppFonts.uiCodeStyle(
                          10.5,
                        ).copyWith(color: p.textFaint),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatOrchestratorTime(post.timestamp),
                style: TextStyle(color: p.textFaint, fontSize: 11),
              ),
              if (onOpenMember != null) ...[
                const SizedBox(width: 4),
                OrchestratorCompactButton(
                  key: ValueKey('peer-open-${post.seq}'),
                  label: '看对话',
                  tone: OrchestratorButtonTone.ghost,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  fontSize: 11,
                  onTap: () => onOpenMember!(
                    post.kind == OrchestratorBoardPostKind.humanIntervention
                        ? post.to
                        : (post.fromMemberId ?? post.from),
                  ),
                ),
              ],
              if (onReply != null &&
                  post.kind !=
                      OrchestratorBoardPostKind.humanIntervention) ...[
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
            style: TextStyle(color: p.text, fontSize: 12.5, height: 1.55),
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
    );
  }
}
