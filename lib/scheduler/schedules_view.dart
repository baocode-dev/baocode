import 'dart:async';

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../base/mouse_navigation.dart';
import '../base/smooth_scroll.dart';
import '../chat/agent_view.dart' show ConversationLayer;
import '../chat/chat_session.dart';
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
    show SettingsColors, SettingsSegmented, SettingsText;
import '../sidebar/sidebar.dart' show SidebarIconButton;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart'
    show SpecularScale, ThemeSurfaceStyle;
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

/// Responsive grid delegate for compact scheduled-task cards.
SliverGridDelegateWithMaxCrossAxisExtent scheduleGridDelegate(
  BuildContext context,
) {
  final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
  return SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 340,
    mainAxisExtent: (146 * scale.clamp(1.0, 1.5)).ceilToDouble(),
    mainAxisSpacing: 10,
    crossAxisSpacing: 10,
  );
}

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

class _ScheduleEditorRoute {
  const _ScheduleEditorRoute({required this.id, this.task});

  final int id;
  final ScheduledTask? task;

  String? get taskId => task?.id;
}

class SchedulesViewState extends State<SchedulesView>
    with SingleTickerProviderStateMixin {
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  late final SearchQueryDebouncer _search;
  final SmoothScrollController _scroll = SmoothScrollController();
  late final AnimationController _layerController = AnimationController(
    vsync: this,
    duration: ConversationLayer.duration,
  );
  late final CurvedAnimation _layerAnimation = ConversationLayer.curve(
    _layerController,
  );

  ScheduleFilterTab _filter = ScheduleFilterTab.all;
  bool _showOneTime = false;
  bool _scrolled = false;
  final Set<String> _runningIds = {};
  final Set<String> _togglingIds = {};

  _ScheduleEditorRoute? _activeRoute;
  _ScheduleEditorRoute? _leavingRoute;
  int _routeSeq = 0;
  bool _editorSubmitting = false;

  Timer? _clockTimer;
  Timer? _toastTimer;
  ({String message, bool isError})? _toast;

  DateTime get _now => (widget.clock ?? DateTime.now)().toLocal();

  ChatSession? get _referenceSession =>
      resolveScheduleReferenceSession(widget.workspace);

  @override
  void initState() {
    super.initState();
    _search = SearchQueryDebouncer(
      _query,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _layerController.addStatusListener(_onLayerStatus);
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
    _layerController.removeStatusListener(_onLayerStatus);
    _layerAnimation.dispose();
    _layerController.dispose();
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    _search.dispose();
    _searchFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onLayerStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed && _leavingRoute != null) {
      setState(() => _leavingRoute = null);
    } else if (status == AnimationStatus.completed && _activeRoute != null) {
      setState(() {});
    }
  }

  void _onExternalChange() {
    if (!mounted) return;
    if (_activeRoute?.taskId case final id?
        when widget.scheduler.getTask(id) == null) {
      _closeEditor();
      return;
    }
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

    if (_activeRoute != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (!_editorSubmitting) {
          _closeEditor();
        }
        return true;
      }
      return false;
    }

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
    setState(() {
      _filter = ScheduleFilterTab.all;
      if (widget.scheduler.tasks.any((t) => t.kind == ScheduleKind.once)) {
        _showOneTime = true;
      }
    });
  }

  void _showToast(String message, {bool isError = false}) {
    _toastTimer?.cancel();
    setState(() => _toast = (message: message, isError: isError));
    _toastTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  List<ScheduledTask> _visibleTasks({
    required ChatSession? referenceSession,
    required String locale,
  }) {
    final all = List<ScheduledTask>.of(widget.scheduler.tasks);
    final query = _search.text.trim().toLowerCase();

    final filtered = all.where((task) {
      if (!_showOneTime && task.kind == ScheduleKind.once) return false;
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
      final modelLabel = formatScheduleModelLabel(
        task.model,
        task.effort,
        referenceSession: referenceSession,
        locale: locale,
      );
      return task.name.toLowerCase().contains(query) ||
          task.prompt.toLowerCase().contains(query) ||
          (task.cron?.toLowerCase().contains(query) ?? false) ||
          task.cwd.toLowerCase().contains(query) ||
          task.id.toLowerCase().contains(query) ||
          (task.model?.toLowerCase().contains(query) ?? false) ||
          (modelLabel?.toLowerCase().contains(query) ?? false) ||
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

  void _openEditor([ScheduledTask? task]) {
    FloatingRegistry.dismissPopover();
    _searchFocus.unfocus();
    setState(() {
      _leavingRoute = null;
      _editorSubmitting = false;
      _activeRoute = _ScheduleEditorRoute(id: ++_routeSeq, task: task);
    });
    unawaited(_layerController.forward(from: 0));
  }

  void _closeEditor() {
    if (_activeRoute == null || _editorSubmitting) return;
    FloatingRegistry.dismissPopover();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _leavingRoute = _activeRoute;
      _activeRoute = null;
      _editorSubmitting = false;
    });
    unawaited(_layerController.reverse());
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

  Future<bool> _confirmDelete(ScheduledTask task) async {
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
    if (confirmed != true || !mounted) return false;
    try {
      await widget.scheduler.deleteTask(task.id);
      return true;
    } on ScheduleException catch (error) {
      if (mounted) _showToast(error.message, isError: true);
      return false;
    }
  }

  Widget _onIsland(Widget child) => switch (widget.island) {
    final color? => Island(color: color, child: child),
    null => child,
  };

  Widget _buildEditorLayer(_ScheduleEditorRoute route) {
    final task = route.task;
    final liveTask = task == null
        ? null
        : (widget.scheduler.getTask(task.id) ?? task);
    return ScheduleEditorPage(
      key: ValueKey('schedule-editor-${route.id}'),
      scheduler: widget.scheduler,
      workspace: widget.workspace,
      initial: task,
      clock: widget.clock,
      pickDirectory: widget.pickDirectory,
      running: liveTask != null && _runningIds.contains(liveTask.id),
      toggling: liveTask != null && _togglingIds.contains(liveTask.id),
      onBack: _closeEditor,
      onSaved: (saved) {
        if (saved.kind == ScheduleKind.once && !_showOneTime) {
          setState(() => _showOneTime = true);
        }
        _closeEditor();
      },
      onSubmittingChanged: (submitting) => _editorSubmitting = submitting,
      onOpenAgent: widget.onOpenAgent,
      onToggleEnabled: liveTask == null
          ? null
          : (enabled) => unawaited(_toggleEnabled(liveTask, enabled)),
      onRunNow: liveTask == null ? null : () => unawaited(_runNow(liveTask)),
      onDelete: liveTask == null
          ? null
          : () => unawaited(() async {
              final deleted = await _confirmDelete(liveTask);
              if (deleted && mounted && _activeRoute?.taskId == liveTask.id) {
                _closeEditor();
              }
            }()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final referenceSession = _referenceSession;
    final hasAnyTasks = widget.scheduler.tasks.isNotEmpty;
    final onceCount = widget.scheduler.tasks
        .where((t) => t.kind == ScheduleKind.once)
        .length;
    final visible = hasAnyTasks
        ? _visibleTasks(referenceSession: referenceSession, locale: locale)
        : const <ScheduledTask>[];
    final secondaryRoute = _activeRoute ?? _leavingRoute;
    final listCovered = _activeRoute != null && _layerController.isCompleted;

    return MouseNavigation(
      onBack: () {
        if (_activeRoute == null) return false;
        if (_editorSubmitting) return true;
        if (FloatingRegistry.dismissPopover()) return true;
        _closeEditor();
        return true;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showTitleBar) _buildTitleBar(l10n),
          Expanded(
            child: _onIsland(
              Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(
                    offstage: listCovered,
                    child: ConversationLayer(
                      entrance: kAlwaysCompleteAnimation,
                      cover: secondaryRoute == null ? null : _layerAnimation,
                      interactive: _activeRoute == null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildHeader(
                            context,
                            hasAnyTasks: hasAnyTasks,
                            onceCount: onceCount,
                          ),
                          Expanded(
                            child: !hasAnyTasks
                                ? _buildEmptyWelcome(l10n)
                                : visible.isEmpty
                                ? _buildNoMatches(l10n)
                                : _buildGrid(
                                    context,
                                    visible,
                                    referenceSession: referenceSession,
                                    locale: locale,
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (secondaryRoute != null)
                    ConversationLayer(
                      entrance: _layerAnimation,
                      interactive: _activeRoute != null,
                      child: _buildEditorLayer(secondaryRoute),
                    ),
                  if (_toast case final toast?)
                    Positioned(
                      left: 20,
                      right: 20,
                      bottom: _activeRoute != null ? 64 : 18,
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
      ),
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

  Widget _buildHeader(
    BuildContext context, {
    required bool hasAnyTasks,
    required int onceCount,
  }) {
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

        final oneTimeToggle = hasAnyTasks
            ? _OneTimeTogglePill(
                label: l10n.schedulesKindOnce,
                count: onceCount,
                selected: _showOneTime,
                onTap: () => setState(() => _showOneTime = !_showOneTime),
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
                onTap: () => _openEditor(),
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
                spacing: 10,
                runSpacing: 8,
                children: [title, ?filterControl, ?oneTimeToggle],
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
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [title, ?filterControl, ?oneTimeToggle],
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
                onTap: () => _openEditor(),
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

  Widget _buildGrid(
    BuildContext context,
    List<ScheduledTask> tasks, {
    required ChatSession? referenceSession,
    required String locale,
  }) {
    final now = _now;
    final delegate = scheduleGridDelegate(context);
    return WorkspaceWidthBuilder(
      builder: (context, side, _) => ScrollEdgeFade(
        fadeLength: 28,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(side, 6, side, 48),
              sliver: SliverGrid(
                gridDelegate: delegate,
                delegate: SliverChildBuilderDelegate((context, index) {
                  final task = tasks[index];
                  final modelLabel = task.newChat || task.sessionId == null
                      ? formatScheduleModelLabel(
                          task.model,
                          task.effort,
                          referenceSession: referenceSession,
                          locale: locale,
                        )
                      : null;
                  return _ScheduleCard(
                    key: ValueKey(task.id),
                    task: task,
                    now: now,
                    boundThread: _resolveThread(task),
                    modelLabel: modelLabel,
                    running: _runningIds.contains(task.id),
                    toggling: _togglingIds.contains(task.id),
                    onTap: () => _openEditor(task),
                    onOpenThread: widget.onOpenAgent,
                    onToggleEnabled: (enabled) =>
                        unawaited(_toggleEnabled(task, enabled)),
                    onRunNow: () => unawaited(_runNow(task)),
                    onDelete: () => unawaited(_confirmDelete(task)),
                  );
                }, childCount: tasks.length),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact borderless tonal card for a single scheduled task.
///
/// Surfaces only high-signal facts: title + enable switch, prompt preview
/// (with compact last-error line on failure), human cadence + next run, and
/// target/model footer with hover-revealed run & delete controls. Clicking the
/// card opens the editor directly.
class _ScheduleCard extends StatefulWidget {
  const _ScheduleCard({
    super.key,
    required this.task,
    required this.now,
    required this.boundThread,
    required this.modelLabel,
    required this.running,
    required this.toggling,
    required this.onTap,
    required this.onOpenThread,
    required this.onToggleEnabled,
    required this.onRunNow,
    required this.onDelete,
  });

  final ScheduledTask task;
  final DateTime now;
  final AgentThread? boundThread;
  final String? modelLabel;
  final bool running;
  final bool toggling;
  final VoidCallback onTap;
  final ValueChanged<AgentThread>? onOpenThread;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onRunNow;
  final VoidCallback onDelete;

  @override
  State<_ScheduleCard> createState() => _ScheduleCardState();
}

class _ScheduleCardState extends State<_ScheduleCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final task = widget.task;
    final now = widget.now;
    final muted = !task.enabled;
    final optical = ThemeSurfaceStyle.current != null;
    final active = _pressed || _hovered;
    final bg = active
        ? Color.alphaBlend(SettingsColors.hover, SettingsColors.card)
        : SettingsColors.card;
    final canToggle =
        !widget.toggling && (task.enabled || canResumeSchedule(task, now: now));
    final showActions = _hovered || widget.running;

    final card = Semantics(
      button: true,
      label: '${task.name}. ${_buildScheduleLine(l10n, task, now)}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
            decoration: optical
                ? null
                : BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(12),
                    border: switch (themeColors.get('contrastBorder')) {
                      final border? => Border.all(color: border),
                      null => null,
                    },
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header: Title + single always-visible IdeSwitch.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Opacity(
                        opacity: muted ? 0.56 : 1,
                        child: Text(
                          task.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsText.label.copyWith(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: _buildToggleSwitch(
                        l10n,
                        task,
                        canToggle: canToggle,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),

                // Body: Prompt preview (or prompt + compact error line).
                Expanded(
                  child: Opacity(
                    opacity: muted ? 0.56 : 1,
                    child: _buildPromptBody(task),
                  ),
                ),
                const SizedBox(height: 7),

                // Cadence + next run line.
                Opacity(
                  opacity: muted ? 0.62 : 1,
                  child: Row(
                    children: [
                      Icon(
                        Codicons.clock,
                        size: 12,
                        color: SettingsColors.textTertiary,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          _buildScheduleLine(l10n, task, now),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: SettingsColors.textSecondary,
                            height: 1.3,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),

                // Footer: target / model on left, hover actions on right.
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 24),
                  child: Row(
                    children: [
                      Expanded(
                        child: Opacity(
                          opacity: muted ? 0.62 : 1,
                          child: _buildFooterMeta(l10n, task),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IgnorePointer(
                        ignoring: !showActions,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {},
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 120),
                            opacity: showActions ? 1 : 0,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IdeActionButton(
                                  icon: Codicons.play,
                                  tooltip: l10n.schedulesRunNow,
                                  size: 24,
                                  iconSize: 13,
                                  iconWidget: widget.running
                                      ? IdeSpinning(
                                          Icon(
                                            Codicons.sync,
                                            size: 13,
                                            color: AppColors.accent,
                                          ),
                                        )
                                      : null,
                                  onPressed: widget.running
                                      ? null
                                      : widget.onRunNow,
                                ),
                                const SizedBox(width: 2),
                                _DeleteCardButton(
                                  tooltip: l10n.schedulesDelete,
                                  onPressed: widget.onDelete,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return OpticalHoverRim.card(
      scale: SpecularScale.compact,
      borderRadius: BorderRadius.circular(12),
      frosted: true,
      showInnerTopHighlight: true,
      enabled: true,
      hovered: active,
      child: card,
    );
  }

  Widget _buildPromptBody(ScheduledTask task) {
    final flatPrompt = task.prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    final hasError = task.lastError != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.start,
      children: [
        Text(
          flatPrompt,
          maxLines: hasError ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: SettingsColors.textTertiary,
            height: 1.4,
          ),
        ),
        if (task.lastError case final error?) ...[
          const SizedBox(height: 3),
          IdeHover(
            message: error,
            child: Row(
              children: [
                Icon(
                  Codicons.warning,
                  size: 11.5,
                  color: themeColors['errorForeground'],
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    error,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: themeColors['errorForeground'],
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  String _buildScheduleLine(
    AppLocalizations l10n,
    ScheduledTask task,
    DateTime now,
  ) {
    if (task.kind == ScheduleKind.once) {
      if (task.enabled) {
        final next = task.nextRunAt;
        if (next != null) {
          if (!next.isAfter(now)) {
            return '${l10n.schedulesKindOnce} · ${l10n.schedulesDueSoon}';
          }
          return l10n.schedulesHumanOnce(
            formatScheduleTime(next, l10n, now: now),
          );
        }
      }
      final base = describeSchedule(task, l10n, now: now);
      return task.isExhausted ? '$base · ${l10n.schedulesCompleted}' : base;
    }

    final cadence = describeCron(task.cron!, l10n);
    final parts = <String>[cadence];
    if (task.enabled) {
      final next = task.nextRunAt;
      if (next != null) {
        parts.add(
          !next.isAfter(now)
              ? l10n.schedulesDueSoon
              : l10n.schedulesNextRun(formatScheduleTime(next, l10n, now: now)),
        );
      }
    } else if (task.isExhausted) {
      parts.add(l10n.schedulesCompleted);
    }
    if (task.maxRuns case final cap?) {
      parts.add(l10n.schedulesRunCountCapped(task.runCount, cap));
    }
    return parts.join(' · ');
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

  Widget _buildFooterMeta(AppLocalizations l10n, ScheduledTask task) {
    final thread = widget.boundThread;
    if (!task.newChat && task.sessionId != null) {
      if (thread != null && widget.onOpenThread != null) {
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: _SessionJumpLink(
            label: thread.localizedTitle(l10n),
            tooltip: l10n.schedulesOpenSession,
            onTap: () => widget.onOpenThread!(thread),
          ),
        );
      }
      final id = task.sessionId!;
      final shortId = id.length <= 12 ? id : '${id.substring(0, 12)}…';
      return Row(
        children: [
          Icon(
            Codicons.commentDiscussion,
            size: 11.5,
            color: SettingsColors.textQuaternary,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              l10n.schedulesSessionMissing(shortId),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: SettingsColors.textQuaternary,
                height: 1.3,
              ),
            ),
          ),
        ],
      );
    }

    final dirLabel = task.cwd.isEmpty
        ? l10n.schedulesTargetNewChat
        : compactDirectoryLabel(task.cwd);
    final modelLabel = widget.modelLabel;
    final combined = modelLabel == null || modelLabel.isEmpty
        ? dirLabel
        : '$dirLabel · $modelLabel';

    final meta = Row(
      children: [
        Icon(Codicons.folder, size: 11.5, color: SettingsColors.textTertiary),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            combined,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: SettingsColors.textTertiary,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
    if (task.cwd.isEmpty) return meta;
    return IdeHover(message: task.cwd, child: meta);
  }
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
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Codicons.commentDiscussion,
                size: 11.5,
                color: hovered ? AppColors.accent : SettingsColors.textTertiary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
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
  );
}

class _DeleteCardButton extends StatefulWidget {
  const _DeleteCardButton({required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_DeleteCardButton> createState() => _DeleteCardButtonState();
}

class _DeleteCardButtonState extends State<_DeleteCardButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: IdeActionButton(
      icon: Codicons.trash,
      tooltip: widget.tooltip,
      size: 24,
      iconSize: 13,
      color: _hovered ? AppColors.removed : null,
      onPressed: widget.onPressed,
    ),
  );
}

class _OneTimeTogglePill extends StatelessWidget {
  const _OneTimeTogglePill({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = count > 0 ? '$label ($count)' : label;
    return Semantics(
      button: true,
      toggled: selected,
      label: text,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface(
            tier: OpticalControlTier.chip,
            scale: SpecularScale.micro,
            selected: selected,
            hovered: hovered,
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            borderRadius: BorderRadius.circular(8),
            fallbackDecoration: BoxDecoration(
              color: selected
                  ? Color.alphaBlend(
                      AppColors.accent.withValues(alpha: 0.14),
                      SettingsColors.card,
                    )
                  : hovered
                  ? SettingsColors.hover
                  : SettingsColors.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected
                    ? AppColors.accent.withValues(alpha: 0.45)
                    : SettingsColors.stroke,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  Icon(
                    Codicons.check,
                    size: 11.5,
                    color: AppColors.textPrimary,
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
                    color: selected
                        ? AppColors.textPrimary
                        : ThemeSurfaceStyle.current != null && hovered
                        ? AppColors.textPrimary
                        : SettingsColors.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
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
