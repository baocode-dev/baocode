import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../ide/ide_hover.dart';
import '../../ide/ide_menu.dart';
import '../../kernel/kernel_types.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../todo_board.dart';
import '../widgets/agent_step.dart' show AgentStep;
import '../widgets/flip_switcher.dart';
import '../widgets/hover_builder.dart';
import '../widgets/pixel_loader.dart';
import '../widgets/shimmer_text.dart';
import '../widgets/todo_step_icons.dart'
    show AnimatedTodoDoneMark, todoDoneGreen;
import '../widgets/tool_call_row.dart'
    show TodoItem, TodoProgressRing, todoOpenIcon;
import 'panel_card.dart' show DockBar, DockRadius;

enum _OpenDrawer { none, todos, tasks }

class _DockMemory {
  _OpenDrawer drawer = _OpenDrawer.none;
}

final Expando<_DockMemory> _rememberedDock = Expando('status chips dock');

/// Horizontal multi-chip status strip right above the composer:
/// - Todo chip: ring + active step + mini progress bar + done/total (clicking
///   opens a floating todo drawer above)
/// - Running subagent & background command chips: side-by-side compact pills
///   with live timer, latest step and stop button (past [maxInlineTaskChips],
///   folds into one summary chip opening a floating tasks drawer above).
class StatusChipsDock extends StatefulWidget {
  const StatusChipsDock({
    super.key,
    required this.tasks,
    this.todoBoard,
    this.stateKey,
    this.onOpenTask,
    this.canOpenTask,
    this.onStopTask,
    this.canStopTask,
    this.moveToBackgroundOf,
    this.detailOf,
  });

  /// All running tasks to surface above the composer (foreground & background
  /// subagents plus background commands).
  final List<KernelTask> tasks;

  /// Live todo plan for the running turn; null when idle or absent.
  final TodoBoard? todoBoard;

  /// Conversation object used to remember drawer state across switches.
  final Object? stateKey;

  final ValueChanged<KernelTask>? onOpenTask;
  final bool Function(KernelTask)? canOpenTask;
  final ValueChanged<KernelTask>? onStopTask;
  final bool Function(KernelTask)? canStopTask;

  /// Moves a foreground running subagent/command to the background.
  final VoidCallback? Function(KernelTask)? moveToBackgroundOf;

  /// Latest step text of a running subagent.
  final String? Function(KernelTask)? detailOf;

  /// Up to this many running tasks render inline as side-by-side chips;
  /// more fold into a single summary chip with an expandable floating drawer.
  static const maxInlineTaskChips = 3;

  /// How long a completed todo chip stays visible while the turn wraps up.
  static const doneFor = Duration(seconds: 2);

  @override
  State<StatusChipsDock> createState() => _StatusChipsDockState();
}

class _StatusChipsDockState extends State<StatusChipsDock> {
  _OpenDrawer _drawer = _OpenDrawer.none;
  bool _sawWorkingTodo = false;
  bool _doneTodoGone = false;
  Timer? _doneTimer;
  Timer? _ticker;

  _OpenDrawer _savedDrawerFor(Object? key) => key == null
      ? _OpenDrawer.none
      : (_rememberedDock[key]?.drawer ?? _OpenDrawer.none);

  void _saveDrawer() {
    if (widget.stateKey case final key?) {
      (_rememberedDock[key] ??= _DockMemory()).drawer = _drawer;
    }
  }

  @override
  void initState() {
    super.initState();
    _drawer = _savedDrawerFor(widget.stateKey);
    _syncTodo(hadBoard: false);
    _syncTicker();
  }

  @override
  void didUpdateWidget(StatusChipsDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sameKey = identical(oldWidget.stateKey, widget.stateKey);
    if (!sameKey) {
      _drawer = _savedDrawerFor(widget.stateKey);
    }
    _syncTodo(hadBoard: sameKey && oldWidget.todoBoard != null);
    _syncTicker();
    if (_drawer == _OpenDrawer.todos && !_showsTodo) {
      _drawer = _OpenDrawer.none;
      _saveDrawer();
    } else if (_drawer == _OpenDrawer.tasks &&
        widget.tasks.length <= StatusChipsDock.maxInlineTaskChips) {
      _drawer = _OpenDrawer.none;
      _saveDrawer();
    }
  }

  void _syncTodo({required bool hadBoard}) {
    final board = widget.todoBoard;
    if (board == null) {
      _doneTimer?.cancel();
      _doneTimer = null;
      _doneTodoGone = false;
      _sawWorkingTodo = false;
      if (hadBoard && _drawer == _OpenDrawer.todos) {
        _drawer = _OpenDrawer.none;
        _saveDrawer();
      }
      return;
    }
    switch (board.phase) {
      case TodoBoardPhase.working:
        _sawWorkingTodo = true;
        _doneTimer?.cancel();
        _doneTimer = null;
        _doneTodoGone = false;
      case TodoBoardPhase.done:
        if (_sawWorkingTodo && !_doneTodoGone && _doneTimer == null) {
          _doneTimer = Timer(StatusChipsDock.doneFor, () {
            if (!mounted) return;
            setState(() {
              _doneTodoGone = true;
              if (_drawer == _OpenDrawer.todos) {
                _drawer = _OpenDrawer.none;
                _saveDrawer();
              }
            });
          });
        }
    }
  }

  void _syncTicker() {
    final running = widget.tasks.isNotEmpty;
    if (running && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _doneTimer?.cancel();
    _ticker?.cancel();
    super.dispose();
  }

  bool get _showsTodo {
    final board = widget.todoBoard;
    if (board == null) return false;
    return board.phase != TodoBoardPhase.done ||
        (_sawWorkingTodo && !_doneTodoGone);
  }

  void _toggleDrawer(_OpenDrawer target) {
    setState(() {
      _drawer = _drawer == target ? _OpenDrawer.none : target;
      _saveDrawer();
    });
  }

  void _closeDrawer() {
    if (_drawer == _OpenDrawer.none) return;
    setState(() {
      _drawer = _OpenDrawer.none;
      _saveDrawer();
    });
  }

  @override
  Widget build(BuildContext context) {
    final todoBoard = _showsTodo ? widget.todoBoard : null;
    final tasks = widget.tasks;
    final hasAny = todoBoard != null || tasks.isNotEmpty;
    final foldedTasks = tasks.length > StatusChipsDock.maxInlineTaskChips;

    final drawerWidget = switch (_drawer) {
      _OpenDrawer.todos when todoBoard != null => _TodoDrawerCard(
        key: const ValueKey('todo-drawer'),
        board: todoBoard,
        onClose: _closeDrawer,
      ),
      _OpenDrawer.tasks when foldedTasks => _TasksDrawerCard(
        key: const ValueKey('tasks-drawer'),
        tasks: tasks,
        detailOf: widget.detailOf,
        onOpenTask: widget.onOpenTask,
        canOpenTask: widget.canOpenTask,
        onStopTask: widget.onStopTask,
        canStopTask: widget.canStopTask,
        moveToBackgroundOf: widget.moveToBackgroundOf,
        onClose: _closeDrawer,
      ),
      _ => null,
    };

    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: !hasAny
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    reverseDuration: const Duration(milliseconds: 130),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.bottomCenter,
                    child: drawerWidget == null
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: drawerWidget,
                          ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (todoBoard != null)
                          _TodoChip(
                            board: todoBoard,
                            open: _drawer == _OpenDrawer.todos,
                            onTap: () => _toggleDrawer(_OpenDrawer.todos),
                          ),
                        if (foldedTasks)
                          _FoldedTasksChip(
                            tasks: tasks,
                            open: _drawer == _OpenDrawer.tasks,
                            onTap: () => _toggleDrawer(_OpenDrawer.tasks),
                          )
                        else
                          for (final task in tasks)
                            _TaskChip(
                              key: ValueKey(task.id),
                              task: task,
                              detail: widget.detailOf?.call(task),
                              onOpen: switch (widget.onOpenTask) {
                                final open?
                                    when widget.canOpenTask?.call(task) ??
                                        task.kind == KernelTaskKind.agent =>
                                  () => open(task),
                                _ => null,
                              },
                              onStop: switch (widget.onStopTask) {
                                final stop?
                                    when widget.canStopTask?.call(task) ??
                                        task.stoppable =>
                                  () => stop(task),
                                _ => null,
                              },
                              onMoveToBackground: widget.moveToBackgroundOf
                                  ?.call(task),
                            ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// Shared pill capsule surface for horizontal status chips.
class _ChipShell extends StatefulWidget {
  const _ChipShell({
    required this.child,
    this.open = false,
    this.onTap,
    this.onContextMenu,
    this.tooltip,
    this.semanticLabel,
  });

  final Widget child;
  final bool open;
  final VoidCallback? onTap;
  final ValueChanged<Offset>? onContextMenu;
  final String? tooltip;
  final String? semanticLabel;

  @override
  State<_ChipShell> createState() => _ChipShellState();
}

class _ChipShellState extends State<_ChipShell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final clickable = widget.onTap != null;
    final active = widget.open || (_hovered && clickable);
    final radius = BorderRadius.circular(999);
    Widget chip = MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapUp: widget.onContextMenu == null
            ? null
            : (details) => widget.onContextMenu!(details.globalPosition),
        child: OpticalHoverRim.card(
          scale: SpecularScale.compact,
          borderRadius: radius,
          enabled: clickable,
          hovered: active,
          showInnerTopHighlight: true,
          clipBehavior: Clip.antiAlias,
          fallbackDecoration: BoxDecoration(
            color: active ? AppColors.bubbleHover : AppColors.bubbleFill,
            borderRadius: radius,
            border: Border.all(
              color: active ? AppColors.borderStrong : AppColors.bubbleBorder(),
            ),
          ),
          child: SizedBox(
            height: 30,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [widget.child],
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip case final tip? when tip.isNotEmpty) {
      chip = IdeHover(message: tip, child: chip);
    }
    if (widget.semanticLabel case final label? when label.isNotEmpty) {
      chip = Semantics(button: clickable, label: label, child: chip);
    }
    return chip;
  }
}

class _TodoChip extends StatelessWidget {
  const _TodoChip({
    required this.board,
    required this.open,
    required this.onTap,
  });

  final TodoBoard board;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final done = board.phase == TodoBoardPhase.done;
    final working = board.phase == TodoBoardPhase.working;
    final title = board.headline?.content ?? l10n.todoAllDone;
    final pct = board.total > 0
        ? (board.done / board.total).clamp(0.0, 1.0)
        : 0.0;
    final countText = '${board.done}/${board.total}';
    return _ChipShell(
      open: open,
      onTap: onTap,
      semanticLabel: open ? l10n.todoBoardCollapse : l10n.todoBoardExpand,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (done)
            const AnimatedTodoDoneMark(size: 15)
          else
            TodoProgressRing(
              done: board.done,
              total: board.total,
              hasInProgress: working,
              spinning: working,
              size: 15,
            ),
          const SizedBox(width: 7),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 168),
            child: working
                ? ShimmerText(
                    title,
                    ellipsis: false,
                    padding: EdgeInsets.zero,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                : Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.text,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 34,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.partBorder,
              borderRadius: BorderRadius.circular(999),
            ),
            clipBehavior: Clip.antiAlias,
            child: Align(
              alignment: Alignment.centerLeft,
              child: AnimatedFractionallySizedBox(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                widthFactor: pct,
                child: ColoredBox(
                  color: done ? todoDoneGreen : AppColors.accent,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            countText,
            style: TextStyle(
              color: AppColors.textFaint,
              fontSize: 11.5,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _TaskChip extends StatelessWidget {
  const _TaskChip({
    super.key,
    required this.task,
    this.detail,
    this.onOpen,
    this.onStop,
    this.onMoveToBackground,
  });

  final KernelTask task;
  final String? detail;
  final VoidCallback? onOpen;
  final VoidCallback? onStop;
  final VoidCallback? onMoveToBackground;

  void _showMenu(BuildContext context, Offset position) {
    final l10n = context.l10n;
    final entries = <IdeMenuEntry>[
      if (onOpen case final open?)
        IdeMenuAction(l10n.chatOpenLink, onSelected: open),
      if (onMoveToBackground case final move?)
        IdeMenuAction(l10n.commandMoveToBackground, onSelected: move),
      if (onStop case final stop?)
        IdeMenuAction(l10n.chatStop, onSelected: stop),
    ];
    if (entries.isEmpty) return;
    unawaited(showIdeMenu(context, position: position, entries: entries));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final elapsed = DateTime.now().difference(task.startedAt);
    final elapsedText = AgentStep.formatDuration(
      elapsed.isNegative ? Duration.zero : elapsed,
      l10n: l10n,
    );
    final model = task.model?.trim();
    final modelLabel = model != null && model.isNotEmpty
        ? AgentStep.modelName(model).label
        : null;
    final tip = [
      task.description,
      ?modelLabel,
      if (detail case final d? when d.isNotEmpty) d,
    ].join(' · ');

    return _ChipShell(
      onTap: onOpen,
      onContextMenu:
          (onOpen != null || onMoveToBackground != null || onStop != null)
          ? (pos) => _showMenu(context, pos)
          : null,
      tooltip: tip,
      semanticLabel: onOpen == null ? null : l10n.stripOpen(task.description),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 13,
            child: task.kind == KernelTaskKind.agent
                ? const PixelLoader.subagent()
                : Icon(Codicons.terminal, size: 13, color: AppColors.textMuted),
          ),
          const SizedBox(width: 7),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 148),
            child: ShimmerText(
              task.description,
              ellipsis: false,
              padding: EdgeInsets.zero,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: task.kind == KernelTaskKind.agent
                    ? FontWeight.w500
                    : FontWeight.normal,
                fontFamily: task.kind == KernelTaskKind.command
                    ? AppFonts.mono
                    : null,
                fontFamilyFallback: task.kind == KernelTaskKind.command
                    ? AppFonts.monoFallbacks
                    : null,
              ),
            ),
          ),
          if (detail case final d? when d.isNotEmpty) ...[
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 104),
              child: FlipSwitcher(
                child: Text(
                  '· $d',
                  key: ValueKey(d),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                ),
              ),
            ),
          ],
          const SizedBox(width: 6),
          Text(
            elapsedText,
            style: TextStyle(
              color: AppColors.textFaint,
              fontSize: 11.5,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (onStop case final stop?) ...[
            const SizedBox(width: 4),
            _ChipStopButton(tooltip: l10n.chatStop, onTap: stop),
          ],
        ],
      ),
    );
  }
}

class _FoldedTasksChip extends StatelessWidget {
  const _FoldedTasksChip({
    required this.tasks,
    required this.open,
    required this.onTap,
  });

  final List<KernelTask> tasks;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final allAgents = tasks.every((t) => t.kind == KernelTaskKind.agent);
    final label = allAgents
        ? l10n.stripAgentsRunning(tasks.length)
        : l10n.stripTasksRunning(tasks.length);
    return _ChipShell(
      open: open,
      onTap: onTap,
      semanticLabel: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(dimension: 13, child: PixelLoader.subagent()),
          const SizedBox(width: 7),
          ShimmerText(
            label,
            ellipsis: false,
            padding: EdgeInsets.zero,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: open ? 0.5 : 0.0,
            duration: const Duration(milliseconds: 160),
            child: Icon(
              Codicons.chevronUp,
              size: 13,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChipStopButton extends StatelessWidget {
  const _ChipStopButton({required this.tooltip, required this.onTap});

  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IdeHover(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: tooltip,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              width: 18,
              height: 18,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hovered ? AppColors.hover : Colors.transparent,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.stop_rounded,
                size: 13,
                color: hovered ? AppColors.textPrimary : AppColors.textFaint,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared floating card shell rendered directly above the chips row.
class _FloatingDrawerCard extends StatelessWidget {
  const _FloatingDrawerCard({
    required this.icon,
    required this.title,
    required this.onClose,
    required this.child,
  });

  final Widget icon;
  final String title;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(DockRadius.card);
    final style = ThemeSurfaceStyle.current;
    return OpticalHoverRim.card(
      scale: SpecularScale.surface,
      borderRadius: radius,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      showInnerTopHighlight: true,
      enabled: false,
      clipBehavior: Clip.antiAlias,
      fallbackDecoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: radius,
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 8, 8, 8),
            child: Row(
              children: [
                icon,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                HoverBuilder(
                  cursor: SystemMouseCursors.click,
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onClose,
                    child: Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: hovered ? AppColors.hover : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 15,
                        color: hovered
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          ColoredBox(
            color: style?.cardHeaderDividerColor ?? AppColors.partBorder,
            child: const SizedBox(height: 1),
          ),
          child,
        ],
      ),
    );
  }
}

class _TodoDrawerCard extends StatelessWidget {
  const _TodoDrawerCard({
    super.key,
    required this.board,
    required this.onClose,
  });

  final TodoBoard board;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final working = board.phase == TodoBoardPhase.working;
    return _FloatingDrawerCard(
      icon: TodoProgressRing(
        done: board.done,
        total: board.total,
        hasInProgress: working,
        spinning: working,
        size: 15,
      ),
      title: l10n.todoCount(board.done, board.total),
      onClose: onClose,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 220),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(13, 6, 13, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final todo in board.items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _todoRow(todo, working),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _todoRow(TodoItem todo, bool working) {
    final active = todo.status == 'in_progress';
    final skipped = todo.status == 'skipped';
    final Widget mark = switch (todo.status) {
      'completed' => const TodoProgressRing(done: 1, total: 1, size: 14),
      'in_progress' => TodoProgressRing(
        done: 0,
        total: 1,
        hasInProgress: true,
        spinning: working,
        size: 14,
      ),
      'skipped' => Icon(
        Codicons.circleSlash,
        size: 14,
        color: AppColors.textFaint,
      ),
      'failed' => Icon(Codicons.error, size: 14, color: AppColors.textMuted),
      _ => SvgPicture.asset(
        todoOpenIcon,
        width: 14,
        height: 14,
        colorFilter: ColorFilter.mode(AppColors.textFaint, BlendMode.srcIn),
      ),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: mark),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            todo.content,
            style: TextStyle(
              color: active
                  ? AppColors.textPrimary
                  : skipped
                  ? AppColors.textFaint
                  : AppColors.textMuted,
              fontSize: 12.5,
              height: 1.45,
              fontWeight: active ? FontWeight.w500 : FontWeight.normal,
            ),
          ),
        ),
      ],
    );
  }
}

class _TasksDrawerCard extends StatelessWidget {
  const _TasksDrawerCard({
    super.key,
    required this.tasks,
    required this.onClose,
    this.detailOf,
    this.onOpenTask,
    this.canOpenTask,
    this.onStopTask,
    this.canStopTask,
    this.moveToBackgroundOf,
  });

  final List<KernelTask> tasks;
  final VoidCallback onClose;
  final String? Function(KernelTask)? detailOf;
  final ValueChanged<KernelTask>? onOpenTask;
  final bool Function(KernelTask)? canOpenTask;
  final ValueChanged<KernelTask>? onStopTask;
  final bool Function(KernelTask)? canStopTask;
  final VoidCallback? Function(KernelTask)? moveToBackgroundOf;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final allAgents = tasks.every((t) => t.kind == KernelTaskKind.agent);
    final title = allAgents
        ? l10n.stripAgentsRunning(tasks.length)
        : l10n.stripTasksRunning(tasks.length);
    return _FloatingDrawerCard(
      icon: const SizedBox.square(dimension: 14, child: PixelLoader.subagent()),
      title: title,
      onClose: onClose,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 220),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            for (final task in tasks)
              _TasksDrawerRow(
                key: ValueKey(task.id),
                task: task,
                detail: detailOf?.call(task),
                onOpen: switch (onOpenTask) {
                  final open?
                      when canOpenTask?.call(task) ??
                          task.kind == KernelTaskKind.agent =>
                    () => open(task),
                  _ => null,
                },
                onStop: switch (onStopTask) {
                  final stop? when canStopTask?.call(task) ?? task.stoppable =>
                    () => stop(task),
                  _ => null,
                },
                onMoveToBackground: moveToBackgroundOf?.call(task),
              ),
          ],
        ),
      ),
    );
  }
}

class _TasksDrawerRow extends StatelessWidget {
  const _TasksDrawerRow({
    super.key,
    required this.task,
    this.detail,
    this.onOpen,
    this.onStop,
    this.onMoveToBackground,
  });

  final KernelTask task;
  final String? detail;
  final VoidCallback? onOpen;
  final VoidCallback? onStop;
  final VoidCallback? onMoveToBackground;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final elapsed = DateTime.now().difference(task.startedAt);
    final model = switch (task.model?.trim()) {
      final v? when v.isNotEmpty => AgentStep.modelName(v).label,
      _ => null,
    };
    return HoverBuilder(
      cursor: onOpen != null ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: Container(
          height: DockBar.innerHeight - 4,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          color: hovered && onOpen != null ? AppColors.hover : null,
          child: Row(
            children: [
              SizedBox.square(
                dimension: 14,
                child: task.kind == KernelTaskKind.agent
                    ? const PixelLoader.subagent()
                    : Icon(
                        Codicons.terminal,
                        size: 14,
                        color: AppColors.textFaint,
                      ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: ShimmerText(
                        task.description,
                        ellipsis: false,
                        padding: EdgeInsets.zero,
                        style: const TextStyle(fontSize: DockBar.fontSize),
                      ),
                    ),
                    if (model != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '· $model',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textFaint,
                          fontSize: DockBar.fontSize,
                        ),
                      ),
                    ],
                    if (detail case final d? when d.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: FlipSwitcher(
                          child: Text(
                            '· $d',
                            key: ValueKey(d),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textFaint,
                              fontSize: DockBar.fontSize,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                AgentStep.formatDuration(
                  elapsed.isNegative ? Duration.zero : elapsed,
                  l10n: l10n,
                ),
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: DockBar.fontSize,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (onStop case final stop?) ...[
                const SizedBox(width: 6),
                _ChipStopButton(tooltip: l10n.chatStop, onTap: stop),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
