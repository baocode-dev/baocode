import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, mapEquals, setEquals, visibleForTesting;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/widgets/agent_message_block.dart'
    show ChatKernelAvatar, ChatKernelScope;
import '../../chat/widgets/edge_fade_mask.dart';
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import '../../l10n/l10n.dart';
import '../../models/model_provider.dart' show parseModelRef;
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/thickness_border.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../orchestrator_board.dart';

bool _isCoordinatorName(String name) {
  final n = name.trim().toLowerCase();
  return n == 'coordinator' || n == '指挥官' || n == 'leader' || n == '主控';
}

String? _resolveKernelId({required String agent, required String model}) {
  final m = model.trim();
  final a = agent.trim();
  if (m.isNotEmpty) {
    if (parsePluginModelRef(m) case final pluginRef?) {
      return pluginRef.pluginId;
    }
    if (parseModelRef(m) != null) {
      return m;
    }
  }
  if (a.isNotEmpty && canonicalOrchestratorAgentId(a) != 'claude-code') {
    return a;
  }
  if (m.isNotEmpty &&
      m.toLowerCase() != 'default' &&
      m.toLowerCase() != 'inherit') {
    return m;
  }
  return a.isNotEmpty ? a : null;
}

/// Cardinal attachment port on a graph node card.
enum _PortSide {
  top,
  right,
  bottom,
  left;

  Offset pointOn(Rect rect, {double alongOffset = 0.0}) => switch (this) {
    top => Offset(rect.center.dx + alongOffset, rect.top),
    right => Offset(rect.right, rect.center.dy + alongOffset),
    bottom => Offset(rect.center.dx + alongOffset, rect.bottom),
    left => Offset(rect.left, rect.center.dy + alongOffset),
  };

  Offset get normal => switch (this) {
    top => const Offset(0, -1),
    right => const Offset(1, 0),
    bottom => const Offset(0, 1),
    left => const Offset(-1, 0),
  };
}

/// Whether a member node belongs to the live active tier (Tier 1) rather than
/// the historical/archived tier (Tier 2).
///
/// Crucially, `working` and non-paused `waiting` both classify as active so
/// routine `working <-> waiting` transitions never alter topology membership or
/// trigger full layout recomputation.
bool _isActiveMemberView(OrchestratorMemberView? member) {
  if (member == null) return false;
  if (member.status == OrchestratorLiveStatus.killed) return false;
  if (member.status == OrchestratorLiveStatus.working) return true;
  if (member.status == OrchestratorLiveStatus.waiting && !member.paused) {
    return true;
  }
  if (member.failure != null && member.failure!.trim().isNotEmpty) {
    return true;
  }
  return false;
}

/// Interactive multi-scale topology graph for the Orchestrator side panel's
/// `总览` tab.
///
/// Features:
/// - Tiered smart layout across 1..300+ agents: coordinator anchored at top
///   center, active cluster immediately beneath, and aspect-balanced grids for
///   medium/large historical archives (eliminating ultra-wide 3x100 ribbons).
/// - Automatic active focus when active agents coexist with large history,
///   paired with a compact glass toggle (`活跃` / `全部`) and `总览` / `复位`
///   camera controls.
/// - Non-tangling port routing with port spreading, bounded arches, lane
///   dispersion, density-aware background edge attenuation, and instant
///   hover spotlighting.
class OrchestratorGraphView extends StatefulWidget {
  const OrchestratorGraphView({
    super.key,
    required this.snapshot,
    this.onTapNode,
    this.coordinatorAgent,
    this.coordinatorModel,
    this.coordinatorEffort,
    this.coordinatorStreaming = false,
    this.fillHeight = false,
    this.boardKey,
  });

  final OrchestratorSnapshot snapshot;
  final ValueChanged<String>? onTapNode;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;
  final bool coordinatorStreaming;

  /// When true (e.g. inside the full-height right side panel), lets the graph
  /// canvas expand to occupy all available vertical space instead of capping
  /// at [_preferredCanvasHeight].
  final bool fillHeight;

  /// Optional identity key for the hosting board/runtime; changing it resets
  /// manual camera pans, drag offsets, and scope filter overrides.
  final Object? boardKey;

  /// Incremented when full graph layout runs; exposed for regression tests.
  @visibleForTesting
  static int debugLayoutComputeCount = 0;

  /// Current hovered node canonical id; exposed for stale-hover cleanup tests.
  @visibleForTesting
  static String? debugHoveredNodeFor(State state) =>
      (state as _OrchestratorGraphViewState)._hoveredNodeNotifier.value;

  /// Current laid-out node rectangles in scene space.
  @visibleForTesting
  static Map<String, Rect> debugNodeRectsFor(State state) => Map.unmodifiable(
    (state as _OrchestratorGraphViewState)._cachedLayout?.rects ?? const {},
  );

  /// Whether the canvas is currently showing only the active tier.
  @visibleForTesting
  static bool debugIsActiveOnlyFor(State state) =>
      (state as _OrchestratorGraphViewState)._lastEffectiveActiveOnly;

  /// Current default focus scale (applied when camera is identity).
  @visibleForTesting
  static double debugFitScaleFor(State state) =>
      (state as _OrchestratorGraphViewState)._cachedLayout?.fitScale ?? 1.0;

  /// Scale required to fit the entire laid-out graph inside the viewport.
  @visibleForTesting
  static double debugOverviewScaleFor(State state) =>
      (state as _OrchestratorGraphViewState)._cachedLayout?.overviewFitScale ??
      1.0;

  /// Bounding rects of all prepared edges in scene space.
  @visibleForTesting
  static List<Rect> debugPreparedEdgeBoundsFor(State state) => [
    for (final pe
        in (state as _OrchestratorGraphViewState)
                ._cachedLayout
                ?.preparedEdges ??
            const <_PreparedEdge>[])
      pe.bounds,
  ];

  /// Number of prepared edges in the current view.
  @visibleForTesting
  static int debugPreparedEdgeCountFor(State state) =>
      (state as _OrchestratorGraphViewState)
          ._cachedLayout
          ?.preparedEdges
          .length ??
      0;

  /// Current camera transform matrix; exposed for camera reset regression tests.
  @visibleForTesting
  static Matrix4 debugCameraMatrixFor(State state) =>
      (state as _OrchestratorGraphViewState)._camera.value.clone();

  /// Current localized archive section divider label painted on canvas.
  @visibleForTesting
  static String? debugArchiveDividerLabelFor(State state) =>
      (state as _OrchestratorGraphViewState)._lastArchiveDividerLabel;

  @override
  State<OrchestratorGraphView> createState() => _OrchestratorGraphViewState();
}

class _OrchestratorGraphViewState extends State<OrchestratorGraphView> {
  static const double _preferredCanvasHeight = 208.0;
  static const double _nodeWidth = 168.0;
  static const double _nodeHeight = 52.0;
  static const double _scenePad = 64.0;
  static const double _panMargin = 240.0;
  static const double _baseMinUserScale = 0.6;
  static const double _maxUserScale = 2.4;
  static const double _nodeCullMarginX = 48.0;
  static const double _nodeCullMarginY = 32.0;

  /// When at least one active worker exists AND historical workers exceed this
  /// threshold, default to the focused Active-only view until the user toggles.
  static const int _autoFocusHistoricalThreshold = 12;

  /// Minimum scale at which the full graph fits comfortably in one screen
  /// without triggering top/active-cluster smart focus.
  static const double _comfortableFullFitScale = 0.62;

  /// Readable default zoom when focusing on the top coordinator + active
  /// cluster of a large graph.
  static const double _largeGraphFocusScale = 0.85;

  static final ValueNotifier<Matrix4> _identityMatrix = ValueNotifier<Matrix4>(
    Matrix4.identity(),
  );

  static const Set<PointerDeviceKind> _nodeDragDevices = {
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  TransformationController _camera = TransformationController();
  final GlobalKey _viewportKey = GlobalKey();
  ValueNotifier<String?> _hoveredNodeNotifier = ValueNotifier<String?>(null);
  final ValueNotifier<int> _visibleNodesVersion = ValueNotifier<int>(0);
  late Listenable _edgesRepaint = Listenable.merge([
    _camera,
    _hoveredNodeNotifier,
  ]);
  final List<ChangeNotifier> _pendingDisposals = <ChangeNotifier>[];
  final _EdgeCountTextCache _edgeCountTextCache = _EdgeCountTextCache();

  final Map<String, Offset> _dragOffsets = <String, Offset>{};
  int _dragRevision = 0;
  String? _draggingNodeCanonical;
  Offset? _dragStartScenePos;
  Offset _dragInitialOffset = Offset.zero;
  Matrix4 _lastFitMatrix = Matrix4.identity();
  Size _lastViewportSize = Size.zero;

  /// Explicit user choice for Active-only (`true`) vs All (`false`), or `null`
  /// to follow automatic multi-scale focus.
  bool? _userActiveOnlyOverride;
  bool _hasResolvedInitialScope = false;
  bool _lastEffectiveActiveOnly = false;
  String? _lastArchiveDividerLabel;

  _GraphModel? _cachedModel;
  OrchestratorSnapshot? _cachedSnapshot;
  List<OrchestratorBoardMessage>? _cachedMessagesRef;
  List<OrchestratorEdge>? _cachedEdgesRef;
  int _nextTopologyKey = 1;
  int _nextEdgesKey = 1;

  // Two-tier layout cache: base placement (depends on topology + scope +
  // viewport) and drag-shifted geometry + prepared edges.
  int _cachedBaseTopologyKey = -1;
  bool _cachedBaseActiveOnly = false;
  Size? _cachedBaseViewport;
  _GraphBaseLayout? _cachedBaseLayout;

  int _cachedLayoutTopologyKey = -1;
  int _cachedLayoutEdgesKey = -1;
  bool _cachedLayoutActiveOnly = false;
  Size? _cachedLayoutViewport;
  int _cachedLayoutDragRevision = -1;
  _GraphLayout? _cachedLayout;

  // Viewport-culled mounted node canonical IDs (updated on camera pan/zoom
  // ONLY when the visible set actually changes).
  List<String> _visibleNodeCanonicals = const <String>[];

  void _scheduleDispose(ChangeNotifier old) {
    _pendingDisposals.add(old);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingDisposals.remove(old)) {
        old.dispose();
      }
    });
  }

  /// Build-safe camera reset: swaps in a fresh identity controller instead of
  /// mutating the mounted controller's `.value` synchronously during
  /// `didUpdateWidget` / `build` (which would notify child listeners such as
  /// `InteractiveViewer` / `ValueListenableBuilder` mid-build).
  void _replaceCameraController({bool clearHover = false}) {
    final oldCamera = _camera;
    oldCamera.removeListener(_onCameraChanged);
    _camera = TransformationController();
    _camera.addListener(_onCameraChanged);
    _scheduleDispose(oldCamera);

    if (clearHover && _hoveredNodeNotifier.value != null) {
      final oldHover = _hoveredNodeNotifier;
      _hoveredNodeNotifier = ValueNotifier<String?>(null);
      _scheduleDispose(oldHover);
    }

    _edgesRepaint = Listenable.merge([_camera, _hoveredNodeNotifier]);
  }

  @override
  void initState() {
    super.initState();
    _camera.addListener(_onCameraChanged);
  }

  @override
  void didUpdateWidget(covariant OrchestratorGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.boardKey, widget.boardKey)) {
      _userActiveOnlyOverride = null;
      _hasResolvedInitialScope = false;
      _dragOffsets.clear();
      _draggingNodeCanonical = null;
      _dragStartScenePos = null;
      _dragInitialOffset = Offset.zero;
      _dragRevision += 1;
      _replaceCameraController(clearHover: true);
    }
  }

  @override
  void dispose() {
    _camera.removeListener(_onCameraChanged);
    _camera.dispose();
    _hoveredNodeNotifier.dispose();
    for (final old in _pendingDisposals) {
      old.dispose();
    }
    _pendingDisposals.clear();
    _visibleNodesVersion.dispose();
    _edgeCountTextCache.dispose();
    super.dispose();
  }

  bool _resolveActiveOnly(_GraphModel model) {
    if (model.activeWorkerCount == 0 || model.historicalWorkerCount == 0) {
      return false;
    }
    if (_userActiveOnlyOverride case final explicit?) {
      return explicit;
    }
    return model.historicalWorkerCount >= _autoFocusHistoricalThreshold;
  }

  void _setActiveOnly(bool activeOnly) {
    if (_lastEffectiveActiveOnly == activeOnly &&
        _userActiveOnlyOverride == activeOnly) {
      return;
    }
    setState(() {
      _userActiveOnlyOverride = activeOnly;
      _lastEffectiveActiveOnly = activeOnly;
      _hasResolvedInitialScope = true;
      _replaceCameraController(clearHover: true);
    });
  }

  void _onCameraChanged() {
    final model = _cachedModel;
    final layout = _cachedLayout;
    final viewport = _lastViewportSize;
    if (model == null || layout == null || viewport == Size.zero) return;
    final next = _computeVisibleNodeCanonicals(layout, viewport);
    if (!listEquals(next, _visibleNodeCanonicals)) {
      _visibleNodeCanonicals = next;
      final hovered = _hoveredNodeNotifier.value;
      if (hovered != null && !next.contains(hovered)) {
        _hoveredNodeNotifier.value = null;
      }
      _visibleNodesVersion.value += 1;
    }
  }

  List<String> _computeVisibleNodeCanonicals(
    _GraphLayout layout,
    Size viewport,
  ) {
    final sorted = layout.sortedNodesByX;
    if (sorted.isEmpty) return const <String>[];

    final visRect = _computeVisibleSceneRect(
      _camera.value,
      layout.fitMatrix,
      viewport,
    );
    if (visRect == null) {
      return [for (final entry in sorted) entry.id];
    }

    final minLeft = visRect.left - _nodeCullMarginX;
    final maxRight = visRect.right + _nodeCullMarginX;
    final minTop = visRect.top - _nodeCullMarginY;
    final maxBottom = visRect.bottom + _nodeCullMarginY;

    final minCenterX = minLeft - _nodeWidth * 0.5;
    final maxCenterX = maxRight + _nodeWidth * 0.5;
    var lo = 0;
    var hi = sorted.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sorted[mid].cx < minCenterX) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    final result = <String>[];
    var draggingIncluded = false;
    final dragging = _draggingNodeCanonical;
    for (var i = lo; i < sorted.length; i++) {
      final entry = sorted[i];
      if (entry.cx > maxCenterX) break;
      final r = entry.rect;
      if (r.right >= minLeft &&
          r.left <= maxRight &&
          r.bottom >= minTop &&
          r.top <= maxBottom) {
        result.add(entry.id);
        if (entry.id == dragging) draggingIncluded = true;
      }
    }
    if (dragging != null &&
        !draggingIncluded &&
        layout.rects.containsKey(dragging)) {
      result.add(dragging);
    }
    return result;
  }

  double _minUserScaleFor(_GraphLayout layout) {
    if (layout.fitScale <= 0) return _baseMinUserScale;
    final overviewRatio = layout.overviewFitScale / layout.fitScale;
    return math.min(_baseMinUserScale, overviewRatio * 0.92).clamp(0.12, 0.6);
  }

  void _zoomBy(double factor) {
    final layout = _cachedLayout;
    if (_lastViewportSize == Size.zero || layout == null) return;
    final minScale = _minUserScaleFor(layout);
    final current = _camera.value;
    final oldScale = current.getMaxScaleOnAxis().clamp(minScale, _maxUserScale);
    final nextScale = (oldScale * factor).clamp(minScale, _maxUserScale);
    if ((nextScale - oldScale).abs() < 0.001) return;
    final cx = _lastViewportSize.width / 2;
    final cy = _lastViewportSize.height / 2;
    final oldTx = current.storage[12];
    final oldTy = current.storage[13];
    final worldX = (cx - oldTx) / oldScale;
    final worldY = (cy - oldTy) / oldScale;
    _camera.value =
        Matrix4.translationValues(
          cx - worldX * nextScale,
          cy - worldY * nextScale,
          0,
        ) *
        Matrix4.diagonal3Values(nextScale, nextScale, nextScale);
  }

  bool _isNearOverviewCamera(Matrix4 cam, _GraphLayout layout) {
    final target = layout.overviewCameraMatrix;
    return (cam.getMaxScaleOnAxis() - target.getMaxScaleOnAxis()).abs() <
            0.025 &&
        (cam.storage[12] - target.storage[12]).abs() < 4.0 &&
        (cam.storage[13] - target.storage[13]).abs() < 4.0;
  }

  void _toggleOverviewFit(_GraphLayout layout) {
    if (_isNearOverviewCamera(_camera.value, layout)) {
      _camera.value = Matrix4.identity();
    } else {
      _camera.value = layout.overviewCameraMatrix.clone();
    }
  }

  void _resetView() {
    _camera.value = Matrix4.identity();
    if (_dragOffsets.isNotEmpty || _draggingNodeCanonical != null) {
      setState(() {
        _dragOffsets.clear();
        _draggingNodeCanonical = null;
        _dragStartScenePos = null;
        _dragInitialOffset = Offset.zero;
        _dragRevision += 1;
      });
    }
  }

  Offset? _globalToScene(Offset globalPosition) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final combined = _camera.value * _lastFitMatrix;
    if (combined.determinant().abs() < 1e-9) return null;
    final inv = Matrix4.inverted(combined);
    return MatrixUtils.transformPoint(inv, box.globalToLocal(globalPosition));
  }

  void _onNodePanStart(String canonicalId, DragStartDetails details) {
    final scene = _globalToScene(details.globalPosition);
    setState(() {
      _draggingNodeCanonical = canonicalId;
      _dragStartScenePos = scene;
      _dragInitialOffset = _dragOffsets[canonicalId] ?? Offset.zero;
    });
  }

  void _onNodePanUpdate(String canonicalId, DragUpdateDetails details) {
    final currentScene = _globalToScene(details.globalPosition);
    if (_draggingNodeCanonical == canonicalId &&
        _dragStartScenePos != null &&
        currentScene != null) {
      final next = _dragInitialOffset + (currentScene - _dragStartScenePos!);
      if (next != _dragOffsets[canonicalId]) {
        setState(() {
          _dragOffsets[canonicalId] = next;
          _dragRevision += 1;
        });
      }
      return;
    }
    if (details.delta == Offset.zero) return;
    final scale = (_camera.value * _lastFitMatrix).getMaxScaleOnAxis().clamp(
      0.15,
      4.0,
    );
    setState(() {
      final prev = _dragOffsets[canonicalId] ?? Offset.zero;
      _dragOffsets[canonicalId] = prev + details.delta / scale;
      _dragRevision += 1;
    });
  }

  void _onNodePanEnd(String canonicalId) {
    if (_draggingNodeCanonical != canonicalId) return;
    setState(() {
      _draggingNodeCanonical = null;
      _dragStartScenePos = null;
      _dragInitialOffset = Offset.zero;
    });
  }

  static String _canonicalOf(String raw) =>
      _isCoordinatorName(raw) ? 'coordinator' : raw.trim().toLowerCase();

  static bool _sameMessages(
    List<OrchestratorBoardMessage>? a,
    List<OrchestratorBoardMessage> b,
  ) {
    if (a == null) return false;
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    if (a.isEmpty) return true;
    if (a.first != b.first || a.last != b.last) return false;
    return listEquals(a, b);
  }

  static bool _sameEdges(List<OrchestratorEdge>? a, List<OrchestratorEdge> b) {
    if (a == null) return false;
    if (identical(a, b)) return true;
    return listEquals(a, b);
  }

  static bool _sameStringPairSets(
    Set<(String, String)> a,
    Set<(String, String)> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final pair in a) {
      if (!b.contains(pair)) return false;
    }
    return true;
  }

  _GraphModel _getModel() {
    final snapshot = widget.snapshot;
    final cached = _cachedModel;
    if (cached != null && identical(_cachedSnapshot, snapshot)) {
      return cached;
    }

    // Fast path: messages and edges did not change (e.g. live streaming ticks
    // or `working <-> waiting` transitions). Refresh only member view
    // attachments while preserving `topologyKey` / `edgesKey` whenever the
    // node set and active-tier membership are unchanged.
    if (cached != null &&
        _sameMessages(_cachedMessagesRef, snapshot.messages) &&
        _sameEdges(_cachedEdgesRef, snapshot.edges)) {
      final membersByCanonical = <String, OrchestratorMemberView>{};
      for (final m in snapshot.members) {
        membersByCanonical[m.name.toLowerCase()] = m;
      }
      final existingCanonicals = cached.nodeByCanonical.keys;
      var nodeSetChanged = false;
      for (final m in snapshot.members) {
        final canon = m.name.toLowerCase();
        final shouldExist =
            m.status != OrchestratorLiveStatus.killed ||
            cached.activePosters.contains(canon);
        if (shouldExist != cached.nodeByCanonical.containsKey(canon)) {
          nodeSetChanged = true;
          break;
        }
      }
      if (!nodeSetChanged) {
        for (final n in cached.nodes) {
          if (n.isCoordinator || cached.activePosters.contains(n.canonicalId)) {
            continue;
          }
          final m = membersByCanonical[n.canonicalId];
          if (m == null || m.status == OrchestratorLiveStatus.killed) {
            nodeSetChanged = true;
            break;
          }
        }
      }
      if (!nodeSetChanged &&
          snapshot.members.isNotEmpty &&
          !existingCanonicals.contains('coordinator')) {
        nodeSetChanged = true;
      }
      if (!nodeSetChanged) {
        var activeTierChanged = false;
        var activeWorkerCount = 0;
        var historicalWorkerCount = 0;
        final updatedActiveWorkerIds = <String>{};
        final updatedNodes = <_GraphNodeData>[];
        for (final n in cached.nodes) {
          final member = membersByCanonical[n.canonicalId];
          final isActive = n.isCoordinator || _isActiveMemberView(member);
          if (!n.isCoordinator) {
            if (isActive) {
              activeWorkerCount += 1;
              updatedActiveWorkerIds.add(n.canonicalId);
            } else {
              historicalWorkerCount += 1;
            }
          }
          if (isActive != n.isActiveTier) {
            activeTierChanged = true;
          }
          updatedNodes.add(
            _GraphNodeData(
              id: n.id,
              canonicalId: n.canonicalId,
              displayName: n.displayName,
              isCoordinator: n.isCoordinator,
              isActiveTier: isActive,
              member: member,
              allBroadcastCount: n.allBroadcastCount,
              postsCount: n.postsCount,
              lastPostSeq: member?.lastPostSeq ?? n.lastPostSeq,
              orderIndex: n.orderIndex,
            ),
          );
        }
        final updatedByCanonical = <String, _GraphNodeData>{
          for (final n in updatedNodes) n.canonicalId: n,
        };
        final refreshed = _GraphModel(
          nodes: updatedNodes,
          nodeByCanonical: updatedByCanonical,
          edges: cached.edges,
          topologyDirectPairs: cached.topologyDirectPairs,
          activePosters: cached.activePosters,
          activeWorkerIds: activeTierChanged
              ? Set.unmodifiable(updatedActiveWorkerIds)
              : cached.activeWorkerIds,
          activeWorkerCount: activeWorkerCount,
          historicalWorkerCount: historicalWorkerCount,
          topologyKey: activeTierChanged
              ? _nextTopologyKey++
              : cached.topologyKey,
          edgesKey: cached.edgesKey,
        );
        _cachedModel = refreshed;
        _cachedSnapshot = snapshot;
        return refreshed;
      }
    }

    final built = _buildModel(previous: cached);
    _cachedModel = built;
    _cachedSnapshot = snapshot;
    _cachedMessagesRef = snapshot.messages;
    _cachedEdgesRef = snapshot.edges;
    return built;
  }

  _GraphModel _buildModel({_GraphModel? previous}) {
    final snapshot = widget.snapshot;
    final messages = snapshot.messages;

    final membersByCanonical = <String, OrchestratorMemberView>{};
    for (final m in snapshot.members) {
      membersByCanonical[m.name.toLowerCase()] = m;
    }

    final nodeIds = <String>[];
    final seen = <String>{};

    void addNode(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      final isCoord = _isCoordinatorName(trimmed);
      final canon = isCoord ? 'coordinator' : trimmed.toLowerCase();
      if (seen.add(canon)) {
        nodeIds.add(isCoord ? 'coordinator' : trimmed);
      }
    }

    final activePosters = <String>{};
    final msgParticipantOrder = <String>[];
    var coordReferenced = snapshot.members.isNotEmpty;
    final liveAllBroadcasts = <String, int>{};
    final livePostCounts = <String, int>{};
    final liveLastPostSeq = <String, int>{};

    for (final m in messages) {
      final fromLower = m.from.toLowerCase();
      activePosters.add(fromLower);
      final fromIsCoord = _isCoordinatorName(m.from);
      if (fromIsCoord) coordReferenced = true;
      if (!isOrchestratorSystemName(m.from)) {
        msgParticipantOrder.add(m.from);
      }
      final fromC = fromIsCoord ? 'coordinator' : m.from.trim().toLowerCase();
      if (m.seq > (liveLastPostSeq[fromC] ?? 0)) {
        liveLastPostSeq[fromC] = m.seq;
      }
      for (final target in m.mentions) {
        final targetLower = target.toLowerCase();
        activePosters.add(targetLower);
        if (_isCoordinatorName(target)) coordReferenced = true;
        msgParticipantOrder.add(target);
        final targetC = _canonicalOf(target);
        if (m.seq > (liveLastPostSeq[targetC] ?? 0)) {
          liveLastPostSeq[targetC] = m.seq;
        }
      }
      livePostCounts[fromC] = (livePostCounts[fromC] ?? 0) + 1;
      if (m.isAll) {
        liveAllBroadcasts[fromC] = (liveAllBroadcasts[fromC] ?? 0) + 1;
      }
    }
    if (!coordReferenced) {
      for (final e in snapshot.edges) {
        if (_isCoordinatorName(e.from) || _isCoordinatorName(e.to)) {
          coordReferenced = true;
          break;
        }
      }
    }

    if (coordReferenced) {
      addNode('coordinator');
    }
    for (final m in snapshot.members) {
      if (m.status != OrchestratorLiveStatus.killed ||
          activePosters.contains(m.name.toLowerCase())) {
        addNode(m.name);
      }
    }
    for (final raw in msgParticipantOrder) {
      addNode(raw);
    }
    for (final e in snapshot.edges) {
      if (!isOrchestratorSystemName(e.from)) {
        addNode(e.from);
      }
      addNode(e.to);
    }

    final idByCanonical = <String, String>{
      for (final id in nodeIds) _canonicalOf(id): id,
    };

    Map<(String, String), _MutableEdge> collectFullEdges() {
      final map = <(String, String), _MutableEdge>{};
      if (snapshot.edges.isNotEmpty) {
        for (final e in snapshot.edges) {
          final fromC = _canonicalOf(e.from);
          final toC = _canonicalOf(e.to);
          if (fromC == toC ||
              !idByCanonical.containsKey(fromC) ||
              !idByCanonical.containsKey(toC)) {
            continue;
          }
          final entry = map.putIfAbsent((
            fromC,
            toC,
          ), () => _MutableEdge(fromC, toC));
          entry.directCount += e.directCount;
          entry.viaAllCount += e.viaAllCount;
        }
      } else {
        for (final m in messages) {
          final fromC = _canonicalOf(m.from);
          if (!idByCanonical.containsKey(fromC)) continue;
          final directTargets = <String>{};
          for (final t in m.mentions) {
            final toC = _canonicalOf(t);
            if (toC == fromC || !idByCanonical.containsKey(toC)) continue;
            directTargets.add(toC);
            final entry = map.putIfAbsent((
              fromC,
              toC,
            ), () => _MutableEdge(fromC, toC));
            entry.directCount += 1;
          }
          if (m.isAll && !m.isDone) {
            final targets = m.broadcastTargets != null
                ? <String>[
                    if (fromC != 'coordinator') 'coordinator',
                    for (final bt in m.broadcastTargets!) _canonicalOf(bt),
                  ]
                : idByCanonical.keys;
            for (final otherC in targets) {
              if (otherC == fromC ||
                  directTargets.contains(otherC) ||
                  !idByCanonical.containsKey(otherC)) {
                continue;
              }
              final entry = map.putIfAbsent((
                fromC,
                otherC,
              ), () => _MutableEdge(fromC, otherC));
              entry.viaAllCount += 1;
            }
          }
        }
      }
      return map;
    }

    final fullEdgeMap = collectFullEdges();
    final topologyDirectPairs = <(String, String)>{
      for (final e in fullEdgeMap.values)
        if (e.directCount > 0) (e.from, e.to),
    };

    var activeWorkerCount = 0;
    var historicalWorkerCount = 0;
    final activeWorkerIds = <String>{};
    final nodes = <_GraphNodeData>[];
    for (var i = 0; i < nodeIds.length; i++) {
      final id = nodeIds[i];
      final canon = _canonicalOf(id);
      final isCoord = _isCoordinatorName(id);
      final member = membersByCanonical[canon];
      final isActive = isCoord || _isActiveMemberView(member);
      if (!isCoord) {
        if (isActive) {
          activeWorkerCount += 1;
          activeWorkerIds.add(canon);
        } else {
          historicalWorkerCount += 1;
        }
      }
      nodes.add(
        _GraphNodeData(
          id: id,
          canonicalId: canon,
          displayName: isCoord ? '指挥官' : id,
          isCoordinator: isCoord,
          isActiveTier: isActive,
          member: member,
          allBroadcastCount: liveAllBroadcasts[canon] ?? 0,
          postsCount: livePostCounts[canon] ?? 0,
          lastPostSeq: math.max(
            member?.lastPostSeq ?? 0,
            liveLastPostSeq[canon] ?? 0,
          ),
          orderIndex: i,
        ),
      );
    }
    final nodeByCanonical = <String, _GraphNodeData>{
      for (final n in nodes) n.canonicalId: n,
    };

    final edges = <_GraphEdgeData>[
      for (final e in fullEdgeMap.values)
        if (e.directCount > 0 || e.viaAllCount > 0)
          _GraphEdgeData(
            fromCanonical: e.from,
            toCanonical: e.to,
            directCount: e.directCount,
            viaAllCount: e.viaAllCount,
          ),
    ];

    final int topologyKey;
    if (previous != null &&
        previous.nodes.length == nodes.length &&
        _sameNodeOrderAndTier(previous.nodes, nodes) &&
        _sameStringPairSets(
          previous.topologyDirectPairs,
          topologyDirectPairs,
        )) {
      topologyKey = previous.topologyKey;
    } else {
      topologyKey = _nextTopologyKey++;
    }

    final int edgesKey;
    if (previous != null && listEquals(previous.edges, edges)) {
      edgesKey = previous.edgesKey;
    } else {
      edgesKey = _nextEdgesKey++;
    }

    return _GraphModel(
      nodes: nodes,
      nodeByCanonical: nodeByCanonical,
      edges: edges,
      topologyDirectPairs: topologyDirectPairs,
      activePosters: activePosters,
      activeWorkerIds:
          previous != null &&
              setEquals(previous.activeWorkerIds, activeWorkerIds)
          ? previous.activeWorkerIds
          : Set.unmodifiable(activeWorkerIds),
      activeWorkerCount: activeWorkerCount,
      historicalWorkerCount: historicalWorkerCount,
      topologyKey: topologyKey,
      edgesKey: edgesKey,
    );
  }

  static bool _sameNodeOrderAndTier(
    List<_GraphNodeData> a,
    List<_GraphNodeData> b,
  ) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].canonicalId != b[i].canonicalId ||
          a[i].isActiveTier != b[i].isActiveTier) {
        return false;
      }
    }
    return true;
  }

  _GraphLayout _getLayout(
    _GraphModel model,
    Size viewport, {
    required bool activeOnly,
  }) {
    final cached = _cachedLayout;
    if (cached != null &&
        _cachedLayoutTopologyKey == model.topologyKey &&
        _cachedLayoutEdgesKey == model.edgesKey &&
        _cachedLayoutActiveOnly == activeOnly &&
        _cachedLayoutViewport == viewport &&
        _cachedLayoutDragRevision == _dragRevision) {
      return cached;
    }
    final built = _computeLayout(model, viewport, activeOnly: activeOnly);
    _cachedLayoutTopologyKey = model.topologyKey;
    _cachedLayoutEdgesKey = model.edgesKey;
    _cachedLayoutActiveOnly = activeOnly;
    _cachedLayoutViewport = viewport;
    _cachedLayoutDragRevision = _dragRevision;
    _cachedLayout = built;
    return built;
  }

  _GraphBaseLayout _getBaseLayout(
    _GraphModel model,
    Size viewport, {
    required bool activeOnly,
  }) {
    final cached = _cachedBaseLayout;
    if (cached != null &&
        _cachedBaseTopologyKey == model.topologyKey &&
        _cachedBaseActiveOnly == activeOnly &&
        _cachedBaseViewport == viewport) {
      return cached;
    }
    final built = _computeBaseLayout(model, viewport, activeOnly: activeOnly);
    _cachedBaseTopologyKey = model.topologyKey;
    _cachedBaseActiveOnly = activeOnly;
    _cachedBaseViewport = viewport;
    _cachedBaseLayout = built;
    return built;
  }

  /// Orders [group] so directly communicating peer workers sit adjacent while
  /// prioritizing recency (when [newestFirst] is true) so recent batches sit
  /// closest to the active core cluster.
  List<_GraphNodeData> _orderByPeerAffinity(
    List<_GraphNodeData> group,
    _GraphModel model, {
    required bool newestFirst,
  }) {
    if (group.length <= 2) return List<_GraphNodeData>.of(group);

    final byId = <String, _GraphNodeData>{
      for (final n in group) n.canonicalId: n,
    };
    final adj = <String, Map<String, int>>{};
    for (final e in model.edges) {
      if (e.directCount <= 0) continue;
      if (!byId.containsKey(e.fromCanonical) ||
          !byId.containsKey(e.toCanonical)) {
        continue;
      }
      final w = e.directCount;
      final mA = adj[e.fromCanonical] ??= <String, int>{};
      mA[e.toCanonical] = (mA[e.toCanonical] ?? 0) + w;
      final mB = adj[e.toCanonical] ??= <String, int>{};
      mB[e.fromCanonical] = (mB[e.fromCanonical] ?? 0) + w;
    }

    int compareRecency(_GraphNodeData a, _GraphNodeData b) {
      if (newestFirst) {
        final byPost = b.lastPostSeq.compareTo(a.lastPostSeq);
        if (byPost != 0) return byPost;
        return b.orderIndex.compareTo(a.orderIndex);
      }
      return a.orderIndex.compareTo(b.orderIndex);
    }

    // Fast path when no direct peer-to-peer links exist inside this tier.
    if (adj.isEmpty) {
      final copy = List<_GraphNodeData>.of(group)..sort(compareRecency);
      return copy;
    }

    // Extract connected components over direct peer links.
    final visited = <String>{};
    final components =
        <({int keyPost, int keyOrder, List<_GraphNodeData> nodes})>[];

    for (final seed in group) {
      if (!visited.add(seed.canonicalId)) continue;
      final members = <_GraphNodeData>[];
      final queue = <String>[seed.canonicalId];
      for (var qi = 0; qi < queue.length; qi++) {
        final cur = queue[qi];
        final node = byId[cur]!;
        members.add(node);
        final neighbors = adj[cur];
        if (neighbors != null) {
          for (final next in neighbors.keys) {
            if (visited.add(next)) {
              queue.add(next);
            }
          }
        }
      }

      // Order nodes inside each multi-node component using a greedy maximum-
      // weight neighbor chain so heavily chatting pairs land side-by-side.
      members.sort(compareRecency);
      final ordered = members.length <= 2
          ? members
          : _orderComponentGreedy(members, adj, compareRecency);

      var keyPost = ordered.first.lastPostSeq;
      var keyOrder = ordered.first.orderIndex;
      for (final n in ordered) {
        if (newestFirst) {
          if (n.lastPostSeq > keyPost) keyPost = n.lastPostSeq;
          if (n.orderIndex > keyOrder) keyOrder = n.orderIndex;
        } else {
          if (n.orderIndex < keyOrder) keyOrder = n.orderIndex;
        }
      }
      components.add((keyPost: keyPost, keyOrder: keyOrder, nodes: ordered));
    }

    components.sort((a, b) {
      if (newestFirst) {
        final byPost = b.keyPost.compareTo(a.keyPost);
        if (byPost != 0) return byPost;
        return b.keyOrder.compareTo(a.keyOrder);
      }
      return a.keyOrder.compareTo(b.keyOrder);
    });

    return [for (final c in components) ...c.nodes];
  }

  List<_GraphNodeData> _orderComponentGreedy(
    List<_GraphNodeData> members,
    Map<String, Map<String, int>> adj,
    Comparator<_GraphNodeData> tieBreak,
  ) {
    final remaining = <String, _GraphNodeData>{
      for (final m in members) m.canonicalId: m,
    };
    final result = <_GraphNodeData>[];
    var current = members.first;
    result.add(current);
    remaining.remove(current.canonicalId);

    while (remaining.isNotEmpty) {
      final neighbors = adj[current.canonicalId];
      _GraphNodeData? best;
      var bestWeight = -1;
      if (neighbors != null) {
        for (final entry in neighbors.entries) {
          final cand = remaining[entry.key];
          if (cand == null) continue;
          if (entry.value > bestWeight ||
              (entry.value == bestWeight &&
                  best != null &&
                  tieBreak(cand, best) < 0)) {
            best = cand;
            bestWeight = entry.value;
          }
        }
      }
      if (best == null) {
        for (final cand in remaining.values) {
          if (best == null || tieBreak(cand, best) < 0) {
            best = cand;
          }
        }
      }
      current = best!;
      result.add(current);
      remaining.remove(current.canonicalId);
    }
    return result;
  }

  /// Picks balanced column count for [count] cards so the grid's aspect ratio
  /// harmonizes with [viewport] instead of forming ultra-wide ribbons.
  int _pickBalancedColumns({
    required int count,
    required Size viewport,
    required double colGap,
    required double rowGap,
    required bool isSmallTier,
  }) {
    if (count <= 1) return 1;
    final cellW = _nodeWidth + colGap;
    final cellH = _nodeHeight + rowGap;

    if (isSmallTier && count <= 10) {
      final padX = viewport.width < 420 ? 18.0 : 28.0;
      final availW = math.max(180.0, viewport.width - padX * 2);
      final availH = math.max(140.0, viewport.height - 120.0);
      final maxCols = math.min(count, 4);
      var bestCols = math.min(count, 2);
      var bestScore = double.negativeInfinity;

      for (var c = 1; c <= maxCols; c++) {
        if (count >= 2 && c == 1 && availW >= _nodeWidth * 1.6) continue;
        final rows = (count / c).ceil();
        final gridW = c * _nodeWidth + math.max(0, c - 1) * colGap;
        final gridH = rows * _nodeHeight + math.max(0, rows - 1) * rowGap;
        final scale = math.min(1.0, math.min(availW / gridW, availH / gridH));
        // Favor high readability scale first, then avoid tall skinny stacks or
        // awkward single-item trailing rows when scales are nearly tied.
        final rem = count % c;
        final balanceBonus = rem == 0 ? 0.04 : (rem == 1 && c >= 3 ? -0.02 : 0);
        final compactnessBonus = rows <= 3 ? 0.03 : 0.0;
        final score = scale + balanceBonus + compactnessBonus;
        if (score > bestScore) {
          bestScore = score;
          bestCols = c;
        }
      }
      return bestCols;
    }

    final rawAspect = viewport.width / math.max(1.0, viewport.height);
    // Keep medium/large grids balanced (accounting for the coordinator +
    // active tiers stacked above) so neither ultra-wide ribbons nor tall
    // narrow 2-column strips occur.
    final targetAspect = rawAspect.clamp(1.26, 1.56);
    final ideal = math.sqrt(count * targetAspect * (cellH / cellW));
    final minCols = (count >= 9 && viewport.width >= 400) ? 3 : 2;
    return ideal.round().clamp(minCols, math.min(count, 14));
  }

  _GraphBaseLayout _computeBaseLayout(
    _GraphModel model,
    Size viewport, {
    required bool activeOnly,
  }) {
    final allNodes = model.nodes;
    if (allNodes.isEmpty) {
      return _GraphBaseLayout(
        baseRects: const {},
        contentW: 0,
        contentH: 0,
        fitMatrix: Matrix4.identity(),
        fitScale: 1.0,
        overviewFitMatrix: Matrix4.identity(),
        overviewFitScale: 1.0,
        tx: 0,
        ty: 0,
        isLeftToRight: false,
        sectionDivider: null,
      );
    }

    final coord = allNodes.where((n) => n.isCoordinator).firstOrNull;
    final activeWorkers = <_GraphNodeData>[
      for (final n in allNodes)
        if (!n.isCoordinator && n.isActiveTier) n,
    ];
    final historicalWorkers = <_GraphNodeData>[
      for (final n in allNodes)
        if (!n.isCoordinator && !n.isActiveTier) n,
    ];

    final visibleHistorical = activeOnly
        ? const <_GraphNodeData>[]
        : historicalWorkers;
    final totalVisibleWorkers = activeWorkers.length + visibleHistorical.length;

    // Compact wide-short canvas (e.g. bounded dock strip with <= 6 workers):
    // preserve crisp left-to-right stage flow so cards stay near 100% scale.
    final useLeftToRight =
        totalVisibleWorkers <= 6 &&
        viewport.height < 260.0 &&
        viewport.width / math.max(1.0, viewport.height) >= 1.65;

    if (useLeftToRight) {
      return _computeCompactLeftToRightBaseLayout(
        model: model,
        coord: coord,
        workers: [...activeWorkers, ...visibleHistorical],
        viewport: viewport,
      );
    }

    return _computeTopDownTieredBaseLayout(
      model: model,
      coord: coord,
      activeWorkers: activeWorkers,
      historicalWorkers: visibleHistorical,
      viewport: viewport,
    );
  }

  _GraphBaseLayout _computeCompactLeftToRightBaseLayout({
    required _GraphModel model,
    required _GraphNodeData? coord,
    required List<_GraphNodeData> workers,
    required Size viewport,
  }) {
    final (:primary, :downstream) = _splitPeerSinks(workers, model);
    final columns = <List<_GraphNodeData>>[
      if (coord != null) [coord],
      if (primary.isNotEmpty) ..._chunkSmallColumns(primary, maxPerCol: 3),
      if (downstream.isNotEmpty)
        ..._chunkSmallColumns(downstream, maxPerCol: 3),
    ];

    final colGap = columns.length <= 2 ? 78.0 : 58.0;
    final maxRows = columns.fold<int>(1, (acc, c) => math.max(acc, c.length));
    final rowGap = maxRows <= 2 ? 24.0 : 16.0;

    final colHeights = [
      for (final col in columns)
        col.length * _nodeHeight + math.max(0, col.length - 1) * rowGap,
    ];
    final contentH = colHeights.fold<double>(_nodeHeight, math.max);

    final baseRects = <String, Rect>{};
    for (var colIdx = 0; colIdx < columns.length; colIdx++) {
      final col = columns[colIdx];
      final x = _scenePad + colIdx * (_nodeWidth + colGap);
      var y = _scenePad + (contentH - colHeights[colIdx]) / 2;
      for (final node in col) {
        baseRects[node.canonicalId] = Rect.fromLTWH(
          x,
          y,
          _nodeWidth,
          _nodeHeight,
        );
        y += _nodeHeight + rowGap;
      }
    }

    return _finalizeBaseLayout(
      baseRects: baseRects,
      focusIds: baseRects.keys,
      viewport: viewport,
      isLeftToRight: true,
      sectionDivider: null,
    );
  }

  ({List<_GraphNodeData> primary, List<_GraphNodeData> downstream})
  _splitPeerSinks(List<_GraphNodeData> workers, _GraphModel model) {
    if (workers.length < 3 || workers.length > 8) {
      return (primary: workers, downstream: const []);
    }
    final workerSet = {for (final w in workers) w.canonicalId};
    final peerInbound = <String, Set<String>>{};
    final peerOutbound = <String, Set<String>>{};
    for (final (from, to) in model.topologyDirectPairs) {
      if (!workerSet.contains(from) || !workerSet.contains(to)) continue;
      (peerOutbound[from] ??= <String>{}).add(to);
      (peerInbound[to] ??= <String>{}).add(from);
    }
    final primary = <_GraphNodeData>[];
    final downstream = <_GraphNodeData>[];
    for (final w in workers) {
      final inPeers = peerInbound[w.canonicalId] ?? const <String>{};
      final outPeers = peerOutbound[w.canonicalId] ?? const <String>{};
      if (inPeers.isNotEmpty && outPeers.isEmpty) {
        downstream.add(w);
      } else {
        primary.add(w);
      }
    }
    if (primary.isEmpty) {
      return (primary: downstream, downstream: const []);
    }
    return (primary: primary, downstream: downstream);
  }

  List<List<_GraphNodeData>> _chunkSmallColumns(
    List<_GraphNodeData> items, {
    required int maxPerCol,
  }) {
    if (items.length <= maxPerCol) return [items];
    final colCount = (items.length / maxPerCol).ceil();
    final perCol = (items.length / colCount).ceil();
    return [
      for (var i = 0; i < items.length; i += perCol)
        items.sublist(i, math.min(i + perCol, items.length)),
    ];
  }

  _GraphBaseLayout _computeTopDownTieredBaseLayout({
    required _GraphModel model,
    required _GraphNodeData? coord,
    required List<_GraphNodeData> activeWorkers,
    required List<_GraphNodeData> historicalWorkers,
    required Size viewport,
  }) {
    final totalWorkers = activeWorkers.length + historicalWorkers.length;
    final colGap = totalWorkers <= 12 ? 28.0 : 26.0;
    final rowGap = totalWorkers <= 12 ? 30.0 : 32.0;
    const coordGap = 48.0;
    const subTierGap = 44.0;
    const archiveSectionGap = 62.0;

    // Order active workers by peer affinity; order historical archive newest-
    // first with peer affinity clustering so recent batches sit closest to top.
    final orderedActive = _orderByPeerAffinity(
      activeWorkers,
      model,
      newestFirst: false,
    );
    final orderedHistorical = _orderByPeerAffinity(
      historicalWorkers,
      model,
      newestFirst: true,
    );

    // For small active teams (<= 8 workers), keep pure downstream peer sinks
    // in a clean sub-row below primary workers so handoff flow reads top-down.
    final activeSplit = _splitPeerSinks(orderedActive, model);
    final hasSmallActiveSplit = activeSplit.downstream.isNotEmpty;

    final activePrimaryCols = activeSplit.primary.isEmpty
        ? 0
        : _pickBalancedColumns(
            count: activeSplit.primary.length,
            viewport: viewport,
            colGap: colGap,
            rowGap: rowGap,
            isSmallTier: activeSplit.primary.length <= 10,
          );
    final activeDownstreamCols = activeSplit.downstream.isEmpty
        ? 0
        : _pickBalancedColumns(
            count: activeSplit.downstream.length,
            viewport: viewport,
            colGap: colGap,
            rowGap: rowGap,
            isSmallTier: true,
          );

    // When only historical nodes exist and the count is small (<= 8), also
    // honor peer-sink sub-layering so small completed teams keep crisp flow.
    final historicalSplit = orderedActive.isEmpty
        ? _splitPeerSinks(orderedHistorical, model)
        : (primary: orderedHistorical, downstream: const <_GraphNodeData>[]);

    final histPrimaryCols = historicalSplit.primary.isEmpty
        ? 0
        : _pickBalancedColumns(
            count: historicalSplit.primary.length,
            viewport: viewport,
            colGap: colGap,
            rowGap: rowGap,
            isSmallTier: historicalSplit.primary.length <= 10,
          );
    final histDownstreamCols = historicalSplit.downstream.isEmpty
        ? 0
        : _pickBalancedColumns(
            count: historicalSplit.downstream.length,
            viewport: viewport,
            colGap: colGap,
            rowGap: rowGap,
            isSmallTier: true,
          );

    final maxCols = [
      1,
      activePrimaryCols,
      activeDownstreamCols,
      histPrimaryCols,
      histDownstreamCols,
    ].reduce(math.max);

    final fullGridWidth =
        maxCols * _nodeWidth + math.max(0, maxCols - 1) * colGap;
    final centerX = _scenePad + fullGridWidth / 2;

    final baseRects = <String, Rect>{};
    var cursorY = _scenePad;

    // Tier 0: Coordinator anchored dead-center at top.
    if (coord != null) {
      baseRects[coord.canonicalId] = Rect.fromLTWH(
        centerX - _nodeWidth / 2,
        cursorY,
        _nodeWidth,
        _nodeHeight,
      );
      cursorY += _nodeHeight + coordGap;
    }

    double placeGrid({
      required List<_GraphNodeData> items,
      required int cols,
      required double startY,
      required bool centerPartialRows,
    }) {
      if (items.isEmpty || cols <= 0) return startY;
      final rowCount = (items.length / cols).ceil();
      final blockWidth = cols * _nodeWidth + math.max(0, cols - 1) * colGap;
      final blockLeft = centerX - blockWidth / 2;
      var y = startY;
      for (var r = 0; r < rowCount; r++) {
        final startIdx = r * cols;
        final endIdx = math.min(startIdx + cols, items.length);
        final rowLen = endIdx - startIdx;
        final rowWidth = rowLen * _nodeWidth + math.max(0, rowLen - 1) * colGap;
        final rowLeft = centerPartialRows ? centerX - rowWidth / 2 : blockLeft;
        for (var c = 0; c < rowLen; c++) {
          final node = items[startIdx + c];
          baseRects[node.canonicalId] = Rect.fromLTWH(
            rowLeft + c * (_nodeWidth + colGap),
            y,
            _nodeWidth,
            _nodeHeight,
          );
        }
        y += _nodeHeight + (r < rowCount - 1 ? rowGap : 0);
      }
      return y;
    }

    // Tier 1: Active core cluster immediately beneath coordinator.
    if (orderedActive.isNotEmpty) {
      cursorY = placeGrid(
        items: activeSplit.primary,
        cols: activePrimaryCols,
        startY: cursorY,
        centerPartialRows: activeSplit.primary.length <= 12,
      );
      if (hasSmallActiveSplit) {
        cursorY += subTierGap;
        cursorY = placeGrid(
          items: activeSplit.downstream,
          cols: activeDownstreamCols,
          startY: cursorY,
          centerPartialRows: true,
        );
      }
    }

    // Optional subtle hairline section divider between Active and Historical.
    _SectionDivider? sectionDivider;
    if (orderedHistorical.isNotEmpty) {
      if (orderedActive.isNotEmpty) {
        final histBlockW =
            histPrimaryCols * _nodeWidth +
            math.max(0, histPrimaryCols - 1) * colGap;
        final divLeft = centerX - histBlockW / 2;
        sectionDivider = _SectionDivider(
          y: cursorY + archiveSectionGap * 0.52,
          left: divLeft,
          right: divLeft + histBlockW,
          count: orderedHistorical.length,
        );
        cursorY += archiveSectionGap;
      }

      cursorY = placeGrid(
        items: historicalSplit.primary,
        cols: histPrimaryCols,
        startY: cursorY,
        centerPartialRows: historicalSplit.primary.length <= 10,
      );
      if (historicalSplit.downstream.isNotEmpty) {
        cursorY += subTierGap;
        cursorY = placeGrid(
          items: historicalSplit.downstream,
          cols: histDownstreamCols,
          startY: cursorY,
          centerPartialRows: true,
        );
      }
    }

    // Focus set for initial camera framing: coordinator + active cluster when
    // active workers exist (otherwise coordinator + leading historical rows).
    final focusIds = <String>[
      if (coord != null) coord.canonicalId,
      if (orderedActive.isNotEmpty)
        ...orderedActive.take(12).map((n) => n.canonicalId)
      else
        ...orderedHistorical.take(8).map((n) => n.canonicalId),
    ];

    return _finalizeBaseLayout(
      baseRects: baseRects,
      focusIds: focusIds,
      viewport: viewport,
      isLeftToRight: false,
      sectionDivider: sectionDivider,
    );
  }

  _GraphBaseLayout _finalizeBaseLayout({
    required Map<String, Rect> baseRects,
    required Iterable<String> focusIds,
    required Size viewport,
    required bool isLeftToRight,
    required _SectionDivider? sectionDivider,
  }) {
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final rect in baseRects.values) {
      if (rect.left < minX) minX = rect.left;
      if (rect.top < minY) minY = rect.top;
      if (rect.right > maxX) maxX = rect.right;
      if (rect.bottom > maxY) maxY = rect.bottom;
    }

    final graphW = math.max(1.0, maxX - minX);
    final graphH = math.max(1.0, maxY - minY);
    final padX = math.min(
      viewport.width * 0.12,
      viewport.width < 420 ? 18.0 : 28.0,
    );
    final padY = math.min(
      viewport.height * 0.12,
      viewport.height < 180 ? 14.0 : 22.0,
    );
    final availW = math.max(16.0, viewport.width - padX * 2);
    final availH = math.max(16.0, viewport.height - padY * 2);

    final overviewFitScale = math
        .min(1.0, math.min(availW / graphW, availH / graphH))
        .clamp(0.14, 1.0);
    final graphCenterX = (minX + maxX) / 2;
    final graphCenterY = (minY + maxY) / 2;
    final overviewTx = viewport.width / 2 - graphCenterX * overviewFitScale;
    final overviewTy = viewport.height / 2 - graphCenterY * overviewFitScale;
    final overviewFitMatrix =
        Matrix4.translationValues(overviewTx, overviewTy, 0) *
        Matrix4.diagonal3Values(
          overviewFitScale,
          overviewFitScale,
          overviewFitScale,
        );

    final double fitScale;
    final double tx;
    final double ty;

    if (overviewFitScale >= _comfortableFullFitScale) {
      // Whole graph fits cleanly at a readable scale -> center the whole graph.
      fitScale = overviewFitScale;
      tx = overviewTx;
      ty = overviewTy;
    } else {
      // Large graph: frame the coordinator + active core cluster at a crisp,
      // readable scale anchored near the top so users immediately see live
      // agents and the start of the graph instead of landing in empty space.
      var focusMinX = double.infinity;
      var focusMinY = double.infinity;
      var focusMaxX = double.negativeInfinity;
      var focusMaxY = double.negativeInfinity;
      for (final id in focusIds) {
        final r = baseRects[id];
        if (r == null) continue;
        if (r.left < focusMinX) focusMinX = r.left;
        if (r.top < focusMinY) focusMinY = r.top;
        if (r.right > focusMaxX) focusMaxX = r.right;
        if (r.bottom > focusMaxY) focusMaxY = r.bottom;
      }
      if (!focusMinX.isFinite) {
        focusMinX = minX;
        focusMinY = minY;
        focusMaxX = maxX;
        focusMaxY = maxY;
      }
      final focusW = math.max(_nodeWidth, focusMaxX - focusMinX);
      final focusH = math.max(_nodeHeight, focusMaxY - focusMinY);
      final fitFocusScale = math.min(availW / focusW, availH / focusH);
      fitScale = fitFocusScale.clamp(
        _largeGraphFocusScale,
        math.max(_largeGraphFocusScale, 0.96),
      );
      final focusCenterX = (focusMinX + focusMaxX) / 2;
      tx = viewport.width / 2 - focusCenterX * fitScale;
      const topInset = 34.0;
      ty = topInset - focusMinY * fitScale;
    }

    final fitMatrix =
        Matrix4.translationValues(tx, ty, 0) *
        Matrix4.diagonal3Values(fitScale, fitScale, fitScale);

    return _GraphBaseLayout(
      baseRects: baseRects,
      contentW: graphW,
      contentH: graphH,
      fitMatrix: fitMatrix,
      fitScale: fitScale,
      overviewFitMatrix: overviewFitMatrix,
      overviewFitScale: overviewFitScale,
      tx: tx,
      ty: ty,
      isLeftToRight: isLeftToRight,
      sectionDivider: sectionDivider,
    );
  }

  _GraphLayout _computeLayout(
    _GraphModel model,
    Size viewport, {
    required bool activeOnly,
  }) {
    OrchestratorGraphView.debugLayoutComputeCount += 1;
    if (model.nodes.isEmpty) {
      return _GraphLayout(
        rects: const {},
        sortedNodesByX: const [],
        preparedEdges: const [],
        visibleEdges: const [],
        sceneSize: viewport,
        fitMatrix: Matrix4.identity(),
        fitScale: 1.0,
        overviewFitMatrix: Matrix4.identity(),
        overviewFitScale: 1.0,
        overviewCameraMatrix: Matrix4.identity(),
        boundaryMargin: const EdgeInsets.all(_panMargin),
        sectionDivider: null,
        hasActiveAndHistorical: false,
      );
    }

    final base = _getBaseLayout(model, viewport, activeOnly: activeOnly);

    final rects = <String, Rect>{};
    final sortedNodesByX = <_IndexedNodeRect>[];
    var rectMinX = double.infinity;
    var rectMinY = double.infinity;
    var rectMaxX = double.negativeInfinity;
    var rectMaxY = double.negativeInfinity;
    for (final entry in base.baseRects.entries) {
      final drag = _dragOffsets[entry.key] ?? Offset.zero;
      final rect = drag == Offset.zero ? entry.value : entry.value.shift(drag);
      rects[entry.key] = rect;
      sortedNodesByX.add(
        _IndexedNodeRect(
          id: entry.key,
          rect: rect,
          cx: rect.center.dx,
          cy: rect.center.dy,
        ),
      );
      if (rect.left < rectMinX) rectMinX = rect.left;
      if (rect.top < rectMinY) rectMinY = rect.top;
      if (rect.right > rectMaxX) rectMaxX = rect.right;
      if (rect.bottom > rectMaxY) rectMaxY = rect.bottom;
    }
    sortedNodesByX.sort((a, b) => a.cx.compareTo(b.cx));

    final sceneW = math.max(
      math.max(viewport.width, base.contentW + _scenePad * 2),
      rectMaxX + _scenePad,
    );
    final sceneH = math.max(
      math.max(viewport.height, base.contentH + _scenePad * 2),
      rectMaxY + _scenePad,
    );

    final boundLeft =
        math.min(0.0, base.tx + rectMinX * base.fitScale) - _panMargin;
    final boundTop =
        math.min(0.0, base.ty + rectMinY * base.fitScale) - _panMargin;
    final boundRight =
        math.max(viewport.width, base.tx + rectMaxX * base.fitScale) +
        _panMargin;
    final boundBottom =
        math.max(viewport.height, base.ty + rectMaxY * base.fitScale) +
        _panMargin;
    final boundaryMargin = EdgeInsets.fromLTRB(
      -boundLeft,
      -boundTop,
      boundRight - sceneW,
      boundBottom - sceneH,
    );

    // Filter edges to those whose endpoints are present in the current scope.
    final visibleEdges = <_GraphEdgeData>[
      for (final edge in model.edges)
        if (rects.containsKey(edge.fromCanonical) &&
            rects.containsKey(edge.toCanonical))
          edge,
    ];

    final preparedEdges = _prepareRoutedEdges(
      edges: visibleEdges,
      rects: rects,
      sortedNodesByX: sortedNodesByX,
      activeWorkerIds: model.activeWorkerIds,
      isLeftToRight: base.isLeftToRight,
    );

    // Camera matrix that maps `fitMatrix` cleanly onto `overviewFitMatrix`:
    // overviewCamera * fitMatrix == overviewFitMatrix.
    final sRatio = base.fitScale > 1e-6
        ? base.overviewFitScale / base.fitScale
        : 1.0;
    final ovTx = base.overviewFitMatrix.storage[12] - base.tx * sRatio;
    final ovTy = base.overviewFitMatrix.storage[13] - base.ty * sRatio;
    final overviewCameraMatrix =
        Matrix4.translationValues(ovTx, ovTy, 0) *
        Matrix4.diagonal3Values(sRatio, sRatio, sRatio);

    return _GraphLayout(
      rects: rects,
      sortedNodesByX: sortedNodesByX,
      preparedEdges: preparedEdges,
      visibleEdges: visibleEdges,
      sceneSize: Size(sceneW, sceneH),
      fitMatrix: base.fitMatrix,
      fitScale: base.fitScale,
      overviewFitMatrix: base.overviewFitMatrix,
      overviewFitScale: base.overviewFitScale,
      overviewCameraMatrix: overviewCameraMatrix,
      boundaryMargin: boundaryMargin,
      sectionDivider: base.sectionDivider,
      hasActiveAndHistorical:
          !activeOnly &&
          model.activeWorkerCount > 0 &&
          model.historicalWorkerCount > 0,
    );
  }

  /// Computes smart ports, fan-out port spreading, bounded arches, and lane
  /// separation for every edge in [edges].
  List<_PreparedEdge> _prepareRoutedEdges({
    required List<_GraphEdgeData> edges,
    required Map<String, Rect> rects,
    required List<_IndexedNodeRect> sortedNodesByX,
    required Set<String> activeWorkerIds,
    required bool isLeftToRight,
  }) {
    if (edges.isEmpty) return const [];

    final pairSet = <(String, String)>{
      for (final e in edges) (e.fromCanonical, e.toCanonical),
    };

    // Pass 1: choose smart ports per edge using spatial obstacle lookup.
    final chosenSides = <({_PortSide fromSide, _PortSide toSide})>[];
    final portBuckets = <(String, _PortSide), List<int>>{};
    final sameSideCorridors = <(_PortSide, int), List<int>>{};

    for (var i = 0; i < edges.length; i++) {
      final edge = edges[i];
      final src = rects[edge.fromCanonical]!;
      final dst = rects[edge.toCanonical]!;
      final sides = _pickSmartPortsIndexed(
        src,
        dst,
        sortedByX: sortedNodesByX,
        fromId: edge.fromCanonical,
        toId: edge.toCanonical,
        preferTopDown: !isLeftToRight,
        edgeIndex: i,
      );
      chosenSides.add(sides);
      (portBuckets[(edge.fromCanonical, sides.fromSide)] ??= <int>[]).add(i);
      (portBuckets[(edge.toCanonical, sides.toSide)] ??= <int>[]).add(i);

      if (sides.fromSide == sides.toSide) {
        final bandCoord =
            (sides.fromSide == _PortSide.top ||
                sides.fromSide == _PortSide.bottom)
            ? ((src.center.dy + dst.center.dy) * 0.5 / 48.0).round()
            : ((src.center.dx + dst.center.dx) * 0.5 / 96.0).round();
        (sameSideCorridors[(sides.fromSide, bandCoord)] ??= <int>[]).add(i);
      }
    }

    // Pass 2: compute fan-out anchor offsets along each node's port side so
    // high-degree nodes (especially Coordinator) spread cleanly without
    // tangling or collapsing onto one white dot.
    final fromOffsets = List<double>.filled(edges.length, 0.0);
    final toOffsets = List<double>.filled(edges.length, 0.0);

    for (final entry in portBuckets.entries) {
      final (nodeId, side) = entry.key;
      final indices = entry.value;
      if (indices.length <= 1) continue;

      final isHorizontalEdge =
          side == _PortSide.top || side == _PortSide.bottom;
      double otherCoordFor(int edgeIdx) {
        final e = edges[edgeIdx];
        final otherId = e.fromCanonical == nodeId
            ? e.toCanonical
            : e.fromCanonical;
        final otherRect = rects[otherId]!;
        return isHorizontalEdge ? otherRect.center.dx : otherRect.center.dy;
      }

      indices.sort((a, b) {
        final cmp = otherCoordFor(a).compareTo(otherCoordFor(b));
        if (cmp != 0) return cmp;
        return a.compareTo(b);
      });

      final count = indices.length;
      final maxSpan = isHorizontalEdge
          ? math.min(_nodeWidth * 0.66, (count - 1) * 14.0)
          : math.min(_nodeHeight * 0.52, (count - 1) * 9.0);
      for (var k = 0; k < count; k++) {
        final edgeIdx = indices[k];
        final t = (k / (count - 1)) - 0.5;
        final offset = t * maxSpan;
        final e = edges[edgeIdx];
        if (e.fromCanonical == nodeId &&
            chosenSides[edgeIdx].fromSide == side) {
          fromOffsets[edgeIdx] = offset;
        }
        if (e.toCanonical == nodeId && chosenSides[edgeIdx].toSide == side) {
          toOffsets[edgeIdx] = offset;
        }
      }
    }

    // Pass 3: rank same-side arches within each corridor by span so shorter
    // arches hug closer and longer arches nest cleanly above/outside them.
    final archLaneRank = List<int>.filled(edges.length, 0);
    for (final indices in sameSideCorridors.values) {
      if (indices.length <= 1) continue;
      double spanOf(int idx) {
        final e = edges[idx];
        return (rects[e.fromCanonical]!.center - rects[e.toCanonical]!.center)
            .distance;
      }

      indices.sort((a, b) {
        final cmp = spanOf(a).compareTo(spanOf(b));
        if (cmp != 0) return cmp;
        return a.compareTo(b);
      });
      for (var k = 0; k < indices.length; k++) {
        archLaneRank[indices[k]] = k;
      }
    }

    // Pass 4: materialize cubic Bézier curves and tight culling bounds.
    final prepared = <_PreparedEdge>[];
    for (var i = 0; i < edges.length; i++) {
      final edge = edges[i];
      final src = rects[edge.fromCanonical]!;
      final dst = rects[edge.toCanonical]!;
      final (:fromSide, :toSide) = chosenSides[i];

      const sourceRimOffset = 3.2;
      const targetRimOffset = 4.0;
      final sourceAnchor = fromSide.pointOn(src, alongOffset: fromOffsets[i]);
      final targetAnchor = toSide.pointOn(dst, alongOffset: toOffsets[i]);
      final start = sourceAnchor + fromSide.normal * sourceRimOffset;
      final tip = targetAnchor + toSide.normal * targetRimOffset;
      final chord = tip - start;
      final dist = chord.distance;
      if (dist < 2) continue;

      final sameSideArch = fromSide == toSide;
      final isBidirectional = pairSet.contains((
        edge.toCanonical,
        edge.fromCanonical,
      ));

      Offset c1;
      Offset c2;
      if (sameSideArch) {
        // Bounded sub-linear arch + corridor lane staggering: completely
        // eliminates 2000px sky-high arches and overlapping white bands.
        final laneStep = (archLaneRank[i] % 7) * 7.0;
        final baseArch = (24.0 + math.sqrt(dist) * 2.1 + laneStep).clamp(
          28.0,
          108.0,
        );
        final biShift = isBidirectional
            ? (edge.fromCanonical.compareTo(edge.toCanonical) < 0 ? 10.0 : -6.0)
            : 0.0;
        final span = (baseArch + biShift).clamp(24.0, 118.0);
        c1 = start + fromSide.normal * span;
        c2 = tip + toSide.normal * span;
      } else {
        final isVerticalFlow =
            (fromSide == _PortSide.bottom && toSide == _PortSide.top) ||
            (fromSide == _PortSide.top && toSide == _PortSide.bottom);
        final double handle;
        if (isVerticalFlow) {
          final dyAbs = (tip.dy - start.dy).abs();
          handle = math.min(math.max(12.0, dyAbs * 0.48), 96.0);
        } else {
          handle = (dist * 0.38).clamp(18.0, 88.0);
        }
        c1 = start + fromSide.normal * handle;
        c2 = tip + toSide.normal * handle;

        if (isBidirectional) {
          final u = chord / dist;
          final perp = Offset(-u.dy, u.dx);
          final laneOffset = (dist * 0.14).clamp(14.0, 24.0);
          c1 = c1 + perp * laneOffset;
          c2 = c2 + perp * laneOffset;
        }
      }

      final tangent = tip - c2;
      final fallback = -toSide.normal;
      final dir = tangent.distance > 0.001 ? tangent : fallback;
      final arrowAngle = math.atan2(dir.dy, dir.dx);
      const arrowSpread = 0.50;
      final arrowWing1 = Offset(
        -math.cos(arrowAngle - arrowSpread),
        -math.sin(arrowAngle - arrowSpread),
      );
      final arrowWing2 = Offset(
        -math.cos(arrowAngle + arrowSpread),
        -math.sin(arrowAngle + arrowSpread),
      );
      final mid = _cubicMidpoint(start, c1, c2, tip);
      final dashedOnly = edge.directCount == 0 && edge.viaAllCount > 0;
      final baseWeight = dashedOnly
          ? 1.1
          : 1.25 + math.min(edge.directCount - 1, 4) * 0.30;

      final touchesActive =
          activeWorkerIds.contains(edge.fromCanonical) ||
          activeWorkerIds.contains(edge.toCanonical);
      final isPeerEdge =
          edge.fromCanonical != 'coordinator' &&
          edge.toCanonical != 'coordinator';

      final bx0 = math.min(math.min(start.dx, tip.dx), math.min(c1.dx, c2.dx));
      final by0 = math.min(math.min(start.dy, tip.dy), math.min(c1.dy, c2.dy));
      final bx1 = math.max(math.max(start.dx, tip.dx), math.max(c1.dx, c2.dx));
      final by1 = math.max(math.max(start.dy, tip.dy), math.max(c1.dy, c2.dy));

      prepared.add(
        _PreparedEdge(
          edge: edge,
          sourceAnchor: sourceAnchor,
          targetAnchor: targetAnchor,
          start: start,
          tip: tip,
          c1: c1,
          c2: c2,
          mid: mid,
          arrowWing1: arrowWing1,
          arrowWing2: arrowWing2,
          dashedOnly: dashedOnly,
          baseWeight: baseWeight,
          touchesActive: touchesActive,
          isPeerEdge: isPeerEdge,
          distance: dist,
          bounds: Rect.fromLTRB(bx0 - 18, by0 - 18, bx1 + 18, by1 + 18),
        ),
      );
    }
    return prepared;
  }

  @override
  Widget build(BuildContext context) {
    final model = _getModel();
    final activeOnly = _resolveActiveOnly(model);
    if (_hasResolvedInitialScope && activeOnly != _lastEffectiveActiveOnly) {
      // Auto-flip between Active-only and All (e.g. crossing the historical
      // threshold or last active worker stopping): safely reset camera to
      // identity without notifying mounted listeners during build.
      _replaceCameraController(clearHover: true);
    }
    _hasResolvedInitialScope = true;
    _lastEffectiveActiveOnly = activeOnly;
    final showScopeToggle =
        model.activeWorkerCount > 0 && model.historicalWorkerCount > 0;
    final totalWorkerCount =
        model.activeWorkerCount + model.historicalWorkerCount;

    final l10n = context.l10n;
    if (model.nodes.isEmpty) {
      _lastArchiveDividerLabel = null;
    }
    final hovered = _hoveredNodeNotifier.value;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dotColor = AppColors.text.withValues(alpha: isDark ? 0.095 : 0.11);
    final accent = AppColors.accent;
    final edgeBase = AppColors.textMuted;
    final countFontSize = MediaQuery.textScalerOf(context).scale(9.5);

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        if ((outerConstraints.maxHeight.isFinite &&
                outerConstraints.maxHeight <= 0) ||
            (outerConstraints.maxWidth.isFinite &&
                outerConstraints.maxWidth <= 0)) {
          return const SizedBox.shrink();
        }
        final expandCanvas =
            widget.fillHeight && outerConstraints.maxHeight.isFinite;
        final double boundedCanvasHeight = outerConstraints.maxHeight.isFinite
            ? outerConstraints.maxHeight.clamp(0.0, _preferredCanvasHeight)
            : _preferredCanvasHeight;
        final effectiveOuterHeight = expandCanvas
            ? outerConstraints.maxHeight
            : boundedCanvasHeight;

        final Widget canvasChild = model.nodes.isEmpty
            ? Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _DotGridPainter(
                            camera: _identityMatrix,
                            fitMatrix: Matrix4.identity(),
                            dotColor: dotColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Text(
                      '暂无协作成员',
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final vw = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : 480.0;
                  final vh = constraints.maxHeight.isFinite
                      ? constraints.maxHeight
                      : boundedCanvasHeight;
                  if (vw <= 0 || vh <= 0) {
                    return const SizedBox.shrink();
                  }
                  final viewport = Size(vw, vh);
                  final layout = _getLayout(
                    model,
                    viewport,
                    activeOnly: activeOnly,
                  );
                  _lastViewportSize = viewport;
                  _lastFitMatrix = layout.fitMatrix;
                  _visibleNodeCanonicals = _computeVisibleNodeCanonicals(
                    layout,
                    viewport,
                  );

                  final archiveDividerLabel = layout.sectionDivider != null
                      ? l10n.orchestratorGraphArchiveSection(
                          layout.sectionDivider!.count,
                        )
                      : null;
                  _lastArchiveDividerLabel = archiveDividerLabel;

                  if (hovered != null && !layout.rects.containsKey(hovered)) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _hoveredNodeNotifier.value == hovered) {
                        _hoveredNodeNotifier.value = null;
                      }
                    });
                  }

                  final minUserScale = _minUserScaleFor(layout);
                  final canToggleOverview =
                      layout.overviewFitScale < layout.fitScale - 0.03;
                  final showFloatingControls = viewport.width >= 96.0;
                  final showTopScopeToggle =
                      showScopeToggle &&
                      showFloatingControls &&
                      viewport.height >= 64.0;

                  return ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Dot-grid backdrop locked to live camera.
                        Positioned.fill(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _DotGridPainter(
                                  camera: _camera,
                                  fitMatrix: layout.fitMatrix,
                                  dotColor: dotColor,
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Viewport-sized, viewport-culled edge & section layer.
                        Positioned.fill(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                key: const ValueKey(
                                  'orchestrator-graph-painter',
                                ),
                                painter: _GraphEdgesPainter(
                                  repaint: _edgesRepaint,
                                  camera: _camera,
                                  fitMatrix: layout.fitMatrix,
                                  rects: layout.rects,
                                  edges: layout.visibleEdges,
                                  preparedEdges: layout.preparedEdges,
                                  sectionDivider: layout.sectionDivider,
                                  sectionDividerLabel: archiveDividerLabel,
                                  activeWorkerIds: model.activeWorkerIds,
                                  hoveredNode: _hoveredNodeNotifier,
                                  isDark: isDark,
                                  accentColor: accent,
                                  edgeColor: edgeBase,
                                  portFillColor: AppColors.bubbleFill,
                                  dividerColor: AppColors.text.withValues(
                                    alpha: isDark ? 0.09 : 0.10,
                                  ),
                                  dividerTextColor: AppColors.textFaint,
                                  labelBgColor: AppColors.surfaceRaised,
                                  labelBorderColor: AppColors.partBorder,
                                  labelTextColor: AppColors.textPrimary,
                                  textCache: _edgeCountTextCache,
                                  countFontSize: countFontSize,
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Interactive pan/zoom canvas with viewport-culled
                        // optical glass node cards.
                        Listener(
                          onPointerSignal: (event) {
                            if (event is PointerScrollEvent &&
                                (event.kind == PointerDeviceKind.mouse ||
                                    event.kind == PointerDeviceKind.trackpad) &&
                                event.scrollDelta.dy != 0 &&
                                event.buttons == 0) {
                              final keys =
                                  HardwareKeyboard.instance.logicalKeysPressed;
                              final modHeld =
                                  keys.contains(
                                    LogicalKeyboardKey.controlLeft,
                                  ) ||
                                  keys.contains(
                                    LogicalKeyboardKey.controlRight,
                                  ) ||
                                  keys.contains(LogicalKeyboardKey.metaLeft) ||
                                  keys.contains(LogicalKeyboardKey.metaRight);
                              if (modHeld) {
                                _zoomBy(event.scrollDelta.dy > 0 ? 0.92 : 1.08);
                              }
                            }
                          },
                          child: InteractiveViewer(
                            key: _viewportKey,
                            transformationController: _camera,
                            constrained: false,
                            boundaryMargin: layout.boundaryMargin,
                            minScale: minUserScale,
                            maxScale: _maxUserScale,
                            panEnabled: true,
                            scaleEnabled: true,
                            child: Transform(
                              alignment: Alignment.topLeft,
                              transform: layout.fitMatrix,
                              child: SizedBox(
                                width: layout.sceneSize.width,
                                height: layout.sceneSize.height,
                                child: ValueListenableBuilder<int>(
                                  valueListenable: _visibleNodesVersion,
                                  builder: (context, _, _) {
                                    final teamRunning =
                                        !widget.snapshot.closed &&
                                        widget.snapshot.runningCount > 0;
                                    return Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        for (final canon
                                            in _visibleNodeCanonicals)
                                          if (model.nodeByCanonical[canon]
                                              case final node?)
                                            if (layout.rects[canon]
                                                case final rect?)
                                              Positioned(
                                                key: ValueKey(
                                                  'graph-pos-${node.id}',
                                                ),
                                                left: rect.left,
                                                top: rect.top,
                                                width: rect.width,
                                                height: rect.height,
                                                child: GestureDetector(
                                                  behavior:
                                                      HitTestBehavior.opaque,
                                                  supportedDevices:
                                                      _nodeDragDevices,
                                                  onPanStart: (d) =>
                                                      _onNodePanStart(
                                                        node.canonicalId,
                                                        d,
                                                      ),
                                                  onPanUpdate: (d) =>
                                                      _onNodePanUpdate(
                                                        node.canonicalId,
                                                        d,
                                                      ),
                                                  onPanEnd: (_) =>
                                                      _onNodePanEnd(
                                                        node.canonicalId,
                                                      ),
                                                  onPanCancel: () =>
                                                      _onNodePanEnd(
                                                        node.canonicalId,
                                                      ),
                                                  onTap:
                                                      node.isCoordinator ||
                                                          widget.onTapNode ==
                                                              null
                                                      ? null
                                                      : () => widget.onTapNode!(
                                                          node.id,
                                                        ),
                                                  child: _GraphNodeCard(
                                                    key: ValueKey(
                                                      'graph-node-${node.id}',
                                                    ),
                                                    node: node,
                                                    coordinatorAgent:
                                                        widget.coordinatorAgent,
                                                    coordinatorModel:
                                                        widget.coordinatorModel,
                                                    coordinatorEffort: widget
                                                        .coordinatorEffort,
                                                    coordinatorStreaming: widget
                                                        .coordinatorStreaming,
                                                    teamRunning: teamRunning,
                                                    dimAsArchived:
                                                        layout
                                                            .hasActiveAndHistorical &&
                                                        !node.isCoordinator &&
                                                        !node.isActiveTier,
                                                    dragging:
                                                        _draggingNodeCanonical ==
                                                        node.canonicalId,
                                                    clickable:
                                                        !node.isCoordinator &&
                                                        widget.onTapNode !=
                                                            null,
                                                    onHoverChanged: (hovered) {
                                                      if (hovered) {
                                                        if (_hoveredNodeNotifier
                                                                .value !=
                                                            node.canonicalId) {
                                                          _hoveredNodeNotifier
                                                                  .value =
                                                              node.canonicalId;
                                                        }
                                                      } else if (_hoveredNodeNotifier
                                                              .value ==
                                                          node.canonicalId) {
                                                        _hoveredNodeNotifier
                                                                .value =
                                                            null;
                                                      }
                                                    },
                                                  ),
                                                ),
                                              ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Compact glass top-right scope pill (`Active N` / `All M`)
                        // shown only when both active and historical agents exist.
                        if (showTopScopeToggle)
                          Positioned(
                            top: 8,
                            right: 10,
                            child: _CanvasScopeToggle(
                              activeOnly: activeOnly,
                              activeLabel: l10n.orchestratorGraphScopeActive,
                              allLabel: l10n.orchestratorGraphScopeAll,
                              activeCount: model.activeWorkerCount,
                              totalCount: totalWorkerCount,
                              onSelect: _setActiveOnly,
                            ),
                          ),

                        // Bottom-right unobtrusive zoom, overview fit & reset controls.
                        if (showFloatingControls)
                          Positioned(
                            right: 10,
                            bottom: 6,
                            child: ValueListenableBuilder<Matrix4>(
                              valueListenable: _camera,
                              builder: (context, cam, _) {
                                final userScale = cam.getMaxScaleOnAxis();
                                final effectiveScale =
                                    (layout.fitScale * userScale).clamp(
                                      0.12,
                                      3.0,
                                    );
                                final isDefaultCamera =
                                    _dragOffsets.isEmpty &&
                                    (userScale - 1.0).abs() < 0.01 &&
                                    cam.storage[12].abs() < 0.5 &&
                                    cam.storage[13].abs() < 0.5;
                                final inOverview =
                                    canToggleOverview &&
                                    _isNearOverviewCamera(cam, layout);
                                return _CanvasZoomControls(
                                  scale: effectiveScale,
                                  showOverviewFit: canToggleOverview,
                                  inOverview: inOverview,
                                  overviewLabel: l10n.orchestratorGraphOverview,
                                  focusLabel: l10n.orchestratorGraphFocus,
                                  resetLabel: l10n.orchestratorGraphReset,
                                  showReset: !isDefaultCamera,
                                  onToggleOverview: () =>
                                      _toggleOverviewFit(layout),
                                  onReset: _resetView,
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );

        final fadeLen = math.min(24.0, effectiveOuterHeight * 0.45);
        final maskedCanvas = fadeLen >= 4.0
            ? EdgeFadeMask(
                top: true,
                bottom: false,
                fadeLength: fadeLen,
                fadeOffset: 0,
                child: canvasChild,
              )
            : canvasChild;

        return expandCanvas
            ? SizedBox.expand(child: maskedCanvas)
            : SizedBox(height: boundedCanvasHeight, child: maskedCanvas);
      },
    );
  }
}

Rect? _computeVisibleSceneRect(
  Matrix4 cameraMatrix,
  Matrix4 fitMatrix,
  Size viewport,
) {
  if (viewport.width <= 0 || viewport.height <= 0) return null;
  final combined = cameraMatrix * fitMatrix;
  if (combined.determinant().abs() < 1e-9) return null;
  final inv = Matrix4.inverted(combined);
  final p0 = MatrixUtils.transformPoint(inv, Offset.zero);
  final p1 = MatrixUtils.transformPoint(
    inv,
    Offset(viewport.width, viewport.height),
  );
  return Rect.fromLTRB(
    math.min(p0.dx, p1.dx),
    math.min(p0.dy, p1.dy),
    math.max(p0.dx, p1.dx),
    math.max(p0.dy, p1.dy),
  );
}

Offset _cubicMidpoint(Offset p0, Offset p1, Offset p2, Offset p3) =>
    p0 * 0.125 + p1 * 0.375 + p2 * 0.375 + p3 * 0.125;

class _IndexedNodeRect {
  const _IndexedNodeRect({
    required this.id,
    required this.rect,
    required this.cx,
    required this.cy,
  });

  final String id;
  final Rect rect;
  final double cx;
  final double cy;
}

class _SectionDivider {
  const _SectionDivider({
    required this.y,
    required this.left,
    required this.right,
    required this.count,
  });

  final double y;
  final double left;
  final double right;
  final int count;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SectionDivider &&
          other.y == y &&
          other.left == left &&
          other.right == right &&
          other.count == count;

  @override
  int get hashCode => Object.hash(y, left, right, count);
}

/// Chooses non-tangling cardinal `(fromSide, toSide)` ports using binary-
/// searched spatial obstacle detection (O(log N) per edge).
///
/// In Top-Down layouts ([preferTopDown] == true), vertical cross-row links
/// route cleanly via `bottom -> top` / `top -> bottom` instead of slashing
/// horizontally behind intermediate cards, while same-row skip links arch over
/// or under intermediate cards cleanly.
({_PortSide fromSide, _PortSide toSide}) _pickSmartPortsIndexed(
  Rect fromRect,
  Rect toRect, {
  required List<_IndexedNodeRect> sortedByX,
  required String fromId,
  required String toId,
  required bool preferTopDown,
  required int edgeIndex,
}) {
  final gapRight = toRect.left - fromRect.right;
  final gapLeft = fromRect.left - toRect.right;
  final gapBottom = toRect.top - fromRect.bottom;
  final gapTop = fromRect.top - toRect.bottom;

  int lowerBoundX(double x) {
    var lo = 0;
    var hi = sortedByX.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sortedByX[mid].cx < x) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  // Same-column skip link jumping over an intermediate vertical card arches
  // cleanly around the flank instead of cutting straight through it.
  if (gapRight < 16 &&
      gapLeft < 16 &&
      (gapBottom > fromRect.height + 24 || gapTop > fromRect.height + 24)) {
    final minY = math.min(fromRect.center.dy, toRect.center.dy);
    final maxY = math.max(fromRect.center.dy, toRect.center.dy);
    final xBand = fromRect.width * 0.65;
    final fromCx = fromRect.center.dx;
    final startIdx = lowerBoundX(fromCx - xBand);
    for (var i = startIdx; i < sortedByX.length; i++) {
      final entry = sortedByX[i];
      if (entry.cx >= fromCx + xBand) break;
      if (entry.id == fromId || entry.id == toId) continue;
      if (entry.cy > minY + 4 && entry.cy < maxY - 4) {
        final side = edgeIndex.isEven ? _PortSide.right : _PortSide.left;
        return (fromSide: side, toSide: side);
      }
    }
  }

  // Same-row link jumping over an intermediate column card arches overhead or
  // underneath (`top -> top` / `bottom -> bottom`) to avoid horizontal bands
  // cutting behind cards.
  if ((gapRight >= 16 || gapLeft >= 16) &&
      (fromRect.center.dy - toRect.center.dy).abs() < fromRect.height * 0.75) {
    final minX = math.min(fromRect.right, toRect.right);
    final maxX = math.max(fromRect.left, toRect.left);
    final midY = (fromRect.center.dy + toRect.center.dy) / 2;
    final yBand = fromRect.height * 0.85;
    final startIdx = lowerBoundX(minX);
    for (var i = startIdx; i < sortedByX.length; i++) {
      final entry = sortedByX[i];
      if (entry.cx >= maxX) break;
      if (entry.cx <= minX) continue;
      if (entry.id == fromId || entry.id == toId) continue;
      if ((entry.cy - midY).abs() < yBand) {
        final side = edgeIndex.isEven ? _PortSide.top : _PortSide.bottom;
        return (fromSide: side, toSide: side);
      }
    }
  }

  if (preferTopDown) {
    if (gapBottom >= 8) {
      return (fromSide: _PortSide.bottom, toSide: _PortSide.top);
    }
    if (gapTop >= 8) {
      return (fromSide: _PortSide.top, toSide: _PortSide.bottom);
    }
    if (gapRight >= 12) {
      return (fromSide: _PortSide.right, toSide: _PortSide.left);
    }
    if (gapLeft >= 12) {
      return (fromSide: _PortSide.left, toSide: _PortSide.right);
    }
  } else {
    if (gapRight >= 16) {
      return (fromSide: _PortSide.right, toSide: _PortSide.left);
    }
    if (gapLeft >= 16) {
      return (fromSide: _PortSide.left, toSide: _PortSide.right);
    }
    if (gapBottom >= 8) {
      return (fromSide: _PortSide.bottom, toSide: _PortSide.top);
    }
    if (gapTop >= 8) {
      return (fromSide: _PortSide.top, toSide: _PortSide.bottom);
    }
  }

  final dx = toRect.center.dx - fromRect.center.dx;
  final dy = toRect.center.dy - fromRect.center.dy;
  if (preferTopDown ? dy.abs() >= dx.abs() * 0.45 : dx.abs() < dy.abs()) {
    return dy >= 0
        ? (fromSide: _PortSide.bottom, toSide: _PortSide.top)
        : (fromSide: _PortSide.top, toSide: _PortSide.bottom);
  }
  return dx >= 0
      ? (fromSide: _PortSide.right, toSide: _PortSide.left)
      : (fromSide: _PortSide.left, toSide: _PortSide.right);
}

class _GraphModel {
  const _GraphModel({
    required this.nodes,
    required this.nodeByCanonical,
    required this.edges,
    required this.topologyDirectPairs,
    required this.activePosters,
    required this.activeWorkerIds,
    required this.activeWorkerCount,
    required this.historicalWorkerCount,
    required this.topologyKey,
    required this.edgesKey,
  });

  final List<_GraphNodeData> nodes;
  final Map<String, _GraphNodeData> nodeByCanonical;
  final List<_GraphEdgeData> edges;
  final Set<(String, String)> topologyDirectPairs;
  final Set<String> activePosters;
  final Set<String> activeWorkerIds;
  final int activeWorkerCount;
  final int historicalWorkerCount;
  final int topologyKey;
  final int edgesKey;
}

class _GraphBaseLayout {
  const _GraphBaseLayout({
    required this.baseRects,
    required this.contentW,
    required this.contentH,
    required this.fitMatrix,
    required this.fitScale,
    required this.overviewFitMatrix,
    required this.overviewFitScale,
    required this.tx,
    required this.ty,
    required this.isLeftToRight,
    required this.sectionDivider,
  });

  final Map<String, Rect> baseRects;
  final double contentW;
  final double contentH;
  final Matrix4 fitMatrix;
  final double fitScale;
  final Matrix4 overviewFitMatrix;
  final double overviewFitScale;
  final double tx;
  final double ty;
  final bool isLeftToRight;
  final _SectionDivider? sectionDivider;
}

class _PreparedEdge {
  _PreparedEdge({
    required this.edge,
    required this.sourceAnchor,
    required this.targetAnchor,
    required this.start,
    required this.tip,
    required this.c1,
    required this.c2,
    required this.mid,
    required this.arrowWing1,
    required this.arrowWing2,
    required this.dashedOnly,
    required this.baseWeight,
    required this.touchesActive,
    required this.isPeerEdge,
    required this.distance,
    required this.bounds,
  });

  final _GraphEdgeData edge;
  final Offset sourceAnchor;
  final Offset targetAnchor;
  final Offset start;
  final Offset tip;
  final Offset c1;
  final Offset c2;
  final Offset mid;
  final Offset arrowWing1;
  final Offset arrowWing2;
  final bool dashedOnly;
  final double baseWeight;
  final bool touchesActive;
  final bool isPeerEdge;
  final double distance;
  final Rect bounds;

  Path? _solidPath;
  Path? _dashedPath;
  double? _cachedArrowHeadLen;
  Path? _cachedArrowPath;

  Path get solidPath => _solidPath ??= (Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, tip.dx, tip.dy));

  /// Lazily built open-V arrowhead [Path] cached for the active head length,
  /// eliminating per-frame trig and `Path` allocations during pan/hover.
  Path arrowPathFor(double headLen) {
    final existing = _cachedArrowPath;
    if (existing != null && _cachedArrowHeadLen == headLen) {
      return existing;
    }
    final p1 = tip + arrowWing1 * headLen;
    final p2 = tip + arrowWing2 * headLen;
    final built = Path()
      ..moveTo(p1.dx, p1.dy)
      ..lineTo(tip.dx, tip.dy)
      ..lineTo(p2.dx, p2.dy);
    _cachedArrowHeadLen = headLen;
    return _cachedArrowPath = built;
  }

  /// Lazily extracted dashed path built at most once per visible dashed edge.
  Path get dashedPath {
    final existing = _dashedPath;
    if (existing != null) return existing;
    const dash = 4.5;
    const gap = 3.5;
    final built = Path();
    for (final metric in solidPath.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        final next = math.min(d + dash, metric.length);
        built.addPath(metric.extractPath(d, next), Offset.zero);
        d += dash + gap;
      }
    }
    return _dashedPath = built;
  }
}

class _GraphLayout {
  const _GraphLayout({
    required this.rects,
    required this.sortedNodesByX,
    required this.preparedEdges,
    required this.visibleEdges,
    required this.sceneSize,
    required this.fitMatrix,
    required this.fitScale,
    required this.overviewFitMatrix,
    required this.overviewFitScale,
    required this.overviewCameraMatrix,
    required this.boundaryMargin,
    required this.sectionDivider,
    required this.hasActiveAndHistorical,
  });

  final Map<String, Rect> rects;
  final List<_IndexedNodeRect> sortedNodesByX;
  final List<_PreparedEdge> preparedEdges;
  final List<_GraphEdgeData> visibleEdges;
  final Size sceneSize;
  final Matrix4 fitMatrix;
  final double fitScale;
  final Matrix4 overviewFitMatrix;
  final double overviewFitScale;
  final Matrix4 overviewCameraMatrix;
  final EdgeInsets boundaryMargin;
  final _SectionDivider? sectionDivider;
  final bool hasActiveAndHistorical;
}

/// Bounded LRU cache of laid-out [TextPainter] instances for edge count badges
/// and section headers.
final class _EdgeCountTextCache {
  static const int _maxEntries = 128;
  final Map<(String, int, int, int), TextPainter> _entries =
      <(String, int, int, int), TextPainter>{};

  TextPainter get(
    String text,
    Color color,
    double fontSize, {
    FontWeight weight = FontWeight.w600,
  }) {
    final key = (text, color.toARGB32(), (fontSize * 10).round(), weight.value);
    final hit = _entries.remove(key);
    if (hit != null) {
      _entries[key] = hit;
      return hit;
    }
    if (_entries.length >= _maxEntries) {
      final oldestKey = _entries.keys.first;
      _entries.remove(oldestKey)?.dispose();
    }
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: weight,
          fontFeatures: const [FontFeature.tabularFigures()],
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _entries[key] = tp;
    return tp;
  }

  void dispose() {
    for (final tp in _entries.values) {
      tp.dispose();
    }
    _entries.clear();
  }
}

class _GraphNodeData {
  const _GraphNodeData({
    required this.id,
    required this.canonicalId,
    required this.displayName,
    required this.isCoordinator,
    required this.isActiveTier,
    required this.member,
    required this.allBroadcastCount,
    required this.postsCount,
    required this.lastPostSeq,
    required this.orderIndex,
  });

  final String id;
  final String canonicalId;
  final String displayName;
  final bool isCoordinator;
  final bool isActiveTier;
  final OrchestratorMemberView? member;
  final int allBroadcastCount;
  final int postsCount;
  final int lastPostSeq;
  final int orderIndex;
}

class _MutableEdge {
  _MutableEdge(this.from, this.to);
  final String from;
  final String to;
  int directCount = 0;
  int viaAllCount = 0;
}

class _GraphEdgeData {
  const _GraphEdgeData({
    required this.fromCanonical,
    required this.toCanonical,
    required this.directCount,
    required this.viaAllCount,
  });

  final String fromCanonical;
  final String toCanonical;
  final int directCount;
  final int viaAllCount;

  int get totalCount => directCount + viaAllCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _GraphEdgeData &&
          other.fromCanonical == fromCanonical &&
          other.toCanonical == toCanonical &&
          other.directCount == directCount &&
          other.viaAllCount == viaAllCount;

  @override
  int get hashCode =>
      Object.hash(fromCanonical, toCanonical, directCount, viaAllCount);
}

/// Compact optical glass node card showing real kernel avatar, name, model
/// subtitle, and restrained live status.
class _GraphNodeCard extends StatelessWidget {
  const _GraphNodeCard({
    super.key,
    required this.node,
    required this.coordinatorAgent,
    required this.coordinatorModel,
    required this.coordinatorEffort,
    required this.coordinatorStreaming,
    required this.teamRunning,
    required this.dimAsArchived,
    required this.dragging,
    required this.clickable,
    required this.onHoverChanged,
  });

  final _GraphNodeData node;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;
  final bool coordinatorStreaming;
  final bool teamRunning;
  final bool dimAsArchived;
  final bool dragging;
  final bool clickable;
  final ValueChanged<bool> onHoverChanged;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final hc = colors.highContrast;

    final member = node.member;
    final killed =
        !node.isCoordinator && member?.status == OrchestratorLiveStatus.killed;
    final hasFailure =
        !node.isCoordinator &&
        !killed &&
        member?.failure != null &&
        member!.failure!.trim().isNotEmpty;
    final failureIsQuota = member?.failureIsQuota ?? false;
    final isWorking =
        !killed &&
        (node.isCoordinator
            ? coordinatorStreaming
            : member?.status == OrchestratorLiveStatus.working);
    final isDone =
        !node.isCoordinator &&
        !killed &&
        !isWorking &&
        !hasFailure &&
        (member?.taskDone ?? false);

    final accent = AppColors.accent;
    final pass = AppColors.added;
    final warn = AppColors.caution;
    final reject = AppColors.removed;

    final Color? statusBorderOverride;
    if (hasFailure) {
      statusBorderOverride = (failureIsQuota ? warn : reject).withValues(
        alpha: 0.45,
      );
    } else if (isWorking) {
      statusBorderOverride = accent.withValues(alpha: isDark ? 0.42 : 0.38);
    } else if (isDone) {
      statusBorderOverride = pass.withValues(alpha: 0.36);
    } else {
      statusBorderOverride = null;
    }

    final resolvedKernel = node.isCoordinator
        ? (_resolveKernelId(
                agent: coordinatorAgent ?? '',
                model: coordinatorModel ?? '',
              ) ??
              ChatKernelScope.maybeOf(context))
        : member != null
        ? _resolveKernelId(agent: member.agent, model: member.model)
        : null;

    final String subtitle;
    if (node.isCoordinator) {
      final formatted = formatOrchestratorModelAndEffort(
        coordinatorModel ?? '',
        coordinatorEffort ?? '',
      );
      subtitle = formatted.isNotEmpty
          ? formatted
          : teamRunning
          ? '调度中'
          : '主控';
    } else if (member != null) {
      final formatted = formatOrchestratorModelAndEffort(
        member.model,
        member.effort,
      );
      final base = formatted.isNotEmpty
          ? formatted
          : (member.agentLabel.trim().isNotEmpty
                ? member.agentLabel.trim()
                : defaultOrchestratorAgentLabel(member.agent));
      subtitle =
          (member.failedOverFrom != null &&
              member.failedOverFrom!.trim().isNotEmpty)
          ? '$base (替补)'
          : base;
    } else {
      subtitle = '';
    }

    final fill = AppColors.bubbleFill;
    final hoveredFill = Color.alphaBlend(AppColors.bubbleHover, fill);

    const radius = BorderRadius.all(Radius.circular(11));

    return MouseRegion(
      onEnter: (_) => onHoverChanged(true),
      onExit: (_) => onHoverChanged(false),
      child: HoverBuilder(
        cursor: dragging
            ? SystemMouseCursors.grabbing
            : clickable
            ? SystemMouseCursors.click
            : SystemMouseCursors.grab,
        builder: (context, hovered) {
          final primaryFg = style != null && hovered
              ? AppColors.textPrimary
              : AppColors.text;
          final secondaryFg = AppColors.textMuted;
          final faintFg = AppColors.textFaint;

          Widget? trailingStatus;
          if (isWorking) {
            trailingStatus = PixelLoader.subagent(size: 11.5, color: accent);
          } else if (hasFailure) {
            trailingStatus = Icon(
              Codicons.error,
              size: 11.5,
              color: failureIsQuota ? warn : reject,
            );
          } else if (isDone) {
            trailingStatus = Icon(Codicons.check, size: 11.5, color: pass);
          }

          Widget card = OpticalControlSurface(
            tier: OpticalControlTier.glass,
            hovered: hovered,
            selected: false,
            borderRadius: radius,
            width: double.infinity,
            height: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
            fallbackDecoration: ThicknessBorderDecoration.fromSurface(
              color: hovered ? hoveredFill : fill,
              borderRadius: 11,
              isDark: isDark,
              emphasized: hovered,
              tint: statusBorderOverride,
              tintStrength: 0.65,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ChatKernelAvatar(
                      kernelId: resolvedKernel,
                      outbound: node.isCoordinator,
                      size: 13.5,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        node.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primaryFg,
                          fontSize: 12,
                          fontWeight: node.isCoordinator
                              ? FontWeight.w600
                              : FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
                    ),
                    if (trailingStatus != null) ...[
                      const SizedBox(width: 5),
                      trailingStatus,
                    ],
                  ],
                ),
                const SizedBox(height: 3.5),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: secondaryFg,
                          fontSize: 10.5,
                          height: 1.2,
                        ),
                      ),
                    ),
                    if (node.allBroadcastCount > 0) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4.5,
                          vertical: 0.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '@all ${node.allBroadcastCount}',
                          style: TextStyle(
                            color: accent,
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            height: 1.2,
                          ),
                        ),
                      ),
                    ] else if (node.postsCount > 0) ...[
                      const SizedBox(width: 4),
                      Text(
                        '${node.postsCount} 帖',
                        style: TextStyle(
                          color: faintFg,
                          fontSize: 9.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.2,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );

          card = DecoratedBox(
            decoration: isWorking && !hc
                ? BoxDecoration(
                    borderRadius: radius,
                    boxShadow: [
                      style != null
                          ? style.runningBeamHaloShadow
                          : BoxShadow(
                              color: accent.withValues(
                                alpha: isDark ? 0.20 : 0.14,
                              ),
                              blurRadius: 18,
                              spreadRadius: -5,
                            ),
                    ],
                  )
                : const BoxDecoration(),
            child: OpticalRunningBorder(
              running: isWorking,
              focused: false,
              alwaysActive: true,
              accentColor: accent,
              drawBaseRim: false,
              sweepPeriod: const Duration(milliseconds: 3000),
              borderRadius: radius,
              child: card,
            ),
          );

          if (killed) {
            return Opacity(opacity: 0.48, child: card);
          }
          if (dimAsArchived && !hovered) {
            return Opacity(opacity: 0.78, child: card);
          }
          return card;
        },
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  const _DotGridPainter({
    required this.camera,
    required this.fitMatrix,
    required this.dotColor,
  }) : super(repaint: camera);

  final ValueListenable<Matrix4> camera;
  final Matrix4 fitMatrix;
  final Color dotColor;

  @override
  void paint(Canvas canvas, Size size) {
    final matrix = camera.value * fitMatrix;
    final scale = matrix.getMaxScaleOnAxis().clamp(0.15, 4.0);
    var step = 22.0 * scale;
    while (step < 14) {
      step *= 2;
    }
    while (step > 44) {
      step /= 2;
    }
    final tx = matrix.storage[12];
    final ty = matrix.storage[13];
    final startX = ((tx % step) + step) % step;
    final startY = ((ty % step) + step) % step;

    final paint = Paint()
      ..color = dotColor
      ..style = PaintingStyle.fill;
    final r = (1.05 * math.sqrt(scale)).clamp(0.85, 1.45);

    for (var x = startX; x < size.width; x += step) {
      for (var y = startY; y < size.height; y += step) {
        canvas.drawCircle(Offset(x, y), r, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) =>
      !identical(old.camera, camera) ||
      old.fitMatrix != fitMatrix ||
      old.dotColor != dotColor;
}

class _GraphEdgesPainter extends CustomPainter {
  const _GraphEdgesPainter({
    required Listenable repaint,
    required this.camera,
    required this.fitMatrix,
    required this.rects,
    required this.edges,
    required this.preparedEdges,
    required this.sectionDivider,
    required this.sectionDividerLabel,
    required this.activeWorkerIds,
    required this.hoveredNode,
    required this.isDark,
    required this.accentColor,
    required this.edgeColor,
    required this.portFillColor,
    required this.dividerColor,
    required this.dividerTextColor,
    required this.labelBgColor,
    required this.labelBorderColor,
    required this.labelTextColor,
    required this.textCache,
    required this.countFontSize,
  }) : super(repaint: repaint);

  final ValueListenable<Matrix4> camera;
  final Matrix4 fitMatrix;
  final Map<String, Rect> rects;
  final List<_GraphEdgeData> edges;
  final List<_PreparedEdge> preparedEdges;
  final _SectionDivider? sectionDivider;
  final String? sectionDividerLabel;
  final Set<String> activeWorkerIds;
  final ValueListenable<String?> hoveredNode;
  final bool isDark;
  final Color accentColor;
  final Color edgeColor;
  final Color portFillColor;
  final Color dividerColor;
  final Color dividerTextColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;
  final _EdgeCountTextCache textCache;
  final double countFontSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final combined = camera.value * fitMatrix;
    final visRect = _computeVisibleSceneRect(
      camera.value,
      fitMatrix,
      size,
    )?.inflate(48.0);

    canvas.save();
    canvas.transform(combined.storage);

    // Draw subtle archive section divider hairline when present in view.
    if (sectionDivider case final div?) {
      final label = sectionDividerLabel;
      if (label != null &&
          label.isNotEmpty &&
          (visRect == null ||
              (div.y >= visRect.top - 24 && div.y <= visRect.bottom + 24))) {
        _paintSectionDivider(canvas, div, label);
      }
    }

    if (preparedEdges.isEmpty) {
      canvas.restore();
      return;
    }

    final hoveredCanonical = hoveredNode.value;
    final hoverActive = hoveredCanonical != null;
    final totalEdges = preparedEdges.length;
    final denseGraph = totalEdges > 48;
    final veryDenseGraph = totalEdges > 140;

    bool isEdgeHighlighted(_GraphEdgeData e) {
      if (!hoverActive) return false;
      return e.fromCanonical == hoveredCanonical ||
          e.toCanonical == hoveredCanonical;
    }

    final backgroundVisible = <_PreparedEdge>[];
    final activeVisible = <_PreparedEdge>[];
    final highlightedVisible = <_PreparedEdge>[];

    for (final pe in preparedEdges) {
      if (visRect != null && !pe.bounds.overlaps(visRect)) continue;
      if (isEdgeHighlighted(pe.edge)) {
        highlightedVisible.add(pe);
        continue;
      }
      // On dense full-archive graphs (100..600+ edges), suppress low-signal
      // historical `@all` broadcast webs unless hovered so cards stay crisp.
      if (denseGraph && pe.dashedOnly && !pe.touchesActive && !hoverActive) {
        continue;
      }
      if (pe.touchesActive) {
        activeVisible.add(pe);
      } else {
        backgroundVisible.add(pe);
      }
    }

    // Density-driven attenuation factor for historical background edges so
    // 600+ edges render as subtle architectural hairlines instead of a solid
    // white spaghetti band.
    final double bgAlpha;
    final double bgStrokeScale;
    if (hoverActive) {
      bgAlpha = denseGraph ? 0.05 : 0.13;
      bgStrokeScale = denseGraph ? 0.72 : 0.95;
    } else if (veryDenseGraph) {
      bgAlpha = isDark ? 0.095 : 0.11;
      bgStrokeScale = 0.72;
    } else if (denseGraph) {
      bgAlpha = isDark ? 0.18 : 0.20;
      bgStrokeScale = 0.84;
    } else {
      bgAlpha = isDark ? 0.46 : 0.48;
      bgStrokeScale = 1.0;
    }

    // Reuse Paint instances across all visible edges to keep pan/hover
    // allocations minimal on 600+ edge graphs.
    final edgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    final portFillPaint = Paint()..color = portFillColor;
    final portStrokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..isAntiAlias = true;
    final pillFillPaint = Paint();
    final pillBorderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85;

    void paintPortAnchor(Offset center, Color strokeColor, double radius) {
      canvas.drawCircle(center, radius, portFillPaint);
      portStrokePaint.color = strokeColor;
      canvas.drawCircle(center, radius, portStrokePaint);
    }

    void paintEdge(
      _PreparedEdge pe, {
      required bool highlighted,
      required bool activeBoost,
    }) {
      final edge = pe.edge;
      final dashedOnly = pe.dashedOnly;
      final dimmed = hoverActive && !highlighted;

      final double strokeWidth;
      final Color baseHue;
      final double alpha;

      if (highlighted) {
        strokeWidth = pe.baseWeight + 0.55;
        baseHue = accentColor;
        alpha = 0.92;
      } else if (activeBoost && !dimmed) {
        strokeWidth = denseGraph ? pe.baseWeight + 0.15 : pe.baseWeight;
        baseHue = denseGraph ? accentColor : edgeColor;
        alpha = dashedOnly
            ? (denseGraph ? 0.36 : (isDark ? 0.34 : 0.36))
            : (denseGraph ? (isDark ? 0.58 : 0.56) : (isDark ? 0.48 : 0.50));
      } else {
        strokeWidth = math.max(0.75, pe.baseWeight * bgStrokeScale);
        baseHue = edgeColor;
        alpha = dashedOnly ? bgAlpha * 0.72 : bgAlpha;
      }

      // On very dense unhovered views, skip ultra-long historical coordinator
      // spokes that span almost the full height of a 300-node archive; hover
      // any node to illuminate 100% of its edges immediately.
      if (!highlighted &&
          !activeBoost &&
          veryDenseGraph &&
          !pe.isPeerEdge &&
          pe.distance > 1100.0 &&
          edge.directCount <= 1) {
        return;
      }

      final color = baseHue.withValues(alpha: alpha);
      final drawPath = dashedOnly ? pe.dashedPath : pe.solidPath;

      if (highlighted) {
        glowPaint
          ..color = baseHue.withValues(alpha: isDark ? 0.22 : 0.16)
          ..strokeWidth = strokeWidth + 3.2;
        canvas.drawPath(drawPath, glowPaint);
      }

      edgePaint
        ..color = color
        ..strokeWidth = strokeWidth;
      canvas.drawPath(drawPath, edgePaint);

      // Draw crisp open-V arrowhead using cached Path on highlighted, active,
      // and non-dense edges (and compact arrows on dense peer edges).
      final drawArrow =
          highlighted || activeBoost || !veryDenseGraph || pe.isPeerEdge;
      if (drawArrow) {
        final headLen = highlighted
            ? 6.2
            : (veryDenseGraph && !activeBoost ? 4.2 : 5.4);
        canvas.drawPath(pe.arrowPathFor(headLen), edgePaint);
      }

      // Draw precision optical port anchor dots at exact spread attachment
      // points for clear edges so curves always meet card rims cleanly.
      if (highlighted || activeBoost || !denseGraph) {
        final portRadius = highlighted ? 3.2 : 2.8;
        final portColor = highlighted
            ? accentColor.withValues(alpha: 0.85)
            : color.withValues(alpha: math.min(0.75, alpha + 0.14));
        paintPortAnchor(pe.sourceAnchor, portColor, portRadius);
        paintPortAnchor(pe.targetAnchor, portColor, portRadius);
      }

      // Count pill at cubic midpoint B(0.5): always shown on small/medium
      // graphs, active edges, and hovered edges; suppressed on dense historical
      // background webs to avoid pill clutter.
      final showCountPill =
          edge.totalCount > 1 &&
          (highlighted || (!denseGraph && !dimmed) || (activeBoost && !dimmed));
      if (showCountPill) {
        _drawCountLabel(
          canvas,
          pe.mid,
          '${edge.totalCount}',
          highlightColor: highlighted
              ? baseHue
              : (activeBoost && denseGraph ? accentColor : null),
          dimmed: dimmed,
          fillPaint: pillFillPaint,
          borderPaint: pillBorderPaint,
        );
      }
    }

    for (final pe in backgroundVisible) {
      paintEdge(pe, highlighted: false, activeBoost: false);
    }
    for (final pe in activeVisible) {
      paintEdge(pe, highlighted: false, activeBoost: true);
    }
    for (final pe in highlightedVisible) {
      paintEdge(pe, highlighted: true, activeBoost: false);
    }

    canvas.restore();
  }

  void _paintSectionDivider(Canvas canvas, _SectionDivider div, String label) {
    final tp = textCache.get(
      label,
      dividerTextColor.withValues(alpha: isDark ? 0.72 : 0.78),
      10.5,
      weight: FontWeight.w500,
    );
    tp.paint(canvas, Offset(div.left, div.y - tp.height / 2));
    final lineStart = div.left + tp.width + 10.0;
    if (div.right > lineStart + 12.0) {
      canvas.drawLine(
        Offset(lineStart, div.y),
        Offset(div.right, div.y),
        Paint()
          ..color = dividerColor
          ..strokeWidth = 0.85,
      );
    }
  }

  void _drawCountLabel(
    Canvas canvas,
    Offset center,
    String text, {
    required Color? highlightColor,
    required bool dimmed,
    required Paint fillPaint,
    required Paint borderPaint,
  }) {
    final textColor = (highlightColor ?? labelTextColor).withValues(
      alpha: dimmed ? 0.30 : 0.92,
    );
    final tp = textCache.get(text, textColor, countFontSize);

    final pillRect = Rect.fromCenter(
      center: center,
      width: math.max(16.0, tp.width + 8),
      height: 14.5,
    );
    final rrect = RRect.fromRectAndRadius(pillRect, const Radius.circular(9));
    fillPaint.color = labelBgColor.withValues(alpha: dimmed ? 0.55 : 0.96);
    canvas.drawRRect(rrect, fillPaint);
    borderPaint.color = (highlightColor ?? labelBorderColor).withValues(
      alpha: dimmed ? 0.24 : (highlightColor != null ? 0.55 : 0.72),
    );
    canvas.drawRRect(rrect, borderPaint);
    tp.paint(
      canvas,
      Offset(center.dx - tp.width / 2, center.dy - tp.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _GraphEdgesPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    return !identical(oldDelegate.camera, camera) ||
        oldDelegate.isDark != isDark ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.edgeColor != edgeColor ||
        oldDelegate.portFillColor != portFillColor ||
        oldDelegate.dividerColor != dividerColor ||
        oldDelegate.dividerTextColor != dividerTextColor ||
        oldDelegate.labelBgColor != labelBgColor ||
        oldDelegate.labelBorderColor != labelBorderColor ||
        oldDelegate.labelTextColor != labelTextColor ||
        oldDelegate.countFontSize != countFontSize ||
        oldDelegate.fitMatrix != fitMatrix ||
        oldDelegate.sectionDivider != sectionDivider ||
        oldDelegate.sectionDividerLabel != sectionDividerLabel ||
        (!identical(oldDelegate.activeWorkerIds, activeWorkerIds) &&
            !setEquals(oldDelegate.activeWorkerIds, activeWorkerIds)) ||
        (!identical(oldDelegate.edges, edges) &&
            !listEquals(oldDelegate.edges, edges)) ||
        (!identical(oldDelegate.rects, rects) &&
            !mapEquals(oldDelegate.rects, rects));
  }
}

/// Compact optical-glass segmented pill in the top-right corner for switching
/// between focused Active agents and the full historical topology.
class _CanvasScopeToggle extends StatelessWidget {
  const _CanvasScopeToggle({
    required this.activeOnly,
    required this.activeLabel,
    required this.allLabel,
    required this.activeCount,
    required this.totalCount,
    required this.onSelect,
  });

  final bool activeOnly;
  final String activeLabel;
  final String allLabel;
  final int activeCount;
  final int totalCount;
  final ValueChanged<bool> onSelect;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const radius = BorderRadius.all(Radius.circular(13));
    return OpticalControlSurface(
      key: const ValueKey('graph-scope-toggle'),
      tier: OpticalControlTier.glass,
      hovered: false,
      selected: false,
      borderRadius: radius,
      padding: const EdgeInsets.all(2),
      fallbackDecoration: ThicknessBorderDecoration.fromSurface(
        color: AppColors.bubbleFill.withValues(alpha: isDark ? 0.90 : 0.94),
        borderRadius: 13,
        isDark: isDark,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ScopeOption(
            key: const ValueKey('graph-scope-active'),
            label: activeLabel,
            count: activeCount,
            selected: activeOnly,
            onTap: () => onSelect(true),
          ),
          const SizedBox(width: 2),
          _ScopeOption(
            key: const ValueKey('graph-scope-all'),
            label: allLabel,
            count: totalCount,
            selected: !activeOnly,
            onTap: () => onSelect(false),
          ),
        ],
      ),
    );
  }
}

class _ScopeOption extends StatelessWidget {
  const _ScopeOption({
    super.key,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) {
        final bg = selected
            ? AppColors.text.withValues(alpha: isDark ? 0.12 : 0.09)
            : hovered
            ? AppColors.text.withValues(alpha: isDark ? 0.06 : 0.05)
            : Colors.transparent;
        final labelColor = selected || hovered
            ? AppColors.textPrimary
            : AppColors.textMuted;
        final countColor = selected || hovered
            ? AppColors.textMuted
            : AppColors.textFaint;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: labelColor,
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    height: 1.0,
                  ),
                ),
                const SizedBox(width: 3.5),
                Text(
                  '$count',
                  style: TextStyle(
                    color: countColor,
                    fontSize: 10,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    height: 1.0,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Compact bottom-right zoom indicator, overview fit toggle, and reset control.
class _CanvasZoomControls extends StatelessWidget {
  const _CanvasZoomControls({
    required this.scale,
    required this.showOverviewFit,
    required this.inOverview,
    required this.overviewLabel,
    required this.focusLabel,
    required this.resetLabel,
    required this.showReset,
    required this.onToggleOverview,
    required this.onReset,
  });

  final double scale;
  final bool showOverviewFit;
  final bool inOverview;
  final String overviewLabel;
  final String focusLabel;
  final String resetLabel;
  final bool showReset;
  final VoidCallback onToggleOverview;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final percent = '${(scale * 100).round()}%';
    return Row(
      key: const ValueKey('canvas-zoom-controls'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          percent,
          key: const ValueKey('canvas-zoom-percent'),
          style: TextStyle(
            color: AppColors.textFaint,
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (showOverviewFit) ...[
          const SizedBox(width: 8),
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => GestureDetector(
              key: const ValueKey('canvas-zoom-fit-btn'),
              behavior: HitTestBehavior.opaque,
              onTap: onToggleOverview,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      inOverview
                          ? Icons.center_focus_strong_rounded
                          : Icons.fit_screen_rounded,
                      size: 11.5,
                      color: hovered
                          ? AppColors.textPrimary
                          : AppColors.textMuted,
                    ),
                    const SizedBox(width: 2.5),
                    Text(
                      inOverview ? focusLabel : overviewLabel,
                      style: TextStyle(
                        color: hovered
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (showReset) ...[
          const SizedBox(width: 8),
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => GestureDetector(
              key: const ValueKey('canvas-zoom-reset-btn'),
              behavior: HitTestBehavior.opaque,
              onTap: onReset,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.filter_center_focus_rounded,
                      size: 11.5,
                      color: hovered
                          ? AppColors.textPrimary
                          : AppColors.textMuted,
                    ),
                    const SizedBox(width: 2.5),
                    Text(
                      resetLabel,
                      style: TextStyle(
                        color: hovered
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
