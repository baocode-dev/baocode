import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/own_selection.dart';
import '../../theme/app_theme.dart';
import '../orchestrator_events.dart';
import 'orchestrator_card_primitives.dart';

/// Collapsible single-line live activity row for an active orchestration member.
///
/// Collapsed: one compact row (`Role · Agent · Model · activity · N files ·
/// elapsed · chevron`) with zero noisy badges or blinking indicators.
/// Expanded inline: recent tool trace lines (`[read]`, `[edit]`, `[run]`) plus
/// a compact direct-message input bar to talk straight to that member.
class OrchestratorMemberActivityRow extends StatefulWidget {
  const OrchestratorMemberActivityRow({
    super.key,
    required this.member,
    this.expanded,
    this.onToggle,
    this.onDirectMessage,
  });

  final OrchestratorMemberState member;

  /// Controlled expansion state. When null, expansion is managed locally.
  final bool? expanded;
  final VoidCallback? onToggle;

  /// Invoked with `(member.id, text)` when the user sends a direct message.
  final void Function(String memberId, String text)? onDirectMessage;

  @override
  State<OrchestratorMemberActivityRow> createState() =>
      _OrchestratorMemberActivityRowState();
}

class _OrchestratorMemberActivityRowState
    extends State<OrchestratorMemberActivityRow> {
  bool _localExpanded = false;
  late final TextEditingController _inputController;

  bool get _isExpanded => widget.expanded ?? _localExpanded;

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController();
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _handleToggle() {
    if (widget.onToggle case final toggle?) {
      toggle();
    } else {
      setState(() => _localExpanded = !_localExpanded);
    }
  }

  void _handleSend() {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;
    widget.onDirectMessage?.call(widget.member.id, text);
    _inputController.clear();
  }

  String _activityText(OrchestratorMemberState m) {
    if (m.currentActivity.trim().isNotEmpty) return m.currentActivity.trim();
    return switch (m.status) {
      OrchestratorMemberStatus.working => '正在执行任务…',
      OrchestratorMemberStatus.waiting => '等待交接通知',
      OrchestratorMemberStatus.blocked => '等待确认或依赖解除',
      OrchestratorMemberStatus.rateLimited => '触发限流，等待替补接力',
      OrchestratorMemberStatus.done => '已完成当前阶段',
      OrchestratorMemberStatus.failed => '执行异常',
      OrchestratorMemberStatus.killed => '已结束',
      OrchestratorMemberStatus.idle => '待命',
    };
  }

  String _metaText(OrchestratorMemberState m) {
    final parts = <String>[
      if (m.editedFilesCount > 0) '改 ${m.editedFilesCount} 文件',
      if (m.elapsed.inSeconds > 0) formatOrchestratorDuration(m.elapsed),
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    return switch (m.status) {
      OrchestratorMemberStatus.done => '已完成',
      OrchestratorMemberStatus.failed => '失败',
      OrchestratorMemberStatus.blocked => '阻塞',
      OrchestratorMemberStatus.rateLimited => '限流',
      _ => '待命',
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final m = widget.member;
    final open = _isExpanded;
    final modelLine = m.model.isEmpty ? m.agentLabel : '${m.agentLabel} · ${m.model}';
    final activity = _activityText(m);
    final meta = _metaText(m);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: p.nestedBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: open ? p.borderStrong : p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            expanded: open,
            label: '${m.name} $activity',
            child: HoverBuilder(
              cursor: SystemMouseCursors.click,
              builder: (context, hovered) => GestureDetector(
                key: ValueKey('member-row-header-${m.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: _handleToggle,
                child: Container(
                  color: hovered ? p.hoverBg : Colors.transparent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, leftBox) {
                            final tight = leftBox.maxWidth < 260;
                            return Row(
                              children: [
                                Flexible(
                                  flex: tight ? 2 : 0,
                                  child: Text(
                                    m.name,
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
                                  flex: tight ? 2 : 0,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 180,
                                    ),
                                    child: Text(
                                      modelLine,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppFonts.uiCodeStyle(
                                        10.5,
                                      ).copyWith(color: p.textFaint),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  flex: tight ? 3 : 1,
                                  child: Text(
                                    activity,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: p.textMuted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        meta,
                        maxLines: 1,
                        style: AppFonts.uiCodeStyle(11).copyWith(
                          color: p.textFaint,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        open
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: p.textFaint,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (open) _buildExpandedDetail(context, p, m),
        ],
      ),
    );
  }

  Widget _buildExpandedDetail(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMemberState m,
  ) {
    final traces = m.traces;
    return Container(
      key: ValueKey('member-row-detail-${m.id}'),
      decoration: BoxDecoration(
        color: p.recessedBg,
        border: Border(top: BorderSide(color: p.border)),
      ),
      padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (traces.isNotEmpty) ...[
            for (var i = 0; i < traces.length; i++) ...[
              if (i > 0) const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 58,
                    child: Text(
                      '[${traces[i].kind}]',
                      style: AppFonts.uiCodeStyle(
                        11,
                      ).copyWith(color: p.textFaint),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      traces[i].detail,
                      style: AppFonts.uiCodeStyle(
                        11,
                      ).copyWith(color: p.textMuted),
                    ),
                  ),
                ],
              ),
            ],
          ] else
            Text(
              '暂无工具调用记录',
              style: AppFonts.uiCodeStyle(11).copyWith(color: p.textFaint),
            ),
          const SizedBox(height: 8),
          OwnSelection(
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: ValueKey('member-direct-input-${m.id}'),
                    controller: _inputController,
                    onSubmitted: (_) => _handleSend(),
                    style: TextStyle(color: p.text, fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: p.cardBg,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 7,
                      ),
                      hintText: '直接对「${m.name}」补充要求（不打扰其他成员）…',
                      hintStyle: TextStyle(color: p.textFaint, fontSize: 11.5),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: p.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: p.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: p.violet),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                OrchestratorCompactButton(
                  key: ValueKey('member-direct-send-${m.id}'),
                  label: '发送',
                  tone: OrchestratorButtonTone.primary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  fontSize: 11.5,
                  onTap: _handleSend,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact vertical stack of [OrchestratorMemberActivityRow]s with tight 5px
/// spacing matching BaoCode's war-room stream.
class OrchestratorMemberActivityStack extends StatelessWidget {
  const OrchestratorMemberActivityStack({
    super.key,
    required this.members,
    this.isMemberExpanded,
    this.onToggleMemberExpanded,
    this.onDirectMessage,
  });

  final List<OrchestratorMemberState> members;
  final bool Function(String memberId)? isMemberExpanded;
  final ValueChanged<String>? onToggleMemberExpanded;
  final void Function(String memberId, String text)? onDirectMessage;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < members.length; i++) ...[
          if (i > 0) const SizedBox(height: 5),
          OrchestratorMemberActivityRow(
            member: members[i],
            expanded: isMemberExpanded?.call(members[i].id),
            onToggle: onToggleMemberExpanded == null
                ? null
                : () => onToggleMemberExpanded!(members[i].id),
            onDirectMessage: onDirectMessage,
          ),
        ],
      ],
    );
  }
}
