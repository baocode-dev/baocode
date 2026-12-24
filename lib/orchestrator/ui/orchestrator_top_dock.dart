import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_canvas.dart';
import 'orchestrator_card_primitives.dart';

/// Background-task-style collapsible topology dock mounted cleanly at the top
/// of the conversation while an orchestrator mode is ready (standby), live, or
/// replaying a historical run.
///
/// The main conversation stream (`ChatHistoryView` or focused member stream)
/// always remains the primary `Expanded` region below this dock:
/// - Standby: starts collapsed as a single-row bar; click to expand & tweak.
/// - Live run: auto-expands with bounded height + draggable bottom resize bar;
///   can be collapsed to 1 row anytime without disrupting execution.
/// - Completed / exited: retires automatically off the top (reopenable on
///   demand via `查看拓扑` on any historical delivery card in `历史回看` mode).
class OrchestratorTopDock extends StatefulWidget {
  const OrchestratorTopDock({
    super.key,
    required this.runtime,
    required this.expanded,
    required this.expandedHeight,
    required this.isLive,
    this.replayArchive,
    this.camera,
    this.coordinatorStreaming = false,
    this.focusedMember,
    this.coordinatorAgentId,
    this.coordinatorIconBuilder,
    this.coordinatorModelId,
    this.coordinatorModelLabel,
    this.coordinatorEffort,
    this.coordinatorModelOptions = const [],
    this.coordinatorEffortOptions = const [],
    this.onSelectCoordinatorModelAndEffort,
    required this.onToggleExpanded,
    required this.onResizeDelta,
    this.onSelectFocusNode,
    this.onReturnCoordinator,
    this.onEditMode,
    this.onExitOrchestrator,
    this.onCloseReplay,
    this.onSelectDecision,
    this.onUpdateActiveMode,
    this.onDeleteMode,
    this.onStopMember,
    this.onFallbackMember,
  });

  final OrchestratorRuntime runtime;
  final bool expanded;
  final double expandedHeight;
  final bool isLive;
  final OrchestratorRunArchive? replayArchive;
  final TransformationController? camera;
  final bool coordinatorStreaming;
  final OrchestratorMemberState? focusedMember;

  final String? coordinatorAgentId;
  final Widget Function(double size, Color color)? coordinatorIconBuilder;
  final String? coordinatorModelId;
  final String? coordinatorModelLabel;
  final String? coordinatorEffort;
  final List<OrchestratorModelOption> coordinatorModelOptions;
  final List<String> coordinatorEffortOptions;
  final void Function({String? modelId, String? effortId})?
  onSelectCoordinatorModelAndEffort;

  final VoidCallback onToggleExpanded;
  final ValueChanged<double> onResizeDelta;
  final ValueChanged<String?>? onSelectFocusNode;
  final VoidCallback? onReturnCoordinator;
  final VoidCallback? onEditMode;
  final VoidCallback? onExitOrchestrator;
  final VoidCallback? onCloseReplay;
  final void Function(String decisionId, OrchestratorDecisionOption option)?
  onSelectDecision;
  final ValueChanged<OrchestratorMode>? onUpdateActiveMode;
  final ValueChanged<String>? onDeleteMode;
  final ValueChanged<String>? onStopMember;
  final ValueChanged<String>? onFallbackMember;

  @override
  State<OrchestratorTopDock> createState() => _OrchestratorTopDockState();
}

class _OrchestratorTopDockState extends State<OrchestratorTopDock> {
  bool _dividerHovered = false;
  bool _dividerDragging = false;

  static String _formatHHMM(DateTime dt) {
    final local = dt.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Widget _buildHeaderLeading(OrchestratorPalette p) {
    final replay = widget.replayArchive;
    final focused = widget.focusedMember;
    if (replay != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Codicons.history, size: 12.5, color: p.textMuted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '历史回看 · ${replay.modeName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            _formatHHMM(replay.completedAt),
            style: AppFonts.uiCodeStyle(11).copyWith(
              color: p.textFaint,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (focused != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                '· 查看「${focused.name}」',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.textMuted, fontSize: 11.5),
              ),
            ),
          ],
        ],
      );
    }

    final mode = widget.runtime.activeMode;
    final modeName = mode?.name ?? '编排模式';
    if (widget.isLive) {
      final decision = widget.runtime.pendingDecision;
      final alive = widget.runtime.members
          .where((m) => m.status != OrchestratorMemberStatus.killed)
          .toList();
      final workingCount = alive
          .where((m) => m.status == OrchestratorMemberStatus.working)
          .length;
      final spinning =
          decision == null &&
          (widget.coordinatorStreaming ||
              workingCount > 0 ||
              widget.runtime.phase == OrchestratorPhase.running);

      final String statusLine;
      if (focused != null) {
        statusLine = '正在与「${focused.name}」对话';
      } else if (decision != null) {
        statusLine = '待拍板 · ${decision.topic}';
      } else if (alive.isEmpty) {
        final prompt = widget.runtime.coordinatorActivitySummary;
        statusLine = prompt.isNotEmpty ? '分析拆活：$prompt' : '分析拆活中';
      } else {
        statusLine = '执行中 $workingCount/${alive.length}';
      }

      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (decision != null)
            Icon(Codicons.question, size: 12.5, color: p.warn)
          else if (spinning)
            PixelLoader.agent(size: 11, color: p.accent)
          else
            Icon(Codicons.typeHierarchySub, size: 12.5, color: p.accent),
          const SizedBox(width: 7),
          Text(
            modeName,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '· $statusLine',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: decision != null ? p.warnText : p.textMuted,
                fontSize: 11.5,
              ),
            ),
          ),
        ],
      );
    }

    final roleCount = mode?.roles.length ?? 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Codicons.typeHierarchySub, size: 12.5, color: p.accent),
        const SizedBox(width: 7),
        Text(
          modeName,
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            widget.expanded
                ? '· $roleCount 角色就绪 · 点节点改模型与思考强度'
                : '· $roleCount 角色就绪 · 展开可微调模型',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textMuted, fontSize: 11.5),
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderButton({
    Key? key,
    required OrchestratorPalette p,
    required String label,
    IconData? icon,
    String? tooltip,
    VoidCallback? onTap,
  }) {
    final child = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: hovered ? p.hoverBg : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (label.isNotEmpty)
                Text(
                  label,
                  style: TextStyle(
                    color: hovered ? p.textPrimary : p.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              if (label.isNotEmpty && icon != null) const SizedBox(width: 3),
              if (icon != null)
                Icon(
                  icon,
                  size: 12,
                  color: hovered ? p.textPrimary : p.textMuted,
                ),
            ],
          ),
        ),
      ),
    );
    if (tooltip == null) return child;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final isReplay = widget.replayArchive != null;
    final focused = widget.focusedMember;
    final activeDivider = _dividerHovered || _dividerDragging;

    return Column(
      key: ValueKey(
        widget.expanded
            ? 'orchestrator-top-dock-expanded'
            : 'orchestrator-top-dock-collapsed',
      ),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact header bar (resembles BaoCode's ActivityStrip / TodoDock)
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border(bottom: BorderSide(color: p.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('orchestrator-dock-header-toggle'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onToggleExpanded,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _buildHeaderLeading(p),
                    ),
                  ),
                ),
              ),
              if (focused != null && widget.onReturnCoordinator != null) ...[
                _buildHeaderButton(
                  key: const ValueKey('orchestrator-return-coordinator-btn'),
                  p: p,
                  label: isReplay ? '← 返回主对话' : '← 切回指挥官',
                  onTap: widget.onReturnCoordinator,
                ),
                const SizedBox(width: 4),
              ],
              _buildHeaderButton(
                key: const ValueKey('orchestrator-dock-toggle-btn'),
                p: p,
                label: widget.expanded ? '收起' : '展开',
                icon: widget.expanded
                    ? Codicons.chevronUp
                    : Codicons.chevronDown,
                onTap: widget.onToggleExpanded,
              ),
              if (!isReplay && !widget.isLive && widget.onEditMode != null) ...[
                const SizedBox(width: 2),
                _buildHeaderButton(
                  key: const ValueKey('orchestrator-dock-edit-btn'),
                  p: p,
                  label: '编辑',
                  onTap: widget.onEditMode,
                ),
              ],
              const SizedBox(width: 2),
              if (isReplay)
                _buildHeaderButton(
                  key: const ValueKey('orchestrator-replay-close-btn'),
                  p: p,
                  label: '关闭',
                  icon: Codicons.close,
                  onTap: widget.onCloseReplay,
                )
              else if (widget.onExitOrchestrator != null)
                _buildHeaderButton(
                  key: const ValueKey('canvas-exit-orchestrator-btn'),
                  p: p,
                  label: '',
                  icon: Codicons.close,
                  tooltip: '退出编排',
                  onTap: widget.onExitOrchestrator,
                ),
            ],
          ),
        ),

        // Bounded topology canvas + draggable bottom resize bar when expanded
        if (widget.expanded) ...[
          SizedBox(
            key: const ValueKey('orchestrator-top-dock-canvas'),
            height: widget.expandedHeight,
            child: OrchestratorInfiniteCanvas(
              runtime: widget.runtime,
              camera: widget.camera,
              replayArchive: widget.replayArchive,
              liveOverride: isReplay ? true : widget.isLive,
              showTopRightButtons: false,
              focusedNodeId: focused?.id ?? 'leader',
              coordinatorStreaming: !isReplay && widget.coordinatorStreaming,
              coordinatorAgentId: widget.coordinatorAgentId,
              coordinatorIconBuilder: widget.coordinatorIconBuilder,
              coordinatorModelId: widget.coordinatorModelId,
              coordinatorModelLabel: widget.coordinatorModelLabel,
              coordinatorEffort: widget.coordinatorEffort,
              coordinatorModelOptions: widget.coordinatorModelOptions,
              coordinatorEffortOptions: widget.coordinatorEffortOptions,
              onSelectCoordinatorModelAndEffort:
                  widget.onSelectCoordinatorModelAndEffort,
              onSelectFocusNode: widget.onSelectFocusNode,
              onSelectDecision: isReplay ? null : widget.onSelectDecision,
              onUpdateActiveMode: isReplay ? null : widget.onUpdateActiveMode,
              onEditMode: (!isReplay && widget.onEditMode != null)
                  ? (_) => widget.onEditMode!()
                  : null,
              onDeleteMode: isReplay ? null : widget.onDeleteMode,
              onOpenMember: widget.onSelectFocusNode,
              onFocusCoordinator: widget.onReturnCoordinator,
              onStopMember: isReplay ? null : widget.onStopMember,
              onFallbackMember: isReplay ? null : widget.onFallbackMember,
            ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.resizeRow,
            onEnter: (_) => setState(() => _dividerHovered = true),
            onExit: (_) => setState(() => _dividerHovered = false),
            child: GestureDetector(
              key: const ValueKey('orchestrator-dock-resize-handle'),
              behavior: HitTestBehavior.opaque,
              onDoubleTap: widget.onToggleExpanded,
              onVerticalDragStart: (_) =>
                  setState(() => _dividerDragging = true),
              onVerticalDragEnd: (_) =>
                  setState(() => _dividerDragging = false),
              onVerticalDragCancel: () =>
                  setState(() => _dividerDragging = false),
              onVerticalDragUpdate: (details) =>
                  widget.onResizeDelta(details.delta.dy),
              child: SizedBox(
                height: 12,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: activeDivider ? p.borderStrong : p.border,
                    ),
                    Container(
                      width: 36,
                      height: 3,
                      decoration: BoxDecoration(
                        color: activeDivider
                            ? p.accent
                            : p.textFaint.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
