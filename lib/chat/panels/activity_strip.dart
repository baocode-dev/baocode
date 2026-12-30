import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../ide/ide_hover.dart';
import '../../ide/ide_list.dart' show IdeListColors;
import '../../ide/ide_menu.dart';
import '../../kernel/kernel_types.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../../workspace/islands.dart';
import '../chat_models.dart';
import '../session_links.dart';
import '../widgets/agent_step.dart' show AgentStep;
import '../widgets/flip_switcher.dart';
import '../widgets/hover_builder.dart';
import '../widgets/pixel_loader.dart';
import '../widgets/shimmer_text.dart';
import 'change_tree.dart';
import 'interaction_panel.dart';
import 'panel_card.dart' show DockBar, DockRadius;

class _ActivityMemory {
  bool filesExpanded = false;
  bool tasksExpanded = true;
  bool handedExpanded = true;
  double? treeHeight;
}

/// Remembers each conversation's strip fold & tree height across switches.
final Expando<_ActivityMemory> _rememberedActivity = Expando('activity strip');

/// A card over the composer, apart from it: the conversations it handed
/// work to while any is still at it or waits on the user, background tasks
/// still running, and the files changed and not yet kept or undone, as a
/// tree (see [ChangeTree]).
class ActivityStrip extends StatefulWidget {
  const ActivityStrip({
    super.key,
    required this.tasks,
    required this.changes,
    required this.onKeep,
    this.stateKey,
    this.onKeepPermanently,
    this.root = '.',
    this.paths,
    this.onUndo,
    this.onKeepFiles,
    this.onUndoFiles,
    this.onOpenFile,
    this.fileActions,
    this.onStopTask,
    this.canStopTask,
    this.onOpenTask,
    this.canOpenTask,
    this.detailOf,
    this.handed = const [],
    this.onOpenHanded,
    this.onStopHanded,
    this.onArchiveHanded,
    this.onArchiveManyHanded,
    this.onDeleteHanded,
  });

  final List<KernelTask> tasks;

  /// Conversation object used to remember fold/height state across switches.
  final Object? stateKey;

  /// The conversations it handed work to (session_new, session_send), as
  /// they stand: shown while one is at it or waits on the user.
  final List<HandedConversation> handed;

  /// Opens one of [handed].
  final ValueChanged<HandedConversation>? onOpenHanded;

  /// Stops a running conversation in [handed].
  final ValueChanged<HandedConversation>? onStopHanded;

  /// Archives one of [handed].
  final ValueChanged<HandedConversation>? onArchiveHanded;

  /// Archives several of [handed] together (e.g. finished ones or all).
  final ValueChanged<List<HandedConversation>>? onArchiveManyHanded;

  /// Deletes one of [handed].
  final ValueChanged<HandedConversation>? onDeleteHanded;
  final List<FileChange> changes;

  /// The project's directory, which [changes]' paths are in.
  final String root;

  /// How [root] and [changes]' paths are spelled; this machine's when null.
  final p.Context? paths;

  /// Stops a running task; null when tasks cannot be stopped.
  final ValueChanged<KernelTask>? onStopTask;
  final bool Function(KernelTask)? canStopTask;

  /// Opens a subagent's conversation or background command's output.
  final ValueChanged<KernelTask>? onOpenTask;
  final bool Function(KernelTask)? canOpenTask;

  /// What a task did last, e.g. a subagent's last step: after its
  /// description, flipping up to the next as it goes on.
  final String? Function(KernelTask task)? detailOf;
  final VoidCallback onKeep;

  /// Keeps all changes and enables automatic acceptance for future edits;
  /// shown in the changed files header's context menu when set.
  final VoidCallback? onKeepPermanently;

  /// Null when the changes cannot be put back: no Undo then.
  final VoidCallback? onUndo;

  final ValueChanged<List<FileChange>>? onKeepFiles;

  /// Null when files cannot be put back one by one.
  final ValueChanged<List<FileChange>>? onUndoFiles;

  /// Opens a file's changes.
  final ValueChanged<FileChange>? onOpenFile;

  /// See [ChangeTree.fileActions].
  final List<List<IdeMenuEntry>> Function(FileChange file)? fileActions;

  static bool hasContent(
    List<KernelTask> tasks,
    List<FileChange> changes, {
    List<HandedConversation> handed = const [],
  }) => tasks.isNotEmpty || changes.isNotEmpty || showsHanded(handed);

  /// Whether [handed] shows: while one is at it or waits on the user.
  static bool showsHanded(List<HandedConversation> handed) => handed.any(
    (conversation) =>
        conversation.status == HandedStatus.running ||
        conversation.status == HandedStatus.waiting,
  );

  @override
  State<ActivityStrip> createState() => _ActivityStripState();
}

class _ActivityStripState extends State<ActivityStrip> {
  /// Past this many rows, tasks scroll within the strip.
  static const _maxTaskRows = 4;

  /// Past this many tasks, a line counting them comes first, to fold them
  /// under, as the files changed do; they show till it is clicked.
  static const _maxUnfoldedTasks = 3;

  bool _filesExpanded = false;
  bool _tasksExpanded = true;
  bool _handedExpanded = true;
  final _pillHovered = ValueNotifier<bool>(false);
  Timer? _ticker;

  /// The files' tree's height as dragged; null for its own.
  double? _treeHeight;
  final _tree = GlobalKey<ChangeTreeState>();

  /// The tree's rows, every folder open: past [ChangeTree.defaultMaxRows]
  /// its height can be dragged.
  int _treeRows = 0;
  bool _dragging = false;
  bool _hoveringSash = false;
  ({double y, double height})? _dragStart;

  /// The highest the tree goes for the rows it shows now.
  double _maxTreeHeight() =>
      ChangeTree.maxHeight(context, _tree.currentState?.rowCount ?? _treeRows);

  /// On the strip's top edge, taking no room of its own: dragged, the
  /// files' tree is higher or lower; double-clicked, as high as it was.
  Widget _sash() => MouseRegion(
    cursor: SystemMouseCursors.resizeRow,
    onEnter: (_) => setState(() => _hoveringSash = true),
    onExit: (_) => setState(() => _hoveringSash = false),
    child: GestureDetector(
      key: const ValueKey('activity-strip-sash'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: (details) {
        final tree = _tree.currentState;
        if (tree == null) return;
        // From the height it shows: one dragged past what it has left no
        // stretch where the pointer moves and it does not.
        final height = (_treeHeight ?? tree.defaultHeight).clamp(
          IdeListColors.rowHeight,
          _maxTreeHeight(),
        );
        setState(() {
          _dragging = true;
          _dragStart = (y: details.globalPosition.dy, height: height);
        });
      },
      onVerticalDragUpdate: (details) {
        final start = _dragStart;
        if (start == null) return;
        setState(() {
          _treeHeight = (start.height + start.y - details.globalPosition.dy)
              .clamp(IdeListColors.rowHeight, _maxTreeHeight());
          _saveMemory();
        });
      },
      onVerticalDragEnd: (_) => _endDrag(),
      onVerticalDragCancel: _endDrag,
      onDoubleTap: () => setState(() {
        _treeHeight = null;
        _saveMemory();
      }),
      child: SizedBox(
        height: 6,
        child: Islands.sashLine(
          dragging: _dragging || _hoveringSash,
          axis: Axis.vertical,
        ),
      ),
    ),
  );

  void _endDrag() {
    if (!mounted) return;
    setState(() {
      _dragging = false;
      _dragStart = null;
    });
  }

  void _countTreeRows() => _treeRows = ChangeTree.rowCount(
    widget.root,
    widget.changes,
    paths: widget.paths,
  );

  void _restoreMemory() {
    final saved = switch (widget.stateKey) {
      final key? => _rememberedActivity[key],
      null => null,
    };
    _filesExpanded = saved?.filesExpanded ?? false;
    _tasksExpanded = saved?.tasksExpanded ?? true;
    _handedExpanded = saved?.handedExpanded ?? true;
    _treeHeight = saved?.treeHeight;
  }

  void _saveMemory() {
    if (widget.stateKey case final key?) {
      final mem = _rememberedActivity[key] ??= _ActivityMemory();
      mem
        ..filesExpanded = _filesExpanded
        ..tasksExpanded = _tasksExpanded
        ..handedExpanded = _handedExpanded
        ..treeHeight = _treeHeight;
    }
  }

  @override
  void initState() {
    super.initState();
    _restoreMemory();
    _syncTicker();
    _countTreeRows();
  }

  @override
  void didUpdateWidget(ActivityStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _restoreMemory();
    }
    _syncTicker();
    if (!identical(oldWidget.changes, widget.changes) ||
        oldWidget.root != widget.root ||
        oldWidget.paths != widget.paths) {
      _countTreeRows();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _pillHovered.dispose();
    super.dispose();
  }

  /// Ticks once a second only while a task is running, for elapsed time.
  void _syncTicker() {
    final running = widget.tasks.isNotEmpty;
    if (running && _ticker == null) {
      _ticker = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } else if (!running) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final changes = widget.changes;
    final showsHanded = ActivityStrip.showsHanded(widget.handed);
    final handed = showsHanded
        ? prioritizeHanded(widget.handed)
        : const <HandedConversation>[];
    final showHandedHeader = showsHanded && handed.length > 1;
    final showHandedRows =
        showsHanded && (handed.length <= 1 || _handedExpanded);
    final settledHanded = showsHanded
        ? [
            for (final conversation in handed)
              if (conversation.status == HandedStatus.done ||
                  conversation.status == HandedStatus.failed)
                conversation,
          ]
        : const <HandedConversation>[];
    final showTasksHeader = widget.tasks.length > _maxUnfoldedTasks;
    final showTaskRows =
        widget.tasks.isNotEmpty &&
        (widget.tasks.length <= _maxUnfoldedTasks || _tasksExpanded);
    final visibleRows =
        (showHandedHeader ? 1 : 0) +
        (showHandedRows ? handed.length : 0) +
        (showTasksHeader ? 1 : 0) +
        (showTaskRows ? widget.tasks.length : 0) +
        (changes.isNotEmpty ? 1 : 0);
    final filesExpanded = changes.isNotEmpty && _filesExpanded;
    final singleRow = !filesExpanded && visibleRows == 1;
    final targetRadius = singleRow ? DockRadius.pill : DockRadius.card;
    final style = ThemeSurfaceStyle.current;
    return Stack(
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween<double>(end: targetRadius),
          duration: DockRadius.morphDuration,
          curve: Curves.easeOutCubic,
          builder: (context, radius, content) {
            final borderRadius = BorderRadius.circular(radius);
            Widget buildCard(bool pillHovered) => OpticalHoverRim.card(
              scale: singleRow ? SpecularScale.compact : SpecularScale.surface,
              borderRadius: borderRadius,
              margin: const EdgeInsets.symmetric(horizontal: 10),
              showInnerTopHighlight: true,
              enabled: singleRow,
              hovered: singleRow && pillHovered,
              clipBehavior: Clip.antiAlias,
              fallbackDecoration: BoxDecoration(
                color: AppColors.bubbleFill,
                borderRadius: borderRadius,
                border: Border.all(color: AppColors.bubbleBorder()),
              ),
              child: content!,
            );
            if (style == null || !singleRow) return buildCard(false);
            return ValueListenableBuilder<bool>(
              valueListenable: _pillHovered,
              builder: (_, hovered, _) => buildCard(hovered),
            );
          },
          child: _StripShape(
            pill: singleRow,
            onPillHover: style != null && singleRow
                ? (hovered) {
                    if (mounted && _pillHovered.value != hovered) {
                      _pillHovered.value = hovered;
                    }
                  }
                : null,
            child: Padding(
              padding: style != null
                  ? EdgeInsets.only(bottom: singleRow || filesExpanded ? 0 : 2)
                  : const EdgeInsets.symmetric(vertical: 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showHandedHeader)
                    _HandedHeader(
                      handed: handed,
                      settled: settledHanded,
                      expanded: _handedExpanded,
                      onToggle: () => setState(() {
                        _pillHovered.value = false;
                        _handedExpanded = !_handedExpanded;
                        _saveMemory();
                      }),
                      onArchiveMany: widget.onArchiveManyHanded,
                    ),
                  if (showHandedRows)
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: _StripRow.height * _maxTaskRows,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        children: [
                          for (final conversation in handed)
                            _HandedRow(
                              key: ValueKey(conversation.id),
                              conversation: conversation,
                              onOpen: switch (widget.onOpenHanded) {
                                final open? => () => open(conversation),
                                null => null,
                              },
                              onStop: switch (widget.onStopHanded) {
                                final stop?
                                    when conversation.status ==
                                        HandedStatus.running =>
                                  () => stop(conversation),
                                _ => null,
                              },
                              onArchive: switch (widget.onArchiveHanded) {
                                final archive? => () => archive(conversation),
                                null => null,
                              },
                              onDelete: switch (widget.onDeleteHanded) {
                                final delete? => () => delete(conversation),
                                null => null,
                              },
                            ),
                        ],
                      ),
                    ),
                  if (showTasksHeader)
                    _TasksHeader(
                      tasks: widget.tasks,
                      expanded: _tasksExpanded,
                      onToggle: () => setState(() {
                        _pillHovered.value = false;
                        _tasksExpanded = !_tasksExpanded;
                        _saveMemory();
                      }),
                    ),
                  if (showTaskRows)
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: _StripRow.height * _maxTaskRows,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        children: [
                          for (final task in widget.tasks)
                            _TaskRow(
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
                            ),
                        ],
                      ),
                    ),
                  if (changes.isNotEmpty) ...[
                    _FilesHeader(
                      changes: changes,
                      expanded: _filesExpanded,
                      onToggle: () => setState(() {
                        _pillHovered.value = false;
                        _filesExpanded = !_filesExpanded;
                        _saveMemory();
                      }),
                      onUndo: widget.onUndo,
                      onKeep: widget.onKeep,
                      onKeepPermanently: widget.onKeepPermanently,
                    ),
                    if (_filesExpanded) ...[
                      if (style != null)
                        ColoredBox(
                          color: style.cardHeaderDividerColor,
                          child: const SizedBox(height: 1),
                        ),
                      Padding(
                        padding: style != null
                            ? const EdgeInsets.symmetric(vertical: 3)
                            : const EdgeInsets.only(bottom: 2),
                        child: ChangeTree(
                          root: widget.root,
                          paths: widget.paths,
                          changes: changes,
                          key: _tree,
                          height: _treeHeight,
                          onOpen: widget.onOpenFile,
                          fileActions: widget.fileActions,
                          onKeep: widget.onKeepFiles,
                          onUndo: widget.onUndoFiles,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
        if (_filesExpanded && _treeRows > ChangeTree.defaultMaxRows)
          // Clear of the corners.
          Positioned(top: 0, left: 20, right: 20, child: _sash()),
      ],
    );
  }
}

class _StripShape extends InheritedWidget {
  const _StripShape({
    required this.pill,
    this.onPillHover,
    required super.child,
  });

  final bool pill;
  final ValueChanged<bool>? onPillHover;

  static _StripShape? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_StripShape>();

  static bool isPill(BuildContext context) => of(context)?.pill ?? false;

  @override
  bool updateShouldNotify(_StripShape oldWidget) =>
      pill != oldWidget.pill ||
      (onPillHover == null) != (oldWidget.onPillHover == null);
}

class _StripRow extends StatefulWidget {
  const _StripRow({
    required this.children,
    this.onTap,
    this.onContextMenu,
    this.semanticLabel,
  });

  static const double height = DockBar.innerHeight - 4;

  final List<Widget> children;
  final VoidCallback? onTap;
  final ValueChanged<Offset>? onContextMenu;

  /// What a tap on it does, read out.
  final String? semanticLabel;

  @override
  State<_StripRow> createState() => _StripRowState();
}

class _StripRowState extends State<_StripRow> {
  bool _hovered = false;
  ValueChanged<bool>? _onPillHover;

  void _setHover(bool value) {
    if (_hovered == value) return;
    _hovered = value;
    final pillHover = _onPillHover;
    if (pillHover != null && widget.onTap != null) {
      pillHover(value);
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = _StripShape.of(context)?.onPillHover;
    if (!identical(next, _onPillHover)) {
      final prev = _onPillHover;
      if (next == null) {
        if (_hovered && prev != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => prev(false));
        }
        _hovered = false;
      }
      _onPillHover = next;
    }
  }

  @override
  void dispose() {
    final pillHover = _onPillHover;
    if (_hovered && pillHover != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pillHover(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shape = _StripShape.of(context);
    final pill = shape?.pill ?? false;
    final style = ThemeSurfaceStyle.current;
    final clickable = widget.onTap != null;
    final Widget body;
    if (style != null && pill) {
      // Single-row pill: outer capsule handles hover fill and light specular.
      body = SizedBox(
        height: DockBar.innerHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Row(children: widget.children),
        ),
      );
    } else if (style != null) {
      // Expanded card header/row: flush to outer card edges, clipped by card.
      body = OpticalControlSurface(
        tier: OpticalControlTier.row,
        hovered: _hovered && clickable,
        enabled: clickable,
        enableHoverRim: false,
        showSelectedOutline: false,
        height: _StripRow.height,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        borderRadius: BorderRadius.zero,
        child: Row(children: widget.children),
      );
    } else {
      final rowRadius = BorderRadius.circular(pill ? DockRadius.pill - 3 : 9);
      body = Container(
        height: _StripRow.height,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: _hovered && clickable
              ? AppColors.bubbleHover
              : Colors.transparent,
          borderRadius: rowRadius,
        ),
        child: Row(children: widget.children),
      );
    }
    final row = MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => _setHover(true),
      onExit: (_) => _setHover(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapUp: widget.onContextMenu == null
            ? null
            : (details) => widget.onContextMenu!(details.globalPosition),
        child: body,
      ),
    );
    return widget.semanticLabel == null
        ? row
        : Semantics(button: true, hint: widget.semanticLabel, child: row);
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    this.detail,
    this.onStop,
    this.onOpen,
  });

  final KernelTask task;

  /// What it did last (see [ActivityStrip.detailOf]).
  final String? detail;
  final VoidCallback? onStop;

  /// Opens a subagent's conversation.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(task.startedAt);
    final l10n = context.l10n;
    final model = switch (task.model?.trim()) {
      final value? when value.isNotEmpty => value,
      _ => null,
    };
    final modelInfo = model == null ? null : AgentStep.modelName(model);
    return _StripRow(
      onTap: onOpen,
      semanticLabel: onOpen == null
          ? null
          : context.l10n.stripOpen(task.description),
      children: [
        SizedBox.square(
          dimension: 14,
          child: task.kind == KernelTaskKind.agent
              ? const PixelLoader.subagent()
              // A shell: its icon alone, as the side panel's terminal tab;
              // the time beside it says it runs.
              : Icon(Codicons.terminal, size: 14, color: AppColors.textFaint),
        ),
        const SizedBox(width: 8),
        // All the room there is, so the time and the action sit at the end.
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Flexible(
                  child: ShimmerText(
                    task.description,
                    ellipsis: false,
                    padding: EdgeInsets.zero,
                    style: TextStyle(
                      fontFamily: task.kind == KernelTaskKind.command
                          ? AppFonts.mono
                          : null,
                      fontFamilyFallback: task.kind == KernelTaskKind.command
                          ? AppFonts.monoFallbacks
                          : null,
                      fontSize: DockBar.fontSize,
                    ),
                  ),
                ),
                // At most half of it, the description having the rest.
                if (model != null || detail != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth / 2,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (modelInfo case (:final label, :final upstream))
                            // The model it runs on, faint: as the agent step
                            // and handed row say theirs (see
                            // [AgentStep.modelName]); the full id on hover.
                            Flexible(
                              child: IdeHover(
                                message: [?upstream, model!].join(' · '),
                                child: Text(
                                  '· $label',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppColors.textFaint,
                                    fontSize: DockBar.fontSize,
                                  ),
                                ),
                              ),
                            ),
                          if (model != null && detail != null)
                            const SizedBox(width: 6),
                          if (detail case final detail?)
                            Flexible(
                              child: FlipSwitcher(
                                child: Text(
                                  '· $detail',
                                  key: ValueKey(detail),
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
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          l10n.stripRunningElapsed(
            AgentStep.formatDuration(
              elapsed.isNegative ? Duration.zero : elapsed,
              l10n: l10n,
            ),
          ),
          style: TextStyle(
            color: AppColors.textMuted,
            fontSize: DockBar.fontSize,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 8),
        if (onStop case final stop?)
          _IconAction(
            icon: Icons.stop_rounded,
            tooltip: context.l10n.chatStop,
            onTap: stop,
          ),
      ],
    );
  }
}

/// Compact header over the handed conversations once there are several,
/// folding them away or showing them, with batch archive in its context menu.
class _HandedHeader extends StatelessWidget {
  const _HandedHeader({
    required this.handed,
    required this.settled,
    required this.expanded,
    required this.onToggle,
    this.onArchiveMany,
  });

  final List<HandedConversation> handed;
  final List<HandedConversation> settled;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<List<HandedConversation>>? onArchiveMany;

  void _showMenu(BuildContext context, Offset position) {
    final archiveMany = onArchiveMany;
    if (archiveMany == null) return;
    final l10n = context.l10n;
    unawaited(
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            if (settled.isNotEmpty)
              IdeMenuAction(
                l10n.stripArchiveFinished,
                onSelected: () => archiveMany(settled),
              ),
            IdeMenuAction(
              l10n.sidebarArchiveAll,
              onSelected: () => archiveMany(handed),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    var waiting = 0;
    var running = 0;
    for (final conversation in handed) {
      if (conversation.status == HandedStatus.waiting) {
        waiting++;
      } else if (conversation.status == HandedStatus.running) {
        running++;
      }
    }
    final summary = [
      if (waiting > 0) l10n.stripHandedWaiting(waiting),
      if (running > 0) l10n.stripHandedRunning(running),
    ].join(' · ');
    return _StripRow(
      onTap: onToggle,
      onContextMenu: onArchiveMany == null
          ? null
          : (position) => _showMenu(context, position),
      children: [
        AnimatedRotation(
          turns: expanded ? 0.25 : 0,
          duration: const Duration(milliseconds: 150),
          child: Icon(
            Icons.chevron_right_rounded,
            size: 16,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(width: 4),
        SizedBox.square(
          dimension: 14,
          child: waiting > 0
              ? Icon(Codicons.question, size: 14, color: AppColors.accent)
              : const PixelLoader.subagent(),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Expanded(
                  child: running > 0 && waiting == 0
                      ? ShimmerText(
                          l10n.stripHandedCount(handed.length),
                          ellipsis: false,
                          padding: EdgeInsets.zero,
                          style: const TextStyle(fontSize: DockBar.fontSize),
                        )
                      : Text(
                          l10n.stripHandedCount(handed.length),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.text,
                            fontSize: DockBar.fontSize,
                          ),
                        ),
                ),
                if (summary.isNotEmpty && constraints.maxWidth > 8) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (constraints.maxWidth - 8) * 0.55,
                    ),
                    child: Text(
                      summary,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: waiting > 0
                            ? AppColors.accent
                            : AppColors.textMuted,
                        fontSize: DockBar.fontSize,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A conversation handed work: how it stands, by its title; the one
/// waiting on the user stands out, offering to answer it.
class _HandedRow extends StatelessWidget {
  const _HandedRow({
    super.key,
    required this.conversation,
    this.onOpen,
    this.onStop,
    this.onArchive,
    this.onDelete,
  });

  final HandedConversation conversation;
  final VoidCallback? onOpen;
  final VoidCallback? onStop;
  final VoidCallback? onArchive;
  final VoidCallback? onDelete;

  bool get _hasMenu =>
      onOpen != null || onStop != null || onArchive != null || onDelete != null;

  void _showMenu(BuildContext context, Offset position) {
    final l10n = context.l10n;
    unawaited(
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            if (onOpen case final open?)
              IdeMenuAction(l10n.chatOpenLink, onSelected: open),
            if (onStop case final stop?)
              IdeMenuAction(l10n.chatStop, onSelected: stop),
            if (onArchive case final archive?)
              IdeMenuAction(l10n.sidebarArchive, onSelected: archive),
          ],
          [
            if (onDelete case final delete?)
              IdeMenuAction(l10n.commonDelete, onSelected: delete),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = conversation.status;
    final waiting = status == HandedStatus.waiting;
    final model = switch (conversation.model?.trim()) {
      final value? when value.isNotEmpty => value,
      _ => null,
    };
    final detail = switch (conversation.detail?.trim()) {
      final value? when status == HandedStatus.running && value.isNotEmpty =>
        value,
      _ => null,
    };
    return _StripRow(
      onTap: onOpen,
      onContextMenu: _hasMenu
          ? (position) => _showMenu(context, position)
          : null,
      semanticLabel: onOpen == null ? null : l10n.stripOpen(conversation.title),
      children: [
        SizedBox.square(
          dimension: 14,
          child: switch (status) {
            HandedStatus.running => const PixelLoader.subagent(),
            HandedStatus.waiting => Icon(
              Codicons.question,
              size: 14,
              color: AppColors.accent,
            ),
            HandedStatus.done => Icon(
              Codicons.check,
              size: 14,
              color: AppColors.textFaint,
            ),
            HandedStatus.failed => Icon(
              Codicons.error,
              size: 14,
              color: themeColors['errorForeground'],
            ),
          },
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final hasStop = !waiting && onStop != null;
              final trailingReserve = hasStop
                  ? (ThemeSurfaceStyle.current != null ? 26.0 : 22.0)
                  : 0.0;
              final bodyWidth = (constraints.maxWidth - trailingReserve).clamp(
                0.0,
                double.infinity,
              );
              final statusMaxWidth =
                  (bodyWidth - 8).clamp(0.0, double.infinity) * 0.5;
              return Row(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, titleConstraints) {
                        final noteMaxWidth = titleConstraints.maxWidth / 2;
                        return Row(
                          children: [
                            Flexible(
                              child: status == HandedStatus.running
                                  ? ShimmerText(
                                      conversation.title,
                                      ellipsis: false,
                                      padding: EdgeInsets.zero,
                                      style: const TextStyle(
                                        fontSize: DockBar.fontSize,
                                      ),
                                    )
                                  : Text(
                                      conversation.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: AppColors.text,
                                        fontSize: DockBar.fontSize,
                                      ),
                                    ),
                            ),
                            // At most half of it, the title having the rest —
                            // matching [_TaskRow].
                            if ((model != null || detail != null) &&
                                noteMaxWidth > 24)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: noteMaxWidth,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // The model it works on, faint: what the
                                      // user follows.
                                      if (model case final model?)
                                        Flexible(
                                          child: Text(
                                            '· $model',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: AppColors.textFaint,
                                              fontSize: DockBar.fontSize,
                                            ),
                                          ),
                                        ),
                                      if (model != null && detail != null)
                                        const SizedBox(width: 6),
                                      if (detail case final detail?)
                                        Flexible(
                                          child: FlipSwitcher(
                                            child: Text(
                                              '· $detail',
                                              key: ValueKey(detail),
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
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (waiting && onOpen != null)
                    SizedBox(
                      height: 20,
                      child: FittedBox(
                        child: PanelButton(
                          label: l10n.sessionAnswer,
                          primary: true,
                          pill: _StripShape.isPill(context),
                          onTap: onOpen,
                        ),
                      ),
                    )
                  else ...[
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: statusMaxWidth),
                      child: Text(
                        l10n.sessionStatus(status.name),
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: status == HandedStatus.running
                              ? AppColors.textMuted
                              : AppColors.textFaint,
                          fontSize: DockBar.fontSize,
                        ),
                      ),
                    ),
                    if (onStop case final stop?) ...[
                      const SizedBox(width: 8),
                      _IconAction(
                        icon: Icons.stop_rounded,
                        tooltip: l10n.chatStop,
                        onTap: stop,
                      ),
                    ],
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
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
          builder: (context, hovered) {
            final styled = ThemeSurfaceStyle.current != null;
            final pill = styled && _StripShape.isPill(context);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: OpticalControlSurface(
                tier: OpticalControlTier.ghost,
                hovered: hovered,
                padding: styled ? const EdgeInsets.all(2) : null,
                borderRadius: BorderRadius.circular(pill ? 9 : 4),
                child: Icon(
                  icon,
                  size: 14,
                  color: styled && hovered
                      ? AppColors.textPrimary
                      : AppColors.textFaint,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The line over the tasks once there are many: how many run, folding
/// them away or showing them.
class _TasksHeader extends StatelessWidget {
  const _TasksHeader({
    required this.tasks,
    required this.expanded,
    required this.onToggle,
  });

  final List<KernelTask> tasks;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final agents = tasks.every((task) => task.kind == KernelTaskKind.agent);
    return _StripRow(
      onTap: onToggle,
      children: [
        AnimatedRotation(
          turns: expanded ? 0.25 : 0,
          duration: const Duration(milliseconds: 150),
          child: Icon(
            Icons.chevron_right_rounded,
            size: 16,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(width: 4),
        if (agents) ...[
          const SizedBox.square(dimension: 14, child: PixelLoader.subagent()),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: ShimmerText(
            agents
                ? l10n.stripAgentsRunning(tasks.length)
                : l10n.stripTasksRunning(tasks.length),
            ellipsis: false,
            padding: EdgeInsets.zero,
            style: const TextStyle(fontSize: DockBar.fontSize),
          ),
        ),
      ],
    );
  }
}

class _FilesHeader extends StatelessWidget {
  const _FilesHeader({
    required this.changes,
    required this.expanded,
    required this.onToggle,
    required this.onUndo,
    required this.onKeep,
    this.onKeepPermanently,
  });

  final List<FileChange> changes;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback? onUndo;
  final VoidCallback onKeep;
  final VoidCallback? onKeepPermanently;

  void _showMenu(BuildContext context, Offset position) {
    final l10n = context.l10n;
    unawaited(
      showIdeMenu(
        context,
        position: position,
        entries: ideMenuGroups([
          [
            IdeMenuAction(l10n.stripKeepAll, onSelected: onKeep),
            IdeMenuAction(
              l10n.stripUndoAll,
              enabled: onUndo != null,
              onSelected: onUndo,
            ),
          ],
          if (onKeepPermanently case final keepPermanently?)
            [
              IdeMenuAction(
                l10n.stripAlwaysAccept,
                onSelected: keepPermanently,
              ),
            ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pill = _StripShape.isPill(context);
    final added = changes.fold(0, (sum, change) => sum + change.added);
    final removed = changes.fold(0, (sum, change) => sum + change.removed);
    return _StripRow(
      onTap: onToggle,
      onContextMenu: (position) => _showMenu(context, position),
      children: [
        // Narrow, the label gives way to the buttons.
        Expanded(
          child: Row(
            children: [
              AnimatedRotation(
                turns: expanded ? 0.25 : 0,
                duration: const Duration(milliseconds: 150),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  context.l10n.stripFilesChanged(changes.length),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: DockBar.fontSize,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '+$added',
                style: TextStyle(
                  color: themeColors['chat.linesAddedForeground'],
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: DockBar.fontSize,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '-$removed',
                style: TextStyle(
                  color: themeColors['chat.linesRemovedForeground'],
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: DockBar.fontSize,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        if (onUndo case final onUndo?) ...[
          SizedBox(
            height: 20,
            child: FittedBox(
              child: PanelButton(
                label: context.l10n.stripUndoAll,
                pill: pill,
                onTap: onUndo,
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
        SizedBox(
          height: 20,
          child: FittedBox(
            child: PanelButton(
              label: context.l10n.stripKeepAll,
              primary: true,
              pill: pill,
              onTap: onKeep,
            ),
          ),
        ),
      ],
    );
  }
}
