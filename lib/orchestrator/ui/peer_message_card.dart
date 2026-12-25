import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/selection/chat_selection.dart';
import '../../chat/widgets/agent_message_block.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart' show formatOrchestratorModelAndEffort;
import 'orchestrator_card_primitives.dart';
import 'orchestrator_chat_actions.dart';

/// Peer-to-peer team dialogue row rendered as BaoCode's plain-text `StepHeader`
/// style ([AgentMessageBlock]):
///
/// ```
/// ↗ [colored kernel icon] 右搏  deepseek-v4.1-flash · XHigh  左搏第二轮…  ›
/// ```
class OrchestratorPeerMessageCard extends StatelessWidget {
  const OrchestratorPeerMessageCard({
    super.key,
    required this.post,
    this.isOutbound,
    this.resolveMemberMeta,
    this.onReply,
    this.onOpenMember,
    this.onOpenFileDiff,
  });

  final OrchestratorBoardPost post;

  /// Overrides outbound/inbound direction. Defaults to outbound when the post
  /// was sent by the coordinator (`'指挥官'`), the user (`'你'`), or a human
  /// intervention, and inbound for all other peer messages.
  final bool? isOutbound;
  final OrchestratorMemberMeta? Function(String idOrName)? resolveMemberMeta;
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

  /// Resolves the peer display name, colored kernel icon id, and compact
  /// `model · effort` badge shown at the left of the communication row.
  ({String peerName, String? kernelId, String modelBadge}) _resolvePeerInfo(
    bool outbound,
  ) {
    final rawPeer = outbound ? post.to.trim() : post.from.trim();
    final isAll = rawPeer.toLowerCase() == 'all';
    final displayPeer = isAll
        ? '全员'
        : (rawPeer.isEmpty ? (outbound ? '全员' : '指挥官') : rawPeer);

    if (post.kind == OrchestratorBoardPostKind.humanIntervention) {
      return (peerName: displayPeer, kernelId: 'human', modelBadge: '');
    }

    String firstNonEmpty(Iterable<String?> candidates) {
      for (final raw in candidates) {
        final t = raw?.trim() ?? '';
        if (t.isNotEmpty) return t;
      }
      return '';
    }

    String firstRealModel(Iterable<String?> candidates) {
      for (final raw in candidates) {
        final t = raw?.trim() ?? '';
        if (t.isNotEmpty && t.toLowerCase() != 'inherit') return t;
      }
      return '';
    }

    final livePeer = !isAll && rawPeer.isNotEmpty
        ? resolveMemberMeta?.call(rawPeer)
        : null;
    final liveSender = resolveMemberMeta?.call(
      post.fromMemberId ?? post.from,
    );

    if (outbound && !isAll) {
      final agent = firstNonEmpty([
        post.toAgent,
        livePeer?.agentId,
        post.fromAgent,
        liveSender?.agentId,
      ]);
      final model = firstRealModel([
        post.toModel,
        livePeer?.model,
        post.fromModel,
        liveSender?.model,
      ]);
      final effort = firstNonEmpty([
        post.toEffort,
        livePeer?.effort,
        post.fromEffort,
        liveSender?.effort,
      ]);
      return (
        peerName: displayPeer,
        kernelId: agent.isNotEmpty ? agent : (model.isNotEmpty ? model : null),
        modelBadge: formatOrchestratorModelAndEffort(model, effort),
      );
    }

    // Inbound from a member/coordinator, OR outbound broadcast to `全员`:
    // attribute kernel icon + model + thinking effort to the sender.
    final agent = firstNonEmpty([
      liveSender?.agentId,
      post.fromAgent,
    ]);
    final model = firstRealModel([
      post.fromModel,
      liveSender?.model,
    ]);
    final effort = firstNonEmpty([
      post.fromEffort,
      liveSender?.effort,
    ]);
    return (
      peerName: displayPeer,
      kernelId: agent.isNotEmpty ? agent : (model.isNotEmpty ? model : null),
      modelBadge: formatOrchestratorModelAndEffort(model, effort),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final outbound = _resolvedOutbound;
    final info = _resolvePeerInfo(outbound);

    return AgentMessageBlock(
      direction: outbound
          ? AgentMessageDirection.outbound
          : AgentMessageDirection.inbound,
      peerName: info.peerName,
      modelBadge: info.modelBadge.isEmpty ? null : info.modelBadge,
      headerKey: ValueKey('peer-header-${post.seq}'),
      kernelId: info.kernelId,
      avatarTooltip: info.modelBadge.isEmpty
          ? info.peerName
          : '${info.peerName} · ${info.modelBadge}',
      preview: extractMessagePreview(post.body),
      bodyBuilder: (_) => OrchestratorInlineText(
        post.body,
        style: TextStyle(color: p.textMuted, fontSize: 12.5, height: 1.6),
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

/// Scheme B collapsible group that coalesces two or more consecutive
/// [OrchestratorBoardPost] messages into a single quiet plain-text summary line
/// (`团队通信 5 条 · 右搏、左搏、全员`), expanding to the indented list of
/// individual [OrchestratorPeerMessageCard] step rows.
class OrchestratorPeerMessageGroup extends StatefulWidget {
  const OrchestratorPeerMessageGroup({
    super.key,
    required this.posts,
    this.resolveMemberMeta,
    this.onReply,
    this.onOpenMember,
    this.onOpenFileDiff,
  });

  final List<OrchestratorBoardPost> posts;
  final OrchestratorMemberMeta? Function(String idOrName)? resolveMemberMeta;
  final ValueChanged<String>? onReply;
  final ValueChanged<String>? onOpenMember;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  State<OrchestratorPeerMessageGroup> createState() =>
      _OrchestratorPeerMessageGroupState();
}

class _OrchestratorPeerMessageGroupState
    extends State<OrchestratorPeerMessageGroup> {
  bool _expanded = false;
  Offset? _pointerDown;

  List<String> _participantNames() {
    final names = <String>[];
    final seen = <String>{};
    void add(String raw) {
      final t = raw.trim();
      if (t.isEmpty) return;
      final normalized = t.toLowerCase() == 'all' ? '全员' : t;
      if (normalized == '指挥官' || normalized.toLowerCase() == 'coordinator') {
        return;
      }
      if (seen.add(normalized)) names.add(normalized);
    }

    for (final post in widget.posts) {
      final from = post.from.trim();
      final isCoord =
          from == '指挥官' ||
          from.toLowerCase() == 'coordinator' ||
          from == '你' ||
          post.kind == OrchestratorBoardPostKind.humanIntervention;
      add(isCoord ? post.to : post.from);
    }
    return names;
  }

  @override
  Widget build(BuildContext context) {
    final participants = _participantNames();
    final participantsLabel = participants.isEmpty
        ? ''
        : ' · ${participants.join('、')}';

    final header = Listener(
      key: ValueKey('peer-group-header-${widget.posts.first.seq}'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        _pointerDown =
            event.buttons == kPrimaryButton &&
                !HardwareKeyboard.instance.isShiftPressed
            ? event.position
            : null;
      },
      onPointerMove: (event) {
        final down = _pointerDown;
        if (down != null && (event.position - down).distance > 4) {
          _pointerDown = null;
        }
      },
      onPointerUp: (_) {
        if (_pointerDown == null) return;
        _pointerDown = null;
        setState(() => _expanded = !_expanded);
      },
      onPointerCancel: (_) => _pointerDown = null,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '团队通信',
                        style: TextStyle(color: AppColors.text),
                      ),
                      TextSpan(
                        text: ' ${widget.posts.length} 条$participantsLabel',
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                ),
              ),
              const SizedBox(width: 3),
              ChatUnselectable(
                child: Opacity(
                  opacity: hovered || _expanded ? 1 : 0,
                  child: AnimatedRotation(
                    turns: _expanded ? 0.25 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 15,
                      color: hovered ? AppColors.text : AppColors.textMuted,
                    ),
                  ),
                ),
              ),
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
          if (_expanded)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 2, bottom: 6, left: 2),
              padding: const EdgeInsets.only(left: 11),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AppColors.textPrimary.withValues(alpha: 0.08),
                    width: 1,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final post in widget.posts)
                    OrchestratorPeerMessageCard(
                      post: post,
                      resolveMemberMeta: widget.resolveMemberMeta,
                      onReply: widget.onReply,
                      onOpenMember: widget.onOpenMember,
                      onOpenFileDiff: widget.onOpenFileDiff,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
