import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../chat/chat_session.dart' show ModelSettingChoice;
import '../../chat/composer/composer_picker.dart';
import '../../chat/composer/session_model_picker.dart'
    show ModelPickerRailOrderSetting;
import '../../chat/floating/floating_layer.dart';
import '../../chat/floating/floating_placement.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/own_selection.dart';
import '../../icons/brand_logos.dart';
import '../../ide/ide_menu.dart';
import '../../kernel/agent_kernel.dart' show KernelChoiceKind;
import '../../kernel/kernel_types.dart' show KernelOption, KernelOptionGroup;
import '../../kernel/plugins/kernel_plugin_manager.dart';
import '../../kernel/plugins/plugin_icon.dart' show buildPluginIcon;
import '../../l10n/l10n.dart';
import '../../models/model_brand.dart' show ModelBrand;
import '../../models/model_icons.dart' show ModelIcon, ProviderIcon;
import '../../models/model_provider.dart'
    show builtinProviderId, parseModelRef;
import '../../models/model_providers.dart' show ModelProviders;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/thickness_border.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../orchestrator_events.dart';
import '../orchestrator_mode.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_card_primitives.dart';

/// Seamless full-bleed infinite dot-grid backdrop synchronized with
/// [OrchestratorInfiniteCanvas]'s [TransformationController] camera so dots
/// span uninterrupted behind the title bar, canvas nodes, fixed dialogue
/// stream, and bottom composer.
class OrchestratorDotGridBackdrop extends StatelessWidget {
  const OrchestratorDotGridBackdrop({
    super.key,
    required this.camera,
    this.originOffset = Offset.zero,
  });

  final TransformationController camera;
  final Offset originOffset;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return ValueListenableBuilder<Matrix4>(
      valueListenable: camera,
      builder: (context, matrix, _) => CustomPaint(
        painter: _InfiniteDotGridPainter(
          matrix: matrix,
          originOffset: originOffset,
          dotColor: p.text.withValues(alpha: p.isDark ? 0.095 : 0.11),
        ),
      ),
    );
  }
}

/// Pure, chrome-free immersive infinite canvas for BaoCode's Cross-Agent
/// Orchestrator Modes across Design, Standby, Running, Awaiting-Decision, and
/// Completed phases.
///
/// Renders transparent over [OrchestratorDotGridBackdrop] with zero status bars,
/// zero zoom toolbars, and zero outer card boxes. Clicking any editable node
/// opens a native FloatDOM (`FloatingLayer` + `OpticalPopupSurface`) popover
/// anchored directly beside that node; clicking any live spawned member opens
/// its independent conversation drawer.
class OrchestratorInfiniteCanvas extends StatefulWidget {
  const OrchestratorInfiniteCanvas({
    super.key,
    required this.runtime,
    this.camera,
    this.paintLocalBackdrop = true,
    this.replayArchive,
    this.liveOverride,
    this.showTopRightButtons = true,
    this.focusedNodeId,
    this.coordinatorStreaming = false,
    this.coordinatorAgentId,
    this.coordinatorIconBuilder,
    this.coordinatorModelId,
    this.coordinatorModelLabel,
    this.coordinatorEffort,
    this.coordinatorModelOptions = const [],
    this.coordinatorEffortOptions = const [],
    this.onSelectCoordinatorModelAndEffort,
    this.onSelectFocusNode,
    this.onSelectDecision,
    this.onUpdateDraft,
    this.onUpdateActiveMode,
    this.onSaveDraft,
    this.onUseSavedMode,
    this.onExitDesign,
    this.onExitOrchestrator,
    this.onEditMode,
    this.onDeleteMode,
    this.onOpenMember,
    this.onFocusCoordinator,
    this.onStopMember,
    this.onFallbackMember,
  });

  final OrchestratorRuntime runtime;

  /// Optional externally owned camera controller so [OrchestratorDotGridBackdrop]
  /// stays locked to the canvas transform.
  final TransformationController? camera;

  /// Whether this canvas paints its own local [OrchestratorDotGridBackdrop].
  /// Set `false` when [ChatScreen] paints a single seamless full-bleed
  /// dot-grid behind the header, canvas, stream, and composer.
  final bool paintLocalBackdrop;

  /// Optional archived completed run to render in read-only history replay mode
  /// (`历史回看`) without mutating [runtime]'s active state.
  final OrchestratorRunArchive? replayArchive;

  /// Optional explicit live/standby switch from the hosting [OrchestratorTopDock]
  /// so Standby blueprints never mix stale pre-restart completed members.
  final bool? liveOverride;

  /// Whether to draw floating top-right `取消 / 保存并启用` or `× 退出编排`
  /// controls inside the canvas itself. Set `false` when hosted inside a top
  /// dock or isolated design overlay that provides its own header bar.
  final bool showTopRightButtons;

  /// Currently focused conversation target in Live mode (`'leader'` / null for
  /// coordinator, or a live `member.id`). Clicking any node switches the docked
  /// bottom dialogue stream and composer directly to that node.
  final String? focusedNodeId;

  /// Whether the main coordinator session is currently streaming.
  final bool coordinatorStreaming;

  /// Live coordinator session info displayed on the leader pill when its
  /// strategy is `inherit`, and editable directly from the leader FloatDOM.
  final String? coordinatorAgentId;
  final Widget Function(double size, Color color)? coordinatorIconBuilder;
  final String? coordinatorModelId;
  final String? coordinatorModelLabel;
  final String? coordinatorEffort;
  final List<OrchestratorModelOption> coordinatorModelOptions;
  final List<String> coordinatorEffortOptions;
  final void Function({String? modelId, String? effortId})?
  onSelectCoordinatorModelAndEffort;

  /// Called in Live mode when the user clicks a node to switch the bottom
  /// stream & composer target (`null` = coordinator, non-null = member id).
  final ValueChanged<String?>? onSelectFocusNode;

  /// Called when the user clicks a decision option directly from a live node.
  final void Function(String decisionId, OrchestratorDecisionOption option)?
  onSelectDecision;

  final ValueChanged<OrchestratorMode>? onUpdateDraft;
  final ValueChanged<OrchestratorMode>? onUpdateActiveMode;
  final VoidCallback? onSaveDraft;
  final ValueChanged<String>? onUseSavedMode;
  final VoidCallback? onExitDesign;
  final VoidCallback? onExitOrchestrator;
  final ValueChanged<String>? onEditMode;
  final ValueChanged<String>? onDeleteMode;
  final ValueChanged<String>? onOpenMember;
  final VoidCallback? onFocusCoordinator;
  final ValueChanged<String>? onStopMember;
  final ValueChanged<String>? onFallbackMember;

  @override
  State<OrchestratorInfiniteCanvas> createState() =>
      _OrchestratorInfiniteCanvasState();
}

class _OrchestratorInfiniteCanvasState
    extends State<OrchestratorInfiniteCanvas> {
  static const double _canvasW = 3200;
  static const double _canvasH = 2200;
  static const Offset _origin = Offset(_canvasW / 2, _canvasH / 2);
  static const double _blueprintNodeWidth = 240;
  static const double _blueprintNodeHeight = 60;
  static const double _blueprintStageGapX = 80;
  static const double _blueprintNodeGapY = 20;
  static const double _liveNodeWidth = 264;
  static const double _liveNodeHeight = 96;
  static const double _liveStageGapX = 112;
  static const double _liveNodeGapY = 24;
  static const double _minScale = 0.45;
  static const double _maxScale = 1.85;

  bool get _isReplay => widget.replayArchive != null;

  bool get _isDesigning => !_isReplay && _runtime.isDesigning;

  List<OrchestratorMemberState> get _effectiveMembers =>
      widget.replayArchive?.members ?? _runtime.members;

  List<OrchestratorBoardPost> get _effectiveBoard =>
      widget.replayArchive?.board ?? _runtime.board;

  OrchestratorPhase get _effectivePhase =>
      _isReplay ? OrchestratorPhase.completed : _runtime.phase;

  bool get _isLiveCanvas =>
      _isReplay ||
      (!_isDesigning &&
          (widget.liveOverride ??
              (widget.coordinatorStreaming ||
                  _effectiveMembers.isNotEmpty ||
                  _effectivePhase == OrchestratorPhase.running ||
                  _effectivePhase == OrchestratorPhase.awaitingDecision ||
                  _effectivePhase == OrchestratorPhase.completed)));

  double get _nodeWidth =>
      _isLiveCanvas ? _liveNodeWidth : _blueprintNodeWidth;
  double get _nodeHeight =>
      _isLiveCanvas ? _liveNodeHeight : _blueprintNodeHeight;
  double get _stageGapX =>
      _isLiveCanvas ? _liveStageGapX : _blueprintStageGapX;
  double get _nodeGapY =>
      _isLiveCanvas ? _liveNodeGapY : _blueprintNodeGapY;

  String get _effectiveFocusedNodeId =>
      (widget.focusedNodeId == null || widget.focusedNodeId!.isEmpty)
      ? 'leader'
      : widget.focusedNodeId!;

  late final TransformationController _ownedCamera = TransformationController();
  TransformationController get _transform => widget.camera ?? _ownedCamera;

  final TextEditingController _roleNameController = TextEditingController();
  final FocusNode _roleNameFocus = FocusNode();
  final TextEditingController _roleDutyController = TextEditingController();
  final FocusNode _roleDutyFocus = FocusNode();

  static const Set<PointerDeviceKind> _nodeDragSupportedDevices = {
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  final GlobalKey _viewportKey = GlobalKey();
  final Map<String, Offset> _dragOffsets = {};
  final Map<String, double> _measuredNodeHeights = {};
  final Object _floatTapGroup = Object();

  String? _draggingNodeId;
  Offset? _dragStartScenePos;
  Offset _dragInitialOffset = Offset.zero;

  void _clearActiveDrag() {
    _draggingNodeId = null;
    _dragStartScenePos = null;
    _dragInitialOffset = Offset.zero;
  }

  Offset? _globalToScene(Offset globalPosition) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    if (_transform.value.determinant().abs() < 1e-9) return null;
    return _transform.toScene(box.globalToLocal(globalPosition));
  }

  void _onNodePanStart(String nodeId, DragStartDetails details) {
    final scene = _globalToScene(details.globalPosition);
    setState(() {
      _draggingNodeId = nodeId;
      _dragStartScenePos = scene;
      _dragInitialOffset = _dragOffsets[nodeId] ?? Offset.zero;
    });
  }

  void _onNodePanUpdate(String nodeId, DragUpdateDetails details) {
    final currentScene = _globalToScene(details.globalPosition);
    if (_draggingNodeId == nodeId &&
        _dragStartScenePos != null &&
        currentScene != null) {
      final next = _dragInitialOffset + (currentScene - _dragStartScenePos!);
      if (next != _dragOffsets[nodeId]) {
        setState(() => _dragOffsets[nodeId] = next);
      }
      return;
    }
    // Fallback if viewport RenderBox is unavailable: `details.delta` from a
    // GestureDetector inside InteractiveViewer is already in scene space.
    if (details.delta == Offset.zero) return;
    setState(() {
      final prev = _dragOffsets[nodeId] ?? Offset.zero;
      _dragOffsets[nodeId] = prev + details.delta;
    });
  }

  void _onNodePanEnd(String nodeId) {
    if (_draggingNodeId != nodeId) return;
    setState(_clearActiveDrag);
  }

  void _recordNodeHeight(String nodeId, double height) {
    final prev = _measuredNodeHeights[nodeId];
    if (prev != null && (prev - height).abs() <= 0.25) return;
    if (!mounted) return;
    setState(() => _measuredNodeHeights[nodeId] = height);
  }

  String? _editingNodeId;
  int _openSubmenuCount = 0;
  String? _inlineNotice;
  Size _viewportSize = Size.zero;
  bool _hasFittedGraph = false;
  String? _lastGraphSignature;

  OrchestratorRuntime get _runtime => widget.runtime;

  OrchestratorMode? get _activeMode => _isReplay
      ? widget.replayArchive?.mode
      : (_isDesigning
            ? _runtime.draft?.mode
            : (_runtime.activeMode ?? _runtime.draft?.mode));

  List<OrchestratorAgentOption> get _agents {
    final fromDraft = _runtime.draft?.availableAgents ?? const [];
    if (fromDraft.isNotEmpty) return fromDraft;
    if (_runtime.availableAgents.isNotEmpty) return _runtime.availableAgents;
    return NoopOrchestratorHostDelegate.defaultAgents();
  }

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onCameraChanged);
  }

  @override
  void didUpdateWidget(covariant OrchestratorInfiniteCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.camera != widget.camera) {
      (oldWidget.camera ?? _ownedCamera).removeListener(_onCameraChanged);
      _transform.addListener(_onCameraChanged);
    }
    final mode = _activeMode;
    if (!_runtime.isDesigning && _editingNodeId != null) {
      if (_editingNodeId != 'leader' &&
          !(mode?.roles.any((r) => r.id == _editingNodeId) ?? false) &&
          _runtime.memberByIdOrName(_editingNodeId!) == null) {
        _editingNodeId = null;
        _inlineNotice = null;
      }
    }
    if (_runtime.isDesigning && (_runtime.draft?.isSaved ?? false)) {
      _editingNodeId = null;
    }
    _syncRoleEditors();
  }

  @override
  void dispose() {
    _transform.removeListener(_onCameraChanged);
    _ownedCamera.dispose();
    _roleNameController.dispose();
    _roleNameFocus.dispose();
    _roleDutyController.dispose();
    _roleDutyFocus.dispose();
    super.dispose();
  }

  void _onCameraChanged() {
    if (mounted) setState(() {});
  }

  void _syncRoleEditors() {
    final id = _editingNodeId;
    if (id == null || id == 'leader') return;
    final role = _activeMode?.roles.where((r) => r.id == id).firstOrNull;
    if (role == null) return;
    if (!_roleNameFocus.hasFocus && _roleNameController.text != role.name) {
      _roleNameController.text = role.name;
    }
    if (!_roleDutyFocus.hasFocus && _roleDutyController.text != role.duty) {
      _roleDutyController.text = role.duty;
    }
  }

  double get _currentScale =>
      _transform.value.storage[0].abs().clamp(_minScale, _maxScale);

  void _setCamera({
    required double tx,
    required double ty,
    required double scale,
  }) {
    final s = scale.clamp(_minScale, _maxScale);
    _transform.value =
        Matrix4.translationValues(tx, ty, 0) * Matrix4.diagonal3Values(s, s, s);
  }

  void _zoomTo(double targetScale) {
    if (_viewportSize == Size.zero) return;
    final oldScale = _currentScale;
    final newScale = targetScale.clamp(_minScale, _maxScale);
    if ((newScale - oldScale).abs() < 0.001) return;
    final cx = _viewportSize.width / 2;
    final cy = _viewportSize.height / 2;
    final oldTx = _transform.value.storage[12];
    final oldTy = _transform.value.storage[13];
    final worldX = (cx - oldTx) / oldScale;
    final worldY = (cy - oldTy) / oldScale;
    _setCamera(
      tx: cx - worldX * newScale,
      ty: cy - worldY * newScale,
      scale: newScale,
    );
  }

  void _zoomBy(double factor) => _zoomTo(_currentScale * factor);

  void _resetView() {
    if (_dragOffsets.isNotEmpty || _draggingNodeId != null) {
      setState(() {
        _dragOffsets.clear();
        _clearActiveDrag();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fitToGraph(_computeGraph().nodes);
      });
    } else {
      _fitToGraph(_computeGraph().nodes);
    }
  }

  void _fitToGraph(List<_CanvasNodeLayout> nodes) {
    if (_viewportSize == Size.zero || nodes.isEmpty) return;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final node in nodes) {
      minX = math.min(minX, node.rect.left);
      minY = math.min(minY, node.rect.top);
      maxX = math.max(maxX, node.rect.right);
      maxY = math.max(maxY, node.rect.bottom);
    }
    final graphW = math.max(1.0, maxX - minX);
    final graphH = math.max(1.0, maxY - minY);
    final padX = _viewportSize.width < 520 ? 36.0 : 64.0;
    final padY = _viewportSize.height < 280 ? 28.0 : 52.0;
    final availW = math.max(140.0, _viewportSize.width - padX);
    final availH = math.max(96.0, _viewportSize.height - padY);
    final scale = math.min(1.0, math.min(availW / graphW, availH / graphH))
        .clamp(0.48, 1.0);
    final centerX = (minX + maxX) / 2;
    final centerY = (minY + maxY) / 2;
    _setCamera(
      tx: _viewportSize.width / 2 - centerX * scale,
      ty: _viewportSize.height / 2 - centerY * scale,
      scale: scale,
    );
    _hasFittedGraph = true;
  }

  // --- Draft & Standby Editing Helpers --------------------------------------

  void _emitMode(OrchestratorMode updated) {
    final withDesc = updated.copyWith(description: updated.autoDescription);
    if (_runtime.isDesigning) {
      widget.onUpdateDraft?.call(withDesc);
    } else {
      (widget.onUpdateActiveMode ?? widget.onUpdateDraft)?.call(withDesc);
    }
  }

  OrchestratorAgentOption? _agentById(String id) {
    final canonical = canonicalOrchestratorAgentId(id);
    for (final agent in _agents) {
      if (agent.id == canonical || agent.id == id) return agent;
    }
    return null;
  }

  List<OrchestratorAgentOption> _agentChoicesFor(
    String currentAgentId,
    String currentAgentLabel,
    String currentModel,
  ) {
    final seen = <String>{};
    final choices = <OrchestratorAgentOption>[];
    for (final agent in _agents) {
      if (agent.id.isEmpty || !seen.add(agent.id)) continue;
      choices.add(agent);
    }
    final canonical = canonicalOrchestratorAgentId(currentAgentId);
    if (!choices.any((a) => a.id == canonical || a.id == currentAgentId)) {
      choices.add(
        OrchestratorAgentOption(
          id: canonical,
          label: currentAgentLabel.isEmpty
              ? defaultOrchestratorAgentLabel(canonical)
              : currentAgentLabel,
          models: [
            if (currentModel.isNotEmpty)
              OrchestratorModelOption(id: currentModel, label: currentModel),
          ],
        ),
      );
    }
    return choices;
  }

  List<OrchestratorModelOption> _modelChoicesFor(
    String agentId,
    String currentModel,
  ) {
    final agent = _agentById(agentId);
    final seen = <String>{};
    final models = <OrchestratorModelOption>[];
    for (final model in agent?.models ?? const <OrchestratorModelOption>[]) {
      if (model.id.isEmpty || !seen.add(model.id)) continue;
      models.add(model);
    }
    if (currentModel.isNotEmpty && seen.add(currentModel)) {
      models.add(OrchestratorModelOption(id: currentModel, label: currentModel));
    }
    return models;
  }

  String _modelDisplayLabel(
    String agentId,
    String modelId, {
    String fallback = '',
  }) {
    if (modelId.trim().isEmpty) return fallback;
    final agent = _agentById(agentId);
    for (final opt in agent?.models ?? const <OrchestratorModelOption>[]) {
      if (opt.id == modelId && opt.label.trim().isNotEmpty) {
        return opt.label.trim();
      }
    }
    return modelId.trim();
  }

  List<OrchestratorAgentOption> _pickerAgentsFor(
    String currentAgentId,
    String currentAgentLabel,
    String currentModel,
  ) {
    final base = _agentChoicesFor(
      currentAgentId,
      currentAgentLabel,
      currentModel,
    );
    final canonicalCurrent = canonicalOrchestratorAgentId(currentAgentId);
    return [
      for (final agent in base)
        OrchestratorAgentOption(
          id: agent.id,
          label: agent.label,
          available: agent.available,
          source: agent.source,
          models: _modelChoicesFor(
            agent.id,
            (agent.id == currentAgentId || agent.id == canonicalCurrent)
                ? currentModel
                : '',
          ),
        ),
    ];
  }

  ({
    List<OrchestratorAgentOption> agents,
    String selectedAgentId,
    String selectedModelId,
  })
  _inheritLeaderCatalog(BuildContext context) {
    final selectedModelId = widget.coordinatorModelId ?? '';
    final selectedPluginRef = parsePluginModelRef(selectedModelId);
    final primaryAgentId = selectedPluginRef != null
        ? 'claude-code'
        : canonicalOrchestratorAgentId(
            widget.coordinatorAgentId ?? 'claude-code',
          );
    final selectedAgentId = selectedPluginRef?.pluginId ?? primaryAgentId;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final manager = KernelPluginManager.current;

    final primaryModels = <OrchestratorModelOption>[];
    final pluginModels = <String, List<OrchestratorModelOption>>{};
    final pluginLabels = <String, String>{};

    for (final opt in widget.coordinatorModelOptions) {
      final pluginRef = parsePluginModelRef(opt.id);
      final pluginId = parsePluginGroupId(opt.groupId) ?? pluginRef?.pluginId;
      final effectiveEfforts = opt.efforts.isNotEmpty
          ? opt.efforts
          : (opt.id == selectedModelId
                ? widget.coordinatorEffortOptions
                : const <String>[]);
      final normalized = OrchestratorModelOption(
        id: opt.id,
        label: opt.label,
        description: opt.description,
        efforts: effectiveEfforts,
        groupId: opt.groupId,
        groupLabel: opt.groupLabel,
      );
      if (pluginId == null) {
        primaryModels.add(normalized);
      } else {
        (pluginModels[pluginId] ??= []).add(normalized);
        if (opt.groupLabel.isNotEmpty) {
          pluginLabels.putIfAbsent(pluginId, () => opt.groupLabel);
        }
      }
    }

    if (selectedModelId.isNotEmpty) {
      final alreadyListed =
          primaryModels.any((m) => m.id == selectedModelId) ||
          pluginModels.values.any(
            (list) => list.any((m) => m.id == selectedModelId),
          );
      if (!alreadyListed) {
        final fallback = OrchestratorModelOption(
          id: selectedModelId,
          label: widget.coordinatorModelLabel ?? selectedModelId,
          efforts: widget.coordinatorEffortOptions,
        );
        if (selectedPluginRef != null) {
          (pluginModels[selectedPluginRef.pluginId] ??= []).add(fallback);
        } else {
          primaryModels.add(fallback);
        }
      }
    }

    final agents = <OrchestratorAgentOption>[
      if (primaryModels.isNotEmpty)
        OrchestratorAgentOption(
          id: primaryAgentId,
          label: defaultOrchestratorAgentLabel(primaryAgentId),
          models: primaryModels,
          source: primaryAgentId == 'claude-code' ? 'builtin' : 'plugin',
        ),
    ];

    final addedPlugins = <String>{};
    for (final plugin
        in manager?.enabledPlugins ?? const <InstalledPluginRecord>[]) {
      final raw = pluginModels[plugin.id];
      if (raw == null || raw.isEmpty) continue;
      addedPlugins.add(plugin.id);
      agents.add(
        OrchestratorAgentOption(
          id: plugin.id,
          label: plugin.manifest.labelFor(locale),
          models: _normalizeInheritPluginModels(context, raw),
          source: 'plugin',
        ),
      );
    }
    for (final MapEntry(key: pluginId, value: raw) in pluginModels.entries) {
      if (raw.isEmpty || !addedPlugins.add(pluginId)) continue;
      agents.add(
        OrchestratorAgentOption(
          id: pluginId,
          label:
              pluginLabels[pluginId] ?? defaultOrchestratorAgentLabel(pluginId),
          models: _normalizeInheritPluginModels(context, raw),
          source: 'plugin',
        ),
      );
    }

    return (
      agents: agents,
      selectedAgentId: selectedAgentId,
      selectedModelId: selectedModelId,
    );
  }

  List<OrchestratorModelOption> _normalizeInheritPluginModels(
    BuildContext context,
    List<OrchestratorModelOption> raw,
  ) {
    if (raw.length == 1 &&
        parsePluginModelRef(raw.first.id)?.modelId == pluginDefaultModelId) {
      final only = raw.first;
      return [
        OrchestratorModelOption(
          id: only.id,
          label: context.l10n.modelPickerDefaultModel,
          description: only.description,
          efforts: only.efforts,
          groupId: only.groupId,
          groupLabel: only.groupLabel,
        ),
      ];
    }
    return raw;
  }

  String _reconcileEffortForModel({
    required String agentId,
    required String modelId,
    required String currentEffort,
  }) {
    if (currentEffort.trim().isEmpty) return '';
    final models = _modelChoicesFor(agentId, modelId);
    final modelOpt = models.where((m) => m.id == modelId).firstOrNull;
    if (modelOpt == null || modelOpt.efforts.isEmpty) return currentEffort;
    final lower = currentEffort.trim().toLowerCase();
    for (final e in modelOpt.efforts) {
      if (e.toLowerCase() == lower) return e;
    }
    return '';
  }

  void _openNodeFloatEditor(String nodeId) {
    setState(() {
      _inlineNotice = null;
      _openSubmenuCount = 0;
      _editingNodeId = _editingNodeId == nodeId ? null : nodeId;
      if (_editingNodeId != null && _editingNodeId != 'leader') {
        final role = _activeMode?.roles
            .where((r) => r.id == _editingNodeId)
            .firstOrNull;
        if (role != null) {
          _roleNameController.text = role.name;
          _roleDutyController.text = role.duty;
        }
      }
    });
  }

  void _closeFloatEditor() {
    if (_openSubmenuCount > 0) return;
    if (_editingNodeId != null) {
      setState(() {
        _editingNodeId = null;
        _inlineNotice = null;
      });
    }
  }

  void _updateLeader({
    OrchestratorLeaderStrategy? strategy,
    String? agentId,
    String? model,
    String? effort,
  }) {
    final mode = _activeMode;
    if (mode == null) return;
    final current = mode.leader;
    final nextAgentId = agentId ?? current.agentId;
    final agentOpt = _agentById(nextAgentId);
    final nextAgentLabel = agentId != null
        ? (agentOpt?.label ?? defaultOrchestratorAgentLabel(nextAgentId))
        : current.agentLabel;
    final nextModel = model ??
        (agentId != null && agentId != current.agentId
            ? (agentOpt?.models.firstOrNull?.id ?? '')
            : current.model);
    final nextEffort = effort ??
        ((agentId != null || model != null)
            ? _reconcileEffortForModel(
                agentId: nextAgentId,
                modelId: nextModel,
                currentEffort: current.effort,
              )
            : current.effort);
    _emitMode(
      mode.copyWith(
        leader: current.copyWith(
          strategy: strategy,
          agentId: nextAgentId,
          agentLabel: nextAgentLabel,
          model: nextModel,
          effort: nextEffort,
        ),
      ),
    );
  }

  void _updateRole(
    String roleId, {
    String? name,
    String? duty,
    OrchestratorRoleStage? stage,
    String? agentId,
    String? model,
    String? effort,
    OrchestratorCountPolicy? countPolicy,
    OrchestratorRolePermission? permission,
  }) {
    final mode = _activeMode;
    if (mode == null) return;
    final roles = List<OrchestratorRole>.of(mode.roles);
    final idx = roles.indexWhere((r) => r.id == roleId);
    if (idx < 0) return;
    final existing = roles[idx];
    final nextAgentId = agentId ?? existing.agentId;
    final agentOpt = _agentById(nextAgentId);
    final nextAgentLabel = agentId != null
        ? (agentOpt?.label ?? defaultOrchestratorAgentLabel(nextAgentId))
        : existing.agentLabel;
    final nextModel = model ??
        (agentId != null && agentId != existing.agentId
            ? (agentOpt?.models.firstOrNull?.id ?? '')
            : existing.model);
    final nextEffort = effort ??
        ((agentId != null || model != null)
            ? _reconcileEffortForModel(
                agentId: nextAgentId,
                modelId: nextModel,
                currentEffort: existing.effort,
              )
            : existing.effort);
    roles[idx] = existing.copyWith(
      name: name,
      duty: duty,
      stage: stage,
      agentId: nextAgentId,
      agentLabel: nextAgentLabel,
      model: nextModel,
      effort: nextEffort,
      countPolicy: countPolicy,
      permission: permission,
    );
    _emitMode(mode.copyWith(roles: roles));
  }

  void _addRole() {
    final mode = _activeMode;
    if (mode == null) return;
    final agent = _agents.first;
    final model = agent.models.firstOrNull?.id ?? '';
    final id = 'r${DateTime.now().microsecondsSinceEpoch}';
    final role = OrchestratorRole(
      id: id,
      stage: OrchestratorRoleStage.build,
      name: '角色 ${mode.roles.length + 1}',
      duty: '',
      agentId: agent.id,
      agentLabel: agent.label,
      model: model,
      countPolicy: OrchestratorCountPolicy.fixedOne,
      permission: OrchestratorRolePermission.write,
    );
    final nextRoles = [...mode.roles, role];
    setState(() {
      _inlineNotice = null;
      _editingNodeId = id;
      _roleNameController.text = role.name;
      _roleDutyController.text = '';
    });
    _emitMode(mode.copyWith(roles: nextRoles));
  }

  void _removeRole(String roleId) {
    final mode = _activeMode;
    if (mode == null) return;
    if (mode.roles.length <= 1) {
      setState(() => _inlineNotice = '至少保留一个队员角色');
      return;
    }
    final nextRoles = [
      for (final r in mode.roles)
        if (r.id != roleId) r,
    ];
    setState(() {
      _editingNodeId = null;
      _inlineNotice = null;
      if (_draggingNodeId == roleId) _clearActiveDrag();
    });
    _dragOffsets.remove(roleId);
    _emitMode(mode.copyWith(roles: nextRoles));
  }

  void _toggleRule({
    bool? reviewGate,
    bool? isolateBranch,
    bool? autoFallback,
    int? maxRejects,
  }) {
    final mode = _activeMode;
    if (mode == null) return;
    _emitMode(
      mode.copyWith(
        rules: mode.rules.copyWith(
          reviewGate: reviewGate,
          isolateBranch: isolateBranch,
          autoFallback: autoFallback,
          maxRejects: maxRejects,
        ),
      ),
    );
  }

  void _openCanvasContextMenu(Offset globalPosition) {
    final mode = _activeMode;
    final designing = _runtime.isDesigning;
    final entries = <IdeMenuEntry>[
      if (designing && mode != null && widget.onUpdateDraft != null)
        IdeMenuAction(
          '添加角色',
          icon: const Icon(Codicons.add),
          onSelected: _addRole,
        ),
      if (designing && mode != null && widget.onUpdateDraft != null)
        IdeMenuAction(
          '协作规则',
          submenu: [
            IdeMenuAction(
              '审查通过再合并',
              checked: mode.rules.reviewGate,
              onSelected: () =>
                  _toggleRule(reviewGate: !mode.rules.reviewGate),
            ),
            IdeMenuAction(
              '并行自动隔分支',
              checked: mode.rules.isolateBranch,
              onSelected: () =>
                  _toggleRule(isolateBranch: !mode.rules.isolateBranch),
            ),
            IdeMenuAction(
              '撞限流自动换替补',
              checked: mode.rules.autoFallback,
              onSelected: () =>
                  _toggleRule(autoFallback: !mode.rules.autoFallback),
            ),
            IdeMenuAction(
              '最多打回 ${mode.rules.maxRejects} 轮（点此+1）',
              onSelected: () => _toggleRule(
                maxRejects: mode.rules.maxRejects >= 5
                    ? 1
                    : mode.rules.maxRejects + 1,
              ),
            ),
          ],
        ),
      if (designing && _runtime.draft != null && widget.onSaveDraft != null)
        IdeMenuAction(
          '保存为模式',
          icon: const Icon(Codicons.save),
          onSelected: widget.onSaveDraft,
        ),
      if (!designing && mode != null && widget.onEditMode != null)
        IdeMenuAction(
          '编辑模式',
          icon: const Icon(Codicons.edit),
          onSelected: () => widget.onEditMode!(mode.id),
        ),
      if (mode != null && widget.onDeleteMode != null)
        IdeMenuAction(
          '删除模式',
          icon: const Icon(Codicons.trash),
          onSelected: () => widget.onDeleteMode!(mode.id),
        ),
      const IdeMenuSeparator(),
      IdeMenuAction(
        '适配画布视图',
        onSelected: _resetView,
      ),
      if (designing && widget.onExitDesign != null)
        IdeMenuAction('退出设计', onSelected: widget.onExitDesign),
    ];
    unawaited(showIdeMenu(context, position: globalPosition, entries: entries));
  }

  // --- Graph Layout Calculation ---------------------------------------------

  ({
    List<_CanvasNodeLayout> nodes,
    List<_CanvasEdge> edges,
    Map<String, Set<OrchestratorPortSide>> ports,
  })
  _computeGraph() {
    final mode = _activeMode;
    final liveMembers = _effectiveMembers;
    final designing = _isDesigning;
    final liveMode = _isLiveCanvas;

    if (designing && mode == null) {
      return (nodes: const [], edges: const [], ports: const {});
    }

    final buildItems =
        <({String id, OrchestratorRole? role, OrchestratorMemberState? member})>[];
    final verifyItems =
        <({String id, OrchestratorRole? role, OrchestratorMemberState? member})>[];

    if (liveMode) {
      // Live war-room: every spawned worker renders as its own distinct live
      // instance grouped by stage; unspawned blueprint roles only show dimmed
      // when zero live instances were spawned for that role.
      final matchedRoleIds = <String>{};
      OrchestratorRole? roleForMember(OrchestratorMemberState m) {
        if (mode == null) return null;
        for (final r in mode.roles) {
          if (m.id == r.id || m.role == r.name || m.name == r.name) {
            matchedRoleIds.add(r.id);
            return r;
          }
        }
        return null;
      }

      for (final m in liveMembers) {
        final role = roleForMember(m);
        final item = (id: m.id, role: role, member: m);
        if (m.stage == OrchestratorRoleStage.verify) {
          verifyItems.add(item);
        } else {
          buildItems.add(item);
        }
      }
      if (mode != null) {
        for (final role in mode.buildRoles) {
          if (!matchedRoleIds.contains(role.id)) {
            buildItems.add((id: role.id, role: role, member: null));
          }
        }
        for (final role in mode.verifyRoles) {
          if (!matchedRoleIds.contains(role.id)) {
            verifyItems.add((id: role.id, role: role, member: null));
          }
        }
      }
    } else if (mode != null) {
      for (final role in mode.buildRoles) {
        buildItems.add((id: role.id, role: role, member: null));
      }
      for (final role in mode.verifyRoles) {
        verifyItems.add((id: role.id, role: role, member: null));
      }
    }

    final columns = <List<_CanvasNodeSpec>>[
      [const _CanvasNodeSpec(id: 'leader', isLeader: true, stageIndex: 0)],
      if (buildItems.isNotEmpty)
        [
          for (final item in buildItems)
            _CanvasNodeSpec(
              id: item.id,
              isLeader: false,
              stageIndex: 1,
              role: item.role,
              member: item.member,
            ),
        ],
      if (verifyItems.isNotEmpty)
        [
          for (final item in verifyItems)
            _CanvasNodeSpec(
              id: item.id,
              isLeader: false,
              stageIndex: buildItems.isNotEmpty ? 2 : 1,
              role: item.role,
              member: item.member,
            ),
        ],
    ];

    final nodeW = _nodeWidth;
    final nodeH = _nodeHeight;
    final stageGap = _stageGapX;
    final nodeGap = _nodeGapY;

    final totalW = columns.length * nodeW + (columns.length - 1) * stageGap;
    final startX = _origin.dx - totalW / 2;

    final layouts = <_CanvasNodeLayout>[];
    final byId = <String, _CanvasNodeLayout>{};

    final decisionAnchor = _decisionAnchorNodeId();
    for (var colIdx = 0; colIdx < columns.length; colIdx++) {
      final col = columns[colIdx];
      final pillHeights = [
        for (final spec in col) _measuredNodeHeights[spec.id] ?? nodeH,
      ];
      final slotHeights = [
        for (var i = 0; i < col.length; i++)
          math.max(pillHeights[i], nodeH) +
              (col[i].id == decisionAnchor ? 48.0 : 0.0),
      ];
      final colH =
          slotHeights.fold<double>(0, (sum, h) => sum + h) +
          math.max(0, col.length - 1) * nodeGap;
      var y = _origin.dy - colH / 2;
      final x = startX + colIdx * (nodeW + stageGap);

      for (var rowIdx = 0; rowIdx < col.length; rowIdx++) {
        final spec = col[rowIdx];
        final h = pillHeights[rowIdx];
        final drag = _dragOffsets[spec.id] ?? Offset.zero;
        final rect = Rect.fromLTWH(x + drag.dx, y + drag.dy, nodeW, h);
        final layout = _CanvasNodeLayout(spec: spec, rect: rect);
        layouts.add(layout);
        byId[spec.id] = layout;
        y += slotHeights[rowIdx] + nodeGap;
      }
    }

    final edges = <_CanvasEdge>[];
    final portsByNode = <String, Set<OrchestratorPortSide>>{};

    void recordEdge({
      required String fromId,
      required String toId,
      required Rect fromRect,
      required Rect toRect,
      required _CanvasEdgeKind kind,
      String? label,
      Map<String, _CanvasEdge>? dedupMap,
      String? dedupKey,
    }) {
      final (:fromSide, :toSide) = pickSmartOrchestratorPorts(
        fromRect,
        toRect,
        preferOverheadArch: kind == _CanvasEdgeKind.reject,
        preferLateralPeer: kind == _CanvasEdgeKind.peer,
        referenceNodeHeight: nodeH,
      );
      final edge = _CanvasEdge(
        fromId: fromId,
        toId: toId,
        from: fromSide.pointOn(fromRect),
        to: toSide.pointOn(toRect),
        fromSide: fromSide,
        toSide: toSide,
        kind: kind,
        label: label,
      );
      if (dedupMap != null && dedupKey != null) {
        dedupMap[dedupKey] = edge;
      } else {
        edges.add(edge);
      }
    }

    // 1) Blueprint stage guide edges (solid normal in design/standby, soft
    // background guide in live mode so real event flows stand out cleanly).
    for (var colIdx = 0; colIdx + 1 < columns.length; colIdx++) {
      final leftCol = columns[colIdx];
      final rightCol = columns[colIdx + 1];
      for (final fromSpec in leftCol) {
        final fromLayout = byId[fromSpec.id]!;
        for (final toSpec in rightCol) {
          final toLayout = byId[toSpec.id]!;
          recordEdge(
            fromId: fromSpec.id,
            toId: toSpec.id,
            fromRect: fromLayout.rect,
            toRect: toLayout.rect,
            kind: liveMode ? _CanvasEdgeKind.guide : _CanvasEdgeKind.blueprint,
          );
        }
      }
    }

    // 2) Live event-flow edges derived directly from the real board posts
    // (plus active dispatch links from leader to working/waiting members).
    if (liveMode) {
      final leaderLayout = byId['leader'];
      final eventEdges = <String, _CanvasEdge>{};
      final rejectCounts = <String, int>{};

      String? resolveNodeId(String rawName, String? memberId) {
        if (memberId != null && byId.containsKey(memberId)) return memberId;
        final trimmed = rawName.trim();
        if (trimmed.isEmpty) return null;
        final lower = trimmed.toLowerCase();
        if (trimmed == '指挥官' ||
            trimmed == '你' ||
            lower == 'coordinator' ||
            lower == 'leader' ||
            lower == 'user') {
          return 'leader';
        }
        if (byId.containsKey(trimmed)) return trimmed;
        for (final m in liveMembers) {
          if (!byId.containsKey(m.id)) continue;
          if (m.id == trimmed || m.name == trimmed || m.role == trimmed) {
            return m.id;
          }
        }
        return null;
      }

      for (final post in _effectiveBoard) {
        if (post.to == 'all') continue;
        final fromId = resolveNodeId(post.from, post.fromMemberId);
        final toId = resolveNodeId(post.to, null);
        if (fromId == null || toId == null || fromId == toId) continue;
        final fromLayout = byId[fromId];
        final toLayout = byId[toId];
        if (fromLayout == null || toLayout == null) continue;

        final (edgeKind, label) = switch (post.kind) {
          OrchestratorBoardPostKind.handoff => (_CanvasEdgeKind.active, '交接'),
          OrchestratorBoardPostKind.done => (_CanvasEdgeKind.done, '完成'),
          OrchestratorBoardPostKind.reviewPass => (_CanvasEdgeKind.done, '通过'),
          OrchestratorBoardPostKind.reviewReject => () {
            final rk = '$fromId->$toId';
            final n = (rejectCounts[rk] ?? 0) + 1;
            rejectCounts[rk] = n;
            return (_CanvasEdgeKind.reject, '打回 #$n');
          }(),
          OrchestratorBoardPostKind.align => (_CanvasEdgeKind.peer, '对齐'),
          OrchestratorBoardPostKind.reply => (_CanvasEdgeKind.peer, '回复'),
          OrchestratorBoardPostKind.blocker => (_CanvasEdgeKind.warn, '受阻'),
          OrchestratorBoardPostKind.decision => (_CanvasEdgeKind.warn, '拍板'),
          OrchestratorBoardPostKind.humanIntervention => (
            _CanvasEdgeKind.active,
            '人工介入',
          ),
        };

        final dedupKey = '$fromId->$toId:${edgeKind.name}';
        recordEdge(
          fromId: fromId,
          toId: toId,
          fromRect: fromLayout.rect,
          toRect: toLayout.rect,
          kind: edgeKind,
          label: label,
          dedupMap: eventEdges,
          dedupKey: dedupKey,
        );
      }

      // Active kickoff dispatch links from leader to live workers whenever no
      // explicit board edge already links leader -> that worker.
      if (leaderLayout != null) {
        for (final m in liveMembers) {
          if (m.status == OrchestratorMemberStatus.killed) continue;
          final targetLayout = byId[m.id];
          if (targetLayout == null) continue;
          final hasLeaderEdge = eventEdges.keys.any(
            (k) => k.startsWith('leader->${m.id}:'),
          );
          if (hasLeaderEdge) continue;
          if (m.stage == OrchestratorRoleStage.build ||
              m.status == OrchestratorMemberStatus.working) {
            recordEdge(
              fromId: 'leader',
              toId: m.id,
              fromRect: leaderLayout.rect,
              toRect: targetLayout.rect,
              kind: m.status == OrchestratorMemberStatus.done
                  ? _CanvasEdgeKind.done
                  : _CanvasEdgeKind.active,
            );
          }
        }
      }

      edges.addAll(eventEdges.values);
    }

    for (final edge in edges) {
      (portsByNode[edge.fromId] ??= <OrchestratorPortSide>{}).add(
        edge.fromSide,
      );
      (portsByNode[edge.toId] ??= <OrchestratorPortSide>{}).add(edge.toSide);
    }

    return (nodes: layouts, edges: edges, ports: portsByNode);
  }

  // --- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final graph = _computeGraph();
    final signature =
        '${_isReplay ? "replay:${widget.replayArchive!.id}" : (_isLiveCanvas ? "live" : "bp")}:'
        '${graph.nodes.map((n) => n.spec.id).join(",")}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final sizeChanged = _viewportSize != size;
        _viewportSize = size;
        if (graph.nodes.isNotEmpty &&
            (!_hasFittedGraph ||
                (sizeChanged && _dragOffsets.isEmpty) ||
                _lastGraphSignature != signature)) {
          _lastGraphSignature = signature;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fitToGraph(graph.nodes);
          });
        } else if (graph.nodes.isEmpty) {
          _lastGraphSignature = signature;
          _hasFittedGraph = false;
        }

        final showDesignActions = widget.showTopRightButtons && _isDesigning;
        final showExitOrchestrator =
            widget.showTopRightButtons &&
            !_isDesigning &&
            !_isReplay &&
            widget.onExitOrchestrator != null;

        return ClipRect(
          key: const ValueKey('orchestrator-infinite-canvas'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Paint a local dot-grid only when not backed by ChatScreen's
              // seamless full-bleed backdrop.
              if (widget.paintLocalBackdrop)
                Positioned.fill(
                  child: IgnorePointer(
                    child: OrchestratorDotGridBackdrop(camera: _transform),
                  ),
                ),

              if (graph.nodes.isEmpty)
                _buildEmptyDesignCanvas(context, p)
              else
                _buildInteractiveGraph(context, p, graph),

              // Minimal top-right entry/exit boundary ONLY (no status bars,
              // no zoom controls, no extra toolbars):
              // - Editing mode: `取消` + `保存并启用`
              // - Active use mode: single quiet `× 退出编排`
              if (showDesignActions)
                Positioned(
                  top: 10,
                  right: 16,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onExitDesign != null) ...[
                        OrchestratorCompactButton(
                          key: const ValueKey('canvas-cancel-design-btn'),
                          label: '取消',
                          tone: OrchestratorButtonTone.ghost,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          fontSize: 12,
                          onTap: widget.onExitDesign,
                        ),
                        if (_runtime.draft != null) const SizedBox(width: 6),
                      ],
                      if (_runtime.draft != null)
                        OrchestratorCompactButton(
                          key: const ValueKey('canvas-save-btn'),
                          label: '保存并启用',
                          tone: OrchestratorButtonTone.primary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          fontSize: 12,
                          onTap: widget.onSaveDraft,
                        ),
                    ],
                  ),
                )
              else if (showExitOrchestrator)
                Positioned(
                  top: 10,
                  right: 16,
                  child: OrchestratorCompactButton(
                    key: const ValueKey('canvas-exit-orchestrator-btn'),
                    label: '× 退出编排',
                    tone: OrchestratorButtonTone.ghost,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4.5,
                    ),
                    fontSize: 11.5,
                    onTap: widget.onExitOrchestrator,
                  ),
                ),

              if (graph.nodes.isNotEmpty)
                Positioned(
                  right: 14,
                  bottom: 10,
                  child: ListenableBuilder(
                    listenable: _transform,
                    builder: (context, _) => _CanvasZoomControls(
                      scale: _currentScale,
                      onReset: _resetView,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEmptyDesignCanvas(BuildContext context, OrchestratorPalette p) {
    final agents = _agents;
    final agentNames = agents.map((a) => a.label).join(' · ');
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Codicons.typeHierarchySub, size: 22, color: p.accent),
            const SizedBox(height: 10),
            Text(
              '在下方描述你想要的团队分工',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              agentNames.isEmpty
                  ? 'AI 将直接在这张无限画布上搭建编排拓扑，点击任意节点悬浮微调'
                  : '本机已就绪：$agentNames · 点击节点即可悬浮编辑',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textMuted, fontSize: 12, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInteractiveGraph(
    BuildContext context,
    OrchestratorPalette p,
    ({
      List<_CanvasNodeLayout> nodes,
      List<_CanvasEdge> edges,
      Map<String, Set<OrchestratorPortSide>> ports,
    })
    graph,
  ) {
    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent &&
            (event.kind == PointerDeviceKind.mouse ||
                event.kind == PointerDeviceKind.trackpad)) {
          if (event.scrollDelta.dy != 0 &&
              event.buttons == 0 &&
              WidgetsBinding.instance.keyboard.logicalKeysPressed.any(
                (k) =>
                    k.keyLabel.toLowerCase().contains('control') ||
                    k.keyLabel.toLowerCase().contains('meta'),
              )) {
            final factor = event.scrollDelta.dy > 0 ? 0.92 : 1.08;
            _zoomBy(factor);
          }
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _closeFloatEditor,
        onSecondaryTapUp: (details) =>
            _openCanvasContextMenu(details.globalPosition),
        child: InteractiveViewer(
          key: _viewportKey,
          transformationController: _transform,
          constrained: false,
          boundaryMargin: const EdgeInsets.all(1200),
          minScale: _minScale,
          maxScale: _maxScale,
          panEnabled: true,
          scaleEnabled: true,
          child: SizedBox(
            width: _canvasW,
            height: _canvasH,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _OrchestratorEdgesPainter(
                        edges: graph.edges,
                        defaultColor: p.textMuted.withValues(
                          alpha: p.isDark ? 0.36 : 0.38,
                        ),
                        guideColor: p.textMuted.withValues(
                          alpha: p.isDark ? 0.14 : 0.16,
                        ),
                        activeColor: p.accent.withValues(alpha: 0.84),
                        peerColor: p.textMuted.withValues(alpha: 0.72),
                        doneColor: p.pass.withValues(alpha: 0.85),
                        warnColor: p.warn.withValues(alpha: 0.88),
                        rejectColor: p.reject.withValues(alpha: 0.9),
                        labelBg: AppColors.surfaceRaised,
                        labelFg: p.textPrimary,
                      ),
                    ),
                  ),
                ),
                for (final layout in graph.nodes)
                  Positioned(
                    key: ValueKey('canvas-positioned-${layout.spec.id}'),
                    left: layout.rect.left,
                    top: layout.rect.top,
                    width: layout.rect.width,
                    child: _buildCanvasNode(
                      context,
                      p,
                      layout.spec,
                      ports: graph.ports[layout.spec.id] ?? const {},
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Picks the single live node that should surface an inline pending decision
  /// action strip (preferring the first waiting member, falling back to leader).
  String? _decisionAnchorNodeId() {
    if (_isReplay) return null;
    final decision = _runtime.pendingDecision;
    if (decision == null || !_isLiveCanvas) return null;
    for (final waiting in decision.waitingMembers) {
      final match = _runtime.memberByIdOrName(waiting);
      if (match != null) return match.id;
    }
    final requester = _runtime.memberByIdOrName(decision.requestedBy);
    if (requester != null) return requester.id;
    return 'leader';
  }

  Widget _buildCanvasNode(
    BuildContext context,
    OrchestratorPalette p,
    _CanvasNodeSpec spec, {
    required Set<OrchestratorPortSide> ports,
  }) {
    final designing = _isDesigning;
    final liveMode = _isLiveCanvas;
    final isEditing = !_isReplay && _editingNodeId == spec.id;
    final isDragging = _draggingNodeId == spec.id;
    final isFocusedTarget = liveMode && _effectiveFocusedNodeId == spec.id;
    final decisionAnchor = _decisionAnchorNodeId();
    final pendingDecision = (!_isReplay && decisionAnchor == spec.id)
        ? _runtime.pendingDecision
        : null;

    Widget tile;
    if (spec.isLeader) {
      tile = liveMode
          ? _buildLiveLeaderNodeContent(
              context,
              p,
              selected: isFocusedTarget || isEditing,
              dragging: isDragging,
              ports: ports,
              onHeight: (h) => _recordNodeHeight(spec.id, h),
              pendingDecision: pendingDecision,
            )
          : _buildLeaderNodeContent(
              context,
              p,
              selected: isEditing,
              dragging: isDragging,
              ports: ports,
              onHeight: (h) => _recordNodeHeight(spec.id, h),
            );
    } else if (liveMode && spec.member != null) {
      tile = _buildLiveMemberNodeContent(
        context,
        p,
        spec.member!,
        selected: isFocusedTarget || isEditing,
        dragging: isDragging,
        ports: ports,
        onHeight: (h) => _recordNodeHeight(spec.id, h),
        pendingDecision: pendingDecision,
      );
    } else {
      tile = _buildRoleNodeContent(
        context,
        p,
        spec.role!,
        selected: isEditing,
        dragging: isDragging,
        dimmed: liveMode,
        ports: ports,
        onHeight: (h) => _recordNodeHeight(spec.id, h),
      );
    }

    final draggable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      supportedDevices: _nodeDragSupportedDevices,
      onPanStart: (details) => _onNodePanStart(spec.id, details),
      onPanUpdate: (details) => _onNodePanUpdate(spec.id, details),
      onPanEnd: (_) => _onNodePanEnd(spec.id),
      onPanCancel: () => _onNodePanEnd(spec.id),
      onTap: () {
        if (designing) {
          _openNodeFloatEditor(spec.id);
        } else if (liveMode) {
          _closeFloatEditor();
          if (spec.isLeader) {
            if (widget.onSelectFocusNode != null) {
              widget.onSelectFocusNode!(null);
            } else {
              widget.onFocusCoordinator?.call();
            }
          } else if (spec.member != null) {
            if (widget.onSelectFocusNode != null) {
              widget.onSelectFocusNode!(spec.member!.id);
            } else {
              widget.onOpenMember?.call(spec.member!.id);
            }
          } else {
            _openNodeFloatEditor(spec.id);
          }
        } else {
          // Standby blueprint mode: clicking any node (leader or role) opens
          // FloatDOM to edit kernel / model / thinking effort in place.
          _openNodeFloatEditor(spec.id);
        }
      },
      child: tile,
    );

    return FloatingLayer(
      visible: isEditing,
      placement: (side: FloatingSide.right, align: FloatingAlign.start),
      gap: 10,
      tapRegionGroupId: _floatTapGroup,
      onTapOutside: _closeFloatEditor,
      builder: (ctx) => _buildNodeFloatDom(ctx, p, spec),
      child: TapRegion(groupId: _floatTapGroup, child: draggable),
    );
  }

  Widget _buildLiveLeaderNodeContent(
    BuildContext context,
    OrchestratorPalette p, {
    required bool selected,
    bool dragging = false,
    required Set<OrchestratorPortSide> ports,
    required ValueChanged<double> onHeight,
    OrchestratorDecisionRequest? pendingDecision,
  }) {
    final leader = _activeMode?.leader ?? const OrchestratorLeader();
    final inherit = leader.strategy == OrchestratorLeaderStrategy.inherit;
    final resolvedAgentId = inherit
        ? (widget.coordinatorAgentId ?? leader.agentId)
        : leader.agentId;
    final liveModelLabel =
        (widget.coordinatorModelLabel?.trim().isNotEmpty ?? false)
        ? widget.coordinatorModelLabel!.trim()
        : (widget.coordinatorModelId?.trim() ?? '');
    final modelText = inherit
        ? (liveModelLabel.isNotEmpty ? liveModelLabel : '沿用当前会话')
        : _modelDisplayLabel(
            leader.agentId,
            leader.model,
            fallback: leader.agentLabel.isEmpty ? '默认模型' : leader.agentLabel,
          );
    final effortRaw = inherit
        ? (widget.coordinatorEffort ?? leader.effort)
        : leader.effort;

    final aliveMembers = _effectiveMembers
        .where((m) => m.status != OrchestratorMemberStatus.killed)
        .toList();
    final workingCount = aliveMembers
        .where((m) => m.status == OrchestratorMemberStatus.working)
        .length;
    final (statusText, statusColor) = switch (_effectivePhase) {
      OrchestratorPhase.awaitingDecision => ('待拍板', p.warnText),
      OrchestratorPhase.completed => ('已完成', p.pass),
      OrchestratorPhase.running => (
        aliveMembers.isEmpty
            ? '分析拆活中'
            : '调度中 · $workingCount/${aliveMembers.length}',
        p.accentText,
      ),
      _ => (
        widget.coordinatorStreaming ? '分析拆活中' : '主对话',
        widget.coordinatorStreaming ? p.accentText : p.textMuted,
      ),
    };

    final latestPost = _effectiveBoard.lastOrNull;
    final dispatchPrompt = _isReplay
        ? (widget.replayArchive?.headline ?? '')
        : _runtime.coordinatorActivitySummary;
    final activityLine = pendingDecision != null
        ? '待拍板：${pendingDecision.topic}'
        : _isReplay && dispatchPrompt.isNotEmpty
        ? dispatchPrompt
        : latestPost != null
        ? '${latestPost.from} → ${latestPost.to}：${latestPost.body.replaceAll(RegExp(r'\s+'), ' ').trim()}'
        : dispatchPrompt.isNotEmpty
        ? '分析拆活：$dispatchPrompt'
        : '主对话 · 点任意节点切换下方对话';

    final coordinatorActive = !_isReplay && widget.coordinatorStreaming;
    final IconData? trailingStatusIcon = coordinatorActive
        ? null
        : (pendingDecision != null ||
              _effectivePhase == OrchestratorPhase.awaitingDecision)
        ? Codicons.warning
        : _effectivePhase == OrchestratorPhase.completed
        ? Codicons.check
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CanvasNodeChrome(
          nodeKey: const ValueKey('canvas-node-leader'),
          selected: selected,
          dragging: dragging,
          running: coordinatorActive,
          accentActive:
              coordinatorActive || (!_isReplay && _runtime.isRunning),
          borderOverride: pendingDecision != null
              ? p.warnBorder
              : (coordinatorActive ? p.accentBorder : null),
          ports: ports,
          onHeight: onHeight,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          builder: (context, hovered, primaryFg, secondaryFg, faintFg) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _NodePrimarySpecRow(
                      agentId: resolvedAgentId,
                      iconBuilder: inherit ? widget.coordinatorIconBuilder : null,
                      modelLabel: modelText,
                      effortRaw: effortRaw,
                      primaryFg: primaryFg,
                      secondaryFg: secondaryFg,
                      faintFg: faintFg,
                    ),
                  ),
                  if (trailingStatusIcon != null) ...[
                    const SizedBox(width: 6),
                    _NodeTrailingStatusIcon(
                      key: const ValueKey('canvas-node-leader-status-icon'),
                      icon: trailingStatusIcon,
                      color: selected
                          ? primaryFg
                          : (pendingDecision != null
                                ? p.warnText
                                : statusColor),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '指挥官',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? primaryFg : p.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    statusText,
                    style: TextStyle(
                      color: selected ? secondaryFg : statusColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                activityLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: pendingDecision != null && !selected
                      ? p.warnText
                      : faintFg,
                  fontSize: 10.5,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        if (pendingDecision != null && widget.onSelectDecision != null)
          _CanvasInlineDecisionStrip(
            decision: pendingDecision,
            onSelect: (opt) => widget.onSelectDecision!(pendingDecision.id, opt),
          ),
      ],
    );
  }

  Widget _buildLeaderNodeContent(
    BuildContext context,
    OrchestratorPalette p, {
    required bool selected,
    bool dragging = false,
    required Set<OrchestratorPortSide> ports,
    required ValueChanged<double> onHeight,
  }) {
    final leader = _activeMode?.leader ?? const OrchestratorLeader();
    final inherit = leader.strategy == OrchestratorLeaderStrategy.inherit;
    final resolvedAgentId = inherit
        ? (widget.coordinatorAgentId ?? leader.agentId)
        : leader.agentId;
    final liveModelLabel =
        (widget.coordinatorModelLabel?.trim().isNotEmpty ?? false)
        ? widget.coordinatorModelLabel!.trim()
        : (widget.coordinatorModelId?.trim() ?? '');
    final modelText = inherit
        ? (liveModelLabel.isNotEmpty ? liveModelLabel : '沿用当前会话')
        : _modelDisplayLabel(
            leader.agentId,
            leader.model,
            fallback: leader.agentLabel.isEmpty ? '默认模型' : leader.agentLabel,
          );
    final effortRaw = inherit
        ? (widget.coordinatorEffort ?? leader.effort)
        : leader.effort;
    final rightMeta = _runtime.isDesigning
        ? (inherit ? '主对话' : '固定主对话')
        : switch (_runtime.phase) {
            OrchestratorPhase.running => '调度中',
            OrchestratorPhase.awaitingDecision => '待拍板',
            OrchestratorPhase.completed => '已完成',
            _ => '主对话',
          };

    return _CanvasNodeChrome(
      nodeKey: const ValueKey('canvas-node-leader'),
      selected: selected,
      dragging: dragging,
      accentActive: _runtime.isRunning,
      ports: ports,
      onHeight: onHeight,
      builder: (context, hovered, primaryFg, secondaryFg, faintFg) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _NodePrimarySpecRow(
            agentId: resolvedAgentId,
            iconBuilder: inherit ? widget.coordinatorIconBuilder : null,
            modelLabel: modelText,
            effortRaw: effortRaw,
            primaryFg: primaryFg,
            secondaryFg: secondaryFg,
            faintFg: faintFg,
          ),
          const SizedBox(height: 3),
          Row(
            children: [
              Expanded(
                child: Text(
                  '指挥官',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: secondaryFg,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                rightMeta,
                style: TextStyle(color: faintFg, fontSize: 10.5),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRoleNodeContent(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorRole role, {
    required bool selected,
    bool dragging = false,
    required bool dimmed,
    required Set<OrchestratorPortSide> ports,
    required ValueChanged<double> onHeight,
  }) {
    final modelText = _modelDisplayLabel(
      role.agentId,
      role.model,
      fallback: role.agentLabel.isEmpty ? '默认模型' : role.agentLabel,
    );
    final tag =
        '${role.countPolicy.compactLabel} · ${role.permission.defaultLabel}';

    return Opacity(
      opacity: dimmed ? 0.58 : 1.0,
      child: _CanvasNodeChrome(
        nodeKey: ValueKey('canvas-node-${role.id}'),
        selected: selected,
        dragging: dragging,
        highlighted: _runtime.draft?.highlightedNodeId == role.id,
        ports: ports,
        onHeight: onHeight,
        builder: (context, hovered, primaryFg, secondaryFg, faintFg) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _NodePrimarySpecRow(
              agentId: role.agentId,
              modelLabel: modelText,
              effortRaw: role.effort,
              primaryFg: primaryFg,
              secondaryFg: secondaryFg,
              faintFg: faintFg,
            ),
            const SizedBox(height: 3),
            Row(
              children: [
                Expanded(
                  child: Text(
                    role.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: secondaryFg,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  tag,
                  style: TextStyle(color: faintFg, fontSize: 10.5),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveMemberNodeContent(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMemberState member, {
    required bool selected,
    bool dragging = false,
    required Set<OrchestratorPortSide> ports,
    required ValueChanged<double> onHeight,
    OrchestratorDecisionRequest? pendingDecision,
  }) {
    final (statusLabel, statusFg, borderOverride) = switch (member.status) {
      OrchestratorMemberStatus.working => ('执行中', p.accentText, p.accentBorder),
      OrchestratorMemberStatus.waiting => ('等待中', p.textMuted, null),
      OrchestratorMemberStatus.blocked => ('受阻', p.warnText, p.warnBorder),
      OrchestratorMemberStatus.rateLimited => ('限流', p.reject, p.rejectBorder),
      OrchestratorMemberStatus.done => ('已完成', p.pass, p.passBorder),
      OrchestratorMemberStatus.failed => ('失败', p.reject, p.rejectBorder),
      OrchestratorMemberStatus.killed => ('已停', p.textFaint, null),
      OrchestratorMemberStatus.idle => ('待命', p.textMuted, null),
    };

    final baseModel = _modelDisplayLabel(
      member.agentId,
      member.model,
      fallback: member.agentLabel.isEmpty ? '默认模型' : member.agentLabel,
    );
    final modelText = member.failedOverFrom != null
        ? '$baseModel (替补)'
        : baseModel;

    final metaParts = <String>[
      statusLabel,
      if (member.elapsed > Duration.zero)
        formatOrchestratorDuration(member.elapsed),
      if (member.editedFilesCount > 0) '${member.editedFilesCount} 文件',
      if (member.rejectCount > 0) '打回 ${member.rejectCount}',
    ];

    final activityText = _liveActivitySummary(member);
    final memberRunning =
        !_isReplay && member.status == OrchestratorMemberStatus.working;
    final IconData? trailingStatusIcon = memberRunning
        ? null
        : (pendingDecision != null ||
              member.status == OrchestratorMemberStatus.blocked)
        ? Codicons.warning
        : switch (member.status) {
            OrchestratorMemberStatus.done => Codicons.check,
            OrchestratorMemberStatus.failed ||
            OrchestratorMemberStatus.rateLimited => Codicons.error,
            _ => null,
          };
    final showFallbackAction =
        member.status == OrchestratorMemberStatus.rateLimited &&
        member.fallback != null &&
        widget.onFallbackMember != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CanvasNodeChrome(
          nodeKey: ValueKey('canvas-member-node-${member.id}'),
          selected: selected,
          dragging: dragging,
          running: memberRunning,
          borderOverride:
              pendingDecision != null ? p.warnBorder : borderOverride,
          ports: ports,
          onHeight: onHeight,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          builder: (context, hovered, primaryFg, secondaryFg, faintFg) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _NodePrimarySpecRow(
                      agentId: member.agentId,
                      modelLabel: modelText,
                      effortRaw: member.effort,
                      primaryFg: member.failedOverFrom != null && !selected
                          ? p.warnText
                          : primaryFg,
                      secondaryFg: secondaryFg,
                      faintFg: faintFg,
                    ),
                  ),
                  if (trailingStatusIcon != null) ...[
                    const SizedBox(width: 6),
                    _NodeTrailingStatusIcon(
                      key: ValueKey('canvas-member-status-icon-${member.id}'),
                      icon: trailingStatusIcon,
                      color: selected
                          ? primaryFg
                          : (pendingDecision != null ? p.warnText : statusFg),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      member.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? primaryFg : p.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    metaParts.join(' · '),
                    style: TextStyle(
                      color: selected ? secondaryFg : statusFg,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (!_isReplay) ...[
                    const SizedBox(width: 3),
                    GestureDetector(
                      key: ValueKey('canvas-member-menu-${member.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openNodeFloatEditor(member.id),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Codicons.ellipsis,
                          size: 12,
                          color: faintFg,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                activityText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: (member.status == OrchestratorMemberStatus.blocked ||
                              member.status ==
                                  OrchestratorMemberStatus.rateLimited) &&
                          !selected
                      ? statusFg
                      : faintFg,
                  fontSize: 10.5,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        if (pendingDecision != null && widget.onSelectDecision != null)
          _CanvasInlineDecisionStrip(
            decision: pendingDecision,
            onSelect: (opt) => widget.onSelectDecision!(pendingDecision.id, opt),
          )
        else if (showFallbackAction)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OrchestratorCompactButton(
                key: ValueKey('canvas-inline-fallback-${member.id}'),
                label: '切替补 (${member.fallback!.model})',
                tone: OrchestratorButtonTone.subtle,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                fontSize: 10.5,
                onTap: () => widget.onFallbackMember!(member.id),
              ),
            ),
          ),
      ],
    );
  }

  String _liveActivitySummary(OrchestratorMemberState member) {
    final activity = member.currentActivity.trim();
    if (activity.isNotEmpty) return activity;
    final lastTrace = member.traces.lastOrNull?.detail.trim() ?? '';
    if (lastTrace.isNotEmpty) return lastTrace;
    if (member.filesOwned.isNotEmpty) {
      final first = member.filesOwned.first;
      return member.filesOwned.length == 1
          ? first
          : '$first +${member.filesOwned.length - 1}';
    }
    return '点击在下方直接对话';
  }

  // --- FloatDOM Node Popover (`FloatingLayer` + `OpticalPopupSurface`) ------

  Widget _buildNodeFloatDom(
    BuildContext context,
    OrchestratorPalette p,
    _CanvasNodeSpec spec,
  ) {
    final radius = BorderRadius.circular(10);
    Widget content;

    if (!_runtime.isDesigning && spec.member != null) {
      content = _buildLiveMemberFloatActions(context, p, spec.member!);
    } else if (spec.isLeader) {
      content = _buildLeaderFloatEditor(context, p);
    } else if (spec.role != null) {
      content = _buildRoleFloatEditor(context, p, spec.role!.id);
    } else {
      return const SizedBox.shrink();
    }

    return OwnSelection(
      child: OpticalPopupSurface.wrap(
        borderRadius: radius,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        fallbackDecoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: radius,
          border: Border.all(color: p.borderStrong),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: p.isDark ? 0.42 : 0.14),
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: SizedBox(width: 288, child: content),
      ),
    );
  }

  Widget _buildLiveMemberFloatActions(
    BuildContext context,
    OrchestratorPalette p,
    OrchestratorMemberState member,
  ) {
    return Column(
      key: ValueKey('float-member-actions-${member.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                member.name,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            OrchestratorCompactButton(
              label: '关闭',
              tone: OrchestratorButtonTone.ghost,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              fontSize: 11,
              onTap: _closeFloatEditor,
            ),
          ],
        ),
        const SizedBox(height: 6),
        _NodePrimarySpecRow(
          agentId: member.agentId,
          modelLabel: _modelDisplayLabel(
            member.agentId,
            member.model,
            fallback: member.agentLabel,
          ),
          effortRaw: member.effort,
          primaryFg: p.textPrimary,
        ),
        if (member.filesOwned.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            '负责范围：${member.filesOwned.join(', ')}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textMuted, fontSize: 11),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            OrchestratorCompactButton(
              key: ValueKey('float-open-member-${member.id}'),
              label: '切换到它的对话',
              tone: OrchestratorButtonTone.primary,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
              fontSize: 11.5,
              onTap: () {
                _closeFloatEditor();
                if (widget.onSelectFocusNode != null) {
                  widget.onSelectFocusNode!(member.id);
                } else {
                  widget.onOpenMember?.call(member.id);
                }
              },
            ),
            if (!member.status.isTerminal &&
                member.fallback != null &&
                widget.onFallbackMember != null)
              OrchestratorCompactButton(
                key: ValueKey('float-fallback-${member.id}'),
                label: '切替补',
                tone: OrchestratorButtonTone.subtle,
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4.5,
                ),
                fontSize: 11.5,
                onTap: () {
                  _closeFloatEditor();
                  widget.onFallbackMember!(member.id);
                },
              ),
            if (!member.status.isTerminal && widget.onStopMember != null)
              OrchestratorCompactButton(
                key: ValueKey('float-stop-${member.id}'),
                label: '停止成员',
                tone: OrchestratorButtonTone.dangerGhost,
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4.5,
                ),
                fontSize: 11.5,
                onTap: () {
                  _closeFloatEditor();
                  widget.onStopMember!(member.id);
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildLeaderFloatEditor(BuildContext context, OrchestratorPalette p) {
    final leader = _activeMode?.leader ?? const OrchestratorLeader();
    final inherit = leader.strategy == OrchestratorLeaderStrategy.inherit;
    final fixedAgents = _pickerAgentsFor(
      leader.agentId,
      leader.agentLabel,
      leader.model,
    );
    final fixedSelectedAgentId = fixedAgents
        .firstWhere(
          (a) =>
              a.id == leader.agentId ||
              a.id == canonicalOrchestratorAgentId(leader.agentId),
          orElse: () => fixedAgents.first,
        )
        .id;
    final fixedSelectedAgent = fixedAgents.firstWhere(
      (a) => a.id == fixedSelectedAgentId,
    );
    final fixedSelectedModel =
        fixedSelectedAgent.models.any((m) => m.id == leader.model)
        ? leader.model
        : (fixedSelectedAgent.models.firstOrNull?.id ?? '');

    final inheritCatalog = inherit ? _inheritLeaderCatalog(context) : null;
    final canEditInherit =
        inherit &&
        widget.onSelectCoordinatorModelAndEffort != null &&
        (inheritCatalog?.agents.any((a) => a.models.isNotEmpty) ?? false);

    return Column(
      key: const ValueKey('float-editor-leader'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _KernelBrandIcon(
              agentId: inherit
                  ? (widget.coordinatorAgentId ?? fixedSelectedAgentId)
                  : fixedSelectedAgentId,
              iconBuilder: inherit ? widget.coordinatorIconBuilder : null,
              size: 14,
              color: p.textPrimary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '编辑「指挥官」',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            OrchestratorCompactButton(
              label: '完成',
              tone: OrchestratorButtonTone.ghost,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              fontSize: 11,
              onTap: _closeFloatEditor,
            ),
          ],
        ),
        const SizedBox(height: 10),
        _OrchestratorModelEffortPicker(
          fieldKey: const ValueKey('float-leader-model'),
          label: '模型与思考强度',
          agents: inherit ? inheritCatalog!.agents : fixedAgents,
          selectedAgentId: inherit
              ? inheritCatalog!.selectedAgentId
              : fixedSelectedAgentId,
          selectedModelId: inherit
              ? inheritCatalog!.selectedModelId
              : fixedSelectedModel,
          selectedEffort: inherit
              ? (widget.coordinatorEffort ?? '')
              : leader.effort,
          selectedAgentIconBuilder: inherit
              ? widget.coordinatorIconBuilder
              : null,
          includeDefaultEffort: !inherit,
          livePluginOverlay: !inherit,
          enabled: !inherit || canEditInherit,
          emptyHint: inherit ? '沿用当前会话' : '默认模型',
          tapRegionGroupId: _floatTapGroup,
          onMenuVisibilityChanged: _trackSubmenu,
          onRefreshCatalog: inherit ? null : _runtime.refreshAvailableAgents,
          onSelected: inherit
              ? (canEditInherit
                    ? (_, modelId, effort) {
                        widget.onSelectCoordinatorModelAndEffort!(
                          modelId: modelId,
                          effortId: effort,
                        );
                      }
                    : null)
              : (agentId, modelId, effort) {
                  _updateLeader(
                    agentId: agentId,
                    model: modelId,
                    effort: effort,
                  );
                },
        ),
        const SizedBox(height: 8),
        _FloatSelectField<OrchestratorLeaderStrategy>(
          fieldKey: const ValueKey('float-leader-strategy'),
          label: '策略',
          value: leader.strategy,
          options: const [
            _FloatMenuOption(
              value: OrchestratorLeaderStrategy.inherit,
              label: '沿用当前会话',
            ),
            _FloatMenuOption(
              value: OrchestratorLeaderStrategy.fixed,
              label: '固定内核与模型',
            ),
          ],
          onMenuVisibilityChanged: _trackSubmenu,
          onChanged: (value) {
            if (value != null) _updateLeader(strategy: value);
          },
        ),
      ],
    );
  }

  Widget _buildRoleFloatEditor(
    BuildContext context,
    OrchestratorPalette p,
    String roleId,
  ) {
    final role = _activeMode?.roles.where((r) => r.id == roleId).firstOrNull;
    if (role == null) return const SizedBox.shrink();

    final pickerAgents = _pickerAgentsFor(
      role.agentId,
      role.agentLabel,
      role.model,
    );
    final selectedAgentId = pickerAgents
        .firstWhere(
          (a) =>
              a.id == role.agentId ||
              a.id == canonicalOrchestratorAgentId(role.agentId),
          orElse: () => pickerAgents.first,
        )
        .id;
    final selectedAgent = pickerAgents.firstWhere(
      (a) => a.id == selectedAgentId,
    );
    final selectedModel = selectedAgent.models.any((m) => m.id == role.model)
        ? role.model
        : (selectedAgent.models.firstOrNull?.id ?? '');

    return Column(
      key: ValueKey('float-editor-${role.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _KernelBrandIcon(
              agentId: selectedAgentId,
              size: 14,
              color: p.textPrimary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '编辑「${role.name}」',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_runtime.isDesigning) ...[
              OrchestratorCompactButton(
                key: ValueKey('float-remove-${role.id}'),
                label: '移除',
                tone: OrchestratorButtonTone.dangerGhost,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                fontSize: 11,
                onTap: () => _removeRole(role.id),
              ),
              const SizedBox(width: 2),
            ],
            OrchestratorCompactButton(
              label: '完成',
              tone: OrchestratorButtonTone.ghost,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              fontSize: 11,
              onTap: _closeFloatEditor,
            ),
          ],
        ),
        const SizedBox(height: 10),
        _OrchestratorModelEffortPicker(
          fieldKey: ValueKey('float-role-model-${role.id}'),
          label: '模型与思考强度',
          agents: pickerAgents,
          selectedAgentId: selectedAgentId,
          selectedModelId: selectedModel,
          selectedEffort: role.effort,
          includeDefaultEffort: true,
          livePluginOverlay: true,
          emptyHint: '默认模型',
          tapRegionGroupId: _floatTapGroup,
          onMenuVisibilityChanged: _trackSubmenu,
          onRefreshCatalog: _runtime.refreshAvailableAgents,
          onSelected: (agentId, modelId, effort) {
            _updateRole(
              role.id,
              agentId: agentId,
              model: modelId,
              effort: effort,
            );
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: _FloatTextField(
                fieldKey: ValueKey('float-role-name-${role.id}'),
                label: '角色名',
                controller: _roleNameController,
                focusNode: _roleNameFocus,
                onChanged: (value) {
                  if (value.trim().isNotEmpty) {
                    _updateRole(role.id, name: value);
                  }
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: _FloatSelectField<OrchestratorRoleStage>(
                fieldKey: ValueKey('float-role-stage-${role.id}'),
                label: '阶段',
                value: role.stage,
                options: const [
                  _FloatMenuOption(
                    value: OrchestratorRoleStage.build,
                    label: '执行',
                  ),
                  _FloatMenuOption(
                    value: OrchestratorRoleStage.verify,
                    label: '审查',
                  ),
                ],
                onMenuVisibilityChanged: _trackSubmenu,
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, stage: value);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _FloatSelectField<OrchestratorCountPolicy>(
                fieldKey: ValueKey('float-role-count-${role.id}'),
                label: '人数',
                value: role.countPolicy,
                options: [
                  for (final policy in OrchestratorCountPolicy.values)
                    _FloatMenuOption(value: policy, label: policy.defaultLabel),
                ],
                onMenuVisibilityChanged: _trackSubmenu,
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, countPolicy: value);
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _FloatSelectField<OrchestratorRolePermission>(
                fieldKey: ValueKey('float-role-perm-${role.id}'),
                label: '权限',
                value: role.permission,
                options: [
                  for (final perm in OrchestratorRolePermission.values)
                    _FloatMenuOption(value: perm, label: perm.defaultLabel),
                ],
                onMenuVisibilityChanged: _trackSubmenu,
                onChanged: (value) {
                  if (value != null) _updateRole(role.id, permission: value);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _FloatTextField(
          fieldKey: ValueKey('float-role-duty-${role.id}'),
          label: '职责说明',
          controller: _roleDutyController,
          focusNode: _roleDutyFocus,
          maxLines: 2,
          onChanged: (value) => _updateRole(role.id, duty: value),
        ),
        if (_inlineNotice case final notice?) ...[
          const SizedBox(height: 6),
          Text(notice, style: TextStyle(color: p.reject, fontSize: 11)),
        ],
      ],
    );
  }

  void _trackSubmenu(bool open) {
    if (open) {
      _openSubmenuCount++;
    } else {
      _openSubmenuCount = math.max(0, _openSubmenuCount - 1);
    }
  }
}

class _CanvasNodeSpec {
  const _CanvasNodeSpec({
    required this.id,
    required this.isLeader,
    required this.stageIndex,
    this.role,
    this.member,
  });

  final String id;
  final bool isLeader;
  final int stageIndex;
  final OrchestratorRole? role;
  final OrchestratorMemberState? member;
}

class _CanvasNodeLayout {
  const _CanvasNodeLayout({required this.spec, required this.rect});

  final _CanvasNodeSpec spec;
  final Rect rect;
}

enum _CanvasEdgeKind {
  blueprint,
  guide,
  active,
  peer,
  done,
  warn,
  reject,
}

/// Cardinal attachment port on an orchestrator canvas node.
enum OrchestratorPortSide {
  top,
  right,
  bottom,
  left;

  /// Exact sub-pixel anchor point on [rect]'s perimeter matching the center of
  /// `_NodePortDot`.
  Offset pointOn(Rect rect) => switch (this) {
    top => Offset(rect.center.dx, rect.top),
    right => Offset(rect.right, rect.center.dy),
    bottom => Offset(rect.center.dx, rect.bottom),
    left => Offset(rect.left, rect.center.dy),
  };

  /// Outward unit normal vector pointing away from the node pill.
  Offset get normal => switch (this) {
    top => const Offset(0, -1),
    right => const Offset(1, 0),
    bottom => const Offset(0, 1),
    left => const Offset(-1, 0),
  };
}

/// Chooses non-tangling cardinal `(fromSide, toSide)` ports based on the live
/// relative geometry of [fromRect] and [toRect].
@visibleForTesting
({OrchestratorPortSide fromSide, OrchestratorPortSide toSide})
pickSmartOrchestratorPorts(
  Rect fromRect,
  Rect toRect, {
  bool preferOverheadArch = false,
  bool preferLateralPeer = false,
  double referenceNodeHeight = 60,
}) {
  final gapRight = toRect.left - fromRect.right;
  final gapLeft = fromRect.left - toRect.right;
  final gapBottom = toRect.top - fromRect.bottom;
  final gapTop = fromRect.top - toRect.bottom;

  // Review-reject loop returning left on roughly the same row arcs cleanly
  // overhead (`top -> top`) so it never collides with forward `交接` edges.
  if (preferOverheadArch &&
      gapLeft >= 16 &&
      (fromRect.center.dy - toRect.center.dy).abs() < 120) {
    return (
      fromSide: OrchestratorPortSide.top,
      toSide: OrchestratorPortSide.top,
    );
  }

  // Same-column peer alignment jumping over a sibling bows cleanly on the
  // outside (`right -> right`) rather than crossing through the middle node.
  if (preferLateralPeer &&
      gapRight < 16 &&
      gapLeft < 16 &&
      (gapBottom > referenceNodeHeight + 30 ||
          gapTop > referenceNodeHeight + 30)) {
    return (
      fromSide: OrchestratorPortSide.right,
      toSide: OrchestratorPortSide.right,
    );
  }

  if (gapRight >= 16) {
    return (
      fromSide: OrchestratorPortSide.right,
      toSide: OrchestratorPortSide.left,
    );
  }
  if (gapLeft >= 16) {
    return (
      fromSide: OrchestratorPortSide.left,
      toSide: OrchestratorPortSide.right,
    );
  }
  if (gapBottom >= 10) {
    return (
      fromSide: OrchestratorPortSide.bottom,
      toSide: OrchestratorPortSide.top,
    );
  }
  if (gapTop >= 10) {
    return (
      fromSide: OrchestratorPortSide.top,
      toSide: OrchestratorPortSide.bottom,
    );
  }

  final dx = toRect.center.dx - fromRect.center.dx;
  final dy = toRect.center.dy - fromRect.center.dy;
  if (dx.abs() >= dy.abs()) {
    return dx >= 0
        ? (
            fromSide: OrchestratorPortSide.right,
            toSide: OrchestratorPortSide.left,
          )
        : (
            fromSide: OrchestratorPortSide.left,
            toSide: OrchestratorPortSide.right,
          );
  }
  return dy >= 0
      ? (
          fromSide: OrchestratorPortSide.bottom,
          toSide: OrchestratorPortSide.top,
        )
      : (
          fromSide: OrchestratorPortSide.top,
          toSide: OrchestratorPortSide.bottom,
        );
}

class _CanvasEdge {
  const _CanvasEdge({
    required this.fromId,
    required this.toId,
    required this.from,
    required this.to,
    required this.fromSide,
    required this.toSide,
    required this.kind,
    this.label,
  });

  final String fromId;
  final String toId;
  final Offset from;
  final Offset to;
  final OrchestratorPortSide fromSide;
  final OrchestratorPortSide toSide;
  final _CanvasEdgeKind kind;
  final String? label;

  @override
  bool operator ==(Object other) =>
      other is _CanvasEdge &&
      other.fromId == fromId &&
      other.toId == toId &&
      other.from == from &&
      other.to == to &&
      other.fromSide == fromSide &&
      other.toSide == toSide &&
      other.kind == kind &&
      other.label == label;

  @override
  int get hashCode =>
      Object.hash(fromId, toId, from, to, fromSide, toSide, kind, label);
}

class _NodeTrailingStatusIcon extends StatelessWidget {
  const _NodeTrailingStatusIcon({
    super.key,
    required this.icon,
    required this.color,
  });

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Icon(icon, size: 12, color: color);
}

class _CanvasInlineDecisionStrip extends StatelessWidget {
  const _CanvasInlineDecisionStrip({
    required this.decision,
    required this.onSelect,
  });

  final OrchestratorDecisionRequest decision;
  final ValueChanged<OrchestratorDecisionOption> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    return Padding(
      key: ValueKey('canvas-inline-decision-${decision.id}'),
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 5,
        runSpacing: 5,
        children: [
          for (final opt in decision.options)
            OrchestratorCompactButton(
              key: ValueKey('canvas-decision-opt-${opt.id}'),
              label: opt.recommended ? '★ ${opt.label}' : opt.label,
              tone: opt.recommended
                  ? OrchestratorButtonTone.primary
                  : OrchestratorButtonTone.subtle,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              fontSize: 10.5,
              onTap: () => onSelect(opt),
            ),
          if (decision.options.isEmpty)
            Text(
              '待拍板：${decision.question}',
              style: TextStyle(color: p.warnText, fontSize: 10.5),
            ),
        ],
      ),
    );
  }
}

class _KernelBrandIcon extends StatelessWidget {
  const _KernelBrandIcon({
    required this.agentId,
    this.iconBuilder,
    this.size = 14,
    required this.color,
  });

  final String agentId;
  final Widget Function(double size, Color color)? iconBuilder;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (iconBuilder case final custom?) {
      return SizedBox.square(
        dimension: size,
        child: Center(child: custom(size, color)),
      );
    }
    final canonical = canonicalOrchestratorAgentId(agentId);
    if (canonical == 'claude-code') {
      return ClaudeColorLogo(size: size);
    }
    final manager = KernelPluginManager.current;
    final endpoint =
        manager?.endpointOf(agentId) ?? manager?.endpointOf(canonical);
    if (endpoint?.iconBuilder case final pluginIcon?) {
      return SizedBox.square(
        dimension: size,
        child: Center(child: pluginIcon(size, color)),
      );
    }
    return switch (canonical) {
      'codex' => BrandLogo('openai', size: size, color: color),
      'antigravity' || 'antigravity-acp' => Image(
        image: const AssetImage('assets/provider_logos/antigravity.png'),
        width: size + 1,
        height: size + 1,
        color: color,
        colorBlendMode: BlendMode.srcIn,
        filterQuality: FilterQuality.medium,
      ),
      _ => Icon(Codicons.typeHierarchySub, size: size, color: color),
    };
  }
}

/// Primary line of every canvas node pill: real kernel icon + model label +
/// thinking strength (`effort`), matching BaoCode's composer & next-button
/// visual density.
class _NodePrimarySpecRow extends StatelessWidget {
  const _NodePrimarySpecRow({
    required this.agentId,
    this.iconBuilder,
    required this.modelLabel,
    required this.effortRaw,
    required this.primaryFg,
    this.secondaryFg,
    this.faintFg,
  });

  final String agentId;
  final Widget Function(double size, Color color)? iconBuilder;
  final String modelLabel;
  final String effortRaw;
  final Color primaryFg;
  final Color? secondaryFg;
  final Color? faintFg;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final effortLabel = formatOrchestratorEffortLabel(effortRaw);
    final hasExplicitEffort = effortRaw.trim().isNotEmpty;
    final effortFg = hasExplicitEffort
        ? (secondaryFg ?? p.textMuted)
        : (faintFg ?? p.textFaint);
    return Row(
      children: [
        _KernelBrandIcon(
          agentId: agentId,
          iconBuilder: iconBuilder,
          size: 14,
          color: primaryFg,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            modelLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: primaryFg,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              height: 1.25,
            ),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          '· $effortLabel',
          maxLines: 1,
          style: TextStyle(
            color: effortFg,
            fontSize: 11.5,
            fontWeight: hasExplicitEffort ? FontWeight.w500 : FontWeight.w400,
            height: 1.25,
          ),
        ),
      ],
    );
  }
}

/// Node container styled after BaoCode's `next-button` (`ReplySuggestionBar._Pill`)
/// glass pill: [OpticalControlSurface] + [ThicknessBorderDecoration.fromSurface]
/// with radius 13 and crisp hover/selection feedback.
class _CanvasNodeChrome extends StatelessWidget {
  const _CanvasNodeChrome({
    this.nodeKey,
    required this.selected,
    this.highlighted = false,
    this.dragging = false,
    this.running = false,
    this.accentActive = false,
    this.borderOverride,
    this.ports = const {},
    this.onHeight,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    required this.builder,
  });

  final Key? nodeKey;
  final bool selected;
  final bool highlighted;
  final bool dragging;
  final bool running;
  final bool accentActive;
  final Color? borderOverride;
  final Set<OrchestratorPortSide> ports;
  final ValueChanged<double>? onHeight;
  final EdgeInsetsGeometry padding;
  final Widget Function(
    BuildContext context,
    bool hovered,
    Color primaryFg,
    Color secondaryFg,
    Color faintFg,
  )
  builder;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final hc = colors.highContrast;
    final selection = colors['list.activeSelectionBackground'];
    final active = selected || highlighted;
    final fill = active
        ? Color.alphaBlend(selection, AppColors.bubbleFill)
        : AppColors.bubbleFill;
    final hoveredFill = active
        ? Color.alphaBlend(selection, fill)
        : Color.alphaBlend(AppColors.bubbleHover, fill);

    return HoverBuilder(
      cursor: dragging ? SystemMouseCursors.grabbing : SystemMouseCursors.click,
      builder: (context, hovered) {
        final primaryFg = active
            ? colors['list.activeSelectionForeground']
            : style != null && hovered
            ? AppColors.textPrimary
            : AppColors.text;
        final secondaryFg = active
            ? primaryFg.withValues(alpha: 0.78)
            : p.textMuted;
        final faintFg = active
            ? primaryFg.withValues(alpha: 0.62)
            : p.textFaint;
        final tint = active ? colors['focusBorder'] : borderOverride;
        final portBorder =
            tint ??
            ((running || accentActive)
                ? p.accent
                : (hovered ? p.borderStrong : p.border));

        const radius = BorderRadius.all(Radius.circular(13));
        Widget pill = OpticalControlSurface(
          tier: active ? OpticalControlTier.chip : OpticalControlTier.glass,
          hovered: hovered,
          selected: active,
          borderRadius: radius,
          width: double.infinity,
          padding: padding,
          fallbackDecoration: ThicknessBorderDecoration.fromSurface(
            color: hovered ? hoveredFill : fill,
            borderRadius: 13,
            isDark: isDark,
            emphasized: hovered || active,
            tint: tint,
            tintStrength: 0.65,
          ),
          child: builder(context, hovered, primaryFg, secondaryFg, faintFg),
        );
        pill = DecoratedBox(
          decoration: running && !hc
              ? BoxDecoration(
                  borderRadius: radius,
                  boxShadow: [
                    style != null
                        ? style.runningBeamHaloShadow
                        : BoxShadow(
                            color: p.accent.withValues(
                              alpha: isDark ? 0.20 : 0.14,
                            ),
                            blurRadius: 20,
                            spreadRadius: -6,
                          ),
                  ],
                )
              : const BoxDecoration(),
          child: OpticalRunningBorder(
            running: running,
            focused: false,
            alwaysActive: true,
            accentColor: p.accent,
            drawBaseRim: false,
            sweepPeriod: const Duration(milliseconds: 3000),
            borderRadius: radius,
            child: pill,
          ),
        );
        if (onHeight case final report?) {
          pill = _MeasureNodeHeight(onHeight: report, child: pill);
        }

        return Stack(
          key: nodeKey,
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            pill,
            if (ports.contains(OrchestratorPortSide.left))
              Positioned(
                left: -3.5,
                child: _NodePortDot(
                  color: portBorder,
                  fill: AppColors.bubbleFill,
                ),
              ),
            if (ports.contains(OrchestratorPortSide.right))
              Positioned(
                right: -3.5,
                child: _NodePortDot(
                  color: portBorder,
                  fill: AppColors.bubbleFill,
                ),
              ),
            if (ports.contains(OrchestratorPortSide.top))
              Positioned(
                top: -3.5,
                child: _NodePortDot(
                  color: portBorder,
                  fill: AppColors.bubbleFill,
                ),
              ),
            if (ports.contains(OrchestratorPortSide.bottom))
              Positioned(
                bottom: -3.5,
                child: _NodePortDot(
                  color: portBorder,
                  fill: AppColors.bubbleFill,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MeasureNodeHeight extends SingleChildRenderObjectWidget {
  const _MeasureNodeHeight({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureNodeHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureNodeHeight renderObject,
  ) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderMeasureNodeHeight extends RenderProxyBox {
  _RenderMeasureNodeHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h > 0 && (_lastHeight == null || (_lastHeight! - h).abs() > 0.25)) {
      _lastHeight = h;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (attached) onHeight(h);
      });
    }
  }
}

class _NodePortDot extends StatelessWidget {
  const _NodePortDot({required this.color, required this.fill});

  final Color color;
  final Color fill;

  @override
  Widget build(BuildContext context) => Container(
    width: 7,
    height: 7,
    decoration: BoxDecoration(
      color: fill,
      shape: BoxShape.circle,
      border: Border.all(color: color, width: 1.2),
    ),
  );
}

class _InfiniteDotGridPainter extends CustomPainter {
  const _InfiniteDotGridPainter({
    required this.matrix,
    required this.originOffset,
    required this.dotColor,
  });

  final Matrix4 matrix;
  final Offset originOffset;
  final Color dotColor;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = matrix.getMaxScaleOnAxis().clamp(0.25, 4.0);
    var step = 24.0 * scale;
    while (step < 14) {
      step *= 2;
    }
    while (step > 48) {
      step /= 2;
    }
    final tx = matrix.storage[12] + originOffset.dx;
    final ty = matrix.storage[13] + originOffset.dy;
    final startX = ((tx % step) + step) % step;
    final startY = ((ty % step) + step) % step;

    final paint = Paint()
      ..color = dotColor
      ..style = PaintingStyle.fill;
    final r = (1.05 * math.sqrt(scale)).clamp(0.85, 1.5);

    for (var x = startX; x < size.width; x += step) {
      for (var y = startY; y < size.height; y += step) {
        canvas.drawCircle(Offset(x, y), r, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_InfiniteDotGridPainter old) =>
      old.matrix != matrix ||
      old.originOffset != originOffset ||
      old.dotColor != dotColor;
}

class _OrchestratorEdgesPainter extends CustomPainter {
  const _OrchestratorEdgesPainter({
    required this.edges,
    required this.defaultColor,
    required this.guideColor,
    required this.activeColor,
    required this.peerColor,
    required this.doneColor,
    required this.warnColor,
    required this.rejectColor,
    required this.labelBg,
    required this.labelFg,
  });

  final List<_CanvasEdge> edges;
  final Color defaultColor;
  final Color guideColor;
  final Color activeColor;
  final Color peerColor;
  final Color doneColor;
  final Color warnColor;
  final Color rejectColor;
  final Color labelBg;
  final Color labelFg;

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in edges) {
      final (color, strokeWidth, dashed) = switch (edge.kind) {
        _CanvasEdgeKind.blueprint => (defaultColor, 1.25, false),
        _CanvasEdgeKind.guide => (guideColor, 1.0, true),
        _CanvasEdgeKind.active => (activeColor, 1.75, false),
        _CanvasEdgeKind.peer => (peerColor, 1.45, false),
        _CanvasEdgeKind.done => (doneColor, 1.75, false),
        _CanvasEdgeKind.warn => (warnColor, 1.75, true),
        _CanvasEdgeKind.reject => (rejectColor, 1.75, true),
      };

      // Exit cleanly from the source port dot's outer rim and land squarely on
      // the destination port dot's outer rim along its exact normal vector.
      const sourceRimOffset = 3.5;
      const targetRimOffset = 4.0;
      final start = edge.from + edge.fromSide.normal * sourceRimOffset;
      final tip = edge.to + edge.toSide.normal * targetRimOffset;
      final sameSideArch = edge.fromSide == edge.toSide;

      final (c1, c2) = sameSideArch
          ? () {
              final arch = math.max(42.0, (tip - start).distance * 0.22);
              return (
                start + edge.fromSide.normal * arch,
                tip + edge.toSide.normal * arch,
              );
            }()
          : () {
              final dist = (tip - start).distance;
              final handle = (dist * 0.44).clamp(26.0, 110.0);
              return (
                start + edge.fromSide.normal * handle,
                tip + edge.toSide.normal * handle,
              );
            }();

      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, tip.dx, tip.dy);

      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;

      if (dashed) {
        _drawDashedPath(canvas, path, paint, dash: 5, gap: 4);
      } else {
        canvas.drawPath(path, paint);
      }

      // Draw symmetrical arrowhead aligned dead-center with arrival tangent.
      if (edge.kind != _CanvasEdgeKind.guide) {
        final tangent = tip - c2;
        final fallback = -edge.toSide.normal;
        final dir = tangent.distance > 0.001 ? tangent : fallback;
        final angle = math.atan2(dir.dy, dir.dx);
        const headLen = 5.8;
        const spread = 0.52;
        final p1 = Offset(
          tip.dx - headLen * math.cos(angle - spread),
          tip.dy - headLen * math.sin(angle - spread),
        );
        final p2 = Offset(
          tip.dx - headLen * math.cos(angle + spread),
          tip.dy - headLen * math.sin(angle + spread),
        );
        final arrow = Path()
          ..moveTo(p1.dx, p1.dy)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo(p2.dx, p2.dy);
        canvas.drawPath(arrow, paint);
      }

      // Draw crisp pill label at cubic bezier midpoint B(0.5).
      if (edge.label case final label? when label.isNotEmpty) {
        final mid = _cubicPoint(start, c1, c2, tip, 0.5);
        _drawEdgeLabel(canvas, mid, label, color);
      }
    }
  }

  Offset _cubicPoint(Offset p0, Offset p1, Offset p2, Offset p3, double t) {
    final mt = 1 - t;
    final mt2 = mt * mt;
    final t2 = t * t;
    return p0 * (mt2 * mt) +
        p1 * (3 * mt2 * t) +
        p2 * (3 * mt * t2) +
        p3 * (t2 * t);
  }

  void _drawDashedPath(
    Canvas canvas,
    Path path,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final end = math.min(dist + dash, metric.length);
        canvas.drawPath(metric.extractPath(dist, end), paint);
        dist += dash + gap;
      }
    }
  }

  void _drawEdgeLabel(
    Canvas canvas,
    Offset center,
    String text,
    Color accentColor,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: accentColor,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final rect = Rect.fromCenter(
      center: center,
      width: tp.width + 12,
      height: tp.height + 6,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(9));
    canvas.drawRRect(rrect, Paint()..color = labelBg);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = accentColor.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  bool shouldRepaint(_OrchestratorEdgesPainter old) =>
      !listEquals(old.edges, edges) ||
      old.defaultColor != defaultColor ||
      old.guideColor != guideColor ||
      old.activeColor != activeColor ||
      old.peerColor != peerColor ||
      old.doneColor != doneColor ||
      old.warnColor != warnColor ||
      old.rejectColor != rejectColor ||
      old.labelBg != labelBg ||
      old.labelFg != labelFg;
}

class _FloatTextField extends StatefulWidget {
  const _FloatTextField({
    this.fieldKey,
    required this.label,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.maxLines = 1,
  });

  final Key? fieldKey;
  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final int maxLines;

  @override
  State<_FloatTextField> createState() => _FloatTextFieldState();
}

class _FloatTextFieldState extends State<_FloatTextField> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    super.dispose();
  }

  void _onFocus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final focused = widget.focusNode.hasFocus;
    final radius = BorderRadius.circular(6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label,
          style: TextStyle(color: p.textFaint, fontSize: 10.5),
        ),
        const SizedBox(height: 3),
        OpticalInputSurface.wrap(
          focused: focused,
          borderRadius: radius,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          fallbackDecoration: BoxDecoration(
            color: p.cardBg,
            borderRadius: radius,
            border: Border.all(color: focused ? p.accent : p.border),
          ),
          child: TextField(
            key: widget.fieldKey,
            controller: widget.controller,
            focusNode: widget.focusNode,
            maxLines: widget.maxLines,
            minLines: 1,
            onChanged: widget.onChanged,
            style: TextStyle(color: p.textPrimary, fontSize: 11.5, height: 1.35),
            decoration: const InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.zero,
              border: InputBorder.none,
            ),
          ),
        ),
      ],
    );
  }
}

/// Unified kernel / model / thinking-effort cascading picker reusing
/// [ComposerPicker] (same left kernel rail, top search bar, brand logos,
/// provider grouping, and hover effort submenu as the chat composer).
class _OrchestratorModelEffortPicker extends StatefulWidget {
  const _OrchestratorModelEffortPicker({
    this.fieldKey,
    required this.label,
    required this.agents,
    required this.selectedAgentId,
    required this.selectedModelId,
    required this.selectedEffort,
    required this.onMenuVisibilityChanged,
    this.onSelected,
    this.onRefreshCatalog,
    this.selectedAgentIconBuilder,
    this.includeDefaultEffort = true,
    this.livePluginOverlay = false,
    this.enabled = true,
    this.emptyHint,
    this.tapRegionGroupId,
  });

  final Key? fieldKey;
  final String label;
  final List<OrchestratorAgentOption> agents;
  final String selectedAgentId;
  final String selectedModelId;
  final String selectedEffort;
  final ValueChanged<bool> onMenuVisibilityChanged;
  final void Function(String agentId, String modelId, String? effort)?
  onSelected;
  final VoidCallback? onRefreshCatalog;
  final Widget Function(double size, Color color)? selectedAgentIconBuilder;
  final bool includeDefaultEffort;
  final bool livePluginOverlay;
  final bool enabled;
  final String? emptyHint;
  final Object? tapRegionGroupId;

  @override
  State<_OrchestratorModelEffortPicker> createState() =>
      _OrchestratorModelEffortPickerState();
}

class _PickerModelEntry {
  const _PickerModelEntry({required this.agentId, required this.model});

  final String agentId;
  final OrchestratorModelOption model;
}

class _OrchestratorModelEffortPickerState
    extends State<_OrchestratorModelEffortPicker> {
  static const _builtinRailOrderId = '_builtin';

  bool _menuOpen = false;
  String? _viewedRailId;
  String _searchQuery = '';
  List<String>? _optimisticRailOrder;
  List<String>? _savedOrderAtReorder;

  static String _encodeId(String agentId, String modelId) =>
      '$agentId\u0000$modelId';

  static String _toOrderId(String agentId) =>
      agentId == 'claude-code' ? _builtinRailOrderId : agentId;

  static String _fromOrderId(String orderId) =>
      orderId == _builtinRailOrderId ? 'claude-code' : orderId;

  @override
  void dispose() {
    if (_menuOpen) {
      _menuOpen = false;
      widget.onMenuVisibilityChanged(false);
    }
    super.dispose();
  }

  void _maybeRefreshPlugin(String agentId) {
    if (agentId == 'claude-code') return;
    final manager = KernelPluginManager.current;
    if (manager == null ||
        manager.hasLoadedModels(agentId) ||
        manager.isLoadingModels(agentId)) {
      return;
    }
    unawaited(
      manager.refreshPluginModels(agentId).then((_) {
        if (mounted) widget.onRefreshCatalog?.call();
      }),
    );
  }

  Widget Function(double size, Color color) _railIconBuilder(
    String agentId,
    KernelPluginManager? manager,
  ) {
    if (agentId == 'claude-code') {
      return (size, _) => ClaudeColorLogo(size: size);
    }
    final plugin = manager?.installedById(agentId);
    if (plugin != null) {
      final icon = buildPluginIcon(
        plugin.manifest.icon,
        packageDir: manager?.installDirOf(plugin.id),
      );
      if (icon != null) {
        return (size, _) => icon(size, AppColors.textPrimary);
      }
    }
    return (size, _) => _KernelBrandIcon(
      agentId: agentId,
      size: size,
      color: AppColors.textPrimary,
    );
  }

  Widget Function(double size, Color color) _modelIconBuilder(
    String agentId,
    OrchestratorModelOption model,
    KernelPluginManager? manager,
    Widget Function(double size, Color color) fallbackIcon,
  ) {
    if (agentId == 'claude-code') {
      final parsedRef = parseModelRef(model.id);
      final providerId =
          parsedRef?.provider ??
          (model.groupId.isNotEmpty ? model.groupId : builtinProviderId);
      final rawModel = parsedRef?.model ?? model.id;
      return (size, color) => ModelIcon(
        provider: providerId,
        model: rawModel,
        size: size,
        color: color,
      );
    }
    final rawModelId = parsePluginModelRef(model.id)?.modelId ?? model.id;
    final cachedIcon = manager
        ?.cachedModelsOf(agentId)
        .where((o) => o.id == rawModelId || o.id == model.id)
        .firstOrNull
        ?.iconBuilder;
    if (cachedIcon != null) return cachedIcon;
    final brand =
        ModelBrand.ofModel(rawModelId) ?? ModelBrand.ofModel(model.label);
    if (brand != null) {
      return (size, color) => BrandLogo(brand, size: size, color: color);
    }
    return fallbackIcon;
  }

  List<OrchestratorAgentOption> _resolvedAgents(
    KernelPluginManager? manager,
    String locale,
  ) {
    final agents = <OrchestratorAgentOption>[];
    for (final agent in widget.agents) {
      final plugin = agent.id == 'claude-code'
          ? null
          : manager?.installedById(agent.id);
      final label = plugin != null
          ? plugin.manifest.labelFor(locale)
          : (agent.label.trim().isEmpty
                ? defaultOrchestratorAgentLabel(agent.id)
                : agent.label);
      var models = agent.models;
      if (widget.livePluginOverlay &&
          agent.id != 'claude-code' &&
          manager != null &&
          manager.hasLoadedModels(agent.id)) {
        final cached = manager.cachedModelsOf(agent.id);
        if (cached.isNotEmpty) {
          final effortsMap = manager.cachedEffortsOf(agent.id);
          final wildcardEfforts = effortsMap['*'] ?? const [];
          final seen = <String>{};
          final merged = <OrchestratorModelOption>[];
          for (final opt in cached) {
            if (opt.id.isEmpty || !seen.add(opt.id.toLowerCase())) continue;
            final modelEfforts = effortsMap[opt.id] ?? wildcardEfforts;
            merged.add(
              OrchestratorModelOption(
                id: opt.id,
                label: opt.label,
                description: opt.description,
                efforts: [for (final e in modelEfforts) e.id],
              ),
            );
          }
          if (agent.id == widget.selectedAgentId &&
              widget.selectedModelId.isNotEmpty &&
              seen.add(widget.selectedModelId.toLowerCase())) {
            final existing = agent.models
                .where((m) => m.id == widget.selectedModelId)
                .firstOrNull;
            merged.add(
              existing ??
                  OrchestratorModelOption(
                    id: widget.selectedModelId,
                    label: widget.selectedModelId,
                  ),
            );
          }
          models = merged;
        }
      }
      if (models.isEmpty) continue;
      agents.add(
        OrchestratorAgentOption(
          id: agent.id,
          label: label,
          models: models,
          available: agent.available,
          source: agent.source,
        ),
      );
    }
    return agents;
  }

  Widget _buildTrigger(
    BuildContext context, {
    required bool effectiveEnabled,
    required bool hovered,
    required bool open,
    required String? modelLabel,
    required String? effortLabel,
  }) {
    final p = OrchestratorPalette.of(context);
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final lit = effectiveEnabled && (hovered || open);
    final fg = !effectiveEnabled
        ? p.textFaint
        : (style != null && lit
              ? p.textPrimary
              : (colors['dropdown.foreground'].a > 0
                    ? colors['dropdown.foreground']
                    : p.text));
    final chevronColor = !effectiveEnabled
        ? p.textFaint
        : open
        ? p.accent
        : hovered
        ? p.textPrimary
        : p.textMuted;
    final radius = BorderRadius.circular(6);
    final hasValue = modelLabel != null && modelLabel.isNotEmpty;

    return OpticalControlSurface(
      key: widget.fieldKey,
      tier: OpticalControlTier.row,
      borderRadius: radius,
      hovered: effectiveEnabled && hovered,
      selected: open,
      width: double.infinity,
      height: 26,
      padding: const EdgeInsets.only(left: 8, right: 6),
      fallbackDecoration: BoxDecoration(
        color: lit ? p.hoverBg : p.cardBg,
        borderRadius: radius,
        border: Border.all(
          color: open
              ? p.accent
              : lit
              ? p.borderStrong
              : p.border,
        ),
      ),
      child: Row(
        children: [
          _KernelBrandIcon(
            agentId: widget.selectedAgentId,
            iconBuilder: widget.selectedAgentIconBuilder,
            size: 13,
            color: effectiveEnabled ? p.textPrimary : p.textFaint,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: !hasValue
                ? Text(
                    widget.emptyHint ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textFaint, fontSize: 11.5),
                  )
                : effortLabel != null && effortLabel.isNotEmpty
                ? Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: modelLabel,
                          style: TextStyle(color: fg, fontSize: 11.5),
                        ),
                        TextSpan(
                          text: ' · $effortLabel',
                          style: TextStyle(
                            color: effectiveEnabled ? p.textMuted : p.textFaint,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : Text(
                    modelLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg, fontSize: 11.5),
                  ),
          ),
          const SizedBox(width: 4),
          Icon(Codicons.chevronDown, size: 12, color: chevronColor),
        ],
      ),
    );
  }

  Widget? _buildPluginNotice(
    BuildContext context,
    KernelPluginManager? manager,
    String pluginId,
  ) {
    if (manager == null || pluginId == 'claude-code') return null;
    if (manager.isLoadingModels(pluginId)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: AppColors.textFaint,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.l10n.modelPickerLoadingModels,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
              ),
            ),
          ],
        ),
      );
    }
    if (manager.modelLoadError(pluginId) case final error?
        when error.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.warning_amber_rounded,
                size: 13,
                color: AppColors.caution,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 11),
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: KernelPluginManager.currentChanges,
    builder: (context, _) => ListenableBuilder(
      listenable: Listenable.merge([
        ?ModelPickerRailOrderSetting.changes,
        ModelProviders.current,
        ?KernelPluginManager.current,
      ]),
      builder: (context, _) => _buildField(context),
    ),
  );

  Widget _buildField(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final l10n = context.l10n;
    final locale =
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
    final manager = KernelPluginManager.current;
    final agents = _resolvedAgents(manager, locale);
    final effectiveEnabled =
        widget.enabled && widget.onSelected != null && agents.isNotEmpty;

    final selectedAgent =
        agents.where((a) => a.id == widget.selectedAgentId).firstOrNull ??
        agents.firstOrNull;
    final selectedModel = selectedAgent?.models
        .where((m) => m.id == widget.selectedModelId)
        .firstOrNull;

    final String? displayModelLabel;
    if (selectedModel != null) {
      final pluginRef = parsePluginModelRef(selectedModel.id);
      displayModelLabel =
          (pluginRef != null && pluginRef.modelId == pluginDefaultModelId)
          ? (selectedAgent?.label ?? selectedModel.label)
          : selectedModel.label;
    } else if (widget.selectedModelId.trim().isNotEmpty) {
      displayModelLabel = widget.selectedModelId.trim();
    } else {
      displayModelLabel = null;
    }
    final displayEffortLabel = widget.selectedEffort.trim().isEmpty
        ? null
        : formatOrchestratorEffortLabel(widget.selectedEffort);

    if (!effectiveEnabled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.label,
            style: TextStyle(color: p.textFaint, fontSize: 10.5),
          ),
          const SizedBox(height: 3),
          _buildTrigger(
            context,
            effectiveEnabled: false,
            hovered: false,
            open: false,
            modelLabel: displayModelLabel,
            effortLabel: displayEffortLabel,
          ),
        ],
      );
    }

    // Order left rails according to user's saved ModelPickerRailOrderSetting.
    final savedRailOrder = ModelPickerRailOrderSetting.current();
    if (_optimisticRailOrder != null &&
        (listEquals(savedRailOrder, _optimisticRailOrder) ||
            (_savedOrderAtReorder != null &&
                !listEquals(savedRailOrder, _savedOrderAtReorder)))) {
      _optimisticRailOrder = null;
      _savedOrderAtReorder = null;
    }
    final railOrder = _optimisticRailOrder ?? savedRailOrder;
    var railItems = <ComposerPickerRailItem>[
      for (final agent in agents)
        ComposerPickerRailItem(
          id: agent.id,
          label: agent.label,
          icon: Icons.hub_outlined,
          iconBuilder: _railIconBuilder(agent.id, manager),
        ),
    ];
    if (railOrder.isNotEmpty && railItems.length >= 2) {
      final byId = {for (final item in railItems) item.id: item};
      final seen = <String>{};
      railItems = [
        for (final orderId in railOrder)
          if (byId[_fromOrderId(orderId)] case final item?
              when seen.add(item.id))
            item,
        for (final item in railItems)
          if (seen.add(item.id)) item,
      ];
    }

    final hasRail = railItems.length >= 2;
    final railIds = {for (final item in railItems) item.id};
    final activeRailId = railIds.contains(widget.selectedAgentId)
        ? widget.selectedAgentId
        : railItems.first.id;
    final viewedRailId = _menuOpen && railIds.contains(_viewedRailId)
        ? _viewedRailId!
        : activeRailId;
    final searchingAll = hasRail && _searchQuery.trim().isNotEmpty;

    final agentById = {for (final a in agents) a.id: a};
    final agentHasEfforts = {
      for (final a in agents) a.id: a.models.any((m) => m.efforts.isNotEmpty),
    };
    final entriesByEncodedId = <String, _PickerModelEntry>{};

    List<KernelOption> buildOptionsForAgent(
      OrchestratorAgentOption agent, {
      required bool includeGroup,
    }) {
      final fallbackIcon = _railIconBuilder(agent.id, manager);
      final pluginGroup = agent.id == 'claude-code'
          ? null
          : KernelOptionGroup(
              pluginGroupId(agent.id),
              agent.label,
              iconBuilder: fallbackIcon,
            );
      final out = <KernelOption>[];
      for (final model in agent.models) {
        final encodedId = _encodeId(agent.id, model.id);
        entriesByEncodedId[encodedId] = _PickerModelEntry(
          agentId: agent.id,
          model: model,
        );
        KernelOptionGroup? group;
        if (includeGroup) {
          if (agent.id == 'claude-code') {
            final groupId = model.groupId.isNotEmpty
                ? model.groupId
                : (parseModelRef(model.id)?.provider ?? builtinProviderId);
            final groupLabel = model.groupLabel.isNotEmpty
                ? model.groupLabel
                : (groupId == builtinProviderId ? 'Claude Code' : groupId);
            group = KernelOptionGroup(
              groupId,
              groupLabel,
              iconBuilder: (size, color) =>
                  ProviderIcon(groupId, size: size, color: color),
            );
          } else {
            group = pluginGroup;
          }
        }
        out.add(
          KernelOption(
            encodedId,
            model.label,
            Icons.bolt_rounded,
            model.description,
            iconBuilder: _modelIconBuilder(
              agent.id,
              model,
              manager,
              fallbackIcon,
            ),
            group: group,
          ),
        );
      }
      return out;
    }

    final List<KernelOption> paneOptions;
    final bool alwaysShowGroups;
    final Widget? headerNotice;

    if (searchingAll) {
      paneOptions = [
        for (final item in railItems)
          if (agentById[item.id] case final agent?)
            ...buildOptionsForAgent(agent, includeGroup: true),
      ];
      alwaysShowGroups = paneOptions.any((o) => o.group != null);
      headerNotice = null;
    } else if (viewedRailId == 'claude-code') {
      final claudeAgent = agentById['claude-code'] ?? agents.first;
      paneOptions = buildOptionsForAgent(claudeAgent, includeGroup: true);
      alwaysShowGroups = paneOptions.any(
        (o) => o.group != null && o.group!.id != builtinProviderId,
      );
      headerNotice = null;
    } else {
      final agent = agentById[viewedRailId] ?? agents.first;
      paneOptions = buildOptionsForAgent(agent, includeGroup: false);
      alwaysShowGroups = false;
      headerNotice = _buildPluginNotice(context, manager, agent.id);
    }

    final selectedEncodedId = _encodeId(
      selectedAgent?.id ?? widget.selectedAgentId,
      selectedModel?.id ?? widget.selectedModelId,
    );
    final selectedKernelOption =
        paneOptions.where((o) => o.id == selectedEncodedId).firstOrNull ??
        KernelOption(
          selectedEncodedId,
          displayModelLabel ?? '',
          Icons.bolt_rounded,
          '',
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label,
          style: TextStyle(color: p.textFaint, fontSize: 10.5),
        ),
        const SizedBox(height: 3),
        ComposerPicker(
          options: paneOptions,
          selected: selectedKernelOption,
          describes: false,
          menuWidth: 340,
          railWidth: 180,
          menuPlacement: const (
            side: FloatingSide.bottom,
            align: FloatingAlign.start,
          ),
          searchPlaceholder: l10n.modelsSearch,
          onQueryChanged: hasRail
              ? (query) {
                  if (_searchQuery == query) return;
                  setState(() => _searchQuery = query);
                }
              : null,
          alwaysShowGroups: alwaysShowGroups,
          headerNotice: headerNotice,
          railItems: hasRail ? railItems : const [],
          activeRailId: hasRail ? activeRailId : null,
          viewedRailId: hasRail ? viewedRailId : null,
          onRailViewed: hasRail
              ? (id) {
                  if (_viewedRailId == id && _searchQuery.isEmpty) return;
                  setState(() {
                    _viewedRailId = id;
                    _searchQuery = '';
                  });
                  _maybeRefreshPlugin(id);
                }
              : null,
          onRailReordered: hasRail
              ? (visibleIds) {
                  final saved = ModelPickerRailOrderSetting.current();
                  final mapped = [for (final id in visibleIds) _toOrderId(id)];
                  final merged = ModelPickerRailOrderSetting.merge(
                    _optimisticRailOrder ?? saved,
                    mapped,
                  );
                  setState(() {
                    _optimisticRailOrder = merged;
                    _savedOrderAtReorder = saved;
                  });
                  ModelPickerRailOrderSetting.write?.call(merged);
                }
              : null,
          settingsOf: (option) {
            final entry = entriesByEncodedId[option.id];
            if (entry == null) return const [];
            return _settingsForOption(
              entry,
              agentHasEfforts[entry.agentId] ?? false,
            );
          },
          onMenuOpenChanged: (open) {
            if (_menuOpen != open) {
              _menuOpen = open;
              widget.onMenuVisibilityChanged(open);
            }
            if (hasRail) {
              setState(() {
                _viewedRailId = open ? activeRailId : null;
                _searchQuery = '';
              });
            } else {
              if (!open) _viewedRailId = null;
              _searchQuery = '';
            }
            if (open) _maybeRefreshPlugin(activeRailId);
          },
          tapRegionGroupId: widget.tapRegionGroupId,
          triggerBuilder: (context, hovered, open) => _buildTrigger(
            context,
            effectiveEnabled: true,
            hovered: hovered,
            open: open,
            modelLabel: displayModelLabel,
            effortLabel: displayEffortLabel,
          ),
          onSelected: (option) {
            final entry = entriesByEncodedId[option.id];
            if (entry == null) return;
            widget.onSelected?.call(entry.agentId, entry.model.id, null);
          },
        ),
      ],
    );
  }

  List<ModelSettingChoice> _settingsForOption(
    _PickerModelEntry entry,
    bool agentHasAnyEffortMetadata,
  ) {
    final isCurrent =
        entry.agentId == widget.selectedAgentId &&
        entry.model.id == widget.selectedModelId;
    final currentEffort = isCurrent ? widget.selectedEffort.trim() : '';

    final List<String> rawEfforts;
    if (entry.model.efforts.isNotEmpty) {
      rawEfforts = entry.model.efforts;
    } else if (widget.includeDefaultEffort && !agentHasAnyEffortMetadata) {
      rawEfforts = defaultOrchestratorEffortOptions;
    } else {
      rawEfforts = const [];
    }

    final seen = <String>{};
    final options = <KernelOption>[];
    if (widget.includeDefaultEffort &&
        (rawEfforts.isNotEmpty || currentEffort.isNotEmpty)) {
      seen.add('');
      options.add(
        const KernelOption('', '默认', Icons.auto_awesome_rounded, ''),
      );
    }
    for (final raw in rawEfforts) {
      final id = raw.trim();
      if (id.isEmpty || !seen.add(id.toLowerCase())) continue;
      options.add(
        KernelOption(
          id,
          formatOrchestratorEffortLabel(id),
          Icons.bolt_rounded,
          '',
        ),
      );
    }
    if (currentEffort.isNotEmpty && seen.add(currentEffort.toLowerCase())) {
      options.add(
        KernelOption(
          currentEffort,
          formatOrchestratorEffortLabel(currentEffort),
          Icons.bolt_rounded,
          '',
        ),
      );
    }
    if (options.isEmpty) return const [];

    final KernelOption? selectedOpt;
    if (!isCurrent) {
      selectedOpt = null;
    } else if (currentEffort.isEmpty && widget.includeDefaultEffort) {
      selectedOpt = options.firstWhere((o) => o.id.isEmpty);
    } else {
      selectedOpt = options
          .where((o) => o.id.toLowerCase() == currentEffort.toLowerCase())
          .firstOrNull;
    }

    return [
      ModelSettingChoice(
        kind: KernelChoiceKind.effort,
        options: options,
        selected: selectedOpt,
        onSelected: (effortOpt) =>
            widget.onSelected?.call(entry.agentId, entry.model.id, effortOpt.id),
      ),
    ];
  }
}

class _FloatMenuOption<T> {
  const _FloatMenuOption({
    required this.value,
    required this.label,
    this.icon,
  });

  final T value;
  final String label;
  final Widget? icon;
}

class _FloatSelectField<T> extends StatefulWidget {
  const _FloatSelectField({
    this.fieldKey,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    required this.onMenuVisibilityChanged,
    this.leading,
    this.enabled = true,
    this.emptyHint,
  });

  final Key? fieldKey;
  final String label;
  final T? value;
  final List<_FloatMenuOption<T>> options;
  final ValueChanged<T?>? onChanged;
  final ValueChanged<bool> onMenuVisibilityChanged;
  final Widget? leading;
  final bool enabled;
  final String? emptyHint;

  @override
  State<_FloatSelectField<T>> createState() => _FloatSelectFieldState<T>();
}

class _FloatSelectFieldState<T> extends State<_FloatSelectField<T>> {
  final GlobalKey _triggerKey = GlobalKey();
  bool _hover = false;
  bool _openMenu = false;

  bool get _effectiveEnabled =>
      widget.enabled && widget.options.isNotEmpty && widget.onChanged != null;

  @override
  void deactivate() {
    _hover = false;
    _openMenu = false;
    super.deactivate();
  }

  void _open() {
    if (!_effectiveEnabled) return;
    final box = _triggerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    setState(() => _openMenu = true);
    widget.onMenuVisibilityChanged(true);
    unawaited(
      showIdeMenu(
        context,
        anchor: box.localToGlobal(Offset.zero) & box.size,
        secondary: true,
        speedSearch: widget.options.length > 6,
        entries: [
          for (final opt in widget.options)
            IdeMenuAction(
              opt.label,
              icon: opt.icon,
              checked: opt.value == widget.value,
              onSelected: () => widget.onChanged?.call(opt.value),
            ),
        ],
      ).whenComplete(() {
        widget.onMenuVisibilityChanged(false);
        if (mounted) setState(() => _openMenu = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final effectiveEnabled = _effectiveEnabled;
    final currentOpt = widget.options
        .where((opt) => opt.value == widget.value)
        .firstOrNull;
    final displayText = currentOpt?.label ?? widget.emptyHint ?? '';
    final lit = effectiveEnabled && (_hover || _openMenu);
    final fg = !effectiveEnabled
        ? p.textFaint
        : (style != null && lit
              ? p.textPrimary
              : (colors['dropdown.foreground'].a > 0
                    ? colors['dropdown.foreground']
                    : p.text));
    final chevronColor = !effectiveEnabled
        ? p.textFaint
        : _openMenu
        ? p.accent
        : _hover
        ? p.textPrimary
        : p.textMuted;
    final radius = BorderRadius.circular(6);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.label,
          style: TextStyle(color: p.textFaint, fontSize: 10.5),
        ),
        const SizedBox(height: 3),
        MouseRegion(
          cursor: effectiveEnabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: (_) {
            if (!_hover) setState(() => _hover = true);
          },
          onExit: (_) {
            if (_hover) setState(() => _hover = false);
          },
          child: GestureDetector(
            key: widget.fieldKey,
            behavior: HitTestBehavior.opaque,
            onTap: effectiveEnabled ? _open : null,
            child: OpticalControlSurface(
              key: _triggerKey,
              tier: OpticalControlTier.row,
              borderRadius: radius,
              hovered: effectiveEnabled && _hover,
              selected: _openMenu,
              width: double.infinity,
              height: 26,
              padding: const EdgeInsets.only(left: 8, right: 6),
              fallbackDecoration: BoxDecoration(
                color: lit ? p.hoverBg : p.cardBg,
                borderRadius: radius,
                border: Border.all(
                  color: _openMenu
                      ? p.accent
                      : lit
                      ? p.borderStrong
                      : p.border,
                ),
              ),
              child: Row(
                children: [
                  if (widget.leading case final leading?) ...[
                    leading,
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      displayText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: currentOpt == null ? p.textFaint : fg,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Codicons.chevronDown, size: 12, color: chevronColor),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Borderless bottom-right zoom percentage indicator + center-reset button
/// floating unobtrusively over [OrchestratorInfiniteCanvas].
class _CanvasZoomControls extends StatelessWidget {
  const _CanvasZoomControls({
    required this.scale,
    required this.onReset,
  });

  final double scale;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final p = OrchestratorPalette.of(context);
    final percent = '${(scale * 100).round()}%';

    return Row(
      key: const ValueKey('canvas-zoom-controls'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          percent,
          key: const ValueKey('canvas-zoom-percent'),
          style: TextStyle(
            color: p.textFaint,
            fontSize: 11,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 10),
        HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) => GestureDetector(
            key: const ValueKey('canvas-zoom-reset-btn'),
            behavior: HitTestBehavior.opaque,
            onTap: onReset,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.filter_center_focus_rounded,
                    size: 12,
                    color: hovered ? p.textPrimary : p.textMuted,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    '复位',
                    style: TextStyle(
                      color: hovered ? p.textPrimary : p.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
