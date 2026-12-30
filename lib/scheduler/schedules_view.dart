import 'dart:async';

import 'package:flutter/material.dart' show Colors, SelectableText;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../base/smooth_scroll.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../customize/agent_plugins_pane.dart' show PluginPillButton;
import '../customize/plugins_view.dart' show CompactSearchField;
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_modal.dart';
import '../ide/ide_spinning.dart';
import '../ide/ide_switch.dart';
import '../l10n/l10n.dart';
import '../settings/pages/settings_widgets.dart'
    show SettingsCard, SettingsColors, SettingsSegmented, SettingsText;
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/islands.dart';
import '../workspace/title_bar_double_click.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_page_header.dart'
    show SearchQueryDebouncer, WorkspaceWidthBuilder;
import 'schedule_editor_modal.dart';
import 'schedule_formatter.dart';
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Filter tabs for [SchedulesView].
enum ScheduleFilterTab { all, enabled, paused }

/// Full-page management view for BaoCode's built-in scheduler (`baocode-schedule`),
/// rendered inside the workbench in place of conversations (matching Plugins,
/// Customize, and Stash views).
///
/// Binds directly to [TaskSchedulerService] so tasks created, modified, paused,
/// triggered, or deleted via the `baocode-schedule` CLI reflect immediately and
/// vice versa.
class SchedulesView extends StatefulWidget {
  const SchedulesView({
    super.key,
    required this.scheduler,
    required this.workspace,
    required this.onClose,
    this.onOpenAgent,
    this.showTitleBar = true,
    this.leading,
    this.titleBarInset = 12,
    this.island,
    this.clock,
    this.pickDirectory,
  });

  final TaskSchedulerService scheduler;
  final Workspace workspace;
  final VoidCallback onClose;
  final ValueChanged<AgentThread>? onOpenAgent;
  final bool showTitleBar;
  final Widget? leading;
  final double titleBarInset;
  final Color? island;
  final DateTime Function()? clock;
  final Future<String?> Function()? pickDirectory;

  @override
  State<SchedulesView> createState() => SchedulesViewState();
}

class SchedulesViewState extends State<SchedulesView> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final SearchQueryDebouncer _search;
  final SmoothScrollController _scroll = SmoothScrollController();

  ScheduleFilterTab _filter = ScheduleFilterTab.all;
  bool _scrolled = false;
  final Set<String> _expandedIds = {};
  final Set<String> _runningIds = {};
  final Set<String> _togglingIds = {};

  Timer? _clockTimer;
  Timer? _toastTimer;
  ({String message, bool isError})? _toast;

  DateTime get _now => (widget.clock ?? DateTime.now)().toLocal();

  @override
  void initState() {
    super.initState();
    _search = SearchQueryDebouncer(
      _query,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _scroll.addListener(_onScroll);
    widget.scheduler.addListener(_onExternalChange);
    widget.workspace.addListener(_onExternalChange);
    HardwareKeyboard.instance.addHandler(_handleKey);
    // Refresh relative timestamps ("in 5m", "2m ago") periodically while open.
    if (widget.clock == null) {
      _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted && widget.scheduler.tasks.isNotEmpty) setState(() {});
      });
    }
  }

  @override
  void didUpdateWidget(SchedulesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scheduler, widget.scheduler)) {
      oldWidget.scheduler.removeListener(_onExternalChange);
      widget.scheduler.addListener(_onExternalChange);
    }
    if (!identical(oldWidget.workspace, widget.workspace)) {
      oldWidget.workspace.removeListener(_onExternalChange);
      widget.workspace.addListener(_onExternalChange);
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    widget.scheduler.removeListener(_onExternalChange);
    widget.workspace.removeListener(_onExternalChange);
    _clockTimer?.cancel();
    _toastTimer?.cancel();
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    _search.dispose();
    _searchFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onExternalChange() {
    if (!mounted) return;
    final liveIds = {for (final t in widget.scheduler.tasks) t.id};
    _expandedIds.removeWhere((id) => !liveIds.contains(id));
    setState(() {});
  }

  void _onScroll() {
    final next = _scroll.hasClients && _scroll.offset > 6;
    if (next != _scrolled && mounted) {
      setState(() => _scrolled = next);
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (FloatingRegistry.isPopoverOpen) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchFocus.hasFocus) {
        _searchFocus.unfocus();
        return true;
      }
      if (_query.text.isNotEmpty) {
        _clearSearch();
        return true;
      }
      widget.onClose();
      return true;
    }

    if (event.logicalKey == LogicalKeyboardKey.slash) {
      final hw = HardwareKeyboard.instance;
      if (hw.isControlPressed ||
          hw.isMetaPressed ||
          hw.isAltPressed ||
          hw.isShiftPressed) {
        return false;
      }
      if (widget.scheduler.tasks.isEmpty) return false;
      final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
      if (focusWidget is EditableText) return false;
      _searchFocus.requestFocus();
      return true;
    }

    return false;
  }

  void _clearSearch() {
    _query.clear();
    _search.flush();
    setState(() {});
  }

  void _clearFilters() {
    _query.clear();
    _search.flush();
    setState(() => _filter = ScheduleFilterTab.all);
  }

  void _showToast(String message, {bool isError = false}) {
    _toastTimer?.cancel();
    setState(() => _toast = (message: message, isError: isError));
    _toastTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  List<ScheduledTask> _visibleTasks() {
    final all = List<ScheduledTask>.of(widget.scheduler.tasks);
    final query = _search.text.trim().toLowerCase();

    final filtered = all.where((task) {
      switch (_filter) {
        case ScheduleFilterTab.all:
          break;
        case ScheduleFilterTab.enabled:
          if (!task.enabled) return false;
        case ScheduleFilterTab.paused:
          if (task.enabled) return false;
      }
      if (query.isEmpty) return true;
      final thread = _resolveThread(task);
      return task.name.toLowerCase().contains(query) ||
          task.prompt.toLowerCase().contains(query) ||
          (task.cron?.toLowerCase().contains(query) ?? false) ||
          task.cwd.toLowerCase().contains(query) ||
          task.id.toLowerCase().contains(query) ||
          (thread?.title.toLowerCase().contains(query) ?? false);
    }).toList();

    // Active schedules sorted by nearest upcoming run; paused/completed below
    // sorted by most recently created.
    filtered.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      if (a.enabled) {
        final an = a.nextRunAt;
        final bn = b.nextRunAt;
        if (an != null && bn != null) return an.compareTo(bn);
        if (an != null) return -1;
        if (bn != null) return 1;
      }
      return b.createdAt.compareTo(a.createdAt);
    });
    return filtered;
  }

  AgentThread? _resolveThread(ScheduledTask task) {
    final sid = task.sessionId?.trim();
    if (task.newChat || sid == null || sid.isEmpty) return null;
    for (final thread in widget.workspace.threads) {
      if (thread.id == sid || thread.record?.id == sid) return thread;
    }
    return null;
  }

  Future<void> _openEditor([ScheduledTask? task]) async {
    await showScheduleEditorModal(
      context,
      scheduler: widget.scheduler,
      workspace: widget.workspace,
      initial: task,
      clock: widget.clock,
      pickDirectory: widget.pickDirectory,
    );
  }

  Future<void> _toggleEnabled(ScheduledTask task, bool enabled) async {
    if (_togglingIds.contains(task.id)) return;
    setState(() => _togglingIds.add(task.id));
    try {
      if (enabled) {
        await widget.scheduler.resumeTask(task.id);
      } else {
        await widget.scheduler.pauseTask(task.id);
      }
    } on ScheduleException catch (error) {
      if (mounted) _showToast(error.message, isError: true);
    } on Object catch (error) {
      if (mounted) _showToast('$error', isError: true);
    } finally {
      if (mounted) setState(() => _togglingIds.remove(task.id));
    }
  }

  Future<void> _runNow(ScheduledTask task) async {
    if (_runningIds.contains(task.id)) return;
    final l10n = context.l10n;
    setState(() => _runningIds.add(task.id));
    try {
      final result = await widget.scheduler.runTaskNow(task.id);
      if (!mounted) return;
      switch (result.outcome) {
        case ScheduleDispatchOutcome.delivered:
          _showToast(l10n.schedulesRunDelivered(task.name));
        case ScheduleDispatchOutcome.deferredBusy:
          _showToast(l10n.schedulesRunDeferred);
        case ScheduleDispatchOutcome.failed:
          _showToast(
            l10n.schedulesRunFailed(result.error ?? ''),
            isError: true,
          );
      }
    } on ScheduleException catch (error) {
      if (mounted) _showToast(error.message, isError: true);
    } on Object catch (error) {
      if (mounted) _showToast('$error', isError: true);
    } finally {
      if (mounted) setState(() => _runningIds.remove(task.id));
    }
  }

  Future<void> _confirmDelete(ScheduledTask task) async {
    final l10n = context.l10n;
    final confirmed = await showIdeModal<bool>(
      context,
      builder: (context) => IdeModal(
        title: l10n.schedulesDeleteTitle,
        maxWidth: 400,
        actions: [
          IdeButton(
            label: l10n.commonCancel,
            secondary: true,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          IdeButton(
            label: l10n.schedulesDelete,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
        child: Text(
          l10n.schedulesDeleteConfirm(task.name),
          style: SettingsText.description,
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.scheduler.deleteTask(task.id);
    } on ScheduleException catch (error) {
      if (mounted) _showToast(error.message, isError: true);
    }
  }

  void _toggleExpanded(String id) {
    setState(() {
      if (!_expandedIds.remove(id)) _expandedIds.add(id);
    });
  }

  Widget _onIsland(Widget child) => switch (widget.island) {
    final color? => Island(color: color, child: child),
    null => child,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasAnyTasks = widget.scheduler.tasks.isNotEmpty;
    final visible = hasAnyTasks ? _visibleTasks() : const <ScheduledTask>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitleBar) _buildTitleBar(l10n),
        Expanded(
          child: _onIsland(
            Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(context, hasAnyTasks: hasAnyTasks),
                    Expanded(
                      child: !hasAnyTasks
                          ? _buildEmptyWelcome(l10n)
                          : visible.isEmpty
                          ? _buildNoMatches(l10n)
                          : _buildList(visible),
                    ),
                  ],
                ),
                if (_toast case final toast?)
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 18,
                    child: Center(
                      child: _ScheduleToast(
                        message: toast.message,
                        isError: toast.isError,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTitleBar(AppLocalizations l10n) => TitleBarDoubleClick(
    child: SizedBox(
      height: AppMetrics.titleBarHeight,
      child: Row(
        children: [
          SizedBox(width: widget.titleBarInset),
          if (widget.leading case final leading?) ...[
            leading,
            const SizedBox(width: 10),
          ],
          const Spacer(),
          SidebarIconButton(
            icon: Codicons.close,
            tooltip: l10n.schedulesClose,
            onTap: widget.onClose,
          ),
          const SizedBox(width: 8),
        ],
      ),
    ),
  );

  Widget _buildHeader(BuildContext context, {required bool hasAnyTasks}) {
    final l10n = context.l10n;
    return WorkspaceWidthBuilder(
      builder: (context, side, width) {
        final contentWidth = width - side * 2;
        final compact = contentWidth < 600;

        final title = Text(
          l10n.sidebarSchedules,
          style: SettingsText.title.copyWith(
            fontSize: 20,
            letterSpacing: -0.4,
            height: 1.2,
          ),
        );

        final filterControl = hasAnyTasks
            ? SettingsSegmented<ScheduleFilterTab>(
                value: _filter,
                options: [
                  (
                    value: ScheduleFilterTab.all,
                    label: l10n.schedulesFilterAll,
                  ),
                  (
                    value: ScheduleFilterTab.enabled,
                    label: l10n.schedulesFilterEnabled,
                  ),
                  (
                    value: ScheduleFilterTab.paused,
                    label: l10n.schedulesFilterPaused,
                  ),
                ],
                onChanged: (next) => setState(() => _filter = next),
              )
            : null;

        final search = hasAnyTasks
            ? CompactSearchField(
                controller: _query,
                focusNode: _searchFocus,
                placeholder: l10n.schedulesSearchPlaceholder,
                expand: compact,
                onSubmit: _search.flush,
                onClear: _clearSearch,
                width: 184,
              )
            : null;

        final newButton = hasAnyTasks
            ? PluginPillButton(
                label: l10n.schedulesNewButton,
                icon: Codicons.add,
                primary: true,
                onTap: () => unawaited(_openEditor()),
              )
            : null;

        final Widget inner;
        if (compact && hasAnyTasks) {
          inner = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [title, ?filterControl],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  if (search != null) Expanded(child: search),
                  if (newButton != null) ...[
                    const SizedBox(width: 8),
                    newButton,
                  ],
                ],
              ),
            ],
          );
        } else {
          inner = Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [title, ?filterControl],
                ),
              ),
              if (search != null || newButton != null) ...[
                const SizedBox(width: 12),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (search != null) ...[search, const SizedBox(width: 8)],
                    ?newButton,
                  ],
                ),
              ],
            ],
          );
        }

        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: _scrolled ? SettingsColors.divider : Colors.transparent,
              ),
            ),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              compact ? 16 : 20,
              side,
              compact ? 12 : 14,
            ),
            child: inner,
          ),
        );
      },
    );
  }

  Widget _buildEmptyWelcome(AppLocalizations l10n) {
    final body = l10n.schedulesEmptyBody;
    const cliToken = 'baocode-schedule';
    final splitIndex = body.indexOf(cliToken);

    final TextSpan bodySpan;
    if (splitIndex >= 0) {
      final before = body.substring(0, splitIndex);
      final after = body.substring(splitIndex + cliToken.length);
      bodySpan = TextSpan(
        style: SettingsText.description,
        children: [
          if (before.isNotEmpty) TextSpan(text: before),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.inlineCodeBackground,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.inlineCodeBorder),
              ),
              child: Text(
                cliToken,
                style: TextStyle(
                  fontFamily: AppFonts.mono,
                  fontFamilyFallback: AppFonts.monoFallbacks,
                  fontSize: 11.5,
                  color: AppColors.inlineCode,
                  height: 1.3,
                ),
              ),
            ),
          ),
          if (after.isNotEmpty) TextSpan(text: after),
        ],
      );
    } else {
      bodySpan = TextSpan(text: body, style: SettingsText.description);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Codicons.clock,
                size: 30,
                color: SettingsColors.iconTertiary,
              ),
              const SizedBox(height: 14),
              Text(
                l10n.schedulesEmptyTitle,
                textAlign: TextAlign.center,
                style: SettingsText.title.copyWith(fontSize: 16),
              ),
              const SizedBox(height: 6),
              Text.rich(bodySpan, textAlign: TextAlign.center),
              const SizedBox(height: 18),
              PluginPillButton(
                label: l10n.schedulesNewButton,
                icon: Codicons.add,
                primary: true,
                onTap: () => unawaited(_openEditor()),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNoMatches(AppLocalizations l10n) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.schedulesNoMatches, style: SettingsText.description),
          const SizedBox(height: 10),
          PluginPillButton(
            label: l10n.schedulesClearFilters,
            compact: true,
            onTap: _clearFilters,
          ),
        ],
      ),
    ),
  );

  Widget _buildList(List<ScheduledTask> tasks) {
    final now = _now;
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => ScrollEdgeFade(
        fadeLength: 28,
        child: ListView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(side, 4, side, 48),
          children: [
            SettingsCard(
              children: [
                for (final task in tasks)
                  _ScheduleRow(
                    key: ValueKey(task.id),
                    task: task,
                    now: now,
                    boundThread: _resolveThread(task),
                    expanded: _expandedIds.contains(task.id),
                    running: _runningIds.contains(task.id),
                    toggling: _togglingIds.contains(task.id),
                    onToggleExpanded: () => _toggleExpanded(task.id),
                    onOpenThread: widget.onOpenAgent,
                    onToggleEnabled: (enabled) =>
                        unawaited(_toggleEnabled(task, enabled)),
                    onRunNow: () => unawaited(_runNow(task)),
                    onEdit: () => unawaited(_openEditor(task)),
                    onDelete: () => unawaited(_confirmDelete(task)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ScheduleRow extends StatefulWidget {
  const _ScheduleRow({
    super.key,
    required this.task,
    required this.now,
    required this.boundThread,
    required this.expanded,
    required this.running,
    required this.toggling,
    required this.onToggleExpanded,
    required this.onOpenThread,
    required this.onToggleEnabled,
    required this.onRunNow,
    required this.onEdit,
    required this.onDelete,
  });

  final ScheduledTask task;
  final DateTime now;
  final AgentThread? boundThread;
  final bool expanded;
  final bool running;
  final bool toggling;
  final VoidCallback onToggleExpanded;
  final ValueChanged<AgentThread>? onOpenThread;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onRunNow;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_ScheduleRow> createState() => _ScheduleRowState();
}

class _ScheduleRowState extends State<_ScheduleRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final task = widget.task;
    final now = widget.now;
    final muted = !task.enabled;
    final cadence = describeSchedule(task, l10n, now: now);
    final rawCron = task.kind == ScheduleKind.cron && task.cron != cadence
        ? task.cron
        : null;
    final canToggle =
        !widget.toggling && (task.enabled || canResumeSchedule(task, now: now));

    final metaItems = _buildMetaItems(l10n, task, now);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        color: _hovered || widget.expanded
            ? SettingsColors.hover
            : Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onToggleExpanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 11, 14, 11),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Opacity(
                            opacity: muted ? 0.56 : 1,
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final tight = constraints.maxWidth < 320;
                                return Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        task.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: SettingsText.label.copyWith(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                          height: 1.3,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      flex: 0,
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: tight ? 120 : 220,
                                        ),
                                        child: Text(
                                          cadence,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: SettingsColors.textSecondary,
                                            height: 1.3,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (rawCron != null && !tight) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        rawCron,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontFamily: AppFonts.mono,
                                          fontFamilyFallback:
                                              AppFonts.monoFallbacks,
                                          fontSize: 11.5,
                                          color: SettingsColors.textTertiary,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 3),
                          _buildMetaLine(l10n, task, metaItems),
                          if (!widget.expanded && task.lastError != null) ...[
                            const SizedBox(height: 4),
                            IdeHover(
                              message: task.lastError!,
                              child: Row(
                                children: [
                                  Icon(
                                    Codicons.warning,
                                    size: 12,
                                    color: themeColors['errorForeground'],
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      task.lastError!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: themeColors['errorForeground'],
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Absorb taps so row action controls never toggle detail
                    // expansion underneath.
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedOpacity(
                            duration: const Duration(milliseconds: 120),
                            opacity:
                                _hovered || widget.expanded || widget.running
                                ? 1
                                : 0.56,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IdeActionButton(
                                  icon: Codicons.play,
                                  tooltip: l10n.schedulesRunNow,
                                  size: 26,
                                  iconSize: 14,
                                  iconWidget: widget.running
                                      ? IdeSpinning(
                                          Icon(
                                            Codicons.sync,
                                            size: 14,
                                            color: AppColors.accent,
                                          ),
                                        )
                                      : null,
                                  onPressed: widget.running
                                      ? null
                                      : widget.onRunNow,
                                ),
                                const SizedBox(width: 2),
                                IdeActionButton(
                                  icon: Codicons.edit,
                                  tooltip: l10n.schedulesEdit,
                                  size: 26,
                                  iconSize: 14,
                                  onPressed: widget.onEdit,
                                ),
                                const SizedBox(width: 2),
                                _DeleteRowButton(
                                  tooltip: l10n.schedulesDelete,
                                  onPressed: widget.onDelete,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _buildToggleSwitch(l10n, task, canToggle: canToggle),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (widget.expanded) _buildExpandedDetails(l10n, task),
          ],
        ),
      ),
    );
  }

  Widget _buildToggleSwitch(
    AppLocalizations l10n,
    ScheduledTask task, {
    required bool canToggle,
  }) {
    final control = IdeSwitch(
      value: task.enabled,
      enabled: canToggle,
      height: 18,
      semanticLabel: l10n.schedulesToggleSemantic(task.name),
      onChanged: widget.onToggleEnabled,
    );
    if (canToggle || widget.toggling) return control;
    return IdeHover(message: l10n.schedulesCannotResumeTooltip, child: control);
  }

  List<String> _buildMetaItems(
    AppLocalizations l10n,
    ScheduledTask task,
    DateTime now,
  ) {
    final items = <String>[];
    if (task.enabled) {
      final next = task.nextRunAt;
      if (next != null) {
        if (!next.isAfter(now)) {
          items.add(l10n.schedulesDueSoon);
        } else {
          items.add(
            l10n.schedulesNextRun(formatScheduleTime(next, l10n, now: now)),
          );
        }
      }
    } else if (task.isExhausted) {
      items.add(l10n.schedulesCompleted);
    }

    if (task.lastRunAt case final last?) {
      items.add(
        l10n.schedulesLastRun(formatScheduleTime(last, l10n, now: now)),
      );
    }
    if (task.maxRuns case final cap?) {
      items.add(l10n.schedulesRunCountCapped(task.runCount, cap));
    } else if (task.runCount > 0 && task.lastRunAt == null) {
      items.add(l10n.schedulesRunCount(task.runCount));
    }
    return items;
  }

  Widget _buildMetaLine(
    AppLocalizations l10n,
    ScheduledTask task,
    List<String> trailingItems,
  ) {
    final sep = Text(
      '  ·  ',
      style: TextStyle(fontSize: 11.5, color: SettingsColors.textQuaternary),
    );
    final trailingText = trailingItems.join('  ·  ');
    return Row(
      children: [
        Flexible(flex: 0, child: _buildTargetMeta(l10n, task)),
        if (trailingText.isNotEmpty) ...[
          sep,
          Expanded(
            child: Text(
              trailingText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: SettingsColors.textTertiary,
                height: 1.35,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTargetMeta(AppLocalizations l10n, ScheduledTask task) {
    final thread = widget.boundThread;
    if (!task.newChat && task.sessionId != null) {
      if (thread != null && widget.onOpenThread != null) {
        return _SessionJumpLink(
          label: thread.localizedTitle(l10n),
          tooltip: l10n.schedulesOpenSession,
          onTap: () => widget.onOpenThread!(thread),
        );
      }
      final id = task.sessionId!;
      final shortId = id.length <= 12 ? id : '${id.substring(0, 12)}…';
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 190),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Codicons.commentDiscussion,
              size: 12,
              color: SettingsColors.textQuaternary,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                l10n.schedulesSessionMissing(shortId),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: SettingsColors.textQuaternary,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final dirLabel = task.cwd.isEmpty
        ? l10n.schedulesTargetNewChat
        : compactDirectoryLabel(task.cwd);
    final dirWidget = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 190),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Codicons.folder, size: 12, color: SettingsColors.textTertiary),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              dirLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: SettingsColors.textTertiary,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
    if (task.cwd.isEmpty) return dirWidget;
    return IdeHover(message: task.cwd, child: dirWidget);
  }

  Widget _buildExpandedDetails(AppLocalizations l10n, ScheduledTask task) =>
      Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: SettingsColors.divider)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DetailField(
              label: l10n.schedulesDetailPrompt,
              child: SelectableText(
                task.prompt,
                style: SettingsText.description.copyWith(
                  color: SettingsColors.textPrimary,
                  height: 1.45,
                ),
              ),
            ),
            if (task.cwd.isNotEmpty) ...[
              const SizedBox(height: 8),
              _DetailField(
                label: l10n.schedulesDetailDirectory,
                child: SelectableText(
                  task.cwd,
                  style: SettingsText.path.copyWith(
                    color: SettingsColors.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            _DetailField(
              label: l10n.schedulesDetailId,
              child: SelectableText(
                '${task.id}  ·  ${l10n.schedulesRunCount(task.runCount)}',
                style: SettingsText.path.copyWith(
                  color: SettingsColors.textTertiary,
                  fontSize: 11.5,
                ),
              ),
            ),
            if (task.lastError case final error?) ...[
              const SizedBox(height: 8),
              _DetailField(
                label: l10n.schedulesDetailLastError,
                labelColor: themeColors['errorForeground'],
                child: SelectableText(
                  error,
                  style: SettingsText.description.copyWith(
                    color: themeColors['errorForeground'],
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ],
        ),
      );
}

class _SessionJumpLink extends StatelessWidget {
  const _SessionJumpLink({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdeHover(
    message: tooltip,
    child: Semantics(
      button: true,
      label: '$tooltip: $label',
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Codicons.commentDiscussion,
                  size: 12,
                  color: hovered
                      ? AppColors.accent
                      : SettingsColors.textTertiary,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: hovered
                          ? AppColors.accent
                          : SettingsColors.textSecondary,
                      decoration: hovered
                          ? TextDecoration.underline
                          : TextDecoration.none,
                      decorationColor: AppColors.accent,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _DeleteRowButton extends StatefulWidget {
  const _DeleteRowButton({required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_DeleteRowButton> createState() => _DeleteRowButtonState();
}

class _DeleteRowButtonState extends State<_DeleteRowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: IdeActionButton(
      icon: Codicons.trash,
      tooltip: widget.tooltip,
      size: 26,
      iconSize: 14,
      color: _hovered ? AppColors.removed : null,
      onPressed: widget.onPressed,
    ),
  );
}

class _DetailField extends StatelessWidget {
  const _DetailField({
    required this.label,
    required this.child,
    this.labelColor,
  });

  final String label;
  final Widget child;
  final Color? labelColor;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 82,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: labelColor ?? SettingsColors.textTertiary,
            height: 1.45,
          ),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(child: child),
    ],
  );
}

class _ScheduleToast extends StatelessWidget {
  const _ScheduleToast({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) => IdeModalSurface(
    borderRadius: 10,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isError) ...[
            Icon(
              Codicons.warning,
              size: 13.5,
              color: themeColors['errorForeground'],
            ),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                color: isError
                    ? themeColors['errorForeground']
                    : AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
