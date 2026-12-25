import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../chat/chat_session.dart';
import '../../chat/panels/interaction_panel.dart' show PanelButton;
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/plan_start.dart' show PlanStartScope;
import '../../ide/ide_switch.dart';
import '../../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../../kernel/kernel_types.dart' show KernelOption;
import '../../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import '../scheduler_file.dart';
import 'orchestrator_canvas.dart';

/// Inline interactive `.scheduler` canvas card rendered directly inside the
/// conversation stream (mirroring [PlanCard] + [PlanStartBar] restraint).
///
/// Reuses [OrchestratorInfiniteCanvas] inside a bounded [canvasHeight] with
/// `paintLocalBackdrop: false` and `showTopRightButtons: false`, reloads from
/// disk via [SchedulerFile.tryReadScheduler] on every [writes] increment or
/// external file-watcher update, writes node edits back atomically via
/// [OrchestratorRuntime.updateFrameFromCanvas] while `drafting`, and locks
/// editing cleanly once `running` or `completed`.
class SchedulerCanvasCard extends StatefulWidget {
  const SchedulerCanvasCard({
    super.key,
    required this.path,
    this.writes = 0,
    this.fallbackText,
    this.round = 1,
    this.session,
    this.runtime,
    this.schedulerFile,
    this.canvasHeight = defaultCanvasHeight,
  });

  static const double defaultCanvasHeight = 340.0;

  final String path;
  final int writes;
  final String? fallbackText;
  final int round;

  /// Optional explicit session (falls back to [PlanStartScope.maybeOf]).
  final ChatSession? session;

  /// Optional explicit runtime (falls back to [session.orchestratorOrNull]).
  final OrchestratorRuntime? runtime;

  /// Optional [SchedulerFile] override for tests (defaults to
  /// `runtime?.schedulerFile ?? SchedulerFile.instance`).
  final SchedulerFile? schedulerFile;

  /// Bounded height for the embedded [OrchestratorInfiniteCanvas].
  final double canvasHeight;

  /// Plain-text representation for copy / minimap / fallback codecs.
  static String plainText(
    String path, {
    String? text,
    int round = 1,
  }) {
    final fallbackName = path.split(RegExp(r'[/\\]')).last;
    if (text != null && text.trim().isNotEmpty) {
      try {
        final frame = SchedulerFrame.parse(text);
        final roles = frame.roles
            .map(
              (r) =>
                  '${r.name} (${r.agentLabel}${r.model.isEmpty ? '' : ' / ${r.model}'})',
            )
            .join(' · ');
        final title = round > 1 ? '${frame.title} (第 $round 轮)' : frame.title;
        return roles.isEmpty ? title : '$title\n$roles';
      } on FormatException {
        // Fall through to filename.
      }
    }
    return round > 1 ? '$fallbackName (第 $round 轮)' : fallbackName;
  }

  @override
  State<SchedulerCanvasCard> createState() => _SchedulerCanvasCardState();
}

class _SchedulerCanvasCardState extends State<SchedulerCanvasCard> {
  SchedulerFrame? _frame;
  SchedulerFrame? _lastSeenRuntimeFrame;
  String? _error;
  bool _loadedOnce = false;
  VoidCallback? _cancelWatch;
  OrchestratorRuntime? _fallbackRuntime;

  ChatSession? get _session => widget.session ?? PlanStartScope.maybeOf(context);

  OrchestratorRuntime? get _boundRuntime =>
      widget.runtime ?? _session?.orchestratorOrNull;

  SchedulerFile get _schedulerFile =>
      widget.schedulerFile ??
      _boundRuntime?.schedulerFile ??
      SchedulerFile.instance;

  OrchestratorRuntime get _canvasRuntime =>
      _boundRuntime ??
      (_fallbackRuntime ??= OrchestratorRuntime(schedulerFile: _schedulerFile));

  static bool _pathsEqual(String a, String b) =>
      p.normalize(a.trim()) == p.normalize(b.trim());

  bool _matchesRuntime(OrchestratorRuntime? runtime) {
    if (runtime == null) return false;
    final currentPath = runtime.schedulerPath;
    if (currentPath == null || currentPath.isEmpty) return true;
    return _pathsEqual(currentPath, widget.path);
  }

  @override
  void initState() {
    super.initState();
    _parseFallbackText(widget.fallbackText);
  }

  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _attachWatcher();
      unawaited(_reloadFromDisk(syncRuntimeIfAllowed: false));
    }
  }

  @override
  void didUpdateWidget(covariant SchedulerCanvasCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pathChanged = oldWidget.path != widget.path;
    final writesChanged = oldWidget.writes != widget.writes;
    final textChanged = oldWidget.fallbackText != widget.fallbackText;
    if (pathChanged) {
      _detachWatcher();
      _frame = null;
      _error = null;
      _loadedOnce = false;
      _parseFallbackText(widget.fallbackText);
      _attachWatcher();
      unawaited(_reloadFromDisk(syncRuntimeIfAllowed: true));
    } else if (writesChanged || textChanged) {
      if (textChanged && _frame == null) {
        _parseFallbackText(widget.fallbackText);
      }
      unawaited(_reloadFromDisk(syncRuntimeIfAllowed: writesChanged));
    }
  }

  @override
  void dispose() {
    _detachWatcher();
    _fallbackRuntime?.dispose();
    super.dispose();
  }

  void _parseFallbackText(String? raw) {
    if (raw == null || raw.trim().isEmpty) return;
    try {
      _frame = SchedulerFrame.parse(raw);
      _error = null;
    } on FormatException catch (err) {
      _error = err.message;
    }
  }

  void _attachWatcher() {
    _detachWatcher();
    if (widget.path.trim().isEmpty) return;
    _cancelWatch = _schedulerFile.watchScheduler(widget.path, () {
      if (mounted) {
        unawaited(_reloadFromDisk(syncRuntimeIfAllowed: true));
      }
    });
  }

  void _detachWatcher() {
    _cancelWatch?.call();
    _cancelWatch = null;
  }

  Future<void> _reloadFromDisk({required bool syncRuntimeIfAllowed}) async {
    if (widget.path.trim().isEmpty) return;
    final res = await _schedulerFile.tryReadScheduler(widget.path);
    if (!mounted) return;
    setState(() {
      _loadedOnce = true;
      if (res.frame != null) {
        _frame = res.frame;
        _error = null;
      } else if (res.error != null) {
        _error = res.error;
      } else if (_frame == null) {
        _parseFallbackText(widget.fallbackText);
      }
    });

    final runtime = _boundRuntime;
    if (runtime != null && res.frame != null && _matchesRuntime(runtime)) {
      // Never downgrade an already-running or completed cold-restored run back
      // to drafting on initial mount; only sync runtime during idle/drafting
      // or when an explicit live write revision bumped.
      final phase = runtime.phase;
      final canSyncPhase =
          phase == OrchestratorPhase.idle ||
          phase == OrchestratorPhase.drafting ||
          (syncRuntimeIfAllowed && phase != OrchestratorPhase.running);
      if (canSyncPhase && runtime.frame != res.frame) {
        unawaited(runtime.onSchedulerFileUpdated(widget.path));
      }
    }
  }

  void _handleModeEdited(OrchestratorMode updatedMode) {
    final base = _frame ?? _boundRuntime?.frame;
    final nextFrame = SchedulerFrame.fromOrchestratorMode(
      updatedMode,
    ).copyWith(version: base?.version ?? 1);
    setState(() {
      _frame = nextFrame;
      _error = null;
    });
    final runtime = _boundRuntime;
    if (runtime != null && _matchesRuntime(runtime)) {
      unawaited(runtime.updateFrameFromCanvas(nextFrame));
    } else {
      unawaited(_schedulerFile.writeScheduler(widget.path, nextFrame));
    }
  }

  void _addRole(SchedulerFrame current) {
    final agents = _canvasRuntime.availableAgents.isNotEmpty
        ? _canvasRuntime.availableAgents
        : NoopOrchestratorHostDelegate.defaultAgents();
    final agent = agents.first;
    final model = agent.models.firstOrNull?.id ?? '';
    final taken = {for (final r in current.roles) r.id};
    final name = '角色 ${current.roles.length + 1}';
    final id = generateOrchestratorRoleId(
      name,
      fallbackIndex: current.roles.length,
      taken: taken,
    );
    final newRole = OrchestratorRole(
      id: id,
      stage: OrchestratorRoleStage.build,
      name: name,
      duty: '',
      agentId: agent.id,
      agentLabel: agent.label,
      model: model,
      countPolicy: OrchestratorCountPolicy.fixedOne,
    );
    final nextFrame = current.copyWith(roles: [...current.roles, newRole]);
    setState(() {
      _frame = nextFrame;
      _error = null;
    });
    final runtime = _boundRuntime;
    if (runtime != null && _matchesRuntime(runtime)) {
      unawaited(
        runtime.updateFrameFromCanvas(
          nextFrame,
          diffSummary: '新增角色「$name」(${agent.id}/${model.isEmpty ? 'default' : model})',
        ),
      );
    } else {
      unawaited(_schedulerFile.writeScheduler(widget.path, nextFrame));
    }
  }

  ({
    String? agentId,
    Widget Function(double size, Color color)? iconBuilder,
    String? modelId,
    String? modelLabel,
    String? effort,
    List<OrchestratorModelOption> modelOptions,
    List<String> effortOptions,
  })
  _coordinatorMeta(ChatSession? session) {
    if (session == null) {
      return (
        agentId: null,
        iconBuilder: null,
        modelId: null,
        modelLabel: null,
        effort: null,
        modelOptions: const [],
        effortOptions: const [],
      );
    }
    final selectedModel = session.models?.selected;
    final pluginModelRef = parsePluginModelRef(selectedModel?.id);
    final coordinatorAgentId = pluginModelRef?.pluginId ?? session.kernel.id;
    final coordinatorIconBuilder = pluginModelRef != null
        ? selectedModel?.group?.iconBuilder
        : null;
    final coordinatorModelOptions = [
      for (final opt in session.models?.options ?? const <KernelOption>[])
        if (opt.id.isNotEmpty)
          OrchestratorModelOption(
            id: opt.id,
            label: opt.label.isEmpty ? opt.id : opt.label,
            description: opt.description,
            groupId: opt.group?.id ?? '',
            groupLabel: opt.group?.label ?? '',
            efforts: [
              for (final s in session.modelSettings(opt.id))
                if (s.kind == KernelChoiceKind.effort)
                  for (final e in s.options)
                    if (e.id.isNotEmpty) e.id,
            ],
          ),
    ];
    final coordinatorEffortOptions = [
      if (selectedModel != null)
        for (final s in session.modelSettings(selectedModel.id))
          if (s.kind == KernelChoiceKind.effort)
            for (final e in s.options)
              if (e.id.isNotEmpty) e.id,
    ];
    return (
      agentId: coordinatorAgentId,
      iconBuilder: coordinatorIconBuilder,
      modelId: selectedModel?.id,
      modelLabel: selectedModel?.label,
      effort: session.selected(KernelChoiceKind.effort),
      modelOptions: coordinatorModelOptions,
      effortOptions: coordinatorEffortOptions,
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final runtime = _boundRuntime;
    final listenable = Listenable.merge([
      ?session,
      if (runtime != null && !identical(runtime, session?.orchestratorOrNull))
        runtime,
    ]);
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) => _buildCard(context, session, runtime),
    );
  }

  Widget _buildCard(
    BuildContext context,
    ChatSession? session,
    OrchestratorRuntime? runtime,
  ) {
    final matchesRuntime = _matchesRuntime(runtime);
    final phase = matchesRuntime ? runtime!.phase : OrchestratorPhase.completed;
    final runtimeFrame = matchesRuntime ? runtime!.frame : null;
    if (runtimeFrame != null && runtimeFrame != _lastSeenRuntimeFrame) {
      _lastSeenRuntimeFrame = runtimeFrame;
      _frame = runtimeFrame;
      _error = null;
    }
    final frame = _frame ?? runtimeFrame;
    final isLocked =
        !matchesRuntime ||
        phase == OrchestratorPhase.running ||
        phase == OrchestratorPhase.completed;
    final isEditable = !isLocked && frame != null;
    final autoConfirm = matchesRuntime && (runtime?.autoConfirm ?? false);
    final isStreaming = session?.isStreaming ?? false;
    final canConfirm = isEditable && !isStreaming;

    final statusLabel = switch (phase) {
      OrchestratorPhase.running when matchesRuntime => '执行中',
      OrchestratorPhase.completed => '已完成',
      _ when isLocked => '已锁定',
      _ => null,
    };

    final coord = _coordinatorMeta(session);
    final title = frame?.title ?? widget.path.split(RegExp(r'[/\\]')).last;

    return SizedBox(
      width: double.infinity,
      child: OpticalHoverRim.card(
        key: const ValueKey('scheduler-canvas-card'),
        scale: SpecularScale.compact,
        borderRadius: BorderRadius.circular(10),
        enabled: true,
        hovered: false,
        showInnerTopHighlight: true,
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.symmetric(vertical: 4),
        fallbackDecoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.partBorder),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Compact factual header
            Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: AppColors.partBorder)),
              ),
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
                      widget.round > 1 ? '$title · 第 ${widget.round} 轮' : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (frame != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${frame.roles.length} 个角色',
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 11.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                  if (statusLabel != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      statusLabel,
                      key: const ValueKey('scheduler-card-status'),
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ] else if (isEditable) ...[
                    const SizedBox(width: 8),
                    HoverBuilder(
                      cursor: SystemMouseCursors.click,
                      builder: (context, hovered) => GestureDetector(
                        key: const ValueKey('scheduler-add-role-btn'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _addRole(frame),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          child: Text(
                            '+ 添加角色',
                            style: TextStyle(
                              color: hovered
                                  ? AppColors.textPrimary
                                  : AppColors.textMuted,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // Bounded interactive canvas (or compact factual status on parse error)
            if (frame != null)
              SizedBox(
                key: const ValueKey('scheduler-canvas-viewport'),
                height: widget.canvasHeight,
                child: OrchestratorInfiniteCanvas(
                  runtime: _canvasRuntime,
                  modeOverride: frame.toOrchestratorMode(),
                  liveOverride: false,
                  editable: isEditable,
                  paintLocalBackdrop: false,
                  showTopRightButtons: false,
                  coordinatorAgentId: coord.agentId,
                  coordinatorIconBuilder: coord.iconBuilder,
                  coordinatorModelId: coord.modelId,
                  coordinatorModelLabel: coord.modelLabel,
                  coordinatorEffort: coord.effort,
                  coordinatorModelOptions: coord.modelOptions,
                  coordinatorEffortOptions: coord.effortOptions,
                  onSelectCoordinatorModelAndEffort: isEditable
                      ? session?.selectCoordinatorModelAndEffort
                      : null,
                  onUpdateActiveMode: isEditable ? _handleModeEdited : null,
                  onUpdateDraft: isEditable ? _handleModeEdited : null,
                ),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 16,
                ),
                child: Text(
                  '编排方案解析失败：$_error',
                  key: const ValueKey('scheduler-card-error'),
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 16,
                ),
                child: Text(
                  _loadedOnce ? '尚未写入编排方案' : '正在读取编排方案…',
                  style: TextStyle(color: AppColors.textFaint, fontSize: 12.5),
                ),
              ),

            // Bottom action bar while drafting (mirrors PlanStartBar restraint)
            if (isEditable)
              Container(
                key: const ValueKey('scheduler-action-bar'),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.partBorder)),
                ),
                child: Row(
                  children: [
                    IdeSwitch(
                      key: const ValueKey('scheduler-auto-confirm-toggle'),
                      value: autoConfirm,
                      height: 14,
                      semanticLabel: '自动确认',
                      onChanged: (next) {
                        if (session != null) {
                          session.setOrchestratorAutoConfirm(next);
                        } else {
                          runtime?.setAutoConfirm(next);
                        }
                      },
                    ),
                    const SizedBox(width: 7),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final next = !autoConfirm;
                        if (session != null) {
                          session.setOrchestratorAutoConfirm(next);
                        } else {
                          runtime?.setAutoConfirm(next);
                        }
                      },
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Text(
                          '自动确认',
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    PanelButton(
                      key: const ValueKey('scheduler-confirm-btn'),
                      label: '开始执行',
                      primary: true,
                      onTap: canConfirm
                          ? () {
                              if (session != null) {
                                session.confirmScheduler();
                              } else {
                                runtime?.confirmScheduler();
                              }
                            }
                          : null,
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
