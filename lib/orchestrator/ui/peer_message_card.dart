import 'package:flutter/material.dart';

import '../../chat/widgets/agent_message_block.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Peer-to-peer team dialogue block rendered as BaoCode's unified pure-content
/// single-line IM bubble ([AgentMessageBlock]).
///
/// Collapsed by default to one line of pure message content with a top-anchored
/// curved tail and a bare colored kernel/plugin icon (`outbound` left-aligned,
/// `inbound` right-aligned). Clicking expands the full body (and clickable file
/// pills, if any) in place without redundant header or footer chrome.
class OrchestratorPeerMessageCard extends StatelessWidget {
  const OrchestratorPeerMessageCard({
    super.key,
    required this.post,
    this.isOutbound,
    this.onReply,
    this.onOpenMember,
    this.onOpenFileDiff,
  });

  final OrchestratorBoardPost post;

  /// Overrides outbound/inbound alignment. Defaults to outbound when the post
  /// was sent by the coordinator (`'指挥官'`), the user (`'你'`), or a human
  /// intervention, and inbound for all other peer messages.
  final bool? isOutbound;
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

  bool get _resolvedOutbound {
    if (isOutbound case final explicit?) return explicit;
    final from = post.from.trim();
    return from == '指挥官' ||
        from.toLowerCase() == 'coordinator' ||
        from == '你' ||
        post.kind == OrchestratorBoardPostKind.humanIntervention;
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final outbound = _resolvedOutbound;

    return AgentMessageBlock(
      direction: outbound
          ? AgentMessageDirection.outbound
          : AgentMessageDirection.inbound,
      headerKey: ValueKey('peer-header-${post.seq}'),
      kernelId: post.kind == OrchestratorBoardPostKind.humanIntervention
          ? 'human'
          : (post.fromAgent.isNotEmpty ? post.fromAgent : post.fromModel),
      avatarTooltip: post.from,
      preview: extractMessagePreview(post.body),
      bodyBuilder: (_) => OrchestratorInlineText(
        post.body,
        style: TextStyle(color: p.text, fontSize: 13, height: 1.55),
      ),
      files: [
        for (final file in post.files)
          OrchestratorFilePill(
            path: file.path,
            added: file.added,
            removed: file.removed,
            onOpenFileDiff: onOpenFileDiff,
          ),
      ],
    );
  }
}
