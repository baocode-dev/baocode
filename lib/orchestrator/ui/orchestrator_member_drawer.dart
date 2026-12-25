import 'package:flutter/material.dart';

import '../../chat/chat_history_view.dart';
import '../../chat/chat_session.dart';
import '../../chat/composer/composer.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_runtime.dart' show OrchestratorRuntime;
import 'orchestrator_card_primitives.dart';
import 'peer_message_card.dart';

/// Embedded live stream for a single orchestrator member shown directly inside
/// the resizable bottom stream pane when the user clicks that member's node on
/// the live canvas.
///
/// Renders the member's real isolated [ChatSession] via [ChatHistoryView] when
/// attached, or falls back cleanly to its brief, owned files, execution traces,
/// and board messages.
class OrchestratorMemberStreamView extends StatelessWidget {
  const OrchestratorMemberStreamView({
    super.key,
    required this.member,
    required this.boardPosts,
    this.workerSession,
    this.orchestratorRuntime,
    this.orchestratorLive = false,
    required this.maxContentWidth,
    this.minimap = false,
    this.onOpenFileDiff,
  });

  final OrchestratorMemberState member;
  final List<OrchestratorBoardPost> boardPosts;
  final ChatSession? workerSession;
  final OrchestratorRuntime? orchestratorRuntime;
  final bool orchestratorLive;
  final double maxContentWidth;
  final bool minimap;
  final ValueChanged<String>? onOpenFileDiff;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    if (workerSession case final session?) {
      final live =
          orchestratorLive && member.status != OrchestratorMemberStatus.killed;
      return ChatHistoryView(
        key: ValueKey(('orch-member-history', member.id)),
        feed: session,
        underTitle: true,
        maxContentWidth: maxContentWidth,
        minimap: minimap,
        orchestratorRuntime: orchestratorRuntime,
        orchestratorLive: live,
      );
    }

    final hasDetails =
        member.brief.trim().isNotEmpty ||
        member.filesOwned.isNotEmpty ||
        member.traces.isNotEmpty ||
        boardPosts.isNotEmpty;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxContentWidth),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          children: [
            if (!hasDetails)
              OrchestratorCardFrame(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${member.name} · ${member.model}',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      member.currentActivity.trim().isNotEmpty
                          ? member.currentActivity.trim()
                          : '暂无该成员的独立对话记录',
                      style: TextStyle(
                        color: p.textMuted,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            if (member.brief.trim().isNotEmpty || member.filesOwned.isNotEmpty)
              OrchestratorCardFrame(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${member.name} · 分工上下文',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (member.brief.trim().isNotEmpty) ...[
                      const SizedBox(height: 5),
                      OrchestratorInlineText(
                        member.brief.trim(),
                        style: TextStyle(
                          color: p.text,
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                    if (member.filesOwned.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: [
                          for (final path in member.filesOwned)
                            OrchestratorFilePill(
                              path: path,
                              onOpenFileDiff: onOpenFileDiff,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            if (member.traces.isNotEmpty) ...[
              const SizedBox(height: 10),
              OrchestratorCardFrame(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '执行轨迹',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    for (final trace in member.traces)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '[${trace.kind}] ${trace.detail}',
                          style: AppFonts.uiCodeStyle(11)
                              .copyWith(color: p.textMuted),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            for (final post in boardPosts) ...[
              const SizedBox(height: 8),
              OrchestratorPeerMessageCard(
                post: post,
                isOutbound:
                    post.fromMemberId == member.id || post.from == member.name,
                onOpenFileDiff: onOpenFileDiff,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Full-height slide-over drawer displaying an individual orchestrator
/// member's independent conversation with direct human takeover.
///
/// Any message sent here is routed straight to the member AND recorded
/// objectively as a `human_intervention` board event so the coordinator and
/// all teammates stay aware of the user's intervention.
class OrchestratorMemberDrawer extends StatefulWidget {
  const OrchestratorMemberDrawer({
    super.key,
    required this.member,
    required this.boardPosts,
    this.workerSession,
    this.orchestratorRuntime,
    this.orchestratorLive = false,
    required this.maxContentWidth,
    this.minimap = false,
    required this.onBack,
    required this.onSendIntervention,
    this.onStopMember,
    this.onFallbackMember,
    this.onOpenFileDiff,
    this.backFocusNode,
  });

  final OrchestratorMemberState member;
  final List<OrchestratorBoardPost> boardPosts;
  final ChatSession? workerSession;
  final OrchestratorRuntime? orchestratorRuntime;
  final bool orchestratorLive;
  final double maxContentWidth;
  final bool minimap;
  final VoidCallback onBack;
  final ValueChanged<ComposerMessage> onSendIntervention;
  final VoidCallback? onStopMember;
  final VoidCallback? onFallbackMember;
  final ValueChanged<String>? onOpenFileDiff;
  final FocusNode? backFocusNode;

  @override
  State<OrchestratorMemberDrawer> createState() =>
      _OrchestratorMemberDrawerState();
}

class _OrchestratorMemberDrawerState extends State<OrchestratorMemberDrawer> {
  final TextEditingController _fallbackInput = TextEditingController();
  final FocusNode _fallbackFocus = FocusNode();

  @override
  void dispose() {
    _fallbackInput.dispose();
    _fallbackFocus.dispose();
    super.dispose();
  }

  void _submitFallbackInput() {
    final text = _fallbackInput.text.trim();
    if (text.isEmpty) return;
    _fallbackInput.clear();
    widget.onSendIntervention(ComposerMessage(text: text));
    _fallbackFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final member = widget.member;
    final workerSession = widget.workerSession;

    return ColoredBox(
      key: const ValueKey('orchestrator-member-drawer'),
      color: AppColors.code,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, p, member),
          Expanded(
            child: OrchestratorMemberStreamView(
              member: member,
              boardPosts: widget.boardPosts,
              workerSession: workerSession,
              orchestratorRuntime: widget.orchestratorRuntime,
              orchestratorLive: widget.orchestratorLive,
              maxContentWidth: widget.maxContentWidth,
              minimap: widget.minimap,
              onOpenFileDiff: widget.onOpenFileDiff,
            ),
          ),
          _buildTakeoverComposer(context, p, member, workerSession),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMemberState member,
  ) {
    final modelLine = member.model.isEmpty
        ? member.agentLabel
        : '${member.agentLabel} · ${member.model}';
    final statusLabel = switch (member.status) {
      OrchestratorMemberStatus.working => '执行中',
      OrchestratorMemberStatus.waiting => '等待中',
      OrchestratorMemberStatus.blocked => '受阻',
      OrchestratorMemberStatus.rateLimited => '限流',
      OrchestratorMemberStatus.done => '已完成',
      OrchestratorMemberStatus.failed => '失败',
      OrchestratorMemberStatus.killed => '已停止',
      OrchestratorMemberStatus.idle => '待命',
    };

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: p.cardBg,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Focus(
            focusNode: widget.backFocusNode,
            child: HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => GestureDetector(
                key: const ValueKey('member-drawer-back-btn'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onBack,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: hovered ? p.hoverBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.arrow_back_rounded,
                        size: 14,
                        color: hovered ? p.textPrimary : p.textMuted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '返回编排面板',
                        style: TextStyle(
                          color: hovered ? p.textPrimary : p.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(width: 1, height: 14, color: p.border),
          const SizedBox(width: 10),
          Icon(Codicons.typeHierarchySub, size: 13.5, color: p.accent),
          const SizedBox(width: 6),
          Text(
            member.name,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              modelLine,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.uiCodeStyle(11).copyWith(color: p.codeFg),
            ),
          ),
          const SizedBox(width: 8),
          OrchestratorTag(
            label: statusLabel,
            backgroundColor: member.status == OrchestratorMemberStatus.done
                ? p.passSoft
                : p.nestedBg,
            foregroundColor: member.status == OrchestratorMemberStatus.done
                ? p.pass
                : p.textMuted,
          ),
          const Spacer(),
          if (widget.onFallbackMember != null &&
              !member.status.isTerminal &&
              member.fallback != null) ...[
            OrchestratorCompactButton(
              key: const ValueKey('member-drawer-fallback-btn'),
              label: '切替补',
              tone: OrchestratorButtonTone.subtle,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              fontSize: 11,
              onTap: widget.onFallbackMember,
            ),
            const SizedBox(width: 6),
          ],
          if (widget.onStopMember != null && !member.status.isTerminal)
            OrchestratorCompactButton(
              key: const ValueKey('member-drawer-stop-btn'),
              label: '停止',
              tone: OrchestratorButtonTone.dangerGhost,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              fontSize: 11,
              onTap: widget.onStopMember,
            ),
        ],
      ),
    );
  }

  Widget _buildTakeoverComposer(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMemberState member,
    ChatSession? workerSession,
  ) {
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxContentWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 5),
                child: Text(
                  '直接接手「${member.name}」· 你的发言会自动客观记入团队事件流并通知指挥官',
                  style: TextStyle(color: p.textFaint, fontSize: 11),
                ),
              ),
              if (workerSession != null)
                ChatComposer(
                  key: ValueKey(('orch-member-composer', member.id)),
                  session: workerSession,
                  draft: workerSession.draft,
                  onIntercept: (message) {
                    widget.onSendIntervention(message);
                    return true;
                  },
                )
              else
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
                  decoration: BoxDecoration(
                    color: p.cardBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('member-drawer-input'),
                          controller: _fallbackInput,
                          focusNode: _fallbackFocus,
                          onSubmitted: (_) => _submitFallbackInput(),
                          style: TextStyle(color: p.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '直接向「${member.name}」下达指令…',
                            hintStyle: TextStyle(
                              color: p.textFaint,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OrchestratorCompactButton(
                        key: const ValueKey('member-drawer-send'),
                        label: '发送',
                        tone: OrchestratorButtonTone.primary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 5,
                        ),
                        fontSize: 12,
                        onTap: _submitFallbackInput,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
