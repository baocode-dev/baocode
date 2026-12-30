import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' show Colors, SelectableText;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../chat/chat_session.dart';
import '../chat/composer/session_model_picker.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_input.dart';
import '../ide/ide_menu.dart';
import '../ide/ide_modal.dart';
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
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart'
    show SpecularScale, ThemeSurfaceStyle;
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/window_controls.dart';
import '../workspace/workspace.dart';
import 'cron_expression.dart';
import 'schedule_formatter.dart';
import 'scheduled_task.dart';
import 'task_scheduler_service.dart';

/// Opens the create / edit scheduled task modal bound directly to [scheduler].
///
/// Returns the created or updated [ScheduledTask], or `null` if cancelled.
Future<ScheduledTask?> showScheduleEditorModal(
  BuildContext context, {
  required TaskSchedulerService scheduler,
  required Workspace workspace,
  ScheduledTask? initial,
  DateTime Function()? clock,
  Future<String?> Function()? pickDirectory,
}) => showIdeModal<ScheduledTask>(
  context,
  builder: (context) => ScheduleEditorModal(
    scheduler: scheduler,
    workspace: workspace,
    initial: initial,
    clock: clock,
    pickDirectory: pickDirectory,
  ),
);

/// Modal dialog for creating a new [ScheduledTask] or editing an existing one.
class ScheduleEditorModal extends StatefulWidget {
  const ScheduleEditorModal({
    super.key,
    required this.scheduler,
    required this.workspace,
    this.initial,
    this.clock,
    this.pickDirectory,
  });

  final TaskSchedulerService scheduler;
  final Workspace workspace;
  final ScheduledTask? initial;
  final DateTime Function()? clock;
  final Future<String?> Function()? pickDirectory;

  @override
  State<ScheduleEditorModal> createState() => _ScheduleEditorModalState();
}

class _ScheduleEditorModalState extends State<ScheduleEditorModal> {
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

  bool get _isRunAtUnchanged =>
      widget.initial != null &&
      widget.initial!.kind == ScheduleKind.once &&
      widget.initial!.runAt != null &&
      _initialRunAtText != null &&
      _runAt.text.trim() == _initialRunAtText;

  List<AgentThread> get _localSessions {
    final items = <AgentThread>[
      for (final thread in widget.workspace.threads)
        if (!thread.archived &&
            !RemoteLocation.isRemote(thread.project.path) &&
            thread.id != null &&
            thread.id!.trim().isNotEmpty)
          thread,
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
        currentThread != null &&
            !currentThread.archived &&
            !RemoteLocation.isRemote(currentThread.project.path) &&
            currentThread.id != null &&
            currentThread.id!.trim().isNotEmpty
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

    widget.workspace.addListener(_onWorkspaceChanged);
    for (final ctrl in [_name, _prompt, _cron, _maxRuns, _runAt, _cwd]) {
      ctrl.addListener(_onFieldChanged);
    }
  }

  @override
  void didUpdateWidget(covariant ScheduleEditorModal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.workspace, widget.workspace)) {
      oldWidget.workspace.removeListener(_onWorkspaceChanged);
      widget.workspace.addListener(_onWorkspaceChanged);
    }
  }

  @override
  void dispose() {
    widget.workspace.removeListener(_onWorkspaceChanged);
    _modelPickerFocus.dispose();
    for (final ctrl in [_name, _prompt, _cron, _maxRuns, _runAt, _cwd]) {
      ctrl
        ..removeListener(_onFieldChanged)
        ..dispose();
    }
    super.dispose();
  }

  void _onWorkspaceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onFieldChanged() {
    if (!mounted) return;
    setState(() => _submitError = null);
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
      _submitting = true;
      _submitError = null;
    });

    try {
      final prompt = _prompt.text.trim();
      final name = _name.text.trim().isEmpty ? null : _name.text.trim();
      final cwd = _newChat
          ? _cwd.text.trim()
          : (_sessionForId(_selectedSessionId)?.project.path ??
                widget.initial?.cwd ??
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
      if (widget.initial case final existing?) {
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
      Navigator.of(context).pop(saved);
    } on ScheduleException catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _submitError = error.message;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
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

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final canSubmit = _canSubmit(l10n);
    final lastError = widget.initial?.lastError;

    return IdeModal(
      title: _isEditing
          ? l10n.schedulesEditorEditTitle
          : l10n.schedulesEditorCreateTitle,
      width: 540,
      maxHeight: 720,
      closeEnabled: !_submitting,
      handleEscape: !_submitting,
      footerLeading: _submitError == null
          ? null
          : Expanded(
              child: Text(
                _submitError!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SettingsText.description.copyWith(
                  color: themeColors['errorForeground'],
                ),
              ),
            ),
      actions: [
        IdeButton(
          label: l10n.commonCancel,
          secondary: true,
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
        ),
        IdeButton(
          label: _isEditing
              ? l10n.schedulesEditorSave
              : l10n.schedulesEditorCreate,
          onPressed: canSubmit ? () => unawaited(_submit()) : null,
        ),
      ],
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildContentCard(l10n),
            const SizedBox(height: 10),
            _buildScheduleCard(l10n),
            const SizedBox(height: 10),
            _buildTargetCard(l10n),
            if (lastError != null) ...[
              const SizedBox(height: 10),
              _buildLastErrorCard(l10n, lastError),
            ],
          ],
        ),
      ),
    );
  }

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
                maxLines: 4,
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
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                if (showHuman) ...[
                  Text(
                    human,
                    style: SettingsText.description.copyWith(
                      color: SettingsColors.textPrimary,
                      fontWeight: FontWeight.w500,
                      fontSize: 11.5,
                    ),
                  ),
                  Text(
                    '  ·  ',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: SettingsColors.textQuaternary,
                    ),
                  ),
                ],
                Text(
                  '${l10n.schedulesNextRunsLabel}: ',
                  style: SettingsText.description.copyWith(
                    color: SettingsColors.textTertiary,
                    fontSize: 11.5,
                  ),
                ),
                Expanded(
                  child: Text(
                    eval.nextRuns
                        .map(
                          (dt) => formatScheduleTime(
                            dt,
                            l10n,
                            now: _now,
                            includeRelative: false,
                          ),
                        )
                        .join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SettingsText.description.copyWith(
                      color: SettingsColors.textSecondary,
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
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
                        style: SettingsText.heading,
                      ),
                    ),
                    if (projects.isNotEmpty)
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

    final currentLabel = matched != null
        ? _sessionLabel(matched, l10n)
        : hasPreservedMissing
        ? l10n.schedulesSessionMissing(_shortId(selectedId))
        : l10n.schedulesNoSessions;

    final boundModelLabel =
        matched != null && matched.isOpen && !matched.session.isDisposed
        ? _boundSessionModelHint(matched.session)
        : null;

    return SettingsRow(
      label: l10n.schedulesFieldSession,
      description: boundModelLabel,
      trailing: SettingsDropdown(
        current: currentLabel,
        semanticLabel: l10n.schedulesFieldSession,
        entries: () => [
          if (hasPreservedMissing) ...[
            IdeMenuAction(
              l10n.schedulesSessionMissing(_shortId(selectedId)),
              checked: true,
              onSelected: () => setState(() => _selectedSessionId = selectedId),
            ),
            if (sessions.isNotEmpty) const IdeMenuSeparator(),
          ],
          for (final thread in sessions)
            IdeMenuAction(
              _sessionLabel(thread, l10n),
              checked: thread.id?.trim() == selectedId,
              onSelected: () =>
                  setState(() => _selectedSessionId = thread.id?.trim()),
            ),
        ],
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
