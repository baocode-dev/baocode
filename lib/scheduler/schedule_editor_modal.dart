import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' show Colors, Icons, SelectableText;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../base/give_way_row.dart';
import '../base/smooth_scroll.dart';
import '../chat/chat_session.dart';
import '../chat/composer/session_model_picker.dart';
import '../chat/floating/floating_layer.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/scroll_edge_fade.dart';
import '../icons/project_icon_view.dart';
import '../ide/ide_back_button.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_spinning.dart';
import '../ide/ide_switch.dart';
import '../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../l10n/l10n.dart';
import '../remote/remote_location.dart';
import '../settings/pages/settings_dropdown.dart';
import '../settings/pages/settings_widgets.dart'
    show
        SettingsCard,
        SettingsColors,
        SettingsRow,
        SettingsSegmented,
        SettingsText;
import '../sidebar/thread_tag_view.dart' show ThreadTagStrip;
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart'
    show SpecularScale, ThemeSurfaceStyle;
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/thread_tag.dart';
import '../workspace/window_controls.dart';
import '../workspace/workspace.dart';
import '../workspace/workspace_page_header.dart' show WorkspaceWidthBuilder;
import 'cron_expression.dart';
import 'schedule_formatter.dart';
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Native in-place secondary page for creating a new [ScheduledTask] or
/// inspecting and editing an existing one inside `SchedulesView`.
class ScheduleEditorPage extends StatefulWidget {
  const ScheduleEditorPage({
    super.key,
    required this.scheduler,
    required this.workspace,
    required this.onBack,
    required this.onSaved,
    this.initial,
    this.clock,
    this.pickDirectory,
    this.running = false,
    this.toggling = false,
    this.onToggleEnabled,
    this.onRunNow,
    this.onDelete,
    this.onOpenAgent,
    this.onSubmittingChanged,
  });

  final TaskSchedulerService scheduler;
  final Workspace workspace;
  final VoidCallback onBack;
  final ValueChanged<ScheduledTask> onSaved;
  final ScheduledTask? initial;
  final DateTime Function()? clock;
  final Future<String?> Function()? pickDirectory;
  final bool running;
  final bool toggling;
  final ValueChanged<bool>? onToggleEnabled;
  final VoidCallback? onRunNow;
  final VoidCallback? onDelete;
  final ValueChanged<AgentThread>? onOpenAgent;
  final ValueChanged<bool>? onSubmittingChanged;

  @override
  State<ScheduleEditorPage> createState() => _ScheduleEditorPageState();
}

class _ScheduleEditorPageState extends State<ScheduleEditorPage> {
  final SmoothScrollController _scroll = SmoothScrollController();
  late final TextEditingController _name;
  late final TextEditingController _prompt;
  late final TextEditingController _cron;
  late final TextEditingController _maxRuns;
  late final TextEditingController _runAt;
  late final TextEditingController _cwd;
  final FocusNode _modelPickerFocus = FocusNode();

  late ScheduleKind _kind;
  late bool _newChat;
  late final String? _initialRunAtText;
  String? _selectedSessionId;
  String? _selectedModel;
  String? _selectedEffort;
  int? _selectedOncePreset;
  bool _submitting = false;
  String? _submitError;

  bool get _isEditing => widget.initial != null;
  DateTime get _now => (widget.clock ?? DateTime.now)().toLocal();

  /// Live snapshot of the edited task from [TaskSchedulerService], falling back
  /// to [widget.initial] while the page animates out after deletion.
  ScheduledTask? get _liveTask => switch (widget.initial) {
    final initial? => widget.scheduler.getTask(initial.id) ?? initial,
    null => null,
  };

  bool get _isRunAtUnchanged =>
      widget.initial != null &&
      widget.initial!.kind == ScheduleKind.once &&
      widget.initial!.runAt != null &&
      _initialRunAtText != null &&
      _runAt.text.trim() == _initialRunAtText;

  bool _isSelectableSession(AgentThread thread) =>
      !thread.archived &&
      widget.workspace.listsInSidebar(thread) &&
      !widget.workspace.isHidden(thread.project) &&
      !RemoteLocation.isRemote(thread.project.path) &&
      thread.id != null &&
      thread.id!.trim().isNotEmpty;

  List<AgentThread> get _localSessions {
    final items = <AgentThread>[
      for (final thread in widget.workspace.threads)
        if (_isSelectableSession(thread)) thread,
    ];
    items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return items;
  }

  List<Project> get _localProjects => [
    for (final project in widget.workspace.sidebarProjectsOn(null))
      if (!RemoteLocation.isRemote(project.path)) project,
  ];

  ChatSession? get _referenceSession =>
      resolveScheduleReferenceSession(widget.workspace);

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    final sessions = _localSessions;
    final projects = _localProjects;
    final now = _now;

    _name = TextEditingController(text: initial?.name ?? '');
    _prompt = TextEditingController(text: initial?.prompt ?? '');
    _cron = TextEditingController(text: initial?.cron ?? '0 9 * * 1-5');
    _maxRuns = TextEditingController(
      text: initial?.maxRuns != null ? '${initial!.maxRuns}' : '',
    );
    final defaultRunAt = initial?.runAt ?? scheduleOncePresets[1].resolve(now);
    final formattedRunAt = formatDateTimeInput(defaultRunAt);
    _initialRunAtText = initial?.kind == ScheduleKind.once
        ? formattedRunAt
        : null;
    _runAt = TextEditingController(text: formattedRunAt);

    final currentThread = widget.workspace.current;
    final currentId =
        currentThread != null && _isSelectableSession(currentThread)
        ? currentThread.id!.trim()
        : null;

    if (initial != null) {
      _kind = initial.kind;
      _newChat = initial.newChat || initial.sessionId == null;
      _selectedSessionId =
          initial.sessionId ?? currentId ?? sessions.firstOrNull?.id?.trim();
      _selectedModel = initial.model;
      _selectedEffort = initial.effort;
      _cwd = TextEditingController(text: initial.cwd);
    } else {
      _kind = ScheduleKind.cron;
      // Creating from the Schedules UI defaults to a fresh chat so standalone
      // tasks never hijack an unrelated open conversation and immediately
      // surface the model selector.
      _newChat = true;
      _selectedSessionId = currentId ?? sessions.firstOrNull?.id?.trim();
      // Keep new schedules on Workspace default (null) instead of pinning the
      // currently open session's model/effort.
      _selectedModel = null;
      _selectedEffort = null;
      final defaultCwd =
          currentThread != null &&
              !RemoteLocation.isRemote(currentThread.project.path)
          ? currentThread.project.path
          : (projects.firstOrNull?.path ?? '');
      _cwd = TextEditingController(text: defaultCwd);
    }

    widget.scheduler.addListener(_onExternalChanged);
    widget.workspace.addListener(_onExternalChanged);
    for (final ctrl in [_name, _prompt, _cron, _maxRuns, _runAt, _cwd]) {
      ctrl.addListener(_onFieldChanged);
    }
  }

  @override
  void didUpdateWidget(covariant ScheduleEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scheduler, widget.scheduler)) {
      oldWidget.scheduler.removeListener(_onExternalChanged);
      widget.scheduler.addListener(_onExternalChanged);
    }
    if (!identical(oldWidget.workspace, widget.workspace)) {
      oldWidget.workspace.removeListener(_onExternalChanged);
      widget.workspace.addListener(_onExternalChanged);
    }
  }

  @override
  void dispose() {
    widget.scheduler.removeListener(_onExternalChanged);
    widget.workspace.removeListener(_onExternalChanged);
    _scroll.dispose();
    _modelPickerFocus.dispose();
    for (final ctrl in [_name, _prompt, _cron, _maxRuns, _runAt, _cwd]) {
      ctrl
        ..removeListener(_onFieldChanged)
        ..dispose();
    }
    super.dispose();
  }

  void _onExternalChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onFieldChanged() {
    if (!mounted) return;
    setState(() => _submitError = null);
  }

  void _setSubmitting(bool value) {
    _submitting = value;
    widget.onSubmittingChanged?.call(value);
  }

  ({CronExpression? expr, List<DateTime> nextRuns, String? error})
  _evaluateCron(AppLocalizations l10n) {
    final raw = _cron.text.trim();
    try {
      final expr = CronExpression.parse(raw);
      final runs = expr.nextRunsAfter(_now, count: 3);
      if (runs.isEmpty) {
        return (
          expr: expr,
          nextRuns: const [],
          error: l10n.schedulesCronNoMatch,
        );
      }
      return (expr: expr, nextRuns: runs, error: null);
    } on FormatException catch (error) {
      return (expr: null, nextRuns: const [], error: error.message);
    }
  }

  ({DateTime? target, String? error}) _evaluateOnce(AppLocalizations l10n) {
    if (_isRunAtUnchanged) {
      return (target: widget.initial!.runAt!, error: null);
    }
    final parsed = parseDateTimeInput(_runAt.text);
    if (parsed == null) {
      return (target: null, error: l10n.schedulesFieldRunAtInvalid);
    }
    if (parsed.difference(_now) < ScheduleTimeParser.minOnceDelay) {
      return (target: parsed, error: l10n.schedulesFieldRunAtPast);
    }
    return (target: parsed, error: null);
  }

  ({int? value, String? error}) _evaluateMaxRuns(AppLocalizations l10n) {
    final raw = _maxRuns.text.trim();
    if (raw.isEmpty) return (value: null, error: null);
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed < 1) {
      return (value: null, error: l10n.schedulesMaxRunsInvalid);
    }
    return (value: parsed, error: null);
  }

  String? _evaluateCwdError(AppLocalizations l10n) {
    if (!_newChat) return null;
    final cwd = _cwd.text.trim();
    if (cwd.isNotEmpty && RemoteLocation.isRemote(cwd)) {
      return l10n.schedulesRemoteDirUnsupported;
    }
    return null;
  }

  bool _canSubmit(AppLocalizations l10n) {
    if (_submitting) return false;
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty || prompt.length > ScheduledTask.maxPromptLength) {
      return false;
    }
    if (_kind == ScheduleKind.cron) {
      if (_evaluateCron(l10n).error != null) return false;
      if (_evaluateMaxRuns(l10n).error != null) return false;
    } else {
      if (_evaluateOnce(l10n).error != null) return false;
    }
    if (_newChat) {
      if (_evaluateCwdError(l10n) != null) return false;
    } else {
      final sid = _selectedSessionId?.trim();
      if (sid == null || sid.isEmpty) return false;
    }
    return true;
  }

  Future<void> _pickFolder() async {
    final picker =
        widget.pickDirectory ??
        (WindowControls.canPickDirectory ? WindowControls.pickDirectory : null);
    if (picker == null) return;
    final picked = await picker();
    if (!mounted || picked == null || picked.trim().isEmpty) return;
    _cwd.text = picked.trim();
  }

  Future<void> _submit() async {
    final l10n = context.l10n;
    if (!_canSubmit(l10n)) return;
    setState(() {
      _setSubmitting(true);
      _submitError = null;
    });

    try {
      final prompt = _prompt.text.trim();
      final name = _name.text.trim().isEmpty ? null : _name.text.trim();
      final existing = _liveTask;
      final cwd = _newChat
          ? _cwd.text.trim()
          : (_sessionForId(_selectedSessionId)?.project.path ??
                existing?.cwd ??
                '');
      final sessionId = _newChat ? null : _selectedSessionId?.trim();
      final model = _newChat ? _selectedModel : null;
      final effort = _newChat ? _selectedEffort : null;

      String? cronArg;
      String? runAtArg;
      int? maxRunsArg;
      if (_kind == ScheduleKind.cron) {
        cronArg = _cron.text.trim();
        maxRunsArg = _evaluateMaxRuns(l10n).value;
      } else if (_isRunAtUnchanged) {
        runAtArg = widget.initial!.runAt!.toIso8601String();
      } else {
        final target = _evaluateOnce(l10n).target!;
        runAtArg = target.toIso8601String();
      }

      final ScheduledTask saved;
      if (existing != null) {
        // Re-enable automatically only when the user explicitly rescheduled a
        // paused/completed one-shot task to a new future time.
        final shouldReenable =
            !existing.enabled &&
            _kind == ScheduleKind.once &&
            !_isRunAtUnchanged &&
            runAtArg != null;
        saved = await widget.scheduler.updateTask(
          existing.id,
          cron: cronArg,
          runAt: runAtArg,
          prompt: prompt,
          name: name,
          maxRuns: maxRunsArg,
          newChat: _newChat,
          cwd: cwd,
          sessionId: sessionId,
          model: model,
          effort: effort,
          enabled: shouldReenable ? true : existing.enabled,
        );
      } else {
        saved = await widget.scheduler.createTask(
          cron: cronArg,
          runAt: runAtArg,
          prompt: prompt,
          name: name,
          maxRuns: maxRunsArg,
          newChat: _newChat,
          cwd: cwd,
          sessionId: sessionId,
          model: model,
          effort: effort,
        );
      }
      if (!mounted) return;
      _setSubmitting(false);
      widget.onSaved(saved);
    } on ScheduleException catch (error) {
      if (!mounted) return;
      setState(() {
        _setSubmitting(false);
        _submitError = error.message;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _setSubmitting(false);
        _submitError = '$error';
      });
    }
  }

  AgentThread? _sessionForId(String? id) {
    final trimmed = id?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    for (final thread in widget.workspace.threads) {
      if (thread.id == trimmed || thread.record?.id == trimmed) return thread;
    }
    return null;
  }

  Map<ShortcutActivator, VoidCallback> _submitShortcuts() {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return {
      SingleActivator(LogicalKeyboardKey.enter, meta: mac, control: !mac): () =>
          unawaited(_submit()),
    };
  }

  void _handleBack() {
    if (_submitting) return;
    widget.onBack();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final canSubmit = _canSubmit(l10n);
    final liveTask = _liveTask;
    final lastError = liveTask?.lastError;

    return WorkspaceWidthBuilder(
      builder: (context, side, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTopBar(l10n, side: side, liveTask: liveTask),
          Expanded(
            child: ScrollEdgeFade(
              fadeLength: 24,
              repaint: _scroll,
              child: ListView(
                controller: _scroll,
                padding: EdgeInsets.fromLTRB(side, 12, side, 28),
                children: [
                  if (liveTask != null) ...[
                    _buildOverviewStrip(l10n, liveTask),
                    const SizedBox(height: 12),
                  ],
                  if (lastError != null) ...[
                    _buildLastErrorCard(l10n, lastError),
                    const SizedBox(height: 10),
                  ],
                  _buildContentCard(l10n),
                  const SizedBox(height: 10),
                  _buildScheduleCard(l10n),
                  const SizedBox(height: 10),
                  _buildTargetCard(l10n),
                ],
              ),
            ),
          ),
          _buildFooterBar(l10n, side: side, canSubmit: canSubmit),
        ],
      ),
    );
  }

  Widget _buildTopBar(
    AppLocalizations l10n, {
    required double side,
    required ScheduledTask? liveTask,
  }) {
    final leftInset = (side - 10).clamp(0.0, double.infinity);
    return SizedBox(
      height: 52,
      child: Padding(
        padding: EdgeInsets.fromLTRB(leftInset, 0, side, 0),
        child: Row(
          children: [
            IdeBackButton(label: l10n.sidebarSchedules, onTap: _handleBack),
            const SizedBox(width: 4),
            Text(
              '/',
              style: TextStyle(
                fontSize: 13,
                color: SettingsColors.textQuaternary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _isEditing
                    ? l10n.schedulesEditorEditTitle
                    : l10n.schedulesEditorCreateTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SettingsText.label.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (liveTask != null) ...[
              const SizedBox(width: 8),
              _buildTopBarActions(l10n, liveTask),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTopBarActions(AppLocalizations l10n, ScheduledTask task) {
    final canToggle =
        !widget.toggling &&
        widget.onToggleEnabled != null &&
        (task.enabled || canResumeSchedule(task, now: _now));
    final toggleControl = IdeSwitch(
      value: task.enabled,
      enabled: canToggle,
      height: 18,
      semanticLabel: l10n.schedulesToggleSemantic(task.name),
      onChanged: (enabled) => widget.onToggleEnabled?.call(enabled),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canToggle || widget.toggling || widget.onToggleEnabled == null)
          toggleControl
        else
          IdeHover(
            message: l10n.schedulesCannotResumeTooltip,
            child: toggleControl,
          ),
        if (widget.onRunNow != null) ...[
          const SizedBox(width: 8),
          IdeActionButton(
            icon: Codicons.play,
            tooltip: l10n.schedulesRunNow,
            size: 26,
            iconSize: 13.5,
            iconWidget: widget.running
                ? IdeSpinning(
                    Icon(Codicons.sync, size: 13.5, color: AppColors.accent),
                  )
                : null,
            onPressed: widget.running ? null : widget.onRunNow,
          ),
        ],
        if (widget.onDelete != null) ...[
          const SizedBox(width: 2),
          _DeletePageButton(
            tooltip: l10n.schedulesDelete,
            onPressed: _submitting ? null : widget.onDelete,
          ),
        ],
      ],
    );
  }

  Widget _buildOverviewStrip(AppLocalizations l10n, ScheduledTask task) {
    final now = _now;
    final boundThread = !task.newChat ? _sessionForId(task.sessionId) : null;
    final summaryLine = _buildOverviewScheduleLine(l10n, task, now);
    final metaItems = <Widget>[
      if (task.lastRunAt case final lastRun?)
        Text(
          l10n.schedulesLastRun(formatScheduleTime(lastRun, l10n, now: now)),
          style: _overviewMetaStyle,
        ),
      if (task.maxRuns case final cap?)
        Text(
          l10n.schedulesRunCountCapped(task.runCount, cap),
          style: _overviewMetaStyle,
        )
      else if (task.runCount > 0)
        Text(l10n.schedulesRunCount(task.runCount), style: _overviewMetaStyle),
      if (!task.newChat && task.sessionId != null)
        if (boundThread != null && widget.onOpenAgent != null)
          _OverviewSessionLink(
            label: boundThread.localizedTitle(l10n),
            tooltip: l10n.schedulesOpenSession,
            onTap: () => widget.onOpenAgent!(boundThread),
          )
        else
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Codicons.commentDiscussion,
                size: 11.5,
                color: SettingsColors.textQuaternary,
              ),
              const SizedBox(width: 4),
              Text(
                l10n.schedulesSessionMissing(_shortId(task.sessionId!)),
                style: _overviewMetaStyle.copyWith(
                  color: SettingsColors.textQuaternary,
                ),
              ),
            ],
          ),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${l10n.schedulesDetailId}: ', style: _overviewMetaStyle),
          SelectableText(
            task.id,
            style: _overviewMetaStyle.copyWith(
              fontFamily: AppFonts.mono,
              fontFamilyFallback: AppFonts.monoFallbacks,
              color: SettingsColors.textSecondary,
            ),
          ),
        ],
      ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Codicons.clock,
                size: 12.5,
                color: SettingsColors.textTertiary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  summaryLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description.copyWith(
                    color: SettingsColors.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: metaItems,
          ),
        ],
      ),
    );
  }

  TextStyle get _overviewMetaStyle => TextStyle(
    fontSize: 11.5,
    height: 1.4,
    color: SettingsColors.textTertiary,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  String _buildOverviewScheduleLine(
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
    return parts.join(' · ');
  }

  Widget _buildFooterBar(
    AppLocalizations l10n, {
    required double side,
    required bool canSubmit,
  }) => Container(
    padding: EdgeInsets.fromLTRB(side, 10, side, 12),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: SettingsColors.divider)),
    ),
    child: Row(
      children: [
        Expanded(
          child: _submitError == null
              ? const SizedBox.shrink()
              : Text(
                  _submitError!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsText.description.copyWith(
                    color: themeColors['errorForeground'],
                  ),
                ),
        ),
        const SizedBox(width: 12),
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: _submitting ? null : _handleBack,
        ),
        const SizedBox(width: 8),
        IdeButton(
          label: _isEditing
              ? l10n.schedulesEditorSave
              : l10n.schedulesEditorCreate,
          onPressed: canSubmit ? () => unawaited(_submit()) : null,
        ),
      ],
    ),
  );

  Widget _buildContentCard(AppLocalizations l10n) {
    final shortcuts = _submitShortcuts();
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.schedulesFieldPrompt, style: SettingsText.heading),
              const SizedBox(height: 5),
              IdeInputBox(
                controller: _prompt,
                autofocus: !_isEditing,
                placeholder: l10n.schedulesFieldPromptPlaceholder,
                semanticsLabel: l10n.schedulesFieldPrompt,
                minLines: 2,
                maxLines: 5,
                fontSize: 12.5,
                lineHeight: 18,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                radius: 6,
                shortcuts: shortcuts,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.schedulesFieldName, style: SettingsText.heading),
              const SizedBox(height: 5),
              IdeInputBox(
                controller: _name,
                placeholder: l10n.schedulesFieldNamePlaceholder,
                semanticsLabel: l10n.schedulesFieldName,
                fontSize: 12.5,
                lineHeight: 18,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                radius: 6,
                shortcuts: shortcuts,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildScheduleCard(AppLocalizations l10n) {
    return SettingsCard(
      children: [
        SettingsRow(
          label: l10n.schedulesFieldKind,
          trailing: SettingsSegmented<ScheduleKind>(
            value: _kind,
            options: [
              (value: ScheduleKind.cron, label: l10n.schedulesKindCron),
              (value: ScheduleKind.once, label: l10n.schedulesKindOnce),
            ],
            onChanged: (next) => setState(() => _kind = next),
          ),
        ),
        if (_kind == ScheduleKind.cron)
          _buildCronSection(l10n)
        else
          _buildOnceSection(l10n),
      ],
    );
  }

  Widget _buildCronSection(AppLocalizations l10n) {
    final eval = _evaluateCron(l10n);
    final maxRunsEval = _evaluateMaxRuns(l10n);
    final normalizedInput = eval.expr?.source ?? _cron.text.trim();
    final human = eval.expr != null
        ? describeCron(eval.expr!.source, l10n)
        : null;
    final showHuman = human != null && human != eval.expr?.source;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in scheduleCronPresets)
                _PresetChip(
                  label: preset.label(l10n),
                  selected: normalizedInput == preset.expression,
                  onTap: () {
                    _cron.text = preset.expression;
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(l10n.schedulesFieldCron, style: SettingsText.heading),
                    const SizedBox(height: 4),
                    IdeInputBox(
                      controller: _cron,
                      placeholder: l10n.schedulesFieldCronPlaceholder,
                      semanticsLabel: l10n.schedulesFieldCron,
                      fontSize: 12.5,
                      lineHeight: 18,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      radius: 6,
                      shortcuts: _submitShortcuts(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 106,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.schedulesFieldMaxRuns,
                      style: SettingsText.heading,
                    ),
                    const SizedBox(height: 4),
                    IdeInputBox(
                      controller: _maxRuns,
                      placeholder: l10n.schedulesFieldMaxRunsPlaceholder,
                      semanticsLabel: l10n.schedulesFieldMaxRuns,
                      fontSize: 12.5,
                      lineHeight: 18,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      radius: 6,
                      shortcuts: _submitShortcuts(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          if (eval.error case final error?)
            Text(
              error,
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
                fontSize: 11.5,
              ),
            )
          else if (maxRunsEval.error case final maxErr?)
            Text(
              maxErr,
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
                fontSize: 11.5,
              ),
            )
          else
            Text.rich(
              TextSpan(
                style: SettingsText.description.copyWith(
                  color: SettingsColors.textSecondary,
                  fontSize: 11.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                children: [
                  if (showHuman) ...[
                    TextSpan(
                      text: human,
                      style: TextStyle(
                        color: SettingsColors.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    TextSpan(
                      text: '  ·  ',
                      style: TextStyle(color: SettingsColors.textQuaternary),
                    ),
                  ],
                  TextSpan(
                    text: '${l10n.schedulesNextRunsLabel}: ',
                    style: TextStyle(color: SettingsColors.textTertiary),
                  ),
                  TextSpan(
                    text: eval.nextRuns
                        .map(
                          (dt) => formatScheduleTime(
                            dt,
                            l10n,
                            now: _now,
                            includeRelative: false,
                          ),
                        )
                        .join(' · '),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }

  Widget _buildOnceSection(AppLocalizations l10n) {
    final eval = _evaluateOnce(l10n);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (index, preset) in scheduleOncePresets.indexed)
                _PresetChip(
                  label: preset.label(l10n),
                  selected: _selectedOncePreset == index,
                  onTap: () {
                    final target = preset.resolve(_now);
                    setState(() => _selectedOncePreset = index);
                    _runAt.text = formatDateTimeInput(target);
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          IdeInputBox(
            controller: _runAt,
            placeholder: l10n.schedulesFieldRunAtPlaceholder,
            semanticsLabel: l10n.schedulesFieldRunAt,
            fontSize: 12.5,
            lineHeight: 18,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            radius: 6,
            onChanged: (_) {
              if (_selectedOncePreset != null) {
                setState(() => _selectedOncePreset = null);
              }
            },
            shortcuts: _submitShortcuts(),
          ),
          const SizedBox(height: 8),
          if (eval.error case final error?)
            Text(
              error,
              style: SettingsText.description.copyWith(
                color: themeColors['errorForeground'],
                fontSize: 11.5,
              ),
            )
          else if (eval.target case final target?)
            Text(
              l10n.schedulesNextRun(
                formatScheduleTime(target, l10n, now: _now),
              ),
              style: SettingsText.description.copyWith(
                color: SettingsColors.textSecondary,
                fontSize: 11.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTargetCard(AppLocalizations l10n) {
    final sessions = _localSessions;
    final projects = _localProjects;
    final cwdError = _evaluateCwdError(l10n);
    final canPickDir =
        widget.pickDirectory != null || WindowControls.canPickDirectory;

    return SettingsCard(
      children: [
        SettingsRow(
          label: l10n.schedulesFieldTarget,
          trailing: SettingsSegmented<bool>(
            value: _newChat,
            options: [
              (value: true, label: l10n.schedulesTargetNewChat),
              (value: false, label: l10n.schedulesTargetSession),
            ],
            onChanged: (next) {
              setState(() {
                _newChat = next;
                if (!next &&
                    (_selectedSessionId == null ||
                        _selectedSessionId!.isEmpty)) {
                  _selectedSessionId = sessions.firstOrNull?.id?.trim();
                }
              });
            },
          ),
        ),
        if (!_newChat)
          _buildSessionPickerRow(l10n, sessions)
        else ...[
          _buildModelPickerRow(l10n),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.schedulesFieldDirectory,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsText.heading,
                      ),
                    ),
                    if (projects.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      SettingsDropdown(
                        current: _selectedProjectLabel(l10n, projects),
                        semanticLabel: l10n.schedulesFieldDirectory,
                        entries: () => [
                          IdeMenuAction(
                            l10n.schedulesNoProjects,
                            checked: _cwd.text.trim().isEmpty,
                            onSelected: () => _cwd.text = '',
                          ),
                          const IdeMenuSeparator(),
                          for (final project in projects)
                            IdeMenuAction(
                              project.name,
                              checked: _cwd.text.trim() == project.path,
                              onSelected: () => _cwd.text = project.path,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: IdeInputBox(
                        controller: _cwd,
                        placeholder: l10n.schedulesFieldDirectoryPlaceholder,
                        semanticsLabel: l10n.schedulesFieldDirectory,
                        fontSize: 12,
                        lineHeight: 18,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        radius: 6,
                        shortcuts: _submitShortcuts(),
                      ),
                    ),
                    if (canPickDir) ...[
                      const SizedBox(width: 6),
                      IdeActionButton(
                        icon: Codicons.folderOpened,
                        tooltip: l10n.schedulesPickDirectory,
                        size: 28,
                        iconSize: 15,
                        onPressed: _pickFolder,
                      ),
                    ],
                  ],
                ),
                if (cwdError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    cwdError,
                    style: SettingsText.description.copyWith(
                      color: themeColors['errorForeground'],
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildModelPickerRow(AppLocalizations l10n) {
    final refSession = _referenceSession;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';

    Widget buildStaticFallback() {
      final fallbackLabel =
          formatScheduleModelLabel(
            _selectedModel,
            _selectedEffort,
            locale: locale,
          ) ??
          l10n.schedulesModelDefault;
      return Text(
        fallbackLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SettingsText.description.copyWith(
          color: SettingsColors.textSecondary,
        ),
      );
    }

    if (refSession == null || refSession.isDisposed) {
      return SettingsRow(
        label: l10n.schedulesFieldModel,
        trailing: buildStaticFallback(),
      );
    }

    return SettingsRow(
      label: l10n.schedulesFieldModel,
      trailing: ListenableBuilder(
        listenable: refSession,
        builder: (context, _) {
          if (refSession.isDisposed) return buildStaticFallback();
          return Focus(
            focusNode: _modelPickerFocus,
            onKeyEvent: (_, event) =>
                FloatingRegistry.handleKey(event) ?? KeyEventResult.ignored,
            child: SessionModelPicker(
              session: refSession,
              focusNode: _modelPickerFocus,
              draftModelId: _selectedModel,
              draftEffortId: _selectedEffort,
              onDraftSelected: (modelId, effortId) => setState(() {
                _selectedModel = modelId;
                _selectedEffort = effortId;
                _submitError = null;
              }),
              menuPlacement: const (
                side: FloatingSide.bottom,
                align: FloatingAlign.end,
              ),
              triggerBuilder: (context, label, iconBuilder, hovered, open) =>
                  _ModelPickerTrigger(
                    label: label,
                    semanticLabel: '${l10n.schedulesFieldModel}: $label',
                    iconBuilder: iconBuilder,
                    hovered: hovered,
                    open: open,
                  ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSessionPickerRow(
    AppLocalizations l10n,
    List<AgentThread> sessions,
  ) {
    final selectedId = _selectedSessionId?.trim();
    final matched = _sessionForId(selectedId);
    final hasPreservedMissing =
        selectedId != null && selectedId.isNotEmpty && matched == null;

    if (sessions.isEmpty && !hasPreservedMissing) {
      return SettingsRow(
        label: l10n.schedulesFieldSession,
        description: l10n.schedulesNoSessions,
      );
    }

    final missingLabel = hasPreservedMissing
        ? l10n.schedulesSessionMissing(_shortId(selectedId))
        : null;
    final currentLabel = matched != null
        ? _sessionLabel(matched, l10n)
        : missingLabel ?? l10n.schedulesNoSessions;

    final boundModelLabel =
        matched != null && matched.isOpen && !matched.session.isDisposed
        ? _boundSessionModelHint(matched.session)
        : null;

    return SettingsRow(
      label: l10n.schedulesFieldSession,
      description: boundModelLabel,
      trailing: ScheduleSessionPicker(
        workspace: widget.workspace,
        sessions: sessions,
        selectedSessionId: selectedId,
        currentLabel: currentLabel,
        semanticLabel: '${l10n.schedulesFieldSession}: $currentLabel',
        missingLabel: missingLabel,
        onSelected: (sessionId) => setState(() {
          _selectedSessionId = sessionId;
          _submitError = null;
        }),
      ),
    );
  }

  String? _boundSessionModelHint(ChatSession session) {
    final choice = session.models;
    if (choice == null) return null;
    final effortId = session
        .modelSettings(choice.selected.id)
        .where((s) => s.kind == KernelChoiceKind.effort)
        .firstOrNull
        ?.selected
        ?.id;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    return formatScheduleModelLabel(
      choice.selected.id,
      effortId,
      referenceSession: session,
      locale: locale,
    );
  }

  Widget _buildLastErrorCard(AppLocalizations l10n, String error) =>
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Codicons.warning,
                      size: 12.5,
                      color: themeColors['errorForeground'],
                    ),
                    const SizedBox(width: 5),
                    Text(
                      l10n.schedulesDetailLastError,
                      style: SettingsText.heading.copyWith(
                        color: themeColors['errorForeground'],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                SelectableText(
                  error,
                  style: SettingsText.description.copyWith(
                    color: themeColors['errorForeground'],
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      );

  String _sessionLabel(AgentThread thread, AppLocalizations l10n) {
    final title = thread.localizedTitle(l10n);
    final projectName = thread.project.name;
    return projectName.isEmpty ? title : '$title · $projectName';
  }

  String _selectedProjectLabel(AppLocalizations l10n, List<Project> projects) {
    final cwd = _cwd.text.trim();
    if (cwd.isEmpty) return l10n.schedulesNoProjects;
    for (final project in projects) {
      if (project.path == cwd) return project.name;
    }
    return compactDirectoryLabel(cwd);
  }

  static String _shortId(String id) =>
      id.length <= 12 ? id : '${id.substring(0, 12)}…';
}

class _OverviewSessionLink extends StatelessWidget {
  const _OverviewSessionLink({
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
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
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

class _DeletePageButton extends StatefulWidget {
  const _DeletePageButton({required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback? onPressed;

  @override
  State<_DeletePageButton> createState() => _DeletePageButtonState();
}

class _DeletePageButtonState extends State<_DeletePageButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: IdeActionButton(
      icon: Codicons.trash,
      tooltip: widget.tooltip,
      size: 26,
      iconSize: 13.5,
      color: _hovered && widget.onPressed != null ? AppColors.removed : null,
      onPressed: widget.onPressed,
    ),
  );
}

/// Anchored sidebar-style session picker for selecting a target conversation.
///
/// Renders a bounded-height popover grouped by project with live search and
/// keyboard navigation, matching the sidebar's visible session rules and
/// styling.
class ScheduleSessionPicker extends StatefulWidget {
  const ScheduleSessionPicker({
    super.key,
    required this.workspace,
    required this.sessions,
    required this.selectedSessionId,
    required this.currentLabel,
    required this.semanticLabel,
    required this.onSelected,
    this.missingLabel,
  });

  static const double preferredWidth = 416;
  static const double maxPopoverHeight = 420;

  final Workspace workspace;
  final List<AgentThread> sessions;
  final String? selectedSessionId;
  final String currentLabel;
  final String semanticLabel;
  final String? missingLabel;
  final ValueChanged<String> onSelected;

  @override
  State<ScheduleSessionPicker> createState() => _ScheduleSessionPickerState();
}

typedef _SessionProjectGroup = ({Project project, List<AgentThread> threads});

class _ScheduleSessionPickerState extends State<ScheduleSessionPicker> {
  final Object _tapRegion = Object();
  final TextEditingController _search = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(onKeyEvent: _onSearchKeyEvent);
  final SmoothScrollController _scroll = SmoothScrollController();
  final Set<String> _collapsedProjects = {};

  bool _open = false;
  bool _hovered = false;
  int _highlightedIndex = -1;

  @override
  void dispose() {
    FloatingRegistry.closePopover(this);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void deactivate() {
    _hovered = false;
    super.deactivate();
  }

  void _toggle() {
    if (_open) {
      _close();
    } else {
      _openPopover();
    }
  }

  void _openPopover() {
    if (_open) return;
    _search.clear();
    setState(() {
      _open = true;
      _highlightedIndex = -1;
    });
    FloatingRegistry.openPopover(this, () {
      if (mounted) _close();
    }, onKey: _handleKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _open) {
        _searchFocus.requestFocus();
      }
    });
  }

  void _close() {
    if (!_open) return;
    FloatingRegistry.closePopover(this);
    if (_searchFocus.hasFocus) _searchFocus.unfocus();
    _search.clear();
    setState(() {
      _open = false;
      _highlightedIndex = -1;
    });
  }

  KeyEventResult _onSearchKeyEvent(FocusNode node, KeyEvent event) =>
      _handleKey(event) ?? KeyEventResult.ignored;

  KeyEventResult? _handleKey(KeyEvent event) {
    if (!_open || event is! KeyDownEvent) return null;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    final l10n = context.l10n;
    final visible = _visibleThreads(_buildGroups(l10n));
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (visible.isNotEmpty) {
        setState(() {
          _highlightedIndex = (_highlightedIndex + 1) % visible.length;
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (visible.isNotEmpty) {
        setState(() {
          _highlightedIndex = _highlightedIndex <= 0
              ? visible.length - 1
              : _highlightedIndex - 1;
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (visible.isNotEmpty) {
        final pick =
            _highlightedIndex >= 0 && _highlightedIndex < visible.length
            ? visible[_highlightedIndex]
            : visible.first;
        _pickThread(pick);
      }
      return KeyEventResult.handled;
    }
    return null;
  }

  void _pickThread(AgentThread thread) {
    final id = thread.id?.trim();
    if (id == null || id.isEmpty) return;
    _close();
    widget.onSelected(id);
  }

  List<_SessionProjectGroup> _buildGroups(AppLocalizations l10n) {
    final byPath = <String, List<AgentThread>>{};
    final projectByPath = <String, Project>{};
    for (final thread in widget.sessions) {
      final path = thread.project.path;
      projectByPath.putIfAbsent(path, () => thread.project);
      byPath.putIfAbsent(path, () => []).add(thread);
    }

    final orderedPaths = <String>[];
    final seen = <String>{};
    for (final project in widget.workspace.sidebarProjectsOn(null)) {
      if (byPath.containsKey(project.path) && seen.add(project.path)) {
        orderedPaths.add(project.path);
      }
    }
    final remaining = byPath.keys.where((path) => !seen.contains(path)).toList()
      ..sort(
        (a, b) =>
            byPath[b]!.first.updatedAt.compareTo(byPath[a]!.first.updatedAt),
      );
    orderedPaths.addAll(remaining);

    final query = _search.text.trim().toLowerCase();
    final terms = query.isEmpty
        ? const <String>[]
        : query.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

    final groups = <_SessionProjectGroup>[];
    for (final path in orderedPaths) {
      final project = projectByPath[path]!;
      final threads = byPath[path]!;
      if (terms.isEmpty) {
        groups.add((project: project, threads: threads));
        continue;
      }
      final projectLower = project.name.toLowerCase();
      final projectMatchesAll = terms.every(projectLower.contains);
      if (projectMatchesAll) {
        groups.add((project: project, threads: threads));
        continue;
      }
      final matched = <AgentThread>[];
      for (final thread in threads) {
        final tagLabels = widget.workspace
            .tagsOf(thread)
            .map((tag) => tag.label.toLowerCase())
            .where((label) => label.isNotEmpty)
            .join(' ');
        final combined =
            '${thread.localizedTitle(l10n).toLowerCase()} $projectLower $tagLabels';
        if (terms.every(combined.contains)) {
          matched.add(thread);
        }
      }
      if (matched.isNotEmpty) {
        groups.add((project: project, threads: matched));
      }
    }
    return groups;
  }

  List<AgentThread> _visibleThreads(List<_SessionProjectGroup> groups) {
    final searching = _search.text.trim().isNotEmpty;
    return [
      for (final group in groups)
        if (searching || !_collapsedProjects.contains(group.project.path))
          ...group.threads,
    ];
  }

  @override
  Widget build(BuildContext context) => FloatingLayer(
    visible: _open,
    placement: const (side: FloatingSide.bottom, align: FloatingAlign.end),
    gap: 6,
    tapRegionGroupId: _tapRegion,
    onTapOutside: _close,
    builder: _buildPopover,
    child: TapRegion(groupId: _tapRegion, child: _buildTrigger(context)),
  );

  Widget _buildTrigger(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final lit = _hovered || _open;
    final fg = style != null && lit
        ? AppColors.textPrimary
        : colors['dropdown.foreground'];
    final chevronColor = style != null
        ? _open
              ? AppColors.accent
              : _hovered
              ? AppColors.textPrimary
              : AppColors.textMuted
        : fg;
    final radius = BorderRadius.circular(6);

    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: _toggle,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            borderRadius: radius,
            hovered: _hovered,
            selected: _open,
            height: 26,
            constraints: const BoxConstraints(maxWidth: 280),
            padding: const EdgeInsets.only(left: 9, right: 6),
            fallbackDecoration: BoxDecoration(
              color: lit ? AppColors.hover : Colors.transparent,
              borderRadius: radius,
              border: Border.all(color: AppColors.borderStrong),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Codicons.commentDiscussion,
                  size: 13,
                  color: style != null && lit
                      ? AppColors.textPrimary
                      : SettingsColors.textTertiary,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    widget.currentLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: fg, height: 1.25),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(Codicons.chevronDown, size: 12, color: chevronColor),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPopover(BuildContext context) {
    final l10n = context.l10n;
    final style = ThemeSurfaceStyle.current;
    final fallbackDecoration = BoxDecoration(
      color: IdeMenuColors.background,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: IdeMenuColors.border),
      boxShadow: themeColors.highContrast ? null : IdeHoverColors.shadow,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxAvailW = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : ScheduleSessionPicker.preferredWidth;
        final maxAvailH = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : ScheduleSessionPicker.maxPopoverHeight;
        final panelWidth = math.min(
          ScheduleSessionPicker.preferredWidth,
          maxAvailW,
        );
        final panelMaxHeight = math.min(
          ScheduleSessionPicker.maxPopoverHeight,
          maxAvailH,
        );

        return OpticalDialogSurface.wrap(
          width: panelWidth,
          borderRadius: const BorderRadius.all(Radius.circular(8)),
          showTopHighlight: false,
          showTopAura: false,
          shadows: style?.menuShadows,
          fallbackDecoration: fallbackDecoration,
          child: KeyedSubtree(
            key: const ValueKey('schedule-session-picker-panel'),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: panelMaxHeight),
              child: ListenableBuilder(
                listenable: Listenable.merge([_search, widget.workspace]),
                builder: (context, _) {
                  final groups = _buildGroups(l10n);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSearchLine(l10n),
                      Container(height: 1, color: IdeMenuColors.separator),
                      Flexible(child: _buildListBody(l10n, groups)),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchLine(AppLocalizations l10n) {
    const inputStyle = TextStyle(fontSize: 12.5, height: 1.25);
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _searchFocus.requestFocus,
        child: ListenableBuilder(
          listenable: _searchFocus,
          builder: (context, child) => Container(
            height: 30,
            margin: const EdgeInsets.all(5),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: themeColors['input.background'],
              border: Border.all(
                color: _searchFocus.hasFocus
                    ? themeColors['focusBorder']
                    : SettingsColors.stroke,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: child,
          ),
          child: Row(
            children: [
              Icon(Codicons.search, size: 13.5, color: AppColors.textFaint),
              const SizedBox(width: 6),
              Expanded(
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    if (_search.text.isEmpty)
                      ExcludeSemantics(
                        child: Text(
                          l10n.sidebarSearchAgents,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: inputStyle.copyWith(
                            color: AppColors.textFaint,
                          ),
                        ),
                      ),
                    Semantics(
                      container: true,
                      label: l10n.sidebarSearchAgents,
                      textField: true,
                      child: EditableText(
                        key: const ValueKey('schedule-session-picker-search'),
                        controller: _search,
                        focusNode: _searchFocus,
                        style: DefaultTextStyle.of(context).style
                            .merge(inputStyle.copyWith(color: AppColors.text)),
                        cursorColor: AppColors.text,
                        cursorWidth: 1,
                        backgroundCursorColor: AppColors.textFaint,
                        onChanged: (_) => setState(() => _highlightedIndex = 0),
                      ),
                    ),
                  ],
                ),
              ),
              if (_search.text.isNotEmpty) ...[
                const SizedBox(width: 4),
                HoverBuilder(
                  cursor: SystemMouseCursors.click,
                  builder: (context, hovered) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _search.clear();
                      setState(() => _highlightedIndex = -1);
                      _searchFocus.requestFocus();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Codicons.close,
                        size: 12,
                        color: hovered
                            ? AppColors.textPrimary
                            : AppColors.textFaint,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListBody(
    AppLocalizations l10n,
    List<_SessionProjectGroup> groups,
  ) {
    final searching = _search.text.trim().isNotEmpty;
    final showMissing = !searching && widget.missingLabel != null;

    if (groups.isEmpty && !showMissing) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
        child: Text(
          l10n.sidebarNoMatchingAgents,
          style: TextStyle(color: AppColors.textFaint, fontSize: 12),
        ),
      );
    }

    final rows = <Widget>[];
    if (showMissing) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
          child: _SessionOptionRow(
            label: widget.missingLabel!,
            selected: true,
            highlighted: false,
            muted: true,
            indent: 8,
            leading: Icon(
              Codicons.commentDiscussion,
              size: 12.5,
              color: SettingsColors.textQuaternary,
            ),
            onHover: () {},
            onTap: _close,
          ),
        ),
      );
      if (groups.isNotEmpty) {
        rows.add(
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: IdeMenuColors.separator,
          ),
        );
      }
    }

    var flatIndex = 0;
    for (final (groupIndex, group) in groups.indexed) {
      final collapsed =
          !searching && _collapsedProjects.contains(group.project.path);
      rows.add(
        _SessionProjectHeader(
          project: group.project,
          workspace: widget.workspace,
          count: group.threads.length,
          collapsed: collapsed,
          first: groupIndex == 0 && !showMissing,
          onTap: searching
              ? null
              : () => setState(() {
                  if (collapsed) {
                    _collapsedProjects.remove(group.project.path);
                  } else {
                    _collapsedProjects.add(group.project.path);
                  }
                }),
        ),
      );
      if (!collapsed) {
        for (final thread in group.threads) {
          final currentFlat = flatIndex++;
          final threadId = thread.id?.trim();
          final selected =
              threadId != null && threadId == widget.selectedSessionId;
          rows.add(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: _SessionOptionRow(
                label: thread.localizedTitle(l10n),
                tags: widget.workspace.tagsOf(thread),
                selected: selected,
                highlighted: _highlightedIndex == currentFlat,
                onHover: () {
                  if (_highlightedIndex != currentFlat) {
                    setState(() => _highlightedIndex = currentFlat);
                  }
                },
                onTap: () => _pickThread(thread),
              ),
            ),
          );
        }
      }
    }

    return ScrollEdgeFade(
      fadeLength: 16,
      repaint: _scroll,
      child: ListView(
        controller: _scroll,
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        children: rows,
      ),
    );
  }
}

class _SessionProjectHeader extends StatelessWidget {
  const _SessionProjectHeader({
    required this.project,
    required this.workspace,
    required this.count,
    required this.collapsed,
    required this.first,
    this.onTap,
  });

  final Project project;
  final Workspace workspace;
  final int count;
  final bool collapsed;
  final bool first;
  final VoidCallback? onTap;

  Widget _buildIcon() {
    final custom = workspace.iconOf(project);
    if (custom != null) {
      return ProjectIconView(
        icon: custom,
        library: workspace.icons,
        size: 13.5,
        color: AppColors.textFaint,
      );
    }
    if (workspace.workspaceOf(project) != null) {
      return Icon(
        Codicons.folderLibrary,
        size: 12.5,
        color: AppColors.textFaint,
      );
    }
    return Icon(Codicons.folder, size: 12.5, color: AppColors.textFaint);
  }

  @override
  Widget build(BuildContext context) {
    final content = HoverBuilder(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered && onTap != null,
          enabled: onTap != null,
          height: 24,
          margin: EdgeInsets.fromLTRB(4, first ? 2 : 6, 4, 1),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          borderRadius: BorderRadius.circular(5),
          fallbackDecoration: BoxDecoration(
            color: hovered && onTap != null
                ? SettingsColors.hover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            children: [
              Icon(
                collapsed ? Codicons.chevronRight : Codicons.chevronDown,
                size: 12,
                color: AppColors.textFaint,
              ),
              const SizedBox(width: 4),
              _buildIcon(),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: SettingsColors.textSecondary,
                    height: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 11,
                  color: SettingsColors.textQuaternary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return content;
  }
}

class _SessionOptionRow extends StatelessWidget {
  const _SessionOptionRow({
    required this.label,
    required this.selected,
    required this.highlighted,
    required this.onHover,
    required this.onTap,
    this.tags = const [],
    this.muted = false,
    this.indent = 22,
    this.leading,
  });

  final String label;
  final List<ThreadTag> tags;
  final bool selected;
  final bool highlighted;
  final bool muted;
  final double indent;
  final Widget? leading;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) {
        final active = hovered || highlighted;
        final fg = muted
            ? SettingsColors.textQuaternary
            : active
            ? IdeMenuColors.selectionForeground
            : selected
            ? AppColors.textPrimary
            : IdeMenuColors.foreground;
        final onSolidSelection =
            active && !themeColors.dark && fg.computeLuminance() > 0.5;
        return MouseRegion(
          onEnter: (_) => onHover(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: OpticalControlSurface(
              tier: OpticalControlTier.row,
              hovered: active,
              selected: selected,
              height: 28,
              padding: EdgeInsets.only(left: indent, right: 8),
              borderRadius: BorderRadius.circular(6),
              fallbackDecoration: BoxDecoration(
                color: active
                    ? IdeMenuColors.selectionBackground
                    : selected
                    ? SettingsColors.hover
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: GiveWayRow(
                children: [
                  if (leading case final icon?)
                    GiveWay(
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: icon,
                      ),
                    ),
                  if (tags.isNotEmpty)
                    GiveWay(
                      priority: 5,
                      compact: ThreadTagStrip(
                        tags: tags,
                        compact: true,
                        onSolidSelection: onSolidSelection,
                      ),
                      ThreadTagStrip(
                        tags: tags,
                        onSolidSelection: onSolidSelection,
                      ),
                    ),
                  GiveWay.fill(
                    minWidth: 72,
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.25,
                          fontWeight: selected
                              ? FontWeight.w500
                              : FontWeight.normal,
                          color: fg,
                        ),
                      ),
                    ),
                  ),
                  if (selected)
                    GiveWay(
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: active
                              ? IdeMenuColors.selectionForeground
                              : AppColors.accent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Settings-row trigger button matching [SettingsDropdown]'s visual language
/// while opening the full conversation [SessionModelPicker] popover.
class _ModelPickerTrigger extends StatelessWidget {
  const _ModelPickerTrigger({
    required this.label,
    required this.semanticLabel,
    required this.iconBuilder,
    required this.hovered,
    required this.open,
  });

  final String label;
  final String semanticLabel;
  final Widget Function(double size, Color color)? iconBuilder;
  final bool hovered;
  final bool open;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final lit = hovered || open;
    final fg = style != null && lit
        ? AppColors.textPrimary
        : colors['dropdown.foreground'];
    final chevronColor = style != null
        ? open
              ? AppColors.accent
              : hovered
              ? AppColors.textPrimary
              : AppColors.textMuted
        : fg;
    final radius = BorderRadius.circular(6);

    return Semantics(
      button: true,
      label: semanticLabel,
      child: OpticalControlSurface(
        tier: OpticalControlTier.row,
        borderRadius: radius,
        hovered: hovered,
        selected: open,
        height: 26,
        constraints: const BoxConstraints(maxWidth: 260),
        padding: const EdgeInsets.only(left: 9, right: 6),
        fallbackDecoration: BoxDecoration(
          color: hovered || open ? AppColors.hover : Colors.transparent,
          borderRadius: radius,
          border: Border.all(color: AppColors.borderStrong),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (iconBuilder case final buildIcon?) ...[
              SizedBox.square(
                dimension: 14,
                child: Center(child: buildIcon(13, fg)),
              ),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: fg, height: 1.25),
              ),
            ),
            const SizedBox(width: 6),
            Icon(Codicons.chevronDown, size: 12, color: chevronColor),
          ],
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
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
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          borderRadius: BorderRadius.circular(12),
          fallbackDecoration: BoxDecoration(
            color: selected
                ? Color.alphaBlend(
                    AppColors.accent.withValues(alpha: 0.14),
                    SettingsColors.card,
                  )
                : hovered
                ? SettingsColors.hover
                : AppColors.code,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? AppColors.accent.withValues(alpha: 0.45)
                  : SettingsColors.stroke,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.2,
              fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
              color: selected
                  ? AppColors.textPrimary
                  : ThemeSurfaceStyle.current != null && hovered
                  ? AppColors.textPrimary
                  : SettingsColors.textSecondary,
            ),
          ),
        ),
      ),
    ),
  );
}
