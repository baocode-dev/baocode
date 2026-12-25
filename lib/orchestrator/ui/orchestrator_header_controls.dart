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
    this.danger = false,
    this.tooltip,
  });

  final String label;
  final VoidCallback? onTap;
  final bool accent;
  final bool danger;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final child = HoverBuilder(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) {
        final color = danger
            ? (hovered ? p.reject : p.textMuted)
            : accent
            ? (hovered ? p.accent : p.accentText)
            : (hovered ? p.textPrimary : p.textMuted);
        final bg = hovered
            ? (danger ? p.reject.withValues(alpha: 0.12) : p.hoverBg)
            : Colors.transparent;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: bg,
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

/// Compact row of bare colored agent/kernel icons (zero heavy circle frames or
/// opaque rings) showing the distinct agents participating in an orchestration
/// mode.
class OrchestratorAgentIconStack extends StatelessWidget {
  const OrchestratorAgentIconStack({
    super.key,
    required this.agents,
    this.cutoutColor = Colors.transparent,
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

  static const double iconSize = 13.0;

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
      'antigravity' || 'antigravity-acp' => const Image(
        image: AssetImage('assets/provider_logos/antigravity.png'),
        width: iconSize,
        height: iconSize,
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
        size: 13,
        color: AppColors.textMuted,
      );
    }
    final visible = agents.length > maxVisible
        ? agents.sublist(0, maxVisible)
        : agents;
    final rest = agents.length - visible.length;

    return Row(
      key: const ValueKey('orchestrator-agent-icon-stack'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, entry) in visible.indexed) ...[
          if (i > 0) const SizedBox(width: 3),
          _brandIcon(entry.agentId, entry.iconBuilder, AppColors.textPrimary),
        ],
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

    final clickable = widget.designing && _canRename;

    return HoverBuilder(
      cursor: _editingName
          ? SystemMouseCursors.text
          : (clickable ? SystemMouseCursors.click : MouseCursor.defer),
      builder: (context, hovered) {
        // Weightless frameless inline header label (zero thick pill fill or
        // heavy border); shows only a faint input box while actively renaming.
        final fill = _editingName
            ? AppColors.text.withValues(alpha: isDark ? 0.06 : 0.04)
            : (clickable && hovered
                  ? AppColors.text.withValues(alpha: isDark ? 0.04 : 0.03)
                  : Colors.transparent);
        final border = _editingName
            ? Border.all(color: p.borderStrong, width: 1)
            : null;

        final capsule = Container(
          height: 22,
          padding: EdgeInsets.symmetric(
            horizontal: _editingName ? 6 : 2,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(6),
            border: border,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              OrchestratorAgentIconStack(agents: agents),
              const SizedBox(width: 6),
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
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              if (!_editingName && clickable && hovered) ...[
                const SizedBox(width: 4),
                Icon(Codicons.edit, size: 10.5, color: p.textMuted),
              ],
              if (!_editingName && _isSpinningLive) ...[
                const SizedBox(width: 6),
                const PixelLoader.agent(size: 12),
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
          onTap: (!_editingName && clickable) ? _beginRename : null,
          child: capsule,
        );

        if (_editingName || !clickable) return interactive;
        return Tooltip(
          message: '点击修改编排名称',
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
    this.canDeleteMode = false,
    this.focusedMember,
    this.onCancelDesign,
    this.onSaveDraft,
    this.onDeleteMode,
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
  final bool canDeleteMode;
  final OrchestratorMemberState? focusedMember;
  final VoidCallback? onCancelDesign;
  final VoidCallback? onSaveDraft;
  final VoidCallback? onDeleteMode;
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
          if (canDeleteMode && onDeleteMode != null) ...[
            OrchestratorHeaderTextButton(
              key: const ValueKey('canvas-delete-mode-btn'),
              label: '删除',
              danger: true,
              tooltip: '删除此编排模式',
              onTap: onDeleteMode,
            ),
            const SizedBox(width: 2),
          ],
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
