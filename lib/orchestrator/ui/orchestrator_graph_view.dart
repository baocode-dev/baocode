import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, mapEquals, visibleForTesting;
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

/// Cardinal attachment port on a graph node card, matching BaoCode v2's
/// optical canvas port dots and normal-aligned Bézier curves.
enum _PortSide {
  top,
  right,
  bottom,
  left;

  Offset pointOn(Rect rect) => switch (this) {
    top => Offset(rect.center.dx, rect.top),
    right => Offset(rect.right, rect.center.dy),
    bottom => Offset(rect.center.dx, rect.bottom),
    left => Offset(rect.left, rect.center.dy),
  };

  Offset get normal => switch (this) {
    top => const Offset(0, -1),
    right => const Offset(1, 0),
    bottom => const Offset(0, 1),
    left => const Offset(-1, 0),
  };
}

/// Interactive live communication topology graph for the Orchestrator side
/// panel's `关系图` tab.
///
/// Restores BaoCode v2's refined canvas craft — dot-grid backdrop synced to the
/// camera, optical glass node cards with [ThicknessBorderDecoration] &
/// [OpticalRunningBorder], cardinal port dots, normal-aligned cubic Bézier
/// directional edges with open-V arrowheads, pan/zoom/node-drag — driven
/// natively by v3's [OrchestratorSnapshot].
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

  /// Incremented when full graph layout runs; exposed for regression tests.
  @visibleForTesting
  static int debugLayoutComputeCount = 0;

  /// Current hovered node canonical id; exposed for stale-hover cleanup tests.
  @visibleForTesting
  static String? debugHoveredNodeFor(State state) =>
      (state as _OrchestratorGraphViewState)._hoveredNodeNotifier.value;

  @override
  State<OrchestratorGraphView> createState() => _OrchestratorGraphViewState();
}

class _OrchestratorGraphViewState extends State<OrchestratorGraphView> {
  static const double _preferredCanvasHeight = 208.0;
  static const double _nodeWidth = 168.0;
  static const double _nodeHeight = 52.0;
  static const double _scenePad = 64.0;
  static const double _panMargin = 240.0;
  static const double _minUserScale = 0.6;
  static const double _maxUserScale = 2.4;
  static const double _nodeCullMarginX = 120.0;
  static const double _nodeCullMarginY = 64.0;

  static final ValueNotifier<Matrix4> _identityMatrix = ValueNotifier<Matrix4>(
    Matrix4.identity(),
  );

  static const Set<PointerDeviceKind> _nodeDragDevices = {
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  final TransformationController _camera = TransformationController();
  final GlobalKey _viewportKey = GlobalKey();
  final ValueNotifier<String?> _hoveredNodeNotifier = ValueNotifier<String?>(
    null,
  );
  final ValueNotifier<int> _visibleNodesVersion = ValueNotifier<int>(0);
  late final Listenable _edgesRepaint = Listenable.merge([
    _camera,
    _hoveredNodeNotifier,
  ]);
  final _EdgeCountTextCache _edgeCountTextCache = _EdgeCountTextCache();

  final Map<String, Offset> _dragOffsets = <String, Offset>{};
  int _dragRevision = 0;
  String? _draggingNodeCanonical;
  Offset? _dragStartScenePos;
  Offset _dragInitialOffset = Offset.zero;
  Matrix4 _lastFitMatrix = Matrix4.identity();
  Size _lastViewportSize = Size.zero;

  _GraphModel? _cachedModel;
  OrchestratorSnapshot? _cachedSnapshot;
  List<OrchestratorBoardMessage>? _cachedMessagesRef;
  List<OrchestratorEdge>? _cachedEdgesRef;
  int _nextTopologyKey = 1;
  int _nextEdgesKey = 1;

  // Two-tier layout cache: base column placement (depends only on topology +
  // viewport) and drag-shifted geometry + prepared edges.
  int _cachedBaseTopologyKey = -1;
  Size? _cachedBaseViewport;
  _GraphBaseLayout? _cachedBaseLayout;

  int _cachedLayoutTopologyKey = -1;
  int _cachedLayoutEdgesKey = -1;
  Size? _cachedLayoutViewport;
  int _cachedLayoutDragRevision = -1;
  _GraphLayout? _cachedLayout;

  // Viewport-culled mounted node canonical IDs (updated on camera pan/zoom
  // ONLY when the visible set actually changes).
  List<String> _visibleNodeCanonicals = const <String>[];

  @override
  void initState() {
    super.initState();
    _camera.addListener(_onCameraChanged);
  }

  @override
  void dispose() {
    _camera.removeListener(_onCameraChanged);
    _camera.dispose();
    _hoveredNodeNotifier.dispose();
    _visibleNodesVersion.dispose();
    _edgeCountTextCache.dispose();
    super.dispose();
  }

  void _onCameraChanged() {
    final model = _cachedModel;
    final layout = _cachedLayout;
    final viewport = _lastViewportSize;
    if (model == null || layout == null || viewport == Size.zero) return;
    final next = _computeVisibleNodeCanonicals(model, layout, viewport);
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
    _GraphModel model,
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
      return [for (final n in model.nodes) n.canonicalId];
    }

    final minLeft = visRect.left - _nodeCullMarginX;
    final maxRight = visRect.right + _nodeCullMarginX;
    final minTop = visRect.top - _nodeCullMarginY;
    final maxBottom = visRect.bottom + _nodeCullMarginY;

    // Binary search sorted-by-centerX list for candidate nodes whose rect can
    // overlap [minLeft, maxRight].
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

  void _zoomBy(double factor) {
    if (_lastViewportSize == Size.zero) return;
    final current = _camera.value;
    final oldScale = current.getMaxScaleOnAxis().clamp(
      _minUserScale,
      _maxUserScale,
    );
    final nextScale = (oldScale * factor).clamp(_minUserScale, _maxUserScale);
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
      0.25,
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

    // Fast path: messages and edges did not change (e.g. a live probe update on
    // a worker). Refresh only member view attachments on nodes and preserve
    // topologyKey/edgesKey so layout and edge painting are completely skipped.
    if (cached != null &&
        _sameMessages(_cachedMessagesRef, snapshot.messages) &&
        _sameEdges(_cachedEdgesRef, snapshot.edges)) {
      final membersByCanonical = <String, OrchestratorMemberView>{};
      for (final m in snapshot.members) {
        membersByCanonical[m.name.toLowerCase()] = m;
      }
      // Verify the set of member-contributed nodes didn't change (e.g. a new
      // unposted member spawned, removed, or an unposted member killed).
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
        final updatedNodes = <_GraphNodeData>[
          for (final n in cached.nodes)
            _GraphNodeData(
              id: n.id,
              canonicalId: n.canonicalId,
              displayName: n.displayName,
              isCoordinator: n.isCoordinator,
              member: membersByCanonical[n.canonicalId],
              allBroadcastCount: n.allBroadcastCount,
              postsCount: n.postsCount,
            ),
        ];
        final updatedByCanonical = <String, _GraphNodeData>{
          for (final n in updatedNodes) n.canonicalId: n,
        };
        final refreshed = _GraphModel(
          nodes: updatedNodes,
          nodeByCanonical: updatedByCanonical,
          edges: cached.edges,
          topologyDirectPairs: cached.topologyDirectPairs,
          activePosters: cached.activePosters,
          topologyKey: cached.topologyKey,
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

    // Single pass over messages to collect activePosters, coordinator
    // reference, message participants, and (in Live mode) post/broadcast
    // counts instead of 4 separate scans over 3,000 messages.
    final activePosters = <String>{};
    final msgParticipantOrder = <String>[];
    var coordReferenced = snapshot.members.isNotEmpty;
    final liveAllBroadcasts = <String, int>{};
    final livePostCounts = <String, int>{};

    for (final m in messages) {
      final fromLower = m.from.toLowerCase();
      activePosters.add(fromLower);
      final fromIsCoord = _isCoordinatorName(m.from);
      if (fromIsCoord) coordReferenced = true;
      if (!isOrchestratorSystemName(m.from)) {
        msgParticipantOrder.add(m.from);
      }
      for (final target in m.mentions) {
        activePosters.add(target.toLowerCase());
        if (_isCoordinatorName(target)) coordReferenced = true;
        msgParticipantOrder.add(target);
      }
      final fromC = fromIsCoord ? 'coordinator' : m.from.trim().toLowerCase();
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

    final nodes = <_GraphNodeData>[
      for (final id in nodeIds)
        _GraphNodeData(
          id: id,
          canonicalId: _canonicalOf(id),
          displayName: _isCoordinatorName(id) ? '指挥官' : id,
          isCoordinator: _isCoordinatorName(id),
          member: membersByCanonical[_canonicalOf(id)],
          allBroadcastCount: liveAllBroadcasts[_canonicalOf(id)] ?? 0,
          postsCount: livePostCounts[_canonicalOf(id)] ?? 0,
        ),
    ];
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
        _sameNodeOrder(previous.nodes, nodes) &&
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
      topologyKey: topologyKey,
      edgesKey: edgesKey,
    );
  }

  static bool _sameNodeOrder(List<_GraphNodeData> a, List<_GraphNodeData> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].canonicalId != b[i].canonicalId) return false;
    }
    return true;
  }

  _GraphLayout _getLayout(_GraphModel model, Size viewport) {
    final cached = _cachedLayout;
    if (cached != null &&
        _cachedLayoutTopologyKey == model.topologyKey &&
        _cachedLayoutEdgesKey == model.edgesKey &&
        _cachedLayoutViewport == viewport &&
        _cachedLayoutDragRevision == _dragRevision) {
      return cached;
    }
    final built = _computeLayout(model, viewport);
    _cachedLayoutTopologyKey = model.topologyKey;
    _cachedLayoutEdgesKey = model.edgesKey;
    _cachedLayoutViewport = viewport;
    _cachedLayoutDragRevision = _dragRevision;
    _cachedLayout = built;
    return built;
  }

  _GraphBaseLayout _getBaseLayout(_GraphModel model, Size viewport) {
    final cached = _cachedBaseLayout;
    if (cached != null &&
        _cachedBaseTopologyKey == model.topologyKey &&
        _cachedBaseViewport == viewport) {
      return cached;
    }
    final built = _computeBaseLayout(model, viewport);
    _cachedBaseTopologyKey = model.topologyKey;
    _cachedBaseViewport = viewport;
    _cachedBaseLayout = built;
    return built;
  }

  _GraphBaseLayout _computeBaseLayout(_GraphModel model, Size viewport) {
    final nodes = model.nodes;
    if (nodes.isEmpty) {
      return _GraphBaseLayout(
        baseRects: const {},
        contentW: 0,
        contentH: 0,
        fitMatrix: Matrix4.identity(),
        fitScale: 1.0,
        tx: 0,
        ty: 0,
      );
    }

    // Partition nodes into clean v2-style left-to-right layered columns:
    // Col 0: Coordinator (if present)
    // Middle col(s): Primary workers (capped to <= 3 rows per column so cards
    // stay crisp and legible inside the bounded dock)
    // Right col: Pure downstream peer sinks (workers that receive direct
    // @mentions from peer workers without messaging back upstream)
    final coord = nodes.where((n) => n.isCoordinator).firstOrNull;
    final workers = nodes.where((n) => !n.isCoordinator).toList();

    final peerInbound = <String, Set<String>>{};
    final peerOutbound = <String, Set<String>>{};
    for (final (from, to) in model.topologyDirectPairs) {
      if (from == 'coordinator' || to == 'coordinator') continue;
      (peerOutbound[from] ??= <String>{}).add(to);
      (peerInbound[to] ??= <String>{}).add(from);
    }

    final downstream = <_GraphNodeData>[];
    final primaryWorkers = <_GraphNodeData>[];
    if (workers.length >= 3) {
      for (final w in workers) {
        final inPeers = peerInbound[w.canonicalId] ?? const <String>{};
        final outPeers = peerOutbound[w.canonicalId] ?? const <String>{};
        final isPureSink = inPeers.isNotEmpty && outPeers.isEmpty;
        if (isPureSink) {
          downstream.add(w);
        } else {
          primaryWorkers.add(w);
        }
      }
      // Keep at least one worker in the primary column.
      if (primaryWorkers.isEmpty) {
        primaryWorkers.addAll(downstream);
        downstream.clear();
      }
    } else {
      primaryWorkers.addAll(workers);
    }

    List<List<_GraphNodeData>> chunkColumn(List<_GraphNodeData> items) {
      if (items.isEmpty) return const [];
      if (items.length <= 3) return [items];
      final colCount = (items.length / 3).ceil();
      final perCol = (items.length / colCount).ceil();
      final result = <List<_GraphNodeData>>[];
      for (var i = 0; i < items.length; i += perCol) {
        result.add(items.sublist(i, math.min(i + perCol, items.length)));
      }
      return result;
    }

    final columns = <List<_GraphNodeData>>[
      if (coord != null) [coord],
      ...chunkColumn(primaryWorkers),
      ...chunkColumn(downstream),
    ];

    final colGap = columns.length <= 2 ? 86.0 : 66.0;
    final maxRows = columns.fold<int>(1, (acc, c) => math.max(acc, c.length));
    final rowGap = maxRows <= 2 ? 24.0 : 16.0;

    final colHeights = [
      for (final col in columns)
        col.length * _nodeHeight + math.max(0, col.length - 1) * rowGap,
    ];
    final contentW =
        columns.length * _nodeWidth + math.max(0, columns.length - 1) * colGap;
    final contentH = colHeights.fold<double>(_nodeHeight, math.max);

    final baseRects = <String, Rect>{};
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (var colIdx = 0; colIdx < columns.length; colIdx++) {
      final col = columns[colIdx];
      final x = _scenePad + colIdx * (_nodeWidth + colGap);
      var y = _scenePad + (contentH - colHeights[colIdx]) / 2;
      for (final node in col) {
        final rect = Rect.fromLTWH(x, y, _nodeWidth, _nodeHeight);
        baseRects[node.canonicalId] = rect;
        minX = math.min(minX, rect.left);
        minY = math.min(minY, rect.top);
        maxX = math.max(maxX, rect.right);
        maxY = math.max(maxY, rect.bottom);
        y += _nodeHeight + rowGap;
      }
    }

    // Fit matrix uses the clean base bounds so dragging a single node never
    // causes the entire camera to jitter underneath the cursor.
    final graphW = math.max(1.0, maxX - minX);
    final graphH = math.max(1.0, maxY - minY);
    final padX = viewport.width < 420 ? 18.0 : 28.0;
    final padY = viewport.height < 180 ? 14.0 : 20.0;
    final availW = math.max(120.0, viewport.width - padX * 2);
    final availH = math.max(72.0, viewport.height - padY * 2);
    final fitScale = math
        .min(1.0, math.min(availW / graphW, availH / graphH))
        .clamp(0.42, 1.0);
    final graphCenterX = (minX + maxX) / 2;
    final graphCenterY = (minY + maxY) / 2;
    final tx = viewport.width / 2 - graphCenterX * fitScale;
    final ty = viewport.height / 2 - graphCenterY * fitScale;
    final fitMatrix =
        Matrix4.translationValues(tx, ty, 0) *
        Matrix4.diagonal3Values(fitScale, fitScale, fitScale);

    return _GraphBaseLayout(
      baseRects: baseRects,
      contentW: contentW,
      contentH: contentH,
      fitMatrix: fitMatrix,
      fitScale: fitScale,
      tx: tx,
      ty: ty,
    );
  }

  _GraphLayout _computeLayout(_GraphModel model, Size viewport) {
    OrchestratorGraphView.debugLayoutComputeCount += 1;
    if (model.nodes.isEmpty) {
      return _GraphLayout(
        rects: const {},
        sortedNodesByX: const [],
        portsByNode: const {},
        preparedEdges: const [],
        sceneSize: viewport,
        fitMatrix: Matrix4.identity(),
        fitScale: 1.0,
        boundaryMargin: const EdgeInsets.all(_panMargin),
      );
    }

    final base = _getBaseLayout(model, viewport);

    // Apply user drag offsets on top of base layout, tracking dragged bounds
    // so sceneSize and pan boundaries follow moved nodes without jittering
    // fitMatrix underneath the cursor.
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
      rectMinX = math.min(rectMinX, rect.left);
      rectMinY = math.min(rectMinY, rect.top);
      rectMaxX = math.max(rectMaxX, rect.right);
      rectMaxY = math.max(rectMaxY, rect.bottom);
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

    // InteractiveViewer computes its pan boundary by inflating `0..sceneSize`
    // with `boundaryMargin` in post-fitMatrix space. Derive asymmetric margins
    // so the boundary covers viewport union fitted nodes (including drags)
    // plus [_panMargin] breathing room on every side.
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

    // Precompute active port sides AND full Bézier edge geometry once per
    // layout using spatial-indexed obstacle lookup (O(E log N) instead of
    // O(E * N) on every paint!).
    final pairSet = <(String, String)>{
      for (final e in model.edges) (e.fromCanonical, e.toCanonical),
    };
    final portsByNode = <String, Set<_PortSide>>{};
    final preparedEdges = <_PreparedEdge>[];
    for (final edge in model.edges) {
      final src = rects[edge.fromCanonical];
      final dst = rects[edge.toCanonical];
      if (src == null || dst == null) continue;
      final (:fromSide, :toSide) = _pickSmartPortsIndexed(
        src,
        dst,
        sortedByX: sortedNodesByX,
        fromId: edge.fromCanonical,
        toId: edge.toCanonical,
      );
      (portsByNode[edge.fromCanonical] ??= <_PortSide>{}).add(fromSide);
      (portsByNode[edge.toCanonical] ??= <_PortSide>{}).add(toSide);

      const sourceRimOffset = 3.5;
      const targetRimOffset = 4.0;
      final start = fromSide.pointOn(src) + fromSide.normal * sourceRimOffset;
      final tip = toSide.pointOn(dst) + toSide.normal * targetRimOffset;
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
        final arch = math.max(36.0, dist * 0.22);
        final laneSign = isBidirectional ? 1.0 : 0.0;
        final extraArch = isBidirectional
            ? (edge.fromCanonical.compareTo(edge.toCanonical) < 0 ? 12.0 : -8.0)
            : 0.0;
        final span = math.max(24.0, arch + extraArch * laneSign);
        c1 = start + fromSide.normal * span;
        c2 = tip + toSide.normal * span;
      } else {
        final handle = (dist * 0.42).clamp(24.0, 96.0);
        c1 = start + fromSide.normal * handle;
        c2 = tip + toSide.normal * handle;

        if (isBidirectional) {
          final u = chord / dist;
          final perp = Offset(-u.dy, u.dx);
          final laneOffset = (dist * 0.16).clamp(16.0, 28.0);
          c1 = c1 + perp * laneOffset;
          c2 = c2 + perp * laneOffset;
        }
      }

      final tangent = tip - c2;
      final fallback = -toSide.normal;
      final dir = tangent.distance > 0.001 ? tangent : fallback;
      final arrowAngle = math.atan2(dir.dy, dir.dx);
      final mid = _cubicMidpoint(start, c1, c2, tip);
      final dashedOnly = edge.directCount == 0 && edge.viaAllCount > 0;
      final baseWeight = dashedOnly
          ? 1.15
          : 1.3 + math.min(edge.directCount - 1, 4) * 0.34;

      // Convex hull of {start, c1, c2, tip} contains the entire cubic curve;
      // inflate by 18px to cover glow stroke, arrowhead, and count pill.
      final bx0 = math.min(math.min(start.dx, tip.dx), math.min(c1.dx, c2.dx));
      final by0 = math.min(math.min(start.dy, tip.dy), math.min(c1.dy, c2.dy));
      final bx1 = math.max(math.max(start.dx, tip.dx), math.max(c1.dx, c2.dx));
      final by1 = math.max(math.max(start.dy, tip.dy), math.max(c1.dy, c2.dy));

      preparedEdges.add(
        _PreparedEdge(
          edge: edge,
          start: start,
          tip: tip,
          c1: c1,
          c2: c2,
          mid: mid,
          arrowAngle: arrowAngle,
          dashedOnly: dashedOnly,
          baseWeight: baseWeight,
          bounds: Rect.fromLTRB(bx0 - 18, by0 - 18, bx1 + 18, by1 + 18),
        ),
      );
    }

    return _GraphLayout(
      rects: rects,
      sortedNodesByX: sortedNodesByX,
      portsByNode: portsByNode,
      preparedEdges: preparedEdges,
      sceneSize: Size(sceneW, sceneH),
      fitMatrix: base.fitMatrix,
      fitScale: base.fitScale,
      boundaryMargin: boundaryMargin,
    );
  }

  @override
  Widget build(BuildContext context) {
    final model = _getModel();
    final hovered = _hoveredNodeNotifier.value;
    if (hovered != null && !model.nodeByCanonical.containsKey(hovered)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hoveredNodeNotifier.value == hovered) {
          _hoveredNodeNotifier.value = null;
        }
      });
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dotColor = AppColors.text.withValues(alpha: isDark ? 0.095 : 0.11);
    final accent = AppColors.accent;
    final edgeBase = AppColors.textMuted;
    final countFontSize = MediaQuery.textScalerOf(context).scale(9.5);

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final expandCanvas =
            widget.fillHeight && outerConstraints.maxHeight.isFinite;
        final double boundedCanvasHeight = outerConstraints.maxHeight.isFinite
            ? math.min(
                _preferredCanvasHeight,
                math.max(96.0, outerConstraints.maxHeight),
              )
            : _preferredCanvasHeight;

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
                  final viewport = Size(
                    constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : 480.0,
                    constraints.maxHeight.isFinite
                        ? math.max(96.0, constraints.maxHeight)
                        : boundedCanvasHeight,
                  );
                  final layout = _getLayout(model, viewport);
                  _lastViewportSize = viewport;
                  _lastFitMatrix = layout.fitMatrix;
                  _visibleNodeCanonicals = _computeVisibleNodeCanonicals(
                    model,
                    layout,
                    viewport,
                  );

                  return ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // v2 dot-grid backdrop locked to live camera
                        // via CustomPainter repaint listenable (zero
                        // widget rebuilds on pan/zoom).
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

                        // Viewport-sized, viewport-culled edge layer
                        // isolated in its own RepaintBoundary so 60fps
                        // PixelLoader / OpticalRunningBorder animations
                        // never repaint edges and giant scenes never
                        // allocate oversized offscreen textures.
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
                                  edges: model.edges,
                                  preparedEdges: layout.preparedEdges,
                                  hoveredNode: _hoveredNodeNotifier,
                                  isDark: isDark,
                                  accentColor: accent,
                                  edgeColor: edgeBase,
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
                        // v2 optical cards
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
                            minScale: _minUserScale,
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
                                                    coordinatorPaused: widget
                                                        .snapshot
                                                        .coordinatorPaused,
                                                    teamRunning: teamRunning,
                                                    dragging:
                                                        _draggingNodeCanonical ==
                                                        node.canonicalId,
                                                    clickable:
                                                        !node.isCoordinator &&
                                                        widget.onTapNode !=
                                                            null,
                                                    ports:
                                                        layout.portsByNode[node
                                                            .canonicalId] ??
                                                        const {},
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

                        // v2 borderless bottom-right zoom & reset indicator
                        Positioned(
                          right: 10,
                          bottom: 5,
                          child: ValueListenableBuilder<Matrix4>(
                            valueListenable: _camera,
                            builder: (context, cam, _) {
                              final userScale = cam.getMaxScaleOnAxis();
                              final effectiveScale =
                                  (layout.fitScale * userScale).clamp(
                                    0.25,
                                    3.0,
                                  );
                              final isDefaultCamera =
                                  _dragOffsets.isEmpty &&
                                  (userScale - 1.0).abs() < 0.01 &&
                                  cam.storage[12].abs() < 0.5 &&
                                  cam.storage[13].abs() < 0.5;
                              return _CanvasZoomControls(
                                scale: effectiveScale,
                                showReset: !isDefaultCamera,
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

        final maskedCanvas = EdgeFadeMask(
          top: true,
          bottom: false,
          fadeLength: 24,
          fadeOffset: 0,
          child: canvasChild,
        );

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

/// Chooses non-tangling cardinal `(fromSide, toSide)` ports based on the live
/// relative geometry of [fromRect] and [toRect], ported from BaoCode v2's
/// `pickSmartOrchestratorPorts` with binary-searched spatial obstacle checks
/// (O(log N) instead of O(N) per edge).
({_PortSide fromSide, _PortSide toSide}) _pickSmartPortsIndexed(
  Rect fromRect,
  Rect toRect, {
  required List<_IndexedNodeRect> sortedByX,
  required String fromId,
  required String toId,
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

  // Same-column link jumping over an intermediate sibling arches cleanly on
  // the outer right flank rather than slicing through the middle card.
  if (gapRight < 16 &&
      gapLeft < 16 &&
      (gapBottom > fromRect.height + 26 || gapTop > fromRect.height + 26)) {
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
        return (fromSide: _PortSide.right, toSide: _PortSide.right);
      }
    }
  }

  // Same-row skip link jumping over an intermediate column card arches
  // overhead (`top -> top`) to keep forward stage lanes clean.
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
        return (fromSide: _PortSide.top, toSide: _PortSide.top);
      }
    }
  }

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

  final dx = toRect.center.dx - fromRect.center.dx;
  final dy = toRect.center.dy - fromRect.center.dy;
  if (dx.abs() >= dy.abs()) {
    return dx >= 0
        ? (fromSide: _PortSide.right, toSide: _PortSide.left)
        : (fromSide: _PortSide.left, toSide: _PortSide.right);
  }
  return dy >= 0
      ? (fromSide: _PortSide.bottom, toSide: _PortSide.top)
      : (fromSide: _PortSide.top, toSide: _PortSide.bottom);
}

class _GraphModel {
  const _GraphModel({
    required this.nodes,
    required this.nodeByCanonical,
    required this.edges,
    required this.topologyDirectPairs,
    required this.activePosters,
    required this.topologyKey,
    required this.edgesKey,
  });

  final List<_GraphNodeData> nodes;
  final Map<String, _GraphNodeData> nodeByCanonical;
  final List<_GraphEdgeData> edges;
  final Set<(String, String)> topologyDirectPairs;
  final Set<String> activePosters;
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
    required this.tx,
    required this.ty,
  });

  final Map<String, Rect> baseRects;
  final double contentW;
  final double contentH;
  final Matrix4 fitMatrix;
  final double fitScale;
  final double tx;
  final double ty;
}

class _PreparedEdge {
  _PreparedEdge({
    required this.edge,
    required this.start,
    required this.tip,
    required this.c1,
    required this.c2,
    required this.mid,
    required this.arrowAngle,
    required this.dashedOnly,
    required this.baseWeight,
    required this.bounds,
  });

  final _GraphEdgeData edge;
  final Offset start;
  final Offset tip;
  final Offset c1;
  final Offset c2;
  final Offset mid;
  final double arrowAngle;
  final bool dashedOnly;
  final double baseWeight;
  final Rect bounds;

  Path? _solidPath;
  Path? _dashedPath;

  Path get solidPath => _solidPath ??= (Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, tip.dx, tip.dy));

  /// Lazily extracted dashed path built at most once per visible dashed edge,
  /// avoiding per-frame `Path.computeMetrics()` allocations and skipping
  /// off-screen edges completely.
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
    required this.portsByNode,
    required this.preparedEdges,
    required this.sceneSize,
    required this.fitMatrix,
    required this.fitScale,
    required this.boundaryMargin,
  });

  final Map<String, Rect> rects;
  final List<_IndexedNodeRect> sortedNodesByX;
  final Map<String, Set<_PortSide>> portsByNode;
  final List<_PreparedEdge> preparedEdges;
  final Size sceneSize;
  final Matrix4 fitMatrix;
  final double fitScale;
  final EdgeInsets boundaryMargin;
}

/// Bounded LRU cache of laid-out [TextPainter] instances for edge count badges,
/// eliminating per-frame `TextPainter.layout()` hotspots and properly disposing
/// evicted/closed paragraphs.
final class _EdgeCountTextCache {
  static const int _maxEntries = 128;
  final Map<(String, int, int), TextPainter> _entries =
      <(String, int, int), TextPainter>{};

  TextPainter get(String text, Color color, double fontSize) {
    final key = (text, color.toARGB32(), (fontSize * 10).round());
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
          fontWeight: FontWeight.w600,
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
    required this.member,
    required this.allBroadcastCount,
    required this.postsCount,
  });

  final String id;
  final String canonicalId;
  final String displayName;
  final bool isCoordinator;
  final OrchestratorMemberView? member;
  final int allBroadcastCount;
  final int postsCount;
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

/// v2-styled optical glass node card (`OpticalControlSurface` +
/// `ThicknessBorderDecoration.fromSurface` + `OpticalRunningBorder` + cardinal
/// port dots) showing real kernel icon, name, model subtitle, and restrained
/// live status without bee icons or strikethrough text.
class _GraphNodeCard extends StatelessWidget {
  const _GraphNodeCard({
    super.key,
    required this.node,
    required this.coordinatorAgent,
    required this.coordinatorModel,
    required this.coordinatorEffort,
    required this.coordinatorStreaming,
    required this.coordinatorPaused,
    required this.teamRunning,
    required this.dragging,
    required this.clickable,
    required this.ports,
    required this.onHoverChanged,
  });

  final _GraphNodeData node;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;
  final bool coordinatorStreaming;
  final bool coordinatorPaused;
  final bool teamRunning;
  final bool dragging;
  final bool clickable;
  final Set<_PortSide> ports;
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
    final paused = node.isCoordinator
        ? coordinatorPaused
        : (member?.paused == true && !killed);
    final hasFailure =
        !node.isCoordinator &&
        !killed &&
        member?.failure != null &&
        member!.failure!.trim().isNotEmpty;
    final failureIsQuota = member?.failureIsQuota ?? false;
    final isWorking =
        !killed &&
        !paused &&
        (node.isCoordinator
            ? coordinatorStreaming
            : member?.status == OrchestratorLiveStatus.working);
    final isDone =
        !node.isCoordinator &&
        !killed &&
        !paused &&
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
    } else if (paused) {
      statusBorderOverride = warn.withValues(alpha: 0.38);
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
          : coordinatorPaused
          ? '已暂停'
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

          final tint = statusBorderOverride;
          final borderStrong = AppColors.borderStrong.a > 0
              ? AppColors.borderStrong
              : AppColors.text.withValues(alpha: isDark ? 0.18 : 0.20);
          final portColor =
              tint ??
              ((isWorking || (node.isCoordinator && teamRunning))
                  ? accent
                  : hovered
                  ? borderStrong
                  : AppColors.partBorder);

          Widget? trailingStatus;
          if (isWorking) {
            trailingStatus = PixelLoader.subagent(size: 11.5, color: accent);
          } else if (hasFailure) {
            trailingStatus = Icon(
              Codicons.error,
              size: 11.5,
              color: failureIsQuota ? warn : reject,
            );
          } else if (paused) {
            trailingStatus = Icon(Codicons.debugPause, size: 11, color: warn);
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
              tint: tint,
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

          Widget stacked = Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              card,
              if (ports.contains(_PortSide.left))
                Positioned(
                  left: -3.5,
                  child: _NodePortDot(
                    color: portColor,
                    fill: AppColors.bubbleFill,
                  ),
                ),
              if (ports.contains(_PortSide.right))
                Positioned(
                  right: -3.5,
                  child: _NodePortDot(
                    color: portColor,
                    fill: AppColors.bubbleFill,
                  ),
                ),
              if (ports.contains(_PortSide.top))
                Positioned(
                  top: -3.5,
                  child: _NodePortDot(
                    color: portColor,
                    fill: AppColors.bubbleFill,
                  ),
                ),
              if (ports.contains(_PortSide.bottom))
                Positioned(
                  bottom: -3.5,
                  child: _NodePortDot(
                    color: portColor,
                    fill: AppColors.bubbleFill,
                  ),
                ),
            ],
          );

          if (killed) {
            stacked = Opacity(opacity: 0.48, child: stacked);
          }
          return stacked;
        },
      ),
    );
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
    final scale = matrix.getMaxScaleOnAxis().clamp(0.25, 4.0);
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
    required this.hoveredNode,
    required this.isDark,
    required this.accentColor,
    required this.edgeColor,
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
  final ValueListenable<String?> hoveredNode;
  final bool isDark;
  final Color accentColor;
  final Color edgeColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;
  final _EdgeCountTextCache textCache;
  final double countFontSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (preparedEdges.isEmpty || size.width <= 0 || size.height <= 0) return;

    final combined = camera.value * fitMatrix;
    final visRect = _computeVisibleSceneRect(
      camera.value,
      fitMatrix,
      size,
    )?.inflate(48.0);
    final hoveredCanonical = hoveredNode.value;
    final hoverActive = hoveredCanonical != null;

    bool isEdgeHighlighted(_GraphEdgeData e) {
      if (hoverActive) {
        return e.fromCanonical == hoveredCanonical ||
            e.toCanonical == hoveredCanonical;
      }
      return false;
    }

    // Viewport-cull off-screen edges in O(1) per edge and separate inactive vs
    // highlighted edges so highlighted edges paint cleanly on top.
    final inactiveVisible = <_PreparedEdge>[];
    final highlightedVisible = <_PreparedEdge>[];
    for (final pe in preparedEdges) {
      if (visRect != null && !pe.bounds.overlaps(visRect)) continue;
      if (isEdgeHighlighted(pe.edge)) {
        highlightedVisible.add(pe);
      } else {
        inactiveVisible.add(pe);
      }
    }
    if (inactiveVisible.isEmpty && highlightedVisible.isEmpty) return;

    canvas.save();
    canvas.transform(combined.storage);

    void paintEdge(_PreparedEdge pe, {required bool highlighted}) {
      final edge = pe.edge;
      final dashedOnly = pe.dashedOnly;
      final dimmed = hoverActive && !highlighted;
      final strokeWidth = highlighted ? pe.baseWeight + 0.55 : pe.baseWeight;
      final baseHue = highlighted ? accentColor : edgeColor;

      final double alpha;
      if (highlighted) {
        alpha = 0.92;
      } else if (dimmed) {
        alpha = 0.14;
      } else if (dashedOnly) {
        alpha = isDark ? 0.34 : 0.36;
      } else {
        alpha = isDark ? 0.48 : 0.50;
      }

      final color = baseHue.withValues(alpha: alpha);
      final drawPath = dashedOnly ? pe.dashedPath : pe.solidPath;

      // Soft luminous under-stroke for active / hovered flow edges.
      if (highlighted) {
        final glowPaint = Paint()
          ..color = baseHue.withValues(alpha: isDark ? 0.22 : 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth + 3.2
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        canvas.drawPath(drawPath, glowPaint);
      }

      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
      canvas.drawPath(drawPath, paint);

      // v2 crisp open-V arrowhead aligned dead-center with arrival tangent.
      final headLen = highlighted ? 6.2 : 5.4;
      const spread = 0.50;
      final tip = pe.tip;
      final angle = pe.arrowAngle;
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

      // Compact count badge at cubic midpoint B(0.5) when count > 1.
      if (edge.totalCount > 1) {
        _drawCountLabel(
          canvas,
          pe.mid,
          '${edge.totalCount}',
          highlightColor: highlighted ? baseHue : null,
          dimmed: dimmed,
        );
      }
    }

    for (final pe in inactiveVisible) {
      paintEdge(pe, highlighted: false);
    }
    for (final pe in highlightedVisible) {
      paintEdge(pe, highlighted: true);
    }

    canvas.restore();
  }

  void _drawCountLabel(
    Canvas canvas,
    Offset center,
    String text, {
    required Color? highlightColor,
    required bool dimmed,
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
    canvas.drawRRect(
      rrect,
      Paint()..color = labelBgColor.withValues(alpha: dimmed ? 0.55 : 0.96),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (highlightColor ?? labelBorderColor).withValues(
          alpha: dimmed ? 0.24 : (highlightColor != null ? 0.55 : 0.72),
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );
    tp.paint(
      canvas,
      Offset(center.dx - tp.width / 2, center.dy - tp.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _GraphEdgesPainter oldDelegate) {
    if (identical(oldDelegate, this)) return false;
    return oldDelegate.isDark != isDark ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.edgeColor != edgeColor ||
        oldDelegate.labelBgColor != labelBgColor ||
        oldDelegate.labelBorderColor != labelBorderColor ||
        oldDelegate.labelTextColor != labelTextColor ||
        oldDelegate.countFontSize != countFontSize ||
        oldDelegate.fitMatrix != fitMatrix ||
        (!identical(oldDelegate.edges, edges) &&
            !listEquals(oldDelegate.edges, edges)) ||
        (!identical(oldDelegate.rects, rects) &&
            !mapEquals(oldDelegate.rects, rects));
  }
}

/// Borderless bottom-right zoom percentage indicator + reset control matching
/// BaoCode v2's unobtrusive canvas controls.
class _CanvasZoomControls extends StatelessWidget {
  const _CanvasZoomControls({
    required this.scale,
    required this.showReset,
    required this.onReset,
  });

  final double scale;
  final bool showReset;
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
                      '复位',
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
