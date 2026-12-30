import 'dart:math' as math;
import 'dart:typed_data' show Float32List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, setEquals, visibleForTesting;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerHoverEvent, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../base/step_clock.dart';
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

  /// Incremented when a cached static world `ui.Picture` (edges or LOD nodes)
  /// is recorded; exposed to assert zero CPU repaints during pan/zoom.
  @visibleForTesting
  static int debugStaticPictureBuildCount = 0;

  /// Current hovered node canonical id; exposed for stale-hover cleanup tests.
  @visibleForTesting
  static String? debugHoveredNodeFor(State state) =>
      (state as _OrchestratorGraphViewState)._hoveredNodeNotifier.value;

  /// Canonical id of the node currently being dragged, or `null` when idle.
  @visibleForTesting
  static String? debugDraggingNodeFor(State state) =>
      (state as _OrchestratorGraphViewState)._draggingNodeCanonical;

  /// Number of mounted interactive `_GraphNodeCard` widgets (0 in Canvas LOD).
  @visibleForTesting
  static int debugMountedNodeCardCountFor(State state) {
    final s = state as _OrchestratorGraphViewState;
    if (s._lodTierNotifier.value != _GraphLodTier.widgets) return 0;
    return s._visibleNodeCanonicals.length;
  }

  /// Whether the graph canvas is currently rendering in Canvas LOD mode.
  @visibleForTesting
  static bool debugIsLodModeFor(State state) =>
      (state as _OrchestratorGraphViewState)._lodTierNotifier.value !=
      _GraphLodTier.widgets;

  /// Active LOD tier name (`widgets`, `canvasDetail`, or `canvasMicro`).
  @visibleForTesting
  static String debugLodTierNameFor(State state) =>
      (state as _OrchestratorGraphViewState)._lodTierNotifier.value.name;

  /// Global screen center of [canonicalId] mapped through the active camera
  /// and fit matrix; exposed for LOD hover/tap regression tests.
  @visibleForTesting
  static Offset? debugNodeGlobalCenterFor(State state, String canonicalId) {
    final s = state as _OrchestratorGraphViewState;
    final rect = s._cachedLayout?.rects[canonicalId];
    final box = s._viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (rect == null || box == null || !box.hasSize) return null;
    final combined = s._camera.value * s._lastFitMatrix;
    final local = MatrixUtils.transformPoint(combined, rect.center);
    return box.localToGlobal(local);
  }

  /// Number of live (non-disposed) cached `ui.Picture` objects owned by state.
  @visibleForTesting
  static int debugActivePictureCountFor(State state) =>
      (state as _OrchestratorGraphViewState)._activePictureCount;

  /// Whether the coordinator <-> working active edge flow loop is ticking.
  @visibleForTesting
  static bool debugIsActiveFlowAnimatingFor(State state) =>
      (state as _OrchestratorGraphViewState)._activeFlowLoop.isGoing;

  /// Current active flow animation phase in `[0, 1)`.
  @visibleForTesting
  static double debugActiveFlowPhaseFor(State state) =>
      (state as _OrchestratorGraphViewState)._activeFlowLoop.value;

  /// Number of active coordinator <-> working luminous flow tracks.
  @visibleForTesting
  static int debugActiveFlowTrackCountFor(State state) =>
      (state as _OrchestratorGraphViewState)._activeFlowTracks.length;

  /// Snapshot of active flow tracks for curve-matching & drag-tracking tests.
  @visibleForTesting
  static List<({String workerId, Offset start, Offset tip, bool synthesized})>
  debugActiveFlowTracksFor(State state) => [
    for (final t in (state as _OrchestratorGraphViewState)._activeFlowTracks)
      (
        workerId: t.workerId,
        start: t.start,
        tip: t.tip,
        synthesized: t.synthesized,
      ),
  ];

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

enum _GraphLodTier { widgets, canvasDetail, canvasMicro }

class _OrchestratorGraphViewState extends State<OrchestratorGraphView> {
  static const double _preferredCanvasHeight = 208.0;
  static const double _nodeWidth = 168.0;
  static const double _nodeHeight = 52.0;
  static const double _scenePad = 64.0;
  static const double _panMargin = 240.0;
  static const double _baseMinUserScale = 0.6;
  static const double _maxUserScale = 2.4;
  static const double _nodeCullMarginX = 16.0;
  static const double _nodeCullMarginY = 16.0;

  /// Hybrid LOD thresholds with hysteresis: keeps mounted heavy
  /// `_GraphNodeCard` subtrees strictly bounded so 300+ node overviews mount
  /// zero Flutter node widgets and pan/zoom purely via GPU matrix transforms.
  static const int _lodEnterMaxWidgetNodes = 40;
  static const int _lodExitMaxWidgetNodes = 32;
  static const int _lodSmallGraphThreshold = 40;
  static const double _lodEnterMinScale = 0.52;
  static const double _lodExitMinScale = 0.56;

  /// Minimum on-screen card height (logical px) for drawing cached `TextPainter`
  /// titles in Canvas LOD mode; below this, clean dark cards + placeholder bars
  /// avoid blurry subpixel glyph soup.
  static const double _lodDetailMinCardPx = 16.0;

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
  ValueNotifier<_GraphLodTier> _lodTierNotifier = ValueNotifier<_GraphLodTier>(
    _GraphLodTier.widgets,
  );
  final ValueNotifier<int> _visibleNodesVersion = ValueNotifier<int>(0);
  final ValueNotifier<int> _dragOverlayVersion = ValueNotifier<int>(0);
  late Listenable _hoverOverlayRepaint = Listenable.merge([
    _hoveredNodeNotifier,
    _dragOverlayVersion,
  ]);
  late Listenable _lodHoverCardRepaint = Listenable.merge([
    _hoveredNodeNotifier,
    _lodTierNotifier,
  ]);
  late Listenable _canvasHitTestRepaint = Listenable.merge([
    _hoveredNodeNotifier,
    _lodTierNotifier,
  ]);
  final List<ChangeNotifier> _pendingDisposals = <ChangeNotifier>[];
  final _EdgeCountTextCache _edgeCountTextCache = _EdgeCountTextCache();
  final _DotGridBuffer _dotGridBuffer = _DotGridBuffer();

  // Shared-clock 30 FPS luminous pulse loop for coordinator <-> `working`
  // active edges (auto-stopped at 0% CPU when idle, reduced motion, or
  // TickerMode disabled).
  static const Duration _activeFlowPeriod = Duration(milliseconds: 2200);
  final StepLoop _activeFlowLoop = StepLoop(_activeFlowPeriod);
  List<_ActiveFlowTrack> _activeFlowTracks = const <_ActiveFlowTrack>[];
  int _activeFlowTracksVersion = 0;
  int _cachedFlowGeometryToken = -1;
  String? _cachedFlowDraggingNode;
  List<String> _cachedFlowWorkingIds = const <String>[];

  // Cached GPU display-list pictures and safe post-frame retirement queue.
  final List<ui.Picture> _retiredPictures = <ui.Picture>[];
  bool _pictureDrainScheduled = false;
  ui.Picture? _staticEdgesPicture;
  _StaticEdgesPictureSpec? _staticEdgesSpec;
  int _staticEdgesPictureVersion = 0;
  late final _LodNodesPictureCache _lodNodesCache = _LodNodesPictureCache(
    onRetirePicture: _retirePicture,
    onPictureBuilt: () {
      OrchestratorGraphView.debugStaticPictureBuildCount += 1;
    },
  );
  int _layoutStaticEdgesToken = 0;
  int _layoutGeometryToken = 0;

  final Map<String, Offset> _dragOffsets = <String, Offset>{};
  int _dragRevision = 0;
  String? _draggingNodeCanonical;
  bool _dragMovedDuringActivePan = false;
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

  // Viewport-culled mounted node canonical IDs (empty in Canvas LOD mode;
  // updated on camera pan/zoom ONLY when the visible set actually changes).
  List<String> _visibleNodeCanonicals = const <String>[];

  int get _activePictureCount =>
      (_staticEdgesPicture != null ? 1 : 0) + _lodNodesCache.activePictureCount;

  void _rebuildDerivedListenables() {
    _hoverOverlayRepaint = Listenable.merge([
      _hoveredNodeNotifier,
      _dragOverlayVersion,
    ]);
    _lodHoverCardRepaint = Listenable.merge([
      _hoveredNodeNotifier,
      _lodTierNotifier,
    ]);
    _canvasHitTestRepaint = Listenable.merge([
      _hoveredNodeNotifier,
      _lodTierNotifier,
    ]);
  }

  void _retirePicture(ui.Picture? picture) {
    if (picture == null) return;
    _retiredPictures.add(picture);
    if (_pictureDrainScheduled) return;
    _pictureDrainScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pictureDrainScheduled = false;
      if (_retiredPictures.isEmpty) return;
      final toDispose = List<ui.Picture>.of(_retiredPictures);
      _retiredPictures.clear();
      for (final p in toDispose) {
        p.dispose();
      }
    });
  }

  void _disposeAllPictures() {
    _staticEdgesPicture?.dispose();
    _staticEdgesPicture = null;
    _staticEdgesSpec = null;
    _lodNodesCache.disposeImmediate();
    for (final p in _retiredPictures) {
      p.dispose();
    }
    _retiredPictures.clear();
    _pictureDrainScheduled = false;
  }

  void _scheduleDispose(ChangeNotifier old) {
    _pendingDisposals.add(old);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingDisposals.remove(old)) {
        old.dispose();
      }
    });
  }

  /// Build-safe LOD tier sync: swaps in a fresh notifier when tier changes
  /// synchronously during `build` instead of notifying active listeners mid-build.
  void _syncLodTierSilently(_GraphLodTier next) {
    if (_lodTierNotifier.value == next) return;
    final oldLod = _lodTierNotifier;
    _lodTierNotifier = ValueNotifier<_GraphLodTier>(next);
    _scheduleDispose(oldLod);
    _rebuildDerivedListenables();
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

    _rebuildDerivedListenables();
  }

  void _clearActiveDragState() {
    _draggingNodeCanonical = null;
    _dragMovedDuringActivePan = false;
    _dragStartScenePos = null;
    _dragInitialOffset = Offset.zero;
  }

  void _syncActiveFlowLoop(
    BuildContext context, {
    required bool animationsDisabled,
    required bool tickerEnabled,
  }) {
    final shouldAnimate =
        _activeFlowTracks.isNotEmpty && !animationsDisabled && tickerEnabled;
    if (shouldAnimate) {
      _activeFlowLoop.isGoing
          ? _activeFlowLoop.keepTo(context)
          : _activeFlowLoop.start(context);
    } else if (_activeFlowLoop.isGoing) {
      _activeFlowLoop.stop();
    }
  }

  void _clearActiveFlowTracks() {
    if (_activeFlowTracks.isNotEmpty || _cachedFlowWorkingIds.isNotEmpty) {
      _activeFlowTracks = const <_ActiveFlowTrack>[];
      _cachedFlowWorkingIds = const <String>[];
      _cachedFlowGeometryToken = -1;
      _cachedFlowDraggingNode = null;
      _activeFlowTracksVersion += 1;
    }
    if (_activeFlowLoop.isGoing) {
      _activeFlowLoop.stop();
    }
  }

  static int _stablePhaseHash(String id) {
    var h = 0x811C9DC5;
    for (var i = 0; i < id.length; i++) {
      h ^= id.codeUnitAt(i);
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  static _ActiveFlowTrack? _synthesizeActiveFlowTrack({
    required String workerId,
    required Rect coordRect,
    required Rect workerRect,
    required bool isLeftToRight,
    required double phaseOffset,
  }) {
    final gapBottom = workerRect.top - coordRect.bottom;
    final gapTop = coordRect.top - workerRect.bottom;
    final gapRight = workerRect.left - coordRect.right;
    final gapLeft = coordRect.left - workerRect.right;
    final _PortSide fromSide;
    final _PortSide toSide;
    if (!isLeftToRight) {
      if (gapBottom >= 8) {
        fromSide = _PortSide.bottom;
        toSide = _PortSide.top;
      } else if (gapTop >= 8) {
        fromSide = _PortSide.top;
        toSide = _PortSide.bottom;
      } else if (gapRight >= 12) {
        fromSide = _PortSide.right;
        toSide = _PortSide.left;
      } else if (gapLeft >= 12) {
        fromSide = _PortSide.left;
        toSide = _PortSide.right;
      } else {
        final dx = workerRect.center.dx - coordRect.center.dx;
        final dy = workerRect.center.dy - coordRect.center.dy;
        if (dy.abs() >= dx.abs() * 0.45) {
          fromSide = dy >= 0 ? _PortSide.bottom : _PortSide.top;
          toSide = dy >= 0 ? _PortSide.top : _PortSide.bottom;
        } else {
          fromSide = dx >= 0 ? _PortSide.right : _PortSide.left;
          toSide = dx >= 0 ? _PortSide.left : _PortSide.right;
        }
      }
    } else {
      if (gapRight >= 16) {
        fromSide = _PortSide.right;
        toSide = _PortSide.left;
      } else if (gapLeft >= 16) {
        fromSide = _PortSide.left;
        toSide = _PortSide.right;
      } else if (gapBottom >= 8) {
        fromSide = _PortSide.bottom;
        toSide = _PortSide.top;
      } else {
        fromSide = _PortSide.top;
        toSide = _PortSide.bottom;
      }
    }

    final start = fromSide.pointOn(coordRect) + fromSide.normal * 3.2;
    final tip = toSide.pointOn(workerRect) + toSide.normal * 4.0;
    final dist = (tip - start).distance;
    if (dist < 2.0) return null;
    final isVertical =
        (fromSide == _PortSide.bottom && toSide == _PortSide.top) ||
        (fromSide == _PortSide.top && toSide == _PortSide.bottom);
    final handle = isVertical
        ? math.min(math.max(12.0, (tip.dy - start.dy).abs() * 0.48), 96.0)
        : (dist * 0.38).clamp(18.0, 88.0);
    final c1 = start + fromSide.normal * handle;
    final c2 = tip + toSide.normal * handle;
    return _ActiveFlowTrack(
      workerId: workerId,
      start: start,
      c1: c1,
      c2: c2,
      tip: tip,
      phaseOffset: phaseOffset,
      synthesized: true,
    );
  }

  /// Refreshes cached luminous flow curves between Coordinator and currently
  /// `working` agents. Skips all work when geometry and working set are
  /// unchanged (e.g. live streaming activity ticks or animation ticks).
  void _refreshActiveFlowTracks(_GraphLayout layout, _GraphModel model) {
    final coordRect = layout.rects['coordinator'];
    if (widget.snapshot.closed || coordRect == null) {
      _clearActiveFlowTracks();
      return;
    }

    final workingIds = <String>[];
    for (final node in model.nodes) {
      if (node.isCoordinator) continue;
      if (node.member?.status != OrchestratorLiveStatus.working) continue;
      if (!layout.rects.containsKey(node.canonicalId)) continue;
      workingIds.add(node.canonicalId);
    }
    if (workingIds.isEmpty) {
      _clearActiveFlowTracks();
      return;
    }

    if (_cachedFlowGeometryToken == _layoutGeometryToken &&
        _cachedFlowDraggingNode == _draggingNodeCanonical &&
        listEquals(_cachedFlowWorkingIds, workingIds)) {
      return;
    }

    // When dragging Coordinator (high-degree hub), read live routed edges
    // directly from `layout.edgesByNode['coordinator']` so curves stay locked
    // to the moving card on every frame.
    Map<String, List<_PreparedEdge>>? liveCoordEdgesByWorker;
    if (_draggingNodeCanonical == 'coordinator') {
      final coordEdges = layout.edgesByNode['coordinator'];
      if (coordEdges != null) {
        final workingSet = workingIds.toSet();
        liveCoordEdgesByWorker = <String, List<_PreparedEdge>>{};
        for (final pe in coordEdges) {
          final other = pe.edge.fromCanonical == 'coordinator'
              ? pe.edge.toCanonical
              : pe.edge.fromCanonical;
          if (workingSet.contains(other)) {
            (liveCoordEdgesByWorker[other] ??= <_PreparedEdge>[]).add(pe);
          }
        }
      }
    }

    final isLeftToRight = _cachedBaseLayout?.isLeftToRight ?? false;
    final built = <_ActiveFlowTrack>[];
    for (final workerId in workingIds) {
      final basePhase = (_stablePhaseHash(workerId) & 0xFF) / 256.0;
      final List<_PreparedEdge>? candidates = liveCoordEdgesByWorker != null
          ? liveCoordEdgesByWorker[workerId]
          : layout.edgesByNode[workerId];
      var matchedCount = 0;
      if (candidates != null) {
        for (final pe in candidates) {
          final fromC = pe.edge.fromCanonical;
          final toC = pe.edge.toCanonical;
          if (fromC != 'coordinator' && toC != 'coordinator') continue;
          final isInbound = toC == 'coordinator';
          built.add(
            _ActiveFlowTrack(
              workerId: workerId,
              start: pe.start,
              c1: pe.c1,
              c2: pe.c2,
              tip: pe.tip,
              phaseOffset: (basePhase + (isInbound ? 0.5 : 0.0)) % 1.0,
              synthesized: false,
            ),
          );
          matchedCount += 1;
        }
      }
      if (matchedCount == 0) {
        final workerRect = layout.rects[workerId];
        if (workerRect != null) {
          final synth = _synthesizeActiveFlowTrack(
            workerId: workerId,
            coordRect: coordRect,
            workerRect: workerRect,
            isLeftToRight: isLeftToRight,
            phaseOffset: basePhase,
          );
          if (synth != null) {
            built.add(synth);
          }
        }
      }
    }

    _activeFlowTracks = built;
    _cachedFlowGeometryToken = _layoutGeometryToken;
    _cachedFlowDraggingNode = _draggingNodeCanonical;
    _cachedFlowWorkingIds = workingIds;
    _activeFlowTracksVersion += 1;
  }

  @override
  void initState() {
    super.initState();
    _camera.addListener(_onCameraChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncActiveFlowLoop(
      context,
      animationsDisabled: MediaQuery.disableAnimationsOf(context),
      tickerEnabled: TickerMode.valuesOf(context).enabled,
    );
  }

  @override
  void didUpdateWidget(covariant OrchestratorGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.boardKey, widget.boardKey)) {
      _userActiveOnlyOverride = null;
      _hasResolvedInitialScope = false;
      _dragOffsets.clear();
      _clearActiveDragState();
      _clearActiveFlowTracks();
      _dragRevision += 1;
      _replaceCameraController(clearHover: true);
    }
  }

  @override
  void dispose() {
    _camera.removeListener(_onCameraChanged);
    _camera.dispose();
    _activeFlowLoop.dispose();
    _hoveredNodeNotifier.dispose();
    _lodTierNotifier.dispose();
    _dragOverlayVersion.dispose();
    for (final old in _pendingDisposals) {
      old.dispose();
    }
    _pendingDisposals.clear();
    _visibleNodesVersion.dispose();
    _disposeAllPictures();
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
      final hadActiveDragMove = _dragMovedDuringActivePan;
      _clearActiveDragState();
      if (hadActiveDragMove) {
        _dragRevision += 1;
      }
      _userActiveOnlyOverride = activeOnly;
      _lastEffectiveActiveOnly = activeOnly;
      _hasResolvedInitialScope = true;
      _replaceCameraController(clearHover: true);
    });
  }

  _GraphLodTier _canvasTierForScale(double effectiveScale) =>
      effectiveScale * _nodeHeight < _lodDetailMinCardPx
      ? _GraphLodTier.canvasMicro
      : _GraphLodTier.canvasDetail;

  ({_GraphLodTier tier, List<String> visibleWidgets, Rect? visRect})
  _resolveLodAndVisibleNodes(
    _GraphLayout layout,
    Size viewport, {
    required _GraphLodTier currentTier,
  }) {
    final effectiveScale = (layout.fitScale * _camera.value.getMaxScaleOnAxis())
        .clamp(0.05, 8.0);
    final currentlyInLod = currentTier != _GraphLodTier.widgets;

    // Fast path: scale is below the interactive widget threshold -> stay/enter
    // Canvas LOD immediately without scanning nodes or allocating widget lists.
    final minScale = currentlyInLod ? _lodExitMinScale : _lodEnterMinScale;
    if (effectiveScale < minScale && _draggingNodeCanonical == null) {
      return (
        tier: _canvasTierForScale(effectiveScale),
        visibleWidgets: const <String>[],
        visRect: null,
      );
    }

    final totalNodes = layout.rects.length;
    final int widgetCap;
    if (currentlyInLod) {
      widgetCap = totalNodes <= _lodSmallGraphThreshold
          ? _lodSmallGraphThreshold
          : _lodExitMaxWidgetNodes;
    } else {
      widgetCap = _lodEnterMaxWidgetNodes;
    }

    final visRect = _computeVisibleSceneRect(
      _camera.value,
      layout.fitMatrix,
      viewport,
    );
    final visible = _computeVisibleNodeCanonicals(
      layout,
      visRect,
      maxCount: _draggingNodeCanonical != null ? null : widgetCap,
    );
    if (visible == null) {
      return (
        tier: _canvasTierForScale(effectiveScale),
        visibleWidgets: const <String>[],
        visRect: visRect,
      );
    }
    return (
      tier: _GraphLodTier.widgets,
      visibleWidgets: visible,
      visRect: visRect,
    );
  }

  void _onCameraChanged() {
    final model = _cachedModel;
    final layout = _cachedLayout;
    final viewport = _lastViewportSize;
    if (model == null || layout == null || viewport == Size.zero) return;

    final resolved = _resolveLodAndVisibleNodes(
      layout,
      viewport,
      currentTier: _lodTierNotifier.value,
    );

    final prevTier = _lodTierNotifier.value;
    if (resolved.tier != prevTier) {
      _lodTierNotifier.value = resolved.tier;
      // When leaving Canvas LOD for Widget mode, clear LOD-tracked hover so a
      // card off the cursor never sticks; if the cursor is over a newly mounted
      // `_GraphNodeCard`, its `MouseRegion` immediately fires `onEnter`.
      if (prevTier != _GraphLodTier.widgets &&
          resolved.tier == _GraphLodTier.widgets &&
          _hoveredNodeNotifier.value != null) {
        _hoveredNodeNotifier.value = null;
      }
    }

    final hovered = _hoveredNodeNotifier.value;
    if (hovered != null) {
      if (resolved.tier == _GraphLodTier.widgets) {
        if (!resolved.visibleWidgets.contains(hovered)) {
          _hoveredNodeNotifier.value = null;
        }
      } else {
        final rect = layout.rects[hovered];
        final visRect =
            resolved.visRect ??
            _computeVisibleSceneRect(_camera.value, layout.fitMatrix, viewport);
        if (rect == null || (visRect != null && !rect.overlaps(visRect))) {
          _hoveredNodeNotifier.value = null;
        }
      }
    }

    if (!listEquals(resolved.visibleWidgets, _visibleNodeCanonicals)) {
      _visibleNodeCanonicals = resolved.visibleWidgets;
      _visibleNodesVersion.value += 1;
    }
  }

  /// Returns visible node canonical IDs in [visRect], or `null` immediately
  /// if [maxCount] is exceeded (O(log N + maxCount) spatial culling).
  List<String>? _computeVisibleNodeCanonicals(
    _GraphLayout layout,
    Rect? visRect, {
    int? maxCount,
  }) {
    final sorted = layout.sortedNodesByX;
    if (sorted.isEmpty) return const <String>[];

    if (visRect == null) {
      if (maxCount != null && sorted.length > maxCount) return null;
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
        if (maxCount != null && result.length > maxCount) {
          return null;
        }
      }
    }
    if (dragging != null &&
        !draggingIncluded &&
        layout.rects.containsKey(dragging)) {
      result.add(dragging);
    }
    return result;
  }

  /// O(log N) spatial hit test in scene coordinates for Canvas LOD hover/tap.
  String? _hitTestNodeInScene(_GraphLayout layout, Offset scenePos) {
    final sorted = layout.sortedNodesByX;
    if (sorted.isEmpty) return null;
    const halfW = _nodeWidth * 0.5;
    final minCx = scenePos.dx - halfW;
    final maxCx = scenePos.dx + halfW;
    var lo = 0;
    var hi = sorted.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sorted[mid].cx < minCx) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    String? hit;
    for (var i = lo; i < sorted.length; i++) {
      final entry = sorted[i];
      if (entry.cx > maxCx) break;
      if (entry.rect.contains(scenePos)) {
        hit = entry.id;
      }
    }
    return hit;
  }

  void _onLodCanvasHover(PointerHoverEvent event) {
    if (_lodTierNotifier.value == _GraphLodTier.widgets) return;
    final layout = _cachedLayout;
    if (layout == null) return;
    final scenePos = _globalToScene(event.position);
    final hit = scenePos != null ? _hitTestNodeInScene(layout, scenePos) : null;
    if (_hoveredNodeNotifier.value != hit) {
      _hoveredNodeNotifier.value = hit;
    }
  }

  void _onLodCanvasExit() {
    if (_lodTierNotifier.value == _GraphLodTier.widgets) return;
    if (_hoveredNodeNotifier.value != null) {
      _hoveredNodeNotifier.value = null;
    }
  }

  void _onLodCanvasTapUp(TapUpDetails details) {
    if (_lodTierNotifier.value == _GraphLodTier.widgets) return;
    final onTapNode = widget.onTapNode;
    final layout = _cachedLayout;
    final model = _cachedModel;
    if (onTapNode == null || layout == null || model == null) return;
    final scenePos = _globalToScene(details.globalPosition);
    if (scenePos == null) return;
    final hit = _hitTestNodeInScene(layout, scenePos);
    if (hit == null) return;
    final node = model.nodeByCanonical[hit];
    if (node == null || node.isCoordinator) return;
    onTapNode(node.id);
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
        _clearActiveDragState();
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
      _dragMovedDuringActivePan = false;
      _dragStartScenePos = scene;
      _dragInitialOffset = _dragOffsets[canonicalId] ?? Offset.zero;
    });
  }

  void _onNodePanUpdate(String canonicalId, DragUpdateDetails details) {
    final Offset next;
    final currentScene = _globalToScene(details.globalPosition);
    if (_draggingNodeCanonical == canonicalId &&
        _dragStartScenePos != null &&
        currentScene != null) {
      next = _dragInitialOffset + (currentScene - _dragStartScenePos!);
    } else {
      if (details.delta == Offset.zero) return;
      final scale = (_camera.value * _lastFitMatrix).getMaxScaleOnAxis().clamp(
        0.15,
        4.0,
      );
      final prev = _dragOffsets[canonicalId] ?? Offset.zero;
      next = prev + details.delta / scale;
    }
    if (next == _dragOffsets[canonicalId]) return;
    _dragOffsets[canonicalId] = next;
    _dragMovedDuringActivePan = true;

    final model = _cachedModel;
    final layout = _cachedLayout;
    final base = _cachedBaseLayout;
    final viewport = _lastViewportSize;
    if (model != null &&
        layout != null &&
        base != null &&
        viewport != Size.zero &&
        base.baseRects.containsKey(canonicalId)) {
      // Incremental drag update: shifts ONLY the dragged node and re-routes
      // ONLY its incident edges — zero full 629-edge layout recomputes and
      // zero static `ui.Picture` rebuilds while dragging!
      final updated = _applyIncrementalNodeDrag(
        prev: layout,
        base: base,
        model: model,
        viewport: viewport,
        draggedId: canonicalId,
        dragOffset: next,
      );
      _dragRevision += 1;
      _cachedLayoutDragRevision = _dragRevision;
      _cachedLayout = updated;
      _layoutGeometryToken += 1;
      _dragOverlayVersion.value += 1;
      setState(() {});
      return;
    }

    setState(() {
      _dragRevision += 1;
    });
  }

  void _onNodePanEnd(String canonicalId) {
    if (_draggingNodeCanonical != canonicalId) return;
    final moved = _dragMovedDuringActivePan;
    setState(() {
      _clearActiveDragState();
      if (moved) {
        // Finalize optimal 4-pass port routing once on drop and bake all edges
        // cleanly back into the static Picture.
        _dragRevision += 1;
      }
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
    // active workers exist; for historical-only mega-graphs include at least
    // one full top row (`histPrimaryCols`) so the focus bounding box stays
    // horizontally centered on the coordinator instead of drifting left.
    final histFocusCount = math.max(8, histPrimaryCols);
    final focusIds = <String>[
      if (coord != null) coord.canonicalId,
      if (orderedActive.isNotEmpty)
        ...orderedActive.take(12).map((n) => n.canonicalId)
      else
        ...orderedHistorical.take(histFocusCount).map((n) => n.canonicalId),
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
    _layoutStaticEdgesToken += 1;
    _layoutGeometryToken += 1;
    if (model.nodes.isEmpty) {
      return _GraphLayout(
        rects: const {},
        sortedNodesByX: const [],
        preparedEdges: const [],
        edgesByNode: const {},
        visibleEdges: const [],
        visibleEdgeIndicesByNode: const {},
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
    final visibleEdgeIndicesByNode = <String, List<int>>{};
    for (var i = 0; i < visibleEdges.length; i++) {
      final edge = visibleEdges[i];
      (visibleEdgeIndicesByNode[edge.fromCanonical] ??= <int>[]).add(i);
      (visibleEdgeIndicesByNode[edge.toCanonical] ??= <int>[]).add(i);
    }

    final preparedEdges = _prepareRoutedEdges(
      edges: visibleEdges,
      rects: rects,
      sortedNodesByX: sortedNodesByX,
      activeWorkerIds: model.activeWorkerIds,
      isLeftToRight: base.isLeftToRight,
    );
    final edgesByNode = _indexPreparedEdgesByNode(preparedEdges);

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
      edgesByNode: edgesByNode,
      visibleEdges: visibleEdges,
      visibleEdgeIndicesByNode: visibleEdgeIndicesByNode,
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

  static Map<String, List<_PreparedEdge>> _indexPreparedEdgesByNode(
    List<_PreparedEdge> preparedEdges,
  ) {
    final map = <String, List<_PreparedEdge>>{};
    for (final pe in preparedEdges) {
      (map[pe.edge.fromCanonical] ??= <_PreparedEdge>[]).add(pe);
      (map[pe.edge.toCanonical] ??= <_PreparedEdge>[]).add(pe);
    }
    return map;
  }

  /// Incrementally updates only [draggedId]'s rect, spatial index entry, pan
  /// bounds, and incident edges during active pointer drag.
  _GraphLayout _applyIncrementalNodeDrag({
    required _GraphLayout prev,
    required _GraphBaseLayout base,
    required _GraphModel model,
    required Size viewport,
    required String draggedId,
    required Offset dragOffset,
  }) {
    final nextRect = base.baseRects[draggedId]!.shift(dragOffset);
    final rects = Map<String, Rect>.of(prev.rects)..[draggedId] = nextRect;

    // Update sortedNodesByX with O(N) insertion repair instead of full sort.
    final sortedNodesByX = List<_IndexedNodeRect>.of(prev.sortedNodesByX);
    final updatedEntry = _IndexedNodeRect(
      id: draggedId,
      rect: nextRect,
      cx: nextRect.center.dx,
      cy: nextRect.center.dy,
    );
    var idx = sortedNodesByX.indexWhere((e) => e.id == draggedId);
    if (idx >= 0) {
      sortedNodesByX[idx] = updatedEntry;
      while (idx > 0 && sortedNodesByX[idx - 1].cx > updatedEntry.cx) {
        sortedNodesByX[idx] = sortedNodesByX[idx - 1];
        idx -= 1;
      }
      while (idx < sortedNodesByX.length - 1 &&
          sortedNodesByX[idx + 1].cx < updatedEntry.cx) {
        sortedNodesByX[idx] = sortedNodesByX[idx + 1];
        idx += 1;
      }
      sortedNodesByX[idx] = updatedEntry;
    }

    var rectMinX = double.infinity;
    var rectMinY = double.infinity;
    var rectMaxX = double.negativeInfinity;
    var rectMaxY = double.negativeInfinity;
    for (final rect in rects.values) {
      if (rect.left < rectMinX) rectMinX = rect.left;
      if (rect.top < rectMinY) rectMinY = rect.top;
      if (rect.right > rectMaxX) rectMaxX = rect.right;
      if (rect.bottom > rectMaxY) rectMaxY = rect.bottom;
    }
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

    final incidentIndices = prev.visibleEdgeIndicesByNode[draggedId];
    if (incidentIndices == null || incidentIndices.isEmpty) {
      return _GraphLayout(
        rects: rects,
        sortedNodesByX: sortedNodesByX,
        preparedEdges: prev.preparedEdges,
        edgesByNode: prev.edgesByNode,
        visibleEdges: prev.visibleEdges,
        visibleEdgeIndicesByNode: prev.visibleEdgeIndicesByNode,
        sceneSize: Size(sceneW, sceneH),
        fitMatrix: prev.fitMatrix,
        fitScale: prev.fitScale,
        overviewFitMatrix: prev.overviewFitMatrix,
        overviewFitScale: prev.overviewFitScale,
        overviewCameraMatrix: prev.overviewCameraMatrix,
        boundaryMargin: boundaryMargin,
        sectionDivider: prev.sectionDivider,
        hasActiveAndHistorical: prev.hasActiveAndHistorical,
      );
    }

    final incidentRaw = <_GraphEdgeData>[
      for (final i in incidentIndices) prev.visibleEdges[i],
    ];
    final reroutedIncident = incidentRaw.length <= 24
        ? _prepareRoutedEdges(
            edges: incidentRaw,
            rects: rects,
            sortedNodesByX: sortedNodesByX,
            activeWorkerIds: model.activeWorkerIds,
            isLeftToRight: base.isLeftToRight,
          )
        : _prepareFastDragEdges(
            edges: incidentRaw,
            rects: rects,
            activeWorkerIds: model.activeWorkerIds,
            isLeftToRight: base.isLeftToRight,
          );

    // Replace incident edges in edgesByNode[draggedId], refresh direct
    // neighbors for small-degree workers so hovering a neighbor during drag
    // paints live coordinates, and update preparedEdges for geometry probes.
    final updatedEdgesByNode = Map<String, List<_PreparedEdge>>.of(
      prev.edgesByNode,
    )..[draggedId] = reroutedIncident;
    var updatedPreparedEdges = prev.preparedEdges;
    if (incidentRaw.length <= 24 &&
        reroutedIncident.length == incidentIndices.length &&
        prev.preparedEdges.length == prev.visibleEdges.length) {
      updatedPreparedEdges = List<_PreparedEdge>.of(prev.preparedEdges);
      final reroutedByNeighbor = <String, List<_PreparedEdge>>{};
      for (var k = 0; k < incidentIndices.length; k++) {
        final pe = reroutedIncident[k];
        updatedPreparedEdges[incidentIndices[k]] = pe;
        final other = pe.edge.fromCanonical == draggedId
            ? pe.edge.toCanonical
            : pe.edge.fromCanonical;
        if (other != draggedId) {
          (reroutedByNeighbor[other] ??= <_PreparedEdge>[]).add(pe);
        }
      }
      for (final entry in reroutedByNeighbor.entries) {
        final prevOther = prev.edgesByNode[entry.key];
        if (prevOther == null) continue;
        updatedEdgesByNode[entry.key] = [
          for (final existing in prevOther)
            if (existing.edge.fromCanonical != draggedId &&
                existing.edge.toCanonical != draggedId)
              existing,
          ...entry.value,
        ];
      }
    }

    return _GraphLayout(
      rects: rects,
      sortedNodesByX: sortedNodesByX,
      preparedEdges: updatedPreparedEdges,
      edgesByNode: updatedEdgesByNode,
      visibleEdges: prev.visibleEdges,
      visibleEdgeIndicesByNode: prev.visibleEdgeIndicesByNode,
      sceneSize: Size(sceneW, sceneH),
      fitMatrix: prev.fitMatrix,
      fitScale: prev.fitScale,
      overviewFitMatrix: prev.overviewFitMatrix,
      overviewFitScale: prev.overviewFitScale,
      overviewCameraMatrix: prev.overviewCameraMatrix,
      boundaryMargin: boundaryMargin,
      sectionDivider: prev.sectionDivider,
      hasActiveAndHistorical: prev.hasActiveAndHistorical,
    );
  }

  /// Single-pass O(K) routing for high-degree hub nodes (e.g. coordinator with
  /// 300+ spokes) during active drag; full 4-pass routing runs once on drop.
  List<_PreparedEdge> _prepareFastDragEdges({
    required List<_GraphEdgeData> edges,
    required Map<String, Rect> rects,
    required Set<String> activeWorkerIds,
    required bool isLeftToRight,
  }) {
    final prepared = <_PreparedEdge>[];
    for (final edge in edges) {
      final src = rects[edge.fromCanonical];
      final dst = rects[edge.toCanonical];
      if (src == null || dst == null) continue;
      final dx = dst.center.dx - src.center.dx;
      final dy = dst.center.dy - src.center.dy;
      final _PortSide fromSide;
      final _PortSide toSide;
      if (!isLeftToRight ? dy.abs() >= dx.abs() * 0.45 : dx.abs() < dy.abs()) {
        if (dy >= 0) {
          fromSide = _PortSide.bottom;
          toSide = _PortSide.top;
        } else {
          fromSide = _PortSide.top;
          toSide = _PortSide.bottom;
        }
      } else {
        if (dx >= 0) {
          fromSide = _PortSide.right;
          toSide = _PortSide.left;
        } else {
          fromSide = _PortSide.left;
          toSide = _PortSide.right;
        }
      }
      final sourceAnchor = fromSide.pointOn(src);
      final targetAnchor = toSide.pointOn(dst);
      final start = sourceAnchor + fromSide.normal * 3.2;
      final tip = targetAnchor + toSide.normal * 4.0;
      final dist = (tip - start).distance;
      if (dist < 2) continue;
      final handle = (dist * 0.36).clamp(16.0, 88.0);
      final c1 = start + fromSide.normal * handle;
      final c2 = tip + toSide.normal * handle;
      final tangent = tip - c2;
      final dir = tangent.distance > 0.001 ? tangent : -toSide.normal;
      final arrowAngle = math.atan2(dir.dy, dir.dx);
      const arrowSpread = 0.50;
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
          mid: _cubicMidpoint(start, c1, c2, tip),
          arrowWing1: Offset(
            -math.cos(arrowAngle - arrowSpread),
            -math.sin(arrowAngle - arrowSpread),
          ),
          arrowWing2: Offset(
            -math.cos(arrowAngle + arrowSpread),
            -math.sin(arrowAngle + arrowSpread),
          ),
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

  ui.Picture _ensureStaticEdgesPicture({
    required _GraphLayout layout,
    required String? archiveDividerLabel,
    required bool isDark,
    required Color accentColor,
    required Color edgeColor,
    required Color portFillColor,
    required Color dividerColor,
    required Color dividerTextColor,
    required Color labelBgColor,
    required Color labelBorderColor,
    required Color labelTextColor,
    required double countFontSize,
  }) {
    final spec = _StaticEdgesPictureSpec(
      layoutToken: _layoutStaticEdgesToken,
      excludedDragNode: _draggingNodeCanonical,
      sectionDivider: layout.sectionDivider,
      sectionDividerLabel: archiveDividerLabel,
      isDark: isDark,
      accentColor: accentColor,
      edgeColor: edgeColor,
      portFillColor: portFillColor,
      dividerColor: dividerColor,
      dividerTextColor: dividerTextColor,
      labelBgColor: labelBgColor,
      labelBorderColor: labelBorderColor,
      labelTextColor: labelTextColor,
      countFontSize: countFontSize,
    );
    final existing = _staticEdgesPicture;
    if (existing != null && _staticEdgesSpec == spec) {
      return existing;
    }
    _retirePicture(existing);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    _paintStaticEdgesLayer(
      canvas: canvas,
      preparedEdges: layout.preparedEdges,
      excludedDragNode: _draggingNodeCanonical,
      sectionDivider: layout.sectionDivider,
      sectionDividerLabel: archiveDividerLabel,
      isDark: isDark,
      accentColor: accentColor,
      edgeColor: edgeColor,
      portFillColor: portFillColor,
      dividerColor: dividerColor,
      dividerTextColor: dividerTextColor,
      labelBgColor: labelBgColor,
      labelBorderColor: labelBorderColor,
      labelTextColor: labelTextColor,
      textCache: _edgeCountTextCache,
      countFontSize: countFontSize,
    );
    final built = recorder.endRecording();
    _staticEdgesPicture = built;
    _staticEdgesSpec = spec;
    _staticEdgesPictureVersion += 1;
    OrchestratorGraphView.debugStaticPictureBuildCount += 1;
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final model = _getModel();
    if (_dragOffsets.isNotEmpty) {
      _dragOffsets.removeWhere((k, _) => !model.nodeByCanonical.containsKey(k));
    }
    if (_draggingNodeCanonical != null &&
        !model.nodeByCanonical.containsKey(_draggingNodeCanonical)) {
      final hadMoved = _dragMovedDuringActivePan;
      _clearActiveDragState();
      if (hadMoved) {
        _dragRevision += 1;
      }
    }
    final activeOnly = _resolveActiveOnly(model);
    if (_hasResolvedInitialScope && activeOnly != _lastEffectiveActiveOnly) {
      // Auto-flip between Active-only and All (e.g. crossing the historical
      // threshold or last active worker stopping): clear any active drag and
      // safely reset camera to identity without notifying listeners mid-build.
      final hadMoved = _dragMovedDuringActivePan;
      _clearActiveDragState();
      if (hadMoved) {
        _dragRevision += 1;
      }
      _replaceCameraController(clearHover: true);
    }
    _hasResolvedInitialScope = true;
    _lastEffectiveActiveOnly = activeOnly;
    final showScopeToggle =
        model.activeWorkerCount > 0 && model.historicalWorkerCount > 0;
    final totalWorkerCount =
        model.activeWorkerCount + model.historicalWorkerCount;

    final l10n = context.l10n;
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final surfaceStyle = ThemeSurfaceStyle.current;
    if (model.nodes.isEmpty) {
      _lastArchiveDividerLabel = null;
      _dragOffsets.clear();
      _clearActiveDragState();
      _clearActiveFlowTracks();
      if (_staticEdgesPicture != null) {
        _retirePicture(_staticEdgesPicture);
        _staticEdgesPicture = null;
        _staticEdgesSpec = null;
      }
      _lodNodesCache.clearSpec();
      _syncLodTierSilently(_GraphLodTier.widgets);
    }
    final hovered = _hoveredNodeNotifier.value;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dotColor = AppColors.text.withValues(alpha: isDark ? 0.095 : 0.11);
    final accent = AppColors.accent;
    final edgeBase = AppColors.textMuted;
    final countFontSize = MediaQuery.textScalerOf(context).scale(9.5);
    final dividerColor = AppColors.text.withValues(alpha: isDark ? 0.09 : 0.10);
    final dividerTextColor = AppColors.textFaint;
    final portFillColor = AppColors.bubbleFill;
    final labelBgColor = AppColors.surfaceRaised;
    final labelBorderColor = AppColors.partBorder;
    final labelTextColor = AppColors.textPrimary;
    final nodeFillColor = AppColors.bubbleFill;
    final nodeHoveredFillColor = Color.alphaBlend(
      AppColors.bubbleHover,
      nodeFillColor,
    );
    final nodeTextColor = AppColors.text;
    final nodePrimaryTextColor = AppColors.textPrimary;
    final nodeMutedColor = AppColors.textMuted;
    final passColor = AppColors.added;
    final warnColor = AppColors.caution;
    final rejectColor = AppColors.removed;

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        if ((outerConstraints.maxHeight.isFinite &&
                outerConstraints.maxHeight <= 0) ||
            (outerConstraints.maxWidth.isFinite &&
                outerConstraints.maxWidth <= 0)) {
          _clearActiveFlowTracks();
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
                            buffer: _dotGridBuffer,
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
                    _clearActiveFlowTracks();
                    return const SizedBox.shrink();
                  }
                  final viewport = Size(vw, vh);
                  final layout = _getLayout(
                    model,
                    viewport,
                    activeOnly: activeOnly,
                  );
                  if (_draggingNodeCanonical != null &&
                      !layout.rects.containsKey(_draggingNodeCanonical)) {
                    // Dragged card was hidden (e.g. demoted out of activeOnly
                    // scope) without Flutter firing onPanEnd: clear drag state
                    // before LOD resolution and static edges Picture lookup.
                    _clearActiveDragState();
                  }
                  _lastViewportSize = viewport;
                  _lastFitMatrix = layout.fitMatrix;

                  _refreshActiveFlowTracks(layout, model);
                  _syncActiveFlowLoop(
                    context,
                    animationsDisabled: animationsDisabled,
                    tickerEnabled: tickerEnabled,
                  );
                  final activeFlowAnimated =
                      _activeFlowTracks.isNotEmpty &&
                      !animationsDisabled &&
                      tickerEnabled;

                  final resolvedLod = _resolveLodAndVisibleNodes(
                    layout,
                    viewport,
                    currentTier: _lodTierNotifier.value,
                  );
                  _syncLodTierSilently(resolvedLod.tier);
                  _visibleNodeCanonicals = resolvedLod.visibleWidgets;

                  final archiveDividerLabel = layout.sectionDivider != null
                      ? l10n.orchestratorGraphArchiveSection(
                          layout.sectionDivider!.count,
                        )
                      : null;
                  _lastArchiveDividerLabel = archiveDividerLabel;

                  final staticEdgesPicture = _ensureStaticEdgesPicture(
                    layout: layout,
                    archiveDividerLabel: archiveDividerLabel,
                    isDark: isDark,
                    accentColor: accent,
                    edgeColor: edgeBase,
                    portFillColor: portFillColor,
                    dividerColor: dividerColor,
                    dividerTextColor: dividerTextColor,
                    labelBgColor: labelBgColor,
                    labelBorderColor: labelBorderColor,
                    labelTextColor: labelTextColor,
                    countFontSize: countFontSize,
                  );

                  // Defer LOD visual spec refresh while actively dragging a
                  // card in Widget mode so drag frames stay O(deg(v)) with
                  // zero per-pixel O(N) LOD entry rebuilds.
                  final lodSpecVersion = _draggingNodeCanonical != null
                      ? _lodNodesCache.specVersion
                      : _lodNodesCache.updateSpec(
                          geometryToken: _layoutGeometryToken,
                          layout: layout,
                          model: model,
                          coordinatorStreaming: widget.coordinatorStreaming,
                          isDark: isDark,
                          fillColor: nodeFillColor,
                          textColor: nodeTextColor,
                          mutedColor: nodeMutedColor,
                          accentColor: accent,
                          passColor: passColor,
                          warnColor: warnColor,
                          rejectColor: rejectColor,
                        );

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

                  final interactiveViewer = InteractiveViewer(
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
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // 1. Static cached edges + section divider Picture
                            //    (GPU-transformed on pan/zoom; 0 CPU repaints).
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey(
                                      'orchestrator-graph-painter',
                                    ),
                                    isComplex: true,
                                    willChange: false,
                                    painter: _StaticGraphEdgesPainter(
                                      picture: staticEdgesPicture,
                                      pictureVersion:
                                          _staticEdgesPictureVersion,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // 1b. Pure luminous flow pulses along coordinator
                            //     <-> `working` agent curves (isolated
                            //     RepaintBoundary driven only by 30 FPS
                            //     StepLoop; 0 widget/Picture/layout rebuilds).
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey(
                                      'orchestrator-graph-active-flow-painter',
                                    ),
                                    willChange: activeFlowAnimated,
                                    painter: _GraphActiveFlowPainter(
                                      loop: _activeFlowLoop,
                                      tracks: _activeFlowTracks,
                                      tracksVersion: _activeFlowTracksVersion,
                                      animated: activeFlowAnimated,
                                      isDark: isDark,
                                      accentColor: accent,
                                      style: surfaceStyle,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // 2. Dynamic hover spotlight & active-drag edges
                            //    (listens ONLY to hover & drag; NEVER camera).
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey(
                                      'orchestrator-graph-hover-painter',
                                    ),
                                    willChange: true,
                                    painter: _GraphHoverOverlayPainter(
                                      repaint: _hoverOverlayRepaint,
                                      hoveredNode: _hoveredNodeNotifier,
                                      draggingNode: _draggingNodeCanonical,
                                      geometryToken: _layoutGeometryToken,
                                      layoutProvider: () => _cachedLayout,
                                      isDark: isDark,
                                      accentColor: accent,
                                      edgeColor: edgeBase,
                                      portFillColor: portFillColor,
                                      labelBgColor: labelBgColor,
                                      labelBorderColor: labelBorderColor,
                                      labelTextColor: labelTextColor,
                                      textCache: _edgeCountTextCache,
                                      countFontSize: countFontSize,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // 3. Static cached LOD node cards Picture (0 heavy
                            //    Flutter widgets mounted in Canvas LOD mode).
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey(
                                      'orchestrator-graph-lod-nodes-painter',
                                    ),
                                    isComplex: true,
                                    willChange: false,
                                    painter: _StaticLodNodesPainter(
                                      lodTier: _lodTierNotifier,
                                      cache: _lodNodesCache,
                                      specVersion: lodSpecVersion,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // 4. Hovered node highlight card in Canvas LOD mode
                            //    (listens ONLY to hover & LOD tier; NEVER camera).
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey(
                                      'orchestrator-graph-lod-hover-card-painter',
                                    ),
                                    willChange: true,
                                    painter: _GraphLodHoverCardPainter(
                                      repaint: _lodHoverCardRepaint,
                                      hoveredNode: _hoveredNodeNotifier,
                                      lodTier: _lodTierNotifier,
                                      cache: _lodNodesCache,
                                      specVersion: lodSpecVersion,
                                      isDark: isDark,
                                      hoveredFillColor: nodeHoveredFillColor,
                                      accentColor: accent,
                                      primaryTextColor: nodePrimaryTextColor,
                                      mutedColor: nodeMutedColor,
                                      passColor: passColor,
                                      warnColor: warnColor,
                                      rejectColor: rejectColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // 5. Interactive optical-glass node cards in near
                            //    view (strictly bounded; 0 mounted in LOD).
                            Positioned.fill(
                              child: ValueListenableBuilder<int>(
                                valueListenable: _visibleNodesVersion,
                                builder: (context, _, _) {
                                  if (_lodTierNotifier.value !=
                                          _GraphLodTier.widgets ||
                                      _visibleNodeCanonicals.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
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
                                                onPanEnd: (_) => _onNodePanEnd(
                                                  node.canonicalId,
                                                ),
                                                onPanCancel: () =>
                                                    _onNodePanEnd(
                                                      node.canonicalId,
                                                    ),
                                                onTap:
                                                    node.isCoordinator ||
                                                        widget.onTapNode == null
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
                                                  coordinatorEffort:
                                                      widget.coordinatorEffort,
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
                                                      widget.onTapNode != null,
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
                          ],
                        ),
                      ),
                    ),
                  );

                  return ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Dot-grid backdrop (batched drawRawPoints, auto-fades
                        // out in low-zoom overview for zero overhead).
                        Positioned.fill(
                          child: IgnorePointer(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _DotGridPainter(
                                  camera: _camera,
                                  fitMatrix: layout.fitMatrix,
                                  dotColor: dotColor,
                                  buffer: _dotGridBuffer,
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Interactive pan/zoom canvas with LOD spatial hit-test
                        // wrapper (child InteractiveViewer never rebuilds on
                        // hover or LOD tier flips).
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
                          child: ListenableBuilder(
                            listenable: _canvasHitTestRepaint,
                            builder: (context, child) {
                              final inLod =
                                  _lodTierNotifier.value !=
                                  _GraphLodTier.widgets;
                              final hoveredId = _hoveredNodeNotifier.value;
                              final clickableHit =
                                  inLod &&
                                  hoveredId != null &&
                                  hoveredId != 'coordinator' &&
                                  widget.onTapNode != null;
                              return MouseRegion(
                                cursor: clickableHit
                                    ? SystemMouseCursors.click
                                    : MouseCursor.defer,
                                onHover: inLod ? _onLodCanvasHover : null,
                                onExit: inLod
                                    ? (_) => _onLodCanvasExit()
                                    : null,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onTapUp: inLod ? _onLodCanvasTapUp : null,
                                  child: child,
                                ),
                              );
                            },
                            child: interactiveViewer,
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
    required this.edgesByNode,
    required this.visibleEdges,
    required this.visibleEdgeIndicesByNode,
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
  final Map<String, List<_PreparedEdge>> edgesByNode;
  final List<_GraphEdgeData> visibleEdges;
  final Map<String, List<int>> visibleEdgeIndicesByNode;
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

/// Reusable scratch buffer and Paint for batched [_DotGridPainter] rendering.
final class _DotGridBuffer {
  Float32List _coords = Float32List(0);
  final Paint paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;

  Float32List ensureCapacity(int floatCount) {
    if (_coords.length < floatCount) {
      _coords = Float32List(floatCount);
    }
    return _coords;
  }
}

class _DotGridPainter extends CustomPainter {
  const _DotGridPainter({
    required this.camera,
    required this.fitMatrix,
    required this.dotColor,
    required this.buffer,
  }) : super(repaint: camera);

  static const double _fadeOutMinScale = 0.25;
  static const double _fadeInFullScale = 0.45;
  static const int _maxDotsPerFrame = 900;

  final ValueListenable<Matrix4> camera;
  final Matrix4 fitMatrix;
  final Color dotColor;
  final _DotGridBuffer buffer;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final matrix = camera.value * fitMatrix;
    final scale = matrix.getMaxScaleOnAxis().clamp(0.10, 4.0);
    // Fade out and skip dot grid in far overview mode where hundreds of nodes
    // already supply spatial rhythm and tiny dots only waste GPU work.
    if (scale <= _fadeOutMinScale) return;

    final fade =
        ((scale - _fadeOutMinScale) / (_fadeInFullScale - _fadeOutMinScale))
            .clamp(0.0, 1.0);
    var step = 22.0 * scale;
    while (step < 20.0) {
      step *= 2;
    }
    while (step > 44.0) {
      step /= 2;
    }
    while ((size.width / step) * (size.height / step) > _maxDotsPerFrame) {
      step *= 2;
    }

    final tx = matrix.storage[12];
    final ty = matrix.storage[13];
    final startX = ((tx % step) + step) % step;
    final startY = ((ty % step) + step) % step;

    final cols = ((size.width - startX) / step).ceil().clamp(0, 200);
    final rows = ((size.height - startY) / step).ceil().clamp(0, 200);
    final maxPoints = cols * rows;
    if (maxPoints <= 0) return;

    final coords = buffer.ensureCapacity(maxPoints * 2);
    var offset = 0;
    for (var x = startX; x < size.width; x += step) {
      for (var y = startY; y < size.height; y += step) {
        if (offset + 2 > coords.length) break;
        coords[offset++] = x;
        coords[offset++] = y;
      }
    }
    if (offset == 0) return;

    final r = (1.05 * math.sqrt(scale)).clamp(0.85, 1.45);
    buffer.paint
      ..color = dotColor.withValues(alpha: dotColor.a * fade)
      ..strokeWidth = r * 2.0;

    final view = offset == coords.length
        ? coords
        : Float32List.sublistView(coords, 0, offset);
    canvas.drawRawPoints(ui.PointMode.points, view, buffer.paint);
  }

  @override
  bool shouldRepaint(_DotGridPainter old) =>
      !identical(old.camera, camera) ||
      old.fitMatrix != fitMatrix ||
      old.dotColor != dotColor;
}

@immutable
class _StaticEdgesPictureSpec {
  const _StaticEdgesPictureSpec({
    required this.layoutToken,
    required this.excludedDragNode,
    required this.sectionDivider,
    required this.sectionDividerLabel,
    required this.isDark,
    required this.accentColor,
    required this.edgeColor,
    required this.portFillColor,
    required this.dividerColor,
    required this.dividerTextColor,
    required this.labelBgColor,
    required this.labelBorderColor,
    required this.labelTextColor,
    required this.countFontSize,
  });

  final int layoutToken;
  final String? excludedDragNode;
  final _SectionDivider? sectionDivider;
  final String? sectionDividerLabel;
  final bool isDark;
  final Color accentColor;
  final Color edgeColor;
  final Color portFillColor;
  final Color dividerColor;
  final Color dividerTextColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;
  final double countFontSize;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _StaticEdgesPictureSpec &&
          other.layoutToken == layoutToken &&
          other.excludedDragNode == excludedDragNode &&
          other.sectionDivider == sectionDivider &&
          other.sectionDividerLabel == sectionDividerLabel &&
          other.isDark == isDark &&
          other.accentColor == accentColor &&
          other.edgeColor == edgeColor &&
          other.portFillColor == portFillColor &&
          other.dividerColor == dividerColor &&
          other.dividerTextColor == dividerTextColor &&
          other.labelBgColor == labelBgColor &&
          other.labelBorderColor == labelBorderColor &&
          other.labelTextColor == labelTextColor &&
          other.countFontSize == countFontSize;

  @override
  int get hashCode => Object.hash(
    layoutToken,
    excludedDragNode,
    sectionDivider,
    sectionDividerLabel,
    isDark,
    accentColor,
    edgeColor,
    portFillColor,
    dividerColor,
    dividerTextColor,
    labelBgColor,
    labelBorderColor,
    labelTextColor,
    countFontSize,
  );
}

void _paintSectionDividerOnCanvas(
  Canvas canvas,
  _SectionDivider div,
  String label, {
  required bool isDark,
  required Color dividerColor,
  required Color dividerTextColor,
  required _EdgeCountTextCache textCache,
}) {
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

void _drawEdgeCountLabelOnCanvas(
  Canvas canvas,
  Offset center,
  String text, {
  required Color? highlightColor,
  required bool dimmed,
  required Color labelBgColor,
  required Color labelBorderColor,
  required Color labelTextColor,
  required double countFontSize,
  required _EdgeCountTextCache textCache,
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
  tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
}

void _paintSinglePreparedEdge({
  required Canvas canvas,
  required _PreparedEdge pe,
  required bool highlighted,
  required bool activeBoost,
  required bool denseGraph,
  required bool veryDenseGraph,
  required double bgAlpha,
  required double bgStrokeScale,
  required bool isDark,
  required Color accentColor,
  required Color edgeColor,
  required Color labelBgColor,
  required Color labelBorderColor,
  required Color labelTextColor,
  required double countFontSize,
  required _EdgeCountTextCache textCache,
  required Paint edgePaint,
  required Paint glowPaint,
  required Paint portFillPaint,
  required Paint portStrokePaint,
  required Paint pillFillPaint,
  required Paint pillBorderPaint,
}) {
  final edge = pe.edge;
  final dashedOnly = pe.dashedOnly;

  final double strokeWidth;
  final Color baseHue;
  final double alpha;

  if (highlighted) {
    strokeWidth = pe.baseWeight + 0.55;
    baseHue = accentColor;
    alpha = 0.92;
  } else if (activeBoost) {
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

  final drawArrow =
      highlighted || activeBoost || !veryDenseGraph || pe.isPeerEdge;
  if (drawArrow) {
    final headLen = highlighted
        ? 6.2
        : (veryDenseGraph && !activeBoost ? 4.2 : 5.4);
    canvas.drawPath(pe.arrowPathFor(headLen), edgePaint);
  }

  if (highlighted || activeBoost || !denseGraph) {
    final portRadius = highlighted ? 3.2 : 2.8;
    final portColor = highlighted
        ? accentColor.withValues(alpha: 0.85)
        : color.withValues(alpha: math.min(0.75, alpha + 0.14));
    canvas.drawCircle(pe.sourceAnchor, portRadius, portFillPaint);
    portStrokePaint.color = portColor;
    canvas.drawCircle(pe.sourceAnchor, portRadius, portStrokePaint);
    canvas.drawCircle(pe.targetAnchor, portRadius, portFillPaint);
    canvas.drawCircle(pe.targetAnchor, portRadius, portStrokePaint);
  }

  final showCountPill =
      edge.totalCount > 1 && (highlighted || !denseGraph || activeBoost);
  if (showCountPill) {
    _drawEdgeCountLabelOnCanvas(
      canvas,
      pe.mid,
      '${edge.totalCount}',
      highlightColor: highlighted
          ? baseHue
          : (activeBoost && denseGraph ? accentColor : null),
      dimmed: false,
      labelBgColor: labelBgColor,
      labelBorderColor: labelBorderColor,
      labelTextColor: labelTextColor,
      countFontSize: countFontSize,
      textCache: textCache,
      fillPaint: pillFillPaint,
      borderPaint: pillBorderPaint,
    );
  }
}

void _paintStaticEdgesLayer({
  required Canvas canvas,
  required List<_PreparedEdge> preparedEdges,
  required String? excludedDragNode,
  required _SectionDivider? sectionDivider,
  required String? sectionDividerLabel,
  required bool isDark,
  required Color accentColor,
  required Color edgeColor,
  required Color portFillColor,
  required Color dividerColor,
  required Color dividerTextColor,
  required Color labelBgColor,
  required Color labelBorderColor,
  required Color labelTextColor,
  required _EdgeCountTextCache textCache,
  required double countFontSize,
}) {
  if (sectionDivider case final div?) {
    final label = sectionDividerLabel;
    if (label != null && label.isNotEmpty) {
      _paintSectionDividerOnCanvas(
        canvas,
        div,
        label,
        isDark: isDark,
        dividerColor: dividerColor,
        dividerTextColor: dividerTextColor,
        textCache: textCache,
      );
    }
  }

  if (preparedEdges.isEmpty) return;

  final totalEdges = preparedEdges.length;
  final denseGraph = totalEdges > 48;
  final veryDenseGraph = totalEdges > 140;

  final double bgAlpha;
  final double bgStrokeScale;
  if (veryDenseGraph) {
    bgAlpha = isDark ? 0.095 : 0.11;
    bgStrokeScale = 0.72;
  } else if (denseGraph) {
    bgAlpha = isDark ? 0.18 : 0.20;
    bgStrokeScale = 0.84;
  } else {
    bgAlpha = isDark ? 0.46 : 0.48;
    bgStrokeScale = 1.0;
  }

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

  final activeEdges = <_PreparedEdge>[];
  for (final pe in preparedEdges) {
    if (excludedDragNode != null &&
        (pe.edge.fromCanonical == excludedDragNode ||
            pe.edge.toCanonical == excludedDragNode)) {
      continue;
    }
    if (denseGraph && pe.dashedOnly && !pe.touchesActive) {
      continue;
    }
    if (pe.touchesActive) {
      activeEdges.add(pe);
      continue;
    }
    _paintSinglePreparedEdge(
      canvas: canvas,
      pe: pe,
      highlighted: false,
      activeBoost: false,
      denseGraph: denseGraph,
      veryDenseGraph: veryDenseGraph,
      bgAlpha: bgAlpha,
      bgStrokeScale: bgStrokeScale,
      isDark: isDark,
      accentColor: accentColor,
      edgeColor: edgeColor,
      labelBgColor: labelBgColor,
      labelBorderColor: labelBorderColor,
      labelTextColor: labelTextColor,
      countFontSize: countFontSize,
      textCache: textCache,
      edgePaint: edgePaint,
      glowPaint: glowPaint,
      portFillPaint: portFillPaint,
      portStrokePaint: portStrokePaint,
      pillFillPaint: pillFillPaint,
      pillBorderPaint: pillBorderPaint,
    );
  }

  for (final pe in activeEdges) {
    _paintSinglePreparedEdge(
      canvas: canvas,
      pe: pe,
      highlighted: false,
      activeBoost: true,
      denseGraph: denseGraph,
      veryDenseGraph: veryDenseGraph,
      bgAlpha: bgAlpha,
      bgStrokeScale: bgStrokeScale,
      isDark: isDark,
      accentColor: accentColor,
      edgeColor: edgeColor,
      labelBgColor: labelBgColor,
      labelBorderColor: labelBorderColor,
      labelTextColor: labelTextColor,
      countFontSize: countFontSize,
      textCache: textCache,
      edgePaint: edgePaint,
      glowPaint: glowPaint,
      portFillPaint: portFillPaint,
      portStrokePaint: portStrokePaint,
      pillFillPaint: pillFillPaint,
      pillBorderPaint: pillBorderPaint,
    );
  }
}

/// Replays the cached static edges & section divider `ui.Picture` inside the
/// `InteractiveViewer` scene. Never listens to camera transforms or hover so
/// panning and zooming execute purely via GPU matrix transforms.
class _StaticGraphEdgesPainter extends CustomPainter {
  const _StaticGraphEdgesPainter({
    required this.picture,
    required this.pictureVersion,
  });

  final ui.Picture picture;
  final int pictureVersion;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    canvas.drawPicture(picture);
  }

  @override
  bool shouldRepaint(covariant _StaticGraphEdgesPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    return !identical(oldDelegate.picture, picture) ||
        oldDelegate.pictureVersion != pictureVersion;
  }
}

/// Immutable cubic Bézier track for a luminous flow pulse between Coordinator
/// and an actively `working` agent.
final class _ActiveFlowTrack {
  _ActiveFlowTrack({
    required this.workerId,
    required this.start,
    required this.c1,
    required this.c2,
    required this.tip,
    required this.phaseOffset,
    required this.synthesized,
  });

  final String workerId;
  final Offset start;
  final Offset c1;
  final Offset c2;
  final Offset tip;
  final double phaseOffset;
  final bool synthesized;

  Path? _guidePath;

  /// Lazily built cubic guide hairline used only when a brand-new `working`
  /// worker has no existing static message edge to Coordinator yet.
  Path get guidePath => _guidePath ??= (Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, tip.dx, tip.dy));
}

/// Isolated lightweight painter for soft, comet-like luminous flow pulses
/// traveling along Coordinator <-> `working` agent curves.
///
/// Driven solely by the app-shared 30 FPS [StepLoop] (auto-stopped when idle
/// or reduced motion is active). Uses pure analytic cubic Bézier evaluation
/// with reused static [Paint] instances (zero `PathMetric` or per-frame heap
/// allocations).
class _GraphActiveFlowPainter extends CustomPainter {
  _GraphActiveFlowPainter({
    required this.loop,
    required this.tracks,
    required this.tracksVersion,
    required this.animated,
    required this.isDark,
    required this.accentColor,
    required this.style,
  }) : super(repaint: animated ? loop : null);

  final StepLoop loop;
  final List<_ActiveFlowTrack> tracks;
  final int tracksVersion;
  final bool animated;
  final bool isDark;
  final Color accentColor;
  final ThemeSurfaceStyle? style;

  static final Paint _guidePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  static final Paint _glowPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  static final Paint _tailPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  static final Paint _headPaint = Paint()
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  static Offset _evalCubic(
    Offset p0,
    Offset c1,
    Offset c2,
    Offset p3,
    double t,
  ) {
    final mt = 1.0 - t;
    final mt2 = mt * mt;
    final t2 = t * t;
    final a = mt2 * mt;
    final b = 3.0 * mt2 * t;
    final c = 3.0 * mt * t2;
    final d = t2 * t;
    return Offset(
      a * p0.dx + b * c1.dx + c * c2.dx + d * p3.dx,
      a * p0.dy + b * c1.dy + c * c2.dy + d * p3.dy,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (tracks.isEmpty) return;

    final s = style;
    final Color baseColor = s != null
        ? s.runningBeamColors[2].withValues(alpha: 1.0)
        : accentColor.withValues(alpha: 1.0);
    final Color midColor = s != null
        ? s.sparkMidColor
        : Color.lerp(baseColor, Colors.white, isDark ? 0.42 : 0.18)!;
    final Color coreColor = s != null
        ? s.sparkCoreColor
        : Color.lerp(baseColor, Colors.white, isDark ? 0.82 : 0.38)!;

    final phase = animated ? loop.value : 0.0;
    const segments = 7;
    const tailSpan = 0.24;

    for (var i = 0; i < tracks.length; i++) {
      final track = tracks[i];
      if (track.synthesized) {
        _guidePaint.color = baseColor.withValues(alpha: isDark ? 0.14 : 0.16);
        canvas.drawPath(track.guidePath, _guidePaint);
      }
      if (!animated) continue;

      final u = (phase + track.phaseOffset) % 1.0;
      final fadeIn = (u / 0.12).clamp(0.0, 1.0);
      final fadeOut = ((1.0 - u) / 0.16).clamp(0.0, 1.0);
      final rawEnv = fadeIn * fadeOut;
      final envelope = rawEnv * rawEnv * (3.0 - 2.0 * rawEnv);
      if (envelope <= 0.005) continue;

      final tailStart = math.max(0.0, u - tailSpan);
      final span = u - tailStart;
      if (span <= 0.004) continue;

      var prev = _evalCubic(
        track.start,
        track.c1,
        track.c2,
        track.tip,
        tailStart,
      );
      for (var step = 1; step <= segments; step++) {
        final frac = step / segments;
        final t = tailStart + span * frac;
        final curr = _evalCubic(track.start, track.c1, track.c2, track.tip, t);
        final intensity = frac * frac * envelope;

        if (frac > 0.35) {
          _glowPaint
            ..color = baseColor.withValues(
              alpha: (isDark ? 0.16 : 0.12) * intensity,
            )
            ..strokeWidth = 3.2 + frac * 2.4;
          canvas.drawLine(prev, curr, _glowPaint);
        }

        final segColor = frac < 0.7
            ? Color.lerp(baseColor, midColor, frac / 0.7)!
            : Color.lerp(midColor, coreColor, (frac - 0.7) / 0.3)!;
        _tailPaint
          ..color = segColor.withValues(
            alpha: (isDark ? 0.80 : 0.86) * intensity,
          )
          ..strokeWidth = 0.85 + frac * 1.15;
        canvas.drawLine(prev, curr, _tailPaint);
        prev = curr;
      }

      // Soft outer halo + crisp luminous pinpoint head at B(u).
      _headPaint.color = baseColor.withValues(
        alpha: (isDark ? 0.22 : 0.15) * envelope,
      );
      canvas.drawCircle(prev, 4.2, _headPaint);
      _headPaint.color = coreColor.withValues(
        alpha: (isDark ? 0.92 : 0.95) * envelope,
      );
      canvas.drawCircle(prev, 1.85, _headPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _GraphActiveFlowPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    if (!animated &&
        !oldDelegate.animated &&
        tracks.isEmpty &&
        oldDelegate.tracks.isEmpty) {
      return false;
    }
    return !identical(oldDelegate.loop, loop) ||
        oldDelegate.tracksVersion != tracksVersion ||
        oldDelegate.animated != animated ||
        oldDelegate.isDark != isDark ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.style != style;
  }
}

/// Lightweight overlay painter for hovered node spotlight edges and actively
/// dragged node incident edges. Listens ONLY to hover and drag updates (never
/// camera transforms), painting only O(deg(v)) edges.
class _GraphHoverOverlayPainter extends CustomPainter {
  const _GraphHoverOverlayPainter({
    required Listenable repaint,
    required this.hoveredNode,
    required this.draggingNode,
    required this.geometryToken,
    required this.layoutProvider,
    required this.isDark,
    required this.accentColor,
    required this.edgeColor,
    required this.portFillColor,
    required this.labelBgColor,
    required this.labelBorderColor,
    required this.labelTextColor,
    required this.textCache,
    required this.countFontSize,
  }) : super(repaint: repaint);

  final ValueListenable<String?> hoveredNode;
  final String? draggingNode;
  final int geometryToken;
  final _GraphLayout? Function() layoutProvider;
  final bool isDark;
  final Color accentColor;
  final Color edgeColor;
  final Color portFillColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;
  final _EdgeCountTextCache textCache;
  final double countFontSize;

  @override
  void paint(Canvas canvas, Size size) {
    final hovered = hoveredNode.value;
    final dragging = draggingNode;
    if (hovered == null && dragging == null) return;
    final layout = layoutProvider();
    if (layout == null || layout.preparedEdges.isEmpty) return;

    final totalEdges = layout.preparedEdges.length;
    final denseGraph = totalEdges > 48;
    final veryDenseGraph = totalEdges > 140;
    final bgAlpha = veryDenseGraph
        ? (isDark ? 0.095 : 0.11)
        : (denseGraph ? (isDark ? 0.18 : 0.20) : (isDark ? 0.46 : 0.48));
    final bgStrokeScale = veryDenseGraph ? 0.72 : (denseGraph ? 0.84 : 1.0);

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

    final dragEdges = dragging != null ? layout.edgesByNode[dragging] : null;
    if (dragEdges != null && dragging != hovered) {
      for (final pe in dragEdges) {
        if (hovered != null &&
            (pe.edge.fromCanonical == hovered ||
                pe.edge.toCanonical == hovered)) {
          // Drawn highlighted below so shared edges never double-paint.
          continue;
        }
        if (denseGraph && pe.dashedOnly && !pe.touchesActive) continue;
        _paintSinglePreparedEdge(
          canvas: canvas,
          pe: pe,
          highlighted: false,
          activeBoost: pe.touchesActive,
          denseGraph: denseGraph,
          veryDenseGraph: veryDenseGraph,
          bgAlpha: bgAlpha,
          bgStrokeScale: bgStrokeScale,
          isDark: isDark,
          accentColor: accentColor,
          edgeColor: edgeColor,
          labelBgColor: labelBgColor,
          labelBorderColor: labelBorderColor,
          labelTextColor: labelTextColor,
          countFontSize: countFontSize,
          textCache: textCache,
          edgePaint: edgePaint,
          glowPaint: glowPaint,
          portFillPaint: portFillPaint,
          portStrokePaint: portStrokePaint,
          pillFillPaint: pillFillPaint,
          pillBorderPaint: pillBorderPaint,
        );
      }
    }

    if (hovered != null) {
      final hoveredEdges = layout.edgesByNode[hovered];
      if (hoveredEdges != null) {
        for (final pe in hoveredEdges) {
          // When hovering a neighbor of a high-degree dragged hub, defer edges
          // touching `dragging` to the live `dragEdges` pass below so we never
          // draw stale pre-drag coordinates.
          if (dragging != null &&
              dragging != hovered &&
              (pe.edge.fromCanonical == dragging ||
                  pe.edge.toCanonical == dragging)) {
            continue;
          }
          _paintSinglePreparedEdge(
            canvas: canvas,
            pe: pe,
            highlighted: true,
            activeBoost: false,
            denseGraph: denseGraph,
            veryDenseGraph: veryDenseGraph,
            bgAlpha: bgAlpha,
            bgStrokeScale: bgStrokeScale,
            isDark: isDark,
            accentColor: accentColor,
            edgeColor: edgeColor,
            labelBgColor: labelBgColor,
            labelBorderColor: labelBorderColor,
            labelTextColor: labelTextColor,
            countFontSize: countFontSize,
            textCache: textCache,
            edgePaint: edgePaint,
            glowPaint: glowPaint,
            portFillPaint: portFillPaint,
            portStrokePaint: portStrokePaint,
            pillFillPaint: pillFillPaint,
            pillBorderPaint: pillBorderPaint,
          );
        }
      }
      if (dragEdges != null && dragging != hovered) {
        for (final pe in dragEdges) {
          if (pe.edge.fromCanonical != hovered &&
              pe.edge.toCanonical != hovered) {
            continue;
          }
          _paintSinglePreparedEdge(
            canvas: canvas,
            pe: pe,
            highlighted: true,
            activeBoost: false,
            denseGraph: denseGraph,
            veryDenseGraph: veryDenseGraph,
            bgAlpha: bgAlpha,
            bgStrokeScale: bgStrokeScale,
            isDark: isDark,
            accentColor: accentColor,
            edgeColor: edgeColor,
            labelBgColor: labelBgColor,
            labelBorderColor: labelBorderColor,
            labelTextColor: labelTextColor,
            countFontSize: countFontSize,
            textCache: textCache,
            edgePaint: edgePaint,
            glowPaint: glowPaint,
            portFillPaint: portFillPaint,
            portStrokePaint: portStrokePaint,
            pillFillPaint: pillFillPaint,
            pillBorderPaint: pillBorderPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GraphHoverOverlayPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    final active = draggingNode != null || hoveredNode.value != null;
    final wasActive =
        oldDelegate.draggingNode != null ||
        oldDelegate.hoveredNode.value != null;
    if (!active && !wasActive) {
      return !identical(oldDelegate.hoveredNode, hoveredNode);
    }
    return !identical(oldDelegate.hoveredNode, hoveredNode) ||
        oldDelegate.draggingNode != draggingNode ||
        oldDelegate.geometryToken != geometryToken ||
        oldDelegate.isDark != isDark ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.edgeColor != edgeColor ||
        oldDelegate.portFillColor != portFillColor ||
        oldDelegate.labelBgColor != labelBgColor ||
        oldDelegate.labelBorderColor != labelBorderColor ||
        oldDelegate.labelTextColor != labelTextColor ||
        oldDelegate.countFontSize != countFontSize;
  }
}

Color _lodKernelDotColor({
  required bool isCoordinator,
  required String? agent,
  required String? model,
  required Color accentColor,
  required Color mutedColor,
}) {
  if (isCoordinator) return accentColor;
  final key = '${agent ?? ''} ${model ?? ''}'.toLowerCase();
  if (key.contains('antigravity') || key.contains('gemini')) {
    return const Color(0xFF6E9BFF);
  }
  if (key.contains('codex') || key.contains('openai') || key.contains('gpt')) {
    return const Color(0xFF4CC38A);
  }
  if (key.contains('claude')) {
    return const Color(0xFFD98A5F);
  }
  return mutedColor;
}

class _LodNodeVisualEntry {
  const _LodNodeVisualEntry({
    required this.canonicalId,
    required this.displayName,
    required this.rect,
    required this.isCoordinator,
    required this.killed,
    required this.isWorking,
    required this.isDone,
    required this.hasFailure,
    required this.failureIsQuota,
    required this.dimAsArchived,
    required this.kernelDotColor,
  });

  final String canonicalId;
  final String displayName;
  final Rect rect;
  final bool isCoordinator;
  final bool killed;
  final bool isWorking;
  final bool isDone;
  final bool hasFailure;
  final bool failureIsQuota;
  final bool dimAsArchived;
  final Color kernelDotColor;
}

class _LodNodesVisualSpec {
  const _LodNodesVisualSpec({
    required this.geometryToken,
    required this.isDark,
    required this.fillColor,
    required this.textColor,
    required this.mutedColor,
    required this.accentColor,
    required this.passColor,
    required this.warnColor,
    required this.rejectColor,
    required this.hasActiveAndHistorical,
    required this.entries,
    required this.entryByCanonical,
  });

  final int geometryToken;
  final bool isDark;
  final Color fillColor;
  final Color textColor;
  final Color mutedColor;
  final Color accentColor;
  final Color passColor;
  final Color warnColor;
  final Color rejectColor;
  final bool hasActiveAndHistorical;
  final List<_LodNodeVisualEntry> entries;
  final Map<String, _LodNodeVisualEntry> entryByCanonical;

  /// Zero-allocation structural & visual equality check so live streaming
  /// activity/step ticks never invalidate cached LOD `ui.Picture`s.
  bool matches({
    required int geometryToken,
    required _GraphLayout layout,
    required _GraphModel model,
    required bool coordinatorStreaming,
    required bool isDark,
    required Color fillColor,
    required Color textColor,
    required Color mutedColor,
    required Color accentColor,
    required Color passColor,
    required Color warnColor,
    required Color rejectColor,
  }) {
    if (this.geometryToken != geometryToken ||
        this.isDark != isDark ||
        this.fillColor != fillColor ||
        this.textColor != textColor ||
        this.mutedColor != mutedColor ||
        this.accentColor != accentColor ||
        this.passColor != passColor ||
        this.warnColor != warnColor ||
        this.rejectColor != rejectColor ||
        hasActiveAndHistorical != layout.hasActiveAndHistorical ||
        entries.length != layout.rects.length) {
      return false;
    }
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final rect = layout.rects[e.canonicalId];
      final node = model.nodeByCanonical[e.canonicalId];
      if (rect == null || node == null || rect != e.rect) return false;
      final member = node.member;
      final killed =
          !node.isCoordinator &&
          member?.status == OrchestratorLiveStatus.killed;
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
      final dimAsArchived =
          layout.hasActiveAndHistorical &&
          !node.isCoordinator &&
          !node.isActiveTier;
      final kernelDotColor = _lodKernelDotColor(
        isCoordinator: node.isCoordinator,
        agent: member?.agent,
        model: member?.model,
        accentColor: accentColor,
        mutedColor: mutedColor,
      );
      if (e.displayName != node.displayName ||
          e.isCoordinator != node.isCoordinator ||
          e.killed != killed ||
          e.isWorking != isWorking ||
          e.isDone != isDone ||
          e.hasFailure != hasFailure ||
          e.failureIsQuota != failureIsQuota ||
          e.dimAsArchived != dimAsArchived ||
          e.kernelDotColor != kernelDotColor) {
        return false;
      }
    }
    return true;
  }
}

/// Manages lazily built, dual-tier cached `ui.Picture`s (`micro` for <16px
/// on-screen card height and `detail` for >=16px) for Canvas LOD node rendering.
/// Both tiers are recorded once per visual spec and retired safely post-frame.
final class _LodNodesPictureCache {
  _LodNodesPictureCache({
    required this.onRetirePicture,
    required this.onPictureBuilt,
  });

  final void Function(ui.Picture?) onRetirePicture;
  final VoidCallback onPictureBuilt;

  _LodNodesVisualSpec? _spec;
  ui.Picture? _microPicture;
  ui.Picture? _detailPicture;
  int _specVersion = 0;

  _LodNodesVisualSpec? get spec => _spec;
  int get specVersion => _specVersion;
  ui.Picture? get microPicture => _microPicture;
  ui.Picture? get detailPicture => _detailPicture;

  int get activePictureCount =>
      (_microPicture != null ? 1 : 0) + (_detailPicture != null ? 1 : 0);

  void clearSpec() {
    if (_spec == null && _microPicture == null && _detailPicture == null) {
      return;
    }
    _spec = null;
    _retireCurrent();
    _specVersion += 1;
  }

  void _retireCurrent() {
    if (_microPicture != null) {
      onRetirePicture(_microPicture);
      _microPicture = null;
    }
    if (_detailPicture != null) {
      onRetirePicture(_detailPicture);
      _detailPicture = null;
    }
  }

  void disposeImmediate() {
    _microPicture?.dispose();
    _microPicture = null;
    _detailPicture?.dispose();
    _detailPicture = null;
    _spec = null;
  }

  int updateSpec({
    required int geometryToken,
    required _GraphLayout layout,
    required _GraphModel model,
    required bool coordinatorStreaming,
    required bool isDark,
    required Color fillColor,
    required Color textColor,
    required Color mutedColor,
    required Color accentColor,
    required Color passColor,
    required Color warnColor,
    required Color rejectColor,
  }) {
    final current = _spec;
    if (current != null &&
        current.matches(
          geometryToken: geometryToken,
          layout: layout,
          model: model,
          coordinatorStreaming: coordinatorStreaming,
          isDark: isDark,
          fillColor: fillColor,
          textColor: textColor,
          mutedColor: mutedColor,
          accentColor: accentColor,
          passColor: passColor,
          warnColor: warnColor,
          rejectColor: rejectColor,
        )) {
      return _specVersion;
    }

    final entries = <_LodNodeVisualEntry>[];
    final byCanonical = <String, _LodNodeVisualEntry>{};
    for (final entry in layout.rects.entries) {
      final node = model.nodeByCanonical[entry.key];
      if (node == null) continue;
      final member = node.member;
      final killed =
          !node.isCoordinator &&
          member?.status == OrchestratorLiveStatus.killed;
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
      final dimAsArchived =
          layout.hasActiveAndHistorical &&
          !node.isCoordinator &&
          !node.isActiveTier;
      final visual = _LodNodeVisualEntry(
        canonicalId: node.canonicalId,
        displayName: node.displayName,
        rect: entry.value,
        isCoordinator: node.isCoordinator,
        killed: killed,
        isWorking: isWorking,
        isDone: isDone,
        hasFailure: hasFailure,
        failureIsQuota: failureIsQuota,
        dimAsArchived: dimAsArchived,
        kernelDotColor: _lodKernelDotColor(
          isCoordinator: node.isCoordinator,
          agent: member?.agent,
          model: member?.model,
          accentColor: accentColor,
          mutedColor: mutedColor,
        ),
      );
      entries.add(visual);
      byCanonical[node.canonicalId] = visual;
    }

    _retireCurrent();
    _spec = _LodNodesVisualSpec(
      geometryToken: geometryToken,
      isDark: isDark,
      fillColor: fillColor,
      textColor: textColor,
      mutedColor: mutedColor,
      accentColor: accentColor,
      passColor: passColor,
      warnColor: warnColor,
      rejectColor: rejectColor,
      hasActiveAndHistorical: layout.hasActiveAndHistorical,
      entries: entries,
      entryByCanonical: byCanonical,
    );
    _specVersion += 1;
    return _specVersion;
  }

  /// Lazily records both micro and detail LOD pictures ONCE per visual spec
  /// (never called for small graphs that stay in widget mode).
  void ensureBuilt() {
    if (_microPicture != null && _detailPicture != null) return;
    final spec = _spec;
    if (spec == null || spec.entries.isEmpty) return;
    _microPicture = _recordLodNodesPicture(spec, detailed: false);
    _detailPicture = _recordLodNodesPicture(spec, detailed: true);
    onPictureBuilt();
  }

  static ui.Picture _recordLodNodesPicture(
    _LodNodesVisualSpec spec, {
    required bool detailed,
  }) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = detailed ? 1.4 : 2.0
      ..isAntiAlias = true;
    final topSheenPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    final accentPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final barPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final checkPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final baseBorderNeutral = spec.isDark
        ? Color.lerp(spec.fillColor, Colors.white, 0.14)!
        : Color.lerp(spec.fillColor, Colors.black, 0.14)!;
    final coordBorderNeutral = spec.isDark
        ? Color.lerp(spec.fillColor, Colors.white, 0.24)!
        : Color.lerp(spec.fillColor, Colors.black, 0.22)!;
    final topSheenBase = spec.isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.white.withValues(alpha: 0.75);

    const cardRadius = Radius.circular(11.0);

    for (final e in spec.entries) {
      final alpha = e.killed ? 0.48 : (e.dimAsArchived ? 0.78 : 1.0);
      final rrect = RRect.fromRectAndRadius(e.rect, cardRadius);

      // Card fill.
      fillPaint.color = spec.fillColor.withValues(
        alpha: spec.fillColor.a * alpha,
      );
      canvas.drawRRect(rrect, fillPaint);

      // Status-aware crisp border.
      final Color borderColor;
      if (e.hasFailure) {
        borderColor = (e.failureIsQuota ? spec.warnColor : spec.rejectColor)
            .withValues(alpha: 0.52 * alpha);
      } else if (e.isWorking) {
        borderColor = spec.accentColor.withValues(alpha: 0.55 * alpha);
      } else if (e.isDone) {
        borderColor = Color.lerp(
          baseBorderNeutral,
          spec.passColor,
          0.32,
        )!.withValues(alpha: 0.88 * alpha);
      } else {
        borderColor = (e.isCoordinator ? coordBorderNeutral : baseBorderNeutral)
            .withValues(alpha: 0.85 * alpha);
      }
      borderPaint.color = borderColor;
      canvas.drawRRect(rrect, borderPaint);

      // Subtle top edge highlight matching ThicknessBorderDecoration feel.
      topSheenPaint.color = topSheenBase.withValues(
        alpha: topSheenBase.a * alpha,
      );
      canvas.drawLine(
        Offset(e.rect.left + 11, e.rect.top + 0.8),
        Offset(e.rect.right - 11, e.rect.top + 0.8),
        topSheenPaint,
      );

      // Left kernel dot badge.
      final dotCenter = Offset(e.rect.left + 15.5, e.rect.top + 16.5);
      accentPaint.color = e.kernelDotColor.withValues(
        alpha: (e.isCoordinator ? 0.92 : 0.78) * alpha,
      );
      canvas.drawCircle(dotCenter, detailed ? 4.6 : 5.0, accentPaint);

      final hasStatus = e.isWorking || e.hasFailure || e.isDone;
      if (detailed) {
        // Card height >= 16px: paint crisp single-line title text.
        final titleMaxW = math.max(
          24.0,
          e.rect.width - (hasStatus ? 46.0 : 34.0),
        );
        final tp = TextPainter(
          text: TextSpan(
            text: e.displayName,
            style: TextStyle(
              color: spec.textColor.withValues(alpha: 0.94 * alpha),
              fontSize: 12.0,
              fontWeight: e.isCoordinator ? FontWeight.w600 : FontWeight.w500,
              height: 1.2,
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: titleMaxW);
        tp.paint(canvas, Offset(e.rect.left + 26.0, e.rect.top + 9.0));
        tp.dispose();

        // Subtle muted subtitle placeholder bar.
        final subW = (44.0 + e.displayName.length * 3.0).clamp(44.0, 92.0);
        barPaint.color = spec.mutedColor.withValues(alpha: 0.24 * alpha);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(e.rect.left + 26.0, e.rect.top + 32.5, subW, 5.0),
            const Radius.circular(2.5),
          ),
          barPaint,
        );
      } else {
        // Micro overview (<16px card height): restrained placeholder bars so
        // 300+ cards stay razor-sharp without subpixel glyph shimmering.
        final titleW = (52.0 + e.displayName.length * 4.2).clamp(
          52.0,
          hasStatus ? 104.0 : 118.0,
        );
        barPaint.color = spec.textColor.withValues(
          alpha: (e.isCoordinator ? 0.56 : 0.34) * alpha,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(e.rect.left + 27.0, e.rect.top + 12.5, titleW, 7.0),
            const Radius.circular(3.5),
          ),
          barPaint,
        );

        final subW = (38.0 + e.displayName.length * 2.8).clamp(38.0, 82.0);
        barPaint.color = spec.mutedColor.withValues(alpha: 0.20 * alpha);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(e.rect.left + 27.0, e.rect.top + 30.0, subW, 5.0),
            const Radius.circular(2.5),
          ),
          barPaint,
        );
      }

      // Top-right status marker.
      if (hasStatus) {
        final statusCenter = Offset(e.rect.right - 14.5, e.rect.top + 16.5);
        if (e.isWorking) {
          accentPaint.color = spec.accentColor.withValues(alpha: 0.26 * alpha);
          canvas.drawCircle(statusCenter, 8.0, accentPaint);
          accentPaint.color = spec.accentColor.withValues(alpha: 0.95 * alpha);
          canvas.drawCircle(statusCenter, 4.2, accentPaint);
        } else if (e.hasFailure) {
          final failColor = e.failureIsQuota
              ? spec.warnColor
              : spec.rejectColor;
          accentPaint.color = failColor.withValues(alpha: 0.92 * alpha);
          canvas.drawCircle(statusCenter, 4.2, accentPaint);
        } else if (e.isDone) {
          if (detailed) {
            checkPaint.color = spec.passColor.withValues(alpha: 0.85 * alpha);
            final p = Path()
              ..moveTo(statusCenter.dx - 3.6, statusCenter.dy + 0.2)
              ..lineTo(statusCenter.dx - 1.0, statusCenter.dy + 2.8)
              ..lineTo(statusCenter.dx + 3.8, statusCenter.dy - 2.6);
            canvas.drawPath(p, checkPaint);
          } else {
            accentPaint.color = spec.passColor.withValues(alpha: 0.72 * alpha);
            canvas.drawCircle(statusCenter, 3.4, accentPaint);
          }
        }
      }
    }

    return recorder.endRecording();
  }
}

/// Replays the cached Canvas LOD node cards `ui.Picture` inside
/// `InteractiveViewer`. Listens ONLY to `_lodTierNotifier` (never camera pan/
/// zoom), swapping cleanly between `micro` and `detail` with zero rebuilds.
class _StaticLodNodesPainter extends CustomPainter {
  const _StaticLodNodesPainter({
    required this.lodTier,
    required this.cache,
    required this.specVersion,
  }) : super(repaint: lodTier);

  final ValueListenable<_GraphLodTier> lodTier;
  final _LodNodesPictureCache cache;
  final int specVersion;

  @override
  void paint(Canvas canvas, Size size) {
    final tier = lodTier.value;
    if (tier == _GraphLodTier.widgets) return;
    cache.ensureBuilt();
    final picture = tier == _GraphLodTier.canvasMicro
        ? cache.microPicture
        : cache.detailPicture;
    if (picture != null) {
      canvas.drawPicture(picture);
    }
  }

  @override
  bool shouldRepaint(covariant _StaticLodNodesPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    return !identical(oldDelegate.lodTier, lodTier) ||
        !identical(oldDelegate.cache, cache) ||
        oldDelegate.specVersion != specVersion;
  }
}

/// Lightweight highlight card drawn on top of the hovered node when in Canvas
/// LOD mode. Listens ONLY to hover & LOD tier (never camera transforms).
class _GraphLodHoverCardPainter extends CustomPainter {
  const _GraphLodHoverCardPainter({
    required Listenable repaint,
    required this.hoveredNode,
    required this.lodTier,
    required this.cache,
    required this.specVersion,
    required this.isDark,
    required this.hoveredFillColor,
    required this.accentColor,
    required this.primaryTextColor,
    required this.mutedColor,
    required this.passColor,
    required this.warnColor,
    required this.rejectColor,
  }) : super(repaint: repaint);

  final ValueListenable<String?> hoveredNode;
  final ValueListenable<_GraphLodTier> lodTier;
  final _LodNodesPictureCache cache;
  final int specVersion;
  final bool isDark;
  final Color hoveredFillColor;
  final Color accentColor;
  final Color primaryTextColor;
  final Color mutedColor;
  final Color passColor;
  final Color warnColor;
  final Color rejectColor;

  @override
  void paint(Canvas canvas, Size size) {
    final tier = lodTier.value;
    if (tier == _GraphLodTier.widgets) return;
    final hovered = hoveredNode.value;
    if (hovered == null) return;
    final entry = cache.spec?.entryByCanonical[hovered];
    if (entry == null) return;

    const radius = Radius.circular(11.0);
    final rrect = RRect.fromRectAndRadius(entry.rect, radius);

    // Subtle accent outer glow so the hovered card pops even in 304-node view.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        entry.rect.inflate(2.5),
        const Radius.circular(13.5),
      ),
      Paint()
        ..color = accentColor.withValues(alpha: isDark ? 0.24 : 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5,
    );

    canvas.drawRRect(rrect, Paint()..color = hoveredFillColor);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = accentColor.withValues(alpha: 0.92)
        ..style = PaintingStyle.stroke
        ..strokeWidth = tier == _GraphLodTier.canvasMicro ? 2.4 : 1.8,
    );

    // Kernel dot.
    canvas.drawCircle(
      Offset(entry.rect.left + 15.5, entry.rect.top + 16.5),
      4.8,
      Paint()..color = entry.kernelDotColor,
    );

    final hasStatus = entry.isWorking || entry.hasFailure || entry.isDone;
    if (tier == _GraphLodTier.canvasDetail) {
      final tp =
          TextPainter(
            text: TextSpan(
              text: entry.displayName,
              style: TextStyle(
                color: primaryTextColor,
                fontSize: 12.0,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
            maxLines: 1,
            ellipsis: '…',
            textDirection: TextDirection.ltr,
          )..layout(
            maxWidth: math.max(
              24.0,
              entry.rect.width - (hasStatus ? 46.0 : 34.0),
            ),
          );
      tp.paint(canvas, Offset(entry.rect.left + 26.0, entry.rect.top + 9.0));
      tp.dispose();
    } else {
      final titleW = (58.0 + entry.displayName.length * 4.2).clamp(
        58.0,
        hasStatus ? 104.0 : 118.0,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            entry.rect.left + 27.0,
            entry.rect.top + 12.5,
            titleW,
            7.0,
          ),
          const Radius.circular(3.5),
        ),
        Paint()..color = primaryTextColor.withValues(alpha: 0.72),
      );
    }

    final subW = (44.0 + entry.displayName.length * 2.8).clamp(44.0, 86.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(entry.rect.left + 27.0, entry.rect.top + 31.0, subW, 5.0),
        const Radius.circular(2.5),
      ),
      Paint()..color = mutedColor.withValues(alpha: 0.36),
    );

    if (hasStatus) {
      final statusCenter = Offset(
        entry.rect.right - 14.5,
        entry.rect.top + 16.5,
      );
      if (entry.isWorking) {
        canvas.drawCircle(
          statusCenter,
          8.0,
          Paint()..color = accentColor.withValues(alpha: 0.28),
        );
        canvas.drawCircle(statusCenter, 4.2, Paint()..color = accentColor);
      } else if (entry.hasFailure) {
        canvas.drawCircle(
          statusCenter,
          4.2,
          Paint()..color = entry.failureIsQuota ? warnColor : rejectColor,
        );
      } else if (entry.isDone) {
        final p = Path()
          ..moveTo(statusCenter.dx - 3.6, statusCenter.dy + 0.2)
          ..lineTo(statusCenter.dx - 1.0, statusCenter.dy + 2.8)
          ..lineTo(statusCenter.dx + 3.8, statusCenter.dy - 2.6);
        canvas.drawPath(
          p,
          Paint()
            ..color = passColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.75
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GraphLodHoverCardPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    final active =
        lodTier.value != _GraphLodTier.widgets && hoveredNode.value != null;
    final wasActive =
        oldDelegate.lodTier.value != _GraphLodTier.widgets &&
        oldDelegate.hoveredNode.value != null;
    if (!active && !wasActive) {
      return !identical(oldDelegate.hoveredNode, hoveredNode) ||
          !identical(oldDelegate.lodTier, lodTier);
    }
    return !identical(oldDelegate.hoveredNode, hoveredNode) ||
        !identical(oldDelegate.lodTier, lodTier) ||
        oldDelegate.specVersion != specVersion ||
        oldDelegate.isDark != isDark ||
        oldDelegate.hoveredFillColor != hoveredFillColor ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.primaryTextColor != primaryTextColor ||
        oldDelegate.mutedColor != mutedColor ||
        oldDelegate.passColor != passColor ||
        oldDelegate.warnColor != warnColor ||
        oldDelegate.rejectColor != rejectColor;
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
