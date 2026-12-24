import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../icons/brand_logos.dart';
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_card_primitives.dart';

/// Restrained text-only action button rendered directly inside BaoCode's single
/// card header / title bar beside the pane icons (zero chunky pill fill).
class OrchestratorHeaderTextButton extends StatelessWidget {
  const OrchestratorHeaderTextButton({
    super.key,
    required this.label,
    this.onTap,
    this.accent = false,
    this.tooltip,
  });

  final String label;
  final VoidCallback? onTap;
  final bool accent;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final child = HoverBuilder(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) {
        final color = accent
            ? (hovered ? p.accent : p.accentText)
            : (hovered ? p.textPrimary : p.textMuted);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: hovered ? p.hoverBg : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: accent ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        );
      },
    );
    if (tooltip == null) return child;
    return Tooltip(
      message: tooltip!,
      waitDuration: const Duration(milliseconds: 350),
      child: child,
    );
  }
}

/// Stacked overlapping circular agent icons matching BaoCode's `StepWebIcons`
/// favicon stack style (outer cutout ring + inner subtle circle + crisp brand
/// mark), showing the distinct agents participating in an orchestration mode.
class OrchestratorAgentIconStack extends StatelessWidget {
  const OrchestratorAgentIconStack({
    super.key,
    required this.agents,
    required this.cutoutColor,
    this.maxVisible = 4,
  });

  final List<
    ({
      String agentId,
      Widget Function(double size, Color color)? iconBuilder,
    })
  >
  agents;
  final Color cutoutColor;
  final int maxVisible;

  static const double badgeSize = 16.0;
  static const double innerSize = 14.0;
  static const double iconSize = 9.0;
  static const double step = 10.5;

  Widget _brandIcon(
    String agentId,
    Widget Function(double size, Color color)? iconBuilder,
    Color color,
  ) {
    if (iconBuilder case final custom?) {
      return SizedBox.square(
        dimension: iconSize,
        child: Center(child: custom(iconSize, color)),
      );
    }
    final canonical = canonicalOrchestratorAgentId(agentId);
    if (canonical == 'claude-code') {
      return const ClaudeColorLogo(size: iconSize);
    }
    final manager = KernelPluginManager.current;
    final endpoint =
        manager?.endpointOf(agentId) ?? manager?.endpointOf(canonical);
    if (endpoint?.iconBuilder case final pluginIcon?) {
      return SizedBox.square(
        dimension: iconSize,
        child: Center(child: pluginIcon(iconSize, color)),
      );
    }
    return switch (canonical) {
      'codex' => BrandLogo('openai', size: iconSize, color: color),
      'antigravity' || 'antigravity-acp' => Image(
        image: const AssetImage('assets/provider_logos/antigravity.png'),
        width: iconSize + 1,
        height: iconSize + 1,
        color: color,
        colorBlendMode: BlendMode.srcIn,
        filterQuality: FilterQuality.medium,
      ),
      _ => Icon(Codicons.typeHierarchySub, size: iconSize, color: color),
    };
  }

  @override
  Widget build(BuildContext context) {
    if (agents.isEmpty) {
      return Icon(
        Codicons.typeHierarchySub,
        size: 12.5,
        color: AppColors.textMuted,
      );
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final visible = agents.length > maxVisible
        ? agents.sublist(0, maxVisible)
        : agents;
    final rest = agents.length - visible.length;
    final stackWidth = badgeSize + (visible.length - 1) * step;
    final innerFill = Color.alphaBlend(
      AppColors.text.withValues(alpha: isDark ? 0.11 : 0.07),
      cutoutColor,
    );
    final outline = AppColors.text.withValues(alpha: isDark ? 0.16 : 0.12);

    return Row(
      key: const ValueKey('orchestrator-agent-icon-stack'),
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: stackWidth,
          height: badgeSize,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (final (i, entry) in visible.indexed)
                Positioned(
                  left: i * step,
                  top: 0,
                  child: Container(
                    width: badgeSize,
                    height: badgeSize,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: cutoutColor,
                    ),
                    child: Container(
                      width: innerSize,
                      height: innerSize,
                      alignment: Alignment.center,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: innerFill,
                      ),
                      foregroundDecoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: outline, width: 0.9),
                      ),
                      child: _brandIcon(
                        entry.agentId,
                        entry.iconBuilder,
                        AppColors.textPrimary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (rest > 0) ...[
          const SizedBox(width: 3),
          Text(
            '+$rest',
            style: TextStyle(
              color: AppColors.textFaint,
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}

/// Slightly lifted capsule pill shown before the conversation title in
/// BaoCode's single header bar: stacked participating agent icons + mode name
/// (inline-editable in Design Mode or via double-click in Standby).
class OrchestratorHeaderTitle extends StatefulWidget {
  const OrchestratorHeaderTitle({
    super.key,
    required this.runtime,
    required this.designing,
    required this.isLive,
    required this.expanded,
    this.replayArchive,
    this.coordinatorStreaming = false,
    this.coordinatorAgentId,
    this.coordinatorIconBuilder,
    this.focusedMember,
    this.conversationTitle = '',
    this.onRenameMode,
    this.onToggleExpanded,
  });

  final OrchestratorRuntime runtime;
  final bool designing;
  final bool isLive;
  final bool expanded;
  final OrchestratorRunArchive? replayArchive;
  final bool coordinatorStreaming;
  final String? coordinatorAgentId;
  final Widget Function(double size, Color color)? coordinatorIconBuilder;
  final OrchestratorMemberState? focusedMember;
  final String conversationTitle;
  final ValueChanged<String>? onRenameMode;
  final VoidCallback? onToggleExpanded;

  @override
  State<OrchestratorHeaderTitle> createState() =>
      _OrchestratorHeaderTitleState();
}

class _OrchestratorHeaderTitleState extends State<OrchestratorHeaderTitle> {
  bool _editingName = false;
  late final TextEditingController _controller = TextEditingController();
  late final FocusNode _focusNode = FocusNode();
  late final FocusNode _keyFocusNode = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _keyFocusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus && _editingName) {
      _commitRename();
    }
  }

  String _currentModeName() {
    if (widget.replayArchive case final replay?) return replay.modeName;
    if (widget.designing) {
      final draftName = widget.runtime.draft?.mode.name.trim() ?? '';
      if (draftName.isNotEmpty) return draftName;
      final pending = widget.runtime.pendingDesignName.trim();
      if (pending.isNotEmpty) return pending;
      return '新建编排模式';
    }
    final activeName = widget.runtime.activeMode?.name.trim() ?? '';
    return activeName.isNotEmpty ? activeName : '编排模式';
  }

  bool get _canRename =>
      widget.onRenameMode != null &&
      widget.replayArchive == null &&
      !widget.isLive;

  void _beginRename() {
    if (!_canRename) return;
    final current = _currentModeName();
    _controller.text = current == '新建编排模式' ? '' : current;
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
    setState(() => _editingName = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _commitRename() {
    if (!_editingName) return;
    final next = _controller.text.trim();
    setState(() => _editingName = false);
    if (next.isNotEmpty) {
      widget.onRenameMode?.call(next);
    }
  }

  void _cancelRename() {
    if (!_editingName) return;
    setState(() => _editingName = false);
  }

  List<
    ({
      String agentId,
      Widget Function(double size, Color color)? iconBuilder,
    })
  >
  _participatingAgents() {
    final seen = <String>{};
    final out =
        <
          ({
            String agentId,
            Widget Function(double size, Color color)? iconBuilder,
          })
        >[];

    void add(
      String? rawId, {
      Widget Function(double size, Color color)? iconBuilder,
    }) {
      if (rawId == null || rawId.trim().isEmpty) return;
      final canonical = canonicalOrchestratorAgentId(rawId);
      if (seen.add(canonical)) {
        out.add((agentId: rawId.trim(), iconBuilder: iconBuilder));
      }
    }

    final replay = widget.replayArchive;
    final mode = replay != null
        ? replay.mode
        : (widget.designing
              ? widget.runtime.draft?.mode
              : widget.runtime.activeMode);

    // 1. Coordinator / Leader agent first.
    final leader = mode?.leader;
    if (leader == null || leader.strategy == OrchestratorLeaderStrategy.inherit) {
      add(
        widget.coordinatorAgentId,
        iconBuilder: widget.coordinatorIconBuilder,
      );
    } else {
      add(leader.agentId);
    }

    // 2. Active/archived members, then configured blueprint roles.
    final members = replay?.members ?? widget.runtime.members;
    for (final m in members) {
      add(m.agentId);
    }
    for (final r in mode?.roles ?? const <OrchestratorRole>[]) {
      add(r.agentId);
    }
    return out;
  }

  static String _formatHHMM(DateTime dt) {
    final local = dt.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _compactStatus() {
    final replay = widget.replayArchive;
    final focused = widget.focusedMember;
    if (replay != null) {
      final time = _formatHHMM(replay.completedAt);
      return focused != null
          ? '历史回看 $time · ${focused.name}'
          : '历史回看 $time';
    }
    if (widget.designing) return '';
    if (widget.isLive) {
      final decision = widget.runtime.pendingDecision;
      if (focused != null) return focused.name;
      if (decision != null) return '待拍板 · ${decision.topic}';
      final alive = widget.runtime.members
          .where((m) => m.status != OrchestratorMemberStatus.killed)
          .toList();
      if (alive.isEmpty) {
        final prompt = widget.runtime.coordinatorActivitySummary;
        return prompt.isNotEmpty ? '分析拆活：$prompt' : '分析拆活中';
      }
      final working = alive
          .where((m) => m.status == OrchestratorMemberStatus.working)
          .length;
      return '$working/${alive.length}';
    }
    return '';
  }

  bool get _isSpinningLive {
    if (!widget.isLive || widget.replayArchive != null) return false;
    if (widget.runtime.pendingDecision != null) return false;
    final working = widget.runtime.members
        .where((m) => m.status == OrchestratorMemberStatus.working)
        .isNotEmpty;
    return widget.coordinatorStreaming ||
        working ||
        widget.runtime.phase == OrchestratorPhase.running;
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final name = _currentModeName();
    final status = _compactStatus();
    final isWarn =
        widget.isLive &&
        widget.replayArchive == null &&
        widget.runtime.pendingDecision != null;
    final agents = _participatingAgents();

    return HoverBuilder(
      cursor: _editingName
          ? SystemMouseCursors.text
          : SystemMouseCursors.click,
      builder: (context, hovered) {
        // Restrained flat subtle capsule (zero glossy bevel or heavy shadow).
        final baseFill = Color.alphaBlend(
          (isDark ? Colors.white : Colors.black).withValues(
            alpha: isDark
                ? (hovered ? 0.085 : 0.058)
                : (hovered ? 0.06 : 0.04),
          ),
          AppColors.surface,
        );
        final borderColor = isWarn
            ? p.warnBorder
            : (hovered || _editingName ? p.borderStrong : p.border);

        // Height 22 (R=11) with 3px left/top/bottom padding around the 16px
        // (R=8) stacked badges keeps inner & outer rounded corners concentric.
        final capsule = Container(
          height: 22,
          padding: const EdgeInsets.fromLTRB(3, 0, 8, 0),
          decoration: BoxDecoration(
            color: baseFill,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: borderColor, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              OrchestratorAgentIconStack(
                agents: agents,
                cutoutColor: baseFill,
              ),
              const SizedBox(width: 5),
              if (_editingName)
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 84,
                    maxWidth: 210,
                  ),
                  child: IntrinsicWidth(
                    child: KeyboardListener(
                      focusNode: _keyFocusNode,
                      onKeyEvent: (event) {
                        if (event is KeyDownEvent &&
                            event.logicalKey == LogicalKeyboardKey.escape) {
                          _cancelRename();
                        }
                      },
                      child: TextField(
                        key: const ValueKey('orchestrator-mode-name-input'),
                        controller: _controller,
                        focusNode: _focusNode,
                        autofocus: true,
                        maxLines: 1,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _commitRename(),
                        onTapOutside: (_) => _commitRename(),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '输入编排名称…',
                          hintStyle: TextStyle(
                            color: p.textFaint,
                            fontSize: 11.5,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 1,
                          ),
                          border: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          enabledBorder: InputBorder.none,
                        ),
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: Text(
                    name,
                    key: const ValueKey('orchestrator-mode-name-display'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              if (!_editingName && widget.designing && hovered && _canRename) ...[
                const SizedBox(width: 4),
                Icon(Codicons.edit, size: 10.5, color: p.textMuted),
              ],
              if (!_editingName && _isSpinningLive) ...[
                const SizedBox(width: 6),
                PixelLoader.agent(size: 9.5, color: p.accent),
              ] else if (!_editingName && isWarn) ...[
                const SizedBox(width: 5),
                Icon(Codicons.question, size: 11.5, color: p.warn),
              ],
              if (!_editingName && status.isNotEmpty) ...[
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isWarn ? p.warnText : p.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );

        final interactive = GestureDetector(
          key: const ValueKey('orchestrator-header-capsule'),
          behavior: HitTestBehavior.opaque,
          onTap: _editingName
              ? null
              : (widget.designing
                    ? (_canRename ? _beginRename : null)
                    : widget.onToggleExpanded),
          child: capsule,
        );

        if (_editingName) return interactive;
        final tooltip = widget.designing && _canRename
            ? '点击修改编排名称'
            : (widget.replayArchive != null
                  ? '点击展开/收起历史拓扑'
                  : '点击展开/收起拓扑');
        return Tooltip(
          message: tooltip,
          waitDuration: const Duration(milliseconds: 500),
          child: interactive,
        );
      },
    );
  }
}

/// Right-aligned pure text action buttons for BaoCode's single header bar
/// (placed directly to the left of the native terminal / side-panel icons).
class OrchestratorHeaderActionsRow extends StatelessWidget {
  const OrchestratorHeaderActionsRow({
    super.key,
    required this.designing,
    required this.hasDraft,
    required this.isLive,
    required this.expanded,
    this.isReplay = false,
    this.focusedMember,
    this.onCancelDesign,
    this.onSaveDraft,
    this.onToggleExpanded,
    this.onEditMode,
    this.onReturnCoordinator,
    this.onExitOrchestrator,
    this.onCloseReplay,
  });

  final bool designing;
  final bool hasDraft;
  final bool isLive;
  final bool expanded;
  final bool isReplay;
  final OrchestratorMemberState? focusedMember;
  final VoidCallback? onCancelDesign;
  final VoidCallback? onSaveDraft;
  final VoidCallback? onToggleExpanded;
  final VoidCallback? onEditMode;
  final VoidCallback? onReturnCoordinator;
  final VoidCallback? onExitOrchestrator;
  final VoidCallback? onCloseReplay;

  @override
  Widget build(BuildContext context) {
    if (designing) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onCancelDesign != null)
            OrchestratorHeaderTextButton(
              key: const ValueKey('canvas-cancel-design-btn'),
              label: '取消',
              onTap: onCancelDesign,
            ),
          if (hasDraft && onSaveDraft != null) ...[
            const SizedBox(width: 2),
            OrchestratorHeaderTextButton(
              key: const ValueKey('canvas-save-btn'),
              label: '保存并启用',
              accent: true,
              onTap: onSaveDraft,
            ),
          ],
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (focusedMember != null && onReturnCoordinator != null) ...[
          OrchestratorHeaderTextButton(
            key: const ValueKey('orchestrator-return-coordinator-btn'),
            label: isReplay ? '返回主对话' : '切回指挥官',
            accent: true,
            onTap: onReturnCoordinator,
          ),
          const SizedBox(width: 2),
        ],
        if (onToggleExpanded != null)
          OrchestratorHeaderTextButton(
            key: const ValueKey('orchestrator-dock-toggle-btn'),
            label: expanded ? '收起' : '展开',
            onTap: onToggleExpanded,
          ),
        if (!isReplay && !isLive && onEditMode != null) ...[
          const SizedBox(width: 2),
          OrchestratorHeaderTextButton(
            key: const ValueKey('orchestrator-dock-edit-btn'),
            label: '编辑',
            onTap: onEditMode,
          ),
        ],
        if (isReplay && onCloseReplay != null) ...[
          const SizedBox(width: 2),
          OrchestratorHeaderTextButton(
            key: const ValueKey('orchestrator-replay-close-btn'),
            label: '关闭',
            onTap: onCloseReplay,
          ),
        ] else if (!isReplay && onExitOrchestrator != null) ...[
          const SizedBox(width: 2),
          OrchestratorHeaderTextButton(
            key: const ValueKey('canvas-exit-orchestrator-btn'),
            label: '退出',
            tooltip: '退出编排',
            onTap: onExitOrchestrator,
          ),
        ],
      ],
    );
  }
}
