import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_events.dart';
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

/// Inline-editable orchestrator mode title for the single card header.
///
/// Clicking the mode name switches directly into a borderless text input so
/// users can rename the orchestration mode in place (Enter / blur commits,
/// Esc cancels).
class OrchestratorHeaderTitle extends StatefulWidget {
  const OrchestratorHeaderTitle({
    super.key,
    required this.runtime,
    required this.designing,
    required this.isLive,
    required this.expanded,
    this.replayArchive,
    this.coordinatorStreaming = false,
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

  static String _formatHHMM(DateTime dt) {
    final local = dt.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Widget _buildLeadingIcon(OrchestratorPalette p) {
    if (widget.replayArchive != null) {
      return Icon(Codicons.history, size: 13, color: p.textMuted);
    }
    if (widget.designing) {
      return Icon(Codicons.typeHierarchySub, size: 13, color: p.accent);
    }
    if (widget.isLive) {
      final decision = widget.runtime.pendingDecision;
      if (decision != null) {
        return Icon(Codicons.question, size: 13, color: p.warn);
      }
      final alive = widget.runtime.members
          .where((m) => m.status != OrchestratorMemberStatus.killed)
          .toList();
      final workingCount = alive
          .where((m) => m.status == OrchestratorMemberStatus.working)
          .length;
      final spinning =
          widget.coordinatorStreaming ||
          workingCount > 0 ||
          widget.runtime.phase == OrchestratorPhase.running;
      if (spinning) {
        return PixelLoader.agent(size: 11, color: p.accent);
      }
    }
    return Icon(Codicons.typeHierarchySub, size: 13, color: p.accent);
  }

  String _statusSuffix() {
    final replay = widget.replayArchive;
    final focused = widget.focusedMember;
    if (replay != null) {
      final time = _formatHHMM(replay.completedAt);
      return focused != null
          ? '历史回看 $time · ${focused.name}'
          : '历史回看 $time';
    }
    if (widget.designing) {
      final roleCount = widget.runtime.draft?.mode.roles.length ?? 0;
      return roleCount > 0 ? '$roleCount 角色' : '设计中';
    }
    if (widget.isLive) {
      final decision = widget.runtime.pendingDecision;
      if (focused != null) return '正在与「${focused.name}」对话';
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
      return '执行中 $working/${alive.length}';
    }
    final roleCount = widget.runtime.activeMode?.roles.length ?? 0;
    return '$roleCount 角色就绪';
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final name = _currentModeName();
    final status = _statusSuffix();
    final isWarn =
        widget.isLive &&
        widget.replayArchive == null &&
        widget.runtime.pendingDecision != null;

    Widget nameWidget;
    if (_editingName) {
      nameWidget = ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 96, maxWidth: 240),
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
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输入编排名称…',
                hintStyle: TextStyle(color: p.textFaint, fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 4,
                ),
                filled: true,
                fillColor: AppColors.bubbleFill,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(5),
                  borderSide: BorderSide(color: p.borderStrong),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(5),
                  borderSide: BorderSide(color: p.accent),
                ),
              ),
            ),
          ),
        ),
      );
    } else if (_canRename) {
      nameWidget = HoverBuilder(
        cursor: SystemMouseCursors.text,
        builder: (context, hovered) => Tooltip(
          message: '点击修改编排名称',
          waitDuration: const Duration(milliseconds: 450),
          child: GestureDetector(
            key: const ValueKey('orchestrator-mode-name-display'),
            behavior: HitTestBehavior.opaque,
            onTap: _beginRename,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: hovered ? p.hoverBg : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (hovered) ...[
                    const SizedBox(width: 4),
                    Icon(Codicons.edit, size: 11, color: p.textMuted),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    } else {
      nameWidget = Text(
        name,
        key: const ValueKey('orchestrator-mode-name-display'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: p.textPrimary,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
      );
    }

    return Row(
      children: [
        _buildLeadingIcon(p),
        const SizedBox(width: 6),
        Flexible(flex: 2, child: nameWidget),
        if (status.isNotEmpty) ...[
          const SizedBox(width: 6),
          Flexible(
            flex: 3,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.designing ? null : widget.onToggleExpanded,
              child: MouseRegion(
                cursor: widget.designing
                    ? MouseCursor.defer
                    : SystemMouseCursors.click,
                child: Text(
                  '· $status',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isWarn ? p.warnText : p.textFaint,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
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
