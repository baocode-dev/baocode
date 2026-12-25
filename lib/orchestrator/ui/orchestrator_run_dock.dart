import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../chat/panels/panel_card.dart' show DockBar, DockRadius;
import '../../chat/session_links.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';

/// Remembers each conversation's collapse choice across switches, matching
/// [TodoDock].
final Expando<bool> _rememberedOpen = Expando('orchestrator run dock open');

/// Compact, high-density Orchestrator runtime tracking card docked directly
/// above the composer at the [TodoDock] slot.
///
/// Mirrors [TodoDock]'s visual language ([OpticalHoverRim.card],
/// [DockBar.innerHeight], [DockBar.fontSize], [AnimatedSize],
/// [AnimatedSwitcher], rotating [Codicons.chevronUp], [maxListHeight] = 220,
/// and [Expando] collapse memory) with restrained factual typography and zero
/// decorative status badges or indicator dots.
class OrchestratorRunDock extends StatefulWidget {
  const OrchestratorRunDock({
    super.key,
    required this.runtime,
    this.stateKey,
    this.onOpenNode,
  });

  final OrchestratorRuntime? runtime;

  /// Conversation object used to remember collapse state across switches.
  final Object? stateKey;

  /// Optional override for clicking a child node row; defaults to
  /// `SessionLinks.of(context)?.open(node.sessionId ?? node.name)`.
  final ValueChanged<OrchestratorNodeState>? onOpenNode;

  static const double maxListHeight = 220.0;

  @override
  State<OrchestratorRunDock> createState() => _OrchestratorRunDockState();
}

class _OrchestratorRunDockState extends State<OrchestratorRunDock> {
  late bool _open;

  bool _savedOpenFor(Object? key) =>
      key == null ? false : (_rememberedOpen[key] ?? false);

  @override
  void initState() {
    super.initState();
    _open = _savedOpenFor(widget.stateKey);
  }

  @override
  void didUpdateWidget(covariant OrchestratorRunDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _open = _savedOpenFor(widget.stateKey);
    }
  }

  void _toggle() {
    setState(() {
      _open = !_open;
      if (widget.stateKey case final key?) {
        _rememberedOpen[key] = _open;
      }
    });
  }

  bool _shouldShow(OrchestratorRuntime? runtime) {
    if (runtime == null) return false;
    if (runtime.nodes.isNotEmpty) return true;
    return runtime.isV2Enabled && runtime.phase == OrchestratorPhase.running;
  }

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    if (runtime == null) {
      return _wrapVisibility(shown: false, child: null);
    }
    return ListenableBuilder(
      listenable: runtime,
      builder: (context, _) {
        final visible = _shouldShow(runtime);
        return _wrapVisibility(
          shown: visible,
          child: visible
              ? _OrchestratorRunCard(
                  runtime: runtime,
                  open: _open,
                  onToggle: _toggle,
                  onOpenNode: widget.onOpenNode,
                )
              : null,
        );
      },
    );
  }

  Widget _wrapVisibility({required bool shown, required Widget? child}) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 150),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: (current, gone) => Stack(
          fit: StackFit.passthrough,
          alignment: Alignment.bottomCenter,
          children: [
            for (final panel in gone)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(child: panel),
              ),
            ?current,
          ],
        ),
        child: !shown || child == null
            ? const SizedBox(
                width: double.infinity,
                key: ValueKey('orchestrator-run-dock-none'),
              )
            : Padding(
                key: const ValueKey('orchestrator-run-dock'),
                padding: const EdgeInsets.only(bottom: 8),
                child: child,
              ),
      ),
    );
  }
}

class _OrchestratorRunCard extends StatefulWidget {
  const _OrchestratorRunCard({
    required this.runtime,
    required this.open,
    required this.onToggle,
    this.onOpenNode,
  });

  final OrchestratorRuntime runtime;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<OrchestratorNodeState>? onOpenNode;

  @override
  State<_OrchestratorRunCard> createState() => _OrchestratorRunCardState();
}

class _OrchestratorRunCardState extends State<_OrchestratorRunCard>
    with SingleTickerProviderStateMixin {
  static const _headerHeight = DockBar.innerHeight;
  static const _collapsedRadius = DockRadius.pill;
  static const _expandedRadius = DockRadius.card;
  static const _titleStyle = TextStyle(
    fontSize: DockBar.fontSize,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 200),
    value: widget.open ? 1.0 : 0.0,
  );
  late final Animation<double> _sizeCurve = CurvedAnimation(
    parent: _expand,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _fadeCurve = CurvedAnimation(
    parent: _expand,
    curve: const Interval(0.15, 1.0, curve: Curves.easeOut),
    reverseCurve: const Interval(0.0, 0.7, curve: Curves.easeIn),
  );
  late final Animation<double> _chevronTurns = Tween<double>(
    begin: 0.0,
    end: 0.5,
  ).animate(_sizeCurve);

  @override
  void didUpdateWidget(covariant _OrchestratorRunCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _expand.forward();
      } else {
        _expand.reverse();
      }
    }
  }

  @override
  void dispose() {
    _expand.dispose();
    super.dispose();
  }

  String _headerSummary(OrchestratorRuntime runtime) {
    final title = (runtime.frame?.title.trim().isNotEmpty ?? false)
        ? runtime.frame!.title.trim()
        : '编排模式';
    final nodes = runtime.nodes;
    if (nodes.isEmpty) {
      return switch (runtime.phase) {
        OrchestratorPhase.running => '$title · 调度中',
        OrchestratorPhase.completed => '$title · 已完成',
        OrchestratorPhase.drafting => '$title · 待确认',
        _ => title,
      };
    }
    final running = runtime.runningNodeCount;
    if (running > 0) {
      return '$title · $running/${nodes.length} 运行中';
    }
    if (runtime.phase == OrchestratorPhase.completed) {
      return '$title · ${nodes.length} 节点已完成';
    }
    final doneCount = nodes
        .where((n) => n.status == OrchestratorMemberStatus.done)
        .length;
    return '$title · $doneCount/${nodes.length} 完成';
  }

  String _nodeActivityText(OrchestratorNodeState node) {
    final parts = <String>[];
    final activity = node.lastActivity.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (activity.isNotEmpty) {
      parts.add(activity);
    } else {
      parts.add(switch (node.status) {
        OrchestratorMemberStatus.working => '运行中',
        OrchestratorMemberStatus.rateLimited => '限流接力',
        OrchestratorMemberStatus.waiting => '等待中',
        OrchestratorMemberStatus.blocked => '阻塞',
        OrchestratorMemberStatus.done => '已完成',
        OrchestratorMemberStatus.failed => '失败',
        OrchestratorMemberStatus.killed => '已停止',
        OrchestratorMemberStatus.idle => '空闲',
      });
    }
    if (node.editedFilesCount > 0) {
      parts.add('${node.editedFilesCount} 文件');
    }
    return parts.join(' · ');
  }

  void _openNode(BuildContext context, OrchestratorNodeState node) {
    if (widget.onOpenNode case final cb?) {
      cb(node);
      return;
    }
    final target = (node.sessionId != null && node.sessionId!.trim().isNotEmpty)
        ? node.sessionId!.trim()
        : node.name;
    SessionLinks.of(context)?.open(target);
  }

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    final nodes = runtime.nodes;
    final summary = _headerSummary(runtime);
    final boardCount = runtime.boardEntryCount;
    final showBoardCount =
        boardCount > 0 ||
        (runtime.boardPath != null && runtime.boardPath!.isNotEmpty);

    return AnimatedBuilder(
      animation: _sizeCurve,
      builder: (context, child) {
        final radius = BorderRadius.circular(
          lerpDouble(_collapsedRadius, _expandedRadius, _sizeCurve.value)!,
        );
        return OpticalHoverRim.card(
          borderRadius: radius,
          margin: const EdgeInsets.symmetric(horizontal: 10),
          showInnerTopHighlight: true,
          enabled: true,
          clipBehavior: Clip.antiAlias,
          fallbackDecoration: BoxDecoration(
            color: AppColors.bubbleFill,
            borderRadius: radius,
            border: Border.all(color: AppColors.bubbleBorder()),
          ),
          child: child!,
        );
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => Semantics(
              button: true,
              label: widget.open ? '收起编排节点列表' : '展开编排节点列表',
              child: GestureDetector(
                key: const ValueKey('orchestrator-run-dock-header'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggle,
                child: OpticalControlSurface(
                  tier: OpticalControlTier.row,
                  hovered: hovered,
                  enableHoverRim: false,
                  showSelectedOutline: false,
                  height: _headerHeight,
                  padding: const EdgeInsets.only(left: 11, right: 12),
                  borderRadius: BorderRadius.zero,
                  fallbackDecoration: hovered
                      ? BoxDecoration(color: AppColors.bubbleHover)
                      : null,
                  child: Row(
                    children: [
                      Icon(
                        Codicons.typeHierarchySub,
                        size: 14,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _titleStyle.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (showBoardCount) ...[
                        const SizedBox(width: 8),
                        Text(
                          '共识 $boardCount 条',
                          key: const ValueKey('orchestrator-run-dock-board'),
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 11.5,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      RotationTransition(
                        turns: _chevronTurns,
                        child: Icon(
                          Codicons.chevronUp,
                          size: 14,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _expand,
            builder: (context, child) {
              if (_expand.isDismissed) return const SizedBox.shrink();
              return SizeTransition(
                sizeFactor: _sizeCurve,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: _fadeCurve, child: child),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxHeight: OrchestratorRunDock.maxListHeight,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 2, bottom: 6),
                child: nodes.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 32,
                          vertical: 6,
                        ),
                        child: Text(
                          '等待指挥官派发节点…',
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12,
                          ),
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final node in nodes) _buildNodeRow(context, node),
                        ],
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNodeRow(BuildContext context, OrchestratorNodeState node) {
    final modelText = formatOrchestratorModelAndEffort(node.model, node.effort);
    final modelLabel = modelText.isNotEmpty ? modelText : node.agentLabel;
    final activity = _nodeActivityText(node);

    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: ValueKey('orchestrator-run-node-${node.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _openNode(context, node),
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          enableHoverRim: false,
          showSelectedOutline: false,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          borderRadius: BorderRadius.zero,
          fallbackDecoration: hovered
              ? BoxDecoration(color: AppColors.bubbleHover)
              : null,
          child: Row(
            children: [
              const SizedBox(width: 20),
              Text(
                node.name,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (modelLabel.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  modelLabel,
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  activity,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 11.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Codicons.chevronRight,
                size: 12,
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
