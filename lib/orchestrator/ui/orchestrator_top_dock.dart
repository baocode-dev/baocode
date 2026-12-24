import 'package:flutter/material.dart';

import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_canvas.dart';
import 'orchestrator_card_primitives.dart';
import 'orchestrator_header_controls.dart';

/// Background-task-style collapsible topology dock mounted cleanly at the top
/// of the conversation while an orchestrator mode is ready (standby), live, or
/// replaying a historical run.
///
/// When hosted inside a titled BaoCode card (`showEmbeddedHeader: false`), all
/// mode title, status, and pure-text action buttons (`展开/收起 · 编辑 · 退出`)
/// live inside BaoCode's single native card header (zero double-stacked headers),
/// and this widget renders only the transparent topology canvas + bottom
/// draggable resize divider when expanded.
class OrchestratorTopDock extends StatefulWidget {
  const OrchestratorTopDock({
    super.key,
    required this.runtime,
    required this.expanded,
    required this.expandedHeight,
    required this.isLive,
    this.showEmbeddedHeader = false,
    this.paintLocalBackdrop = false,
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
    this.onRenameMode,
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
  final bool showEmbeddedHeader;
  final bool paintLocalBackdrop;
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
  final ValueChanged<String>? onRenameMode;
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

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final isReplay = widget.replayArchive != null;
    final focused = widget.focusedMember;
    final activeDivider = _dividerHovered || _dividerDragging;

    // Inside a titled card header, collapsed standby renders zero extra bar
    // below the native header (all controls already live in that single header).
    if (!widget.showEmbeddedHeader && !widget.expanded) {
      return const SizedBox.shrink(
        key: ValueKey('orchestrator-top-dock-collapsed'),
      );
    }

    return Column(
      key: ValueKey(
        widget.expanded
            ? 'orchestrator-top-dock-expanded'
            : 'orchestrator-top-dock-collapsed',
      ),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showEmbeddedHeader)
          Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OrchestratorHeaderTitle(
                      runtime: widget.runtime,
                      designing: false,
                      isLive: widget.isLive,
                      expanded: widget.expanded,
                      replayArchive: widget.replayArchive,
                      coordinatorStreaming: widget.coordinatorStreaming,
                      coordinatorAgentId: widget.coordinatorAgentId,
                      coordinatorIconBuilder: widget.coordinatorIconBuilder,
                      focusedMember: focused,
                      onRenameMode: widget.onRenameMode,
                      onToggleExpanded: widget.onToggleExpanded,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OrchestratorHeaderActionsRow(
                  designing: false,
                  hasDraft: false,
                  isLive: widget.isLive,
                  expanded: widget.expanded,
                  isReplay: isReplay,
                  focusedMember: focused,
                  onToggleExpanded: widget.onToggleExpanded,
                  onEditMode: widget.onEditMode,
                  onReturnCoordinator: widget.onReturnCoordinator,
                  onExitOrchestrator: widget.onExitOrchestrator,
                  onCloseReplay: widget.onCloseReplay,
                ),
              ],
            ),
          ),

        // Topology canvas + draggable bottom resize divider when expanded
        if (widget.expanded) ...[
          SizedBox(
            key: const ValueKey('orchestrator-top-dock-canvas'),
            height: widget.expandedHeight,
            child: OrchestratorInfiniteCanvas(
              runtime: widget.runtime,
              camera: widget.camera,
              paintLocalBackdrop: widget.paintLocalBackdrop,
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
