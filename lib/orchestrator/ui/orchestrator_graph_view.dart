import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../chat/widgets/agent_message_block.dart'
    show ChatKernelAvatar, ChatKernelScope;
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

/// Interactive communication topology graph + timeline replay scrubber for the
/// Orchestrator dock's `关系图` tab.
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
  });

  final OrchestratorSnapshot snapshot;
  final ValueChanged<String>? onTapNode;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;
  final bool coordinatorStreaming;

  @override
  State<OrchestratorGraphView> createState() => _OrchestratorGraphViewState();
}

class _OrchestratorGraphViewState extends State<OrchestratorGraphView> {
  static const double _preferredCanvasHeight = 208.0;
  static const double _bottomChromeReserve = 56.0;
  static const double _nodeWidth = 168.0;
  static const double _nodeHeight = 52.0;
  static const double _scenePad = 64.0;
  static const double _panMargin = 240.0;
  static const double _minUserScale = 0.6;
  static const double _maxUserScale = 2.4;

  static const Set<PointerDeviceKind> _nodeDragDevices = {
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  final TransformationController _camera = TransformationController();
  final GlobalKey _viewportKey = GlobalKey();

  bool _isLive = true;
  int _replayIndex = 0;
  bool _isPlaying = false;
  Timer? _playTimer;

  String? _hoveredNodeCanonical;
  final Map<String, Offset> _dragOffsets = <String, Offset>{};
  int _dragRevision = 0;
  String? _draggingNodeCanonical;
  Offset? _dragStartScenePos;
  Offset _dragInitialOffset = Offset.zero;
  Matrix4 _lastFitMatrix = Matrix4.identity();
  Size _lastViewportSize = Size.zero;

  _GraphModel? _cachedModel;
  OrchestratorSnapshot? _cachedSnapshot;
  bool? _cachedIsLive;
  int? _cachedReplayIndex;

  _GraphModel? _cachedLayoutModel;
  Size? _cachedLayoutViewport;
  int _cachedLayoutDragRevision = -1;
  _GraphLayout? _cachedLayout;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled && _isPlaying) {
      _stopPlayback();
    }
  }

  @override
  void didUpdateWidget(covariant OrchestratorGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final total = widget.snapshot.messages.length;
    if (_replayIndex > total) {
      _replayIndex = total;
    }
    if (total == 0 && _isPlaying) {
      _stopPlayback();
    }
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    _camera.dispose();
    super.dispose();
  }

  int get _effectiveIndex =>
      _isLive ? widget.snapshot.messages.length : _replayIndex;

  void _stopPlayback() {
    _playTimer?.cancel();
    _playTimer = null;
    _isPlaying = false;
  }

  void _jumpStart() {
    setState(() {
      _stopPlayback();
      _isLive = false;
      _replayIndex = 0;
    });
  }

  void _stepBack() {
    final total = widget.snapshot.messages.length;
    if (total == 0) return;
    setState(() {
      _stopPlayback();
      final current = _effectiveIndex;
      _isLive = false;
      _replayIndex = (current - 1).clamp(0, total);
    });
  }

  void _stepForward() {
    final total = widget.snapshot.messages.length;
    if (total == 0) return;
    setState(() {
      _stopPlayback();
      final current = _effectiveIndex;
      final next = (current + 1).clamp(0, total);
      _isLive = false;
      _replayIndex = next;
    });
  }

  void _togglePlay() {
    final total = widget.snapshot.messages.length;
    if (total == 0) return;
    if (_isPlaying) {
      setState(_stopPlayback);
      return;
    }
    setState(() {
      if (_isLive || _replayIndex >= total || _replayIndex == 0) {
        _replayIndex = 1;
      }
      _isLive = false;
      _isPlaying = _replayIndex < total;
    });
    _playTimer?.cancel();
    if (!_isPlaying) return;
    _playTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
      if (!mounted) return;
      final maxLen = widget.snapshot.messages.length;
      if (_replayIndex >= maxLen) {
        setState(_stopPlayback);
        return;
      }
      setState(() {
        _replayIndex = (_replayIndex + 1).clamp(0, maxLen);
        if (_replayIndex >= maxLen) {
          _stopPlayback();
        }
      });
    });
  }

  void _setScrubIndex(int index) {
    final total = widget.snapshot.messages.length;
    setState(() {
      _stopPlayback();
      _isLive = false;
      _replayIndex = index.clamp(0, total);
    });
  }

  void _goLive() {
    setState(() {
      _stopPlayback();
      _isLive = true;
    });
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

  _GraphModel _getModel() {
    final snapshot = widget.snapshot;
    final cached = _cachedModel;
    if (cached != null &&
        _cachedIsLive == _isLive &&
        _cachedReplayIndex == _replayIndex &&
        (identical(_cachedSnapshot, snapshot) || _cachedSnapshot == snapshot)) {
      return cached;
    }
    final built = _buildModel();
    _cachedModel = built;
    _cachedSnapshot = snapshot;
    _cachedIsLive = _isLive;
    _cachedReplayIndex = _replayIndex;
    return built;
  }

  _GraphModel _buildModel() {
    final snapshot = widget.snapshot;
    final messages = snapshot.messages;
    final step = _effectiveIndex.clamp(0, messages.length);
    final visibleMessages = messages.take(step).toList();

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

    final coordReferenced =
        snapshot.members.isNotEmpty ||
        messages.any(
          (m) =>
              _isCoordinatorName(m.from) || m.mentions.any(_isCoordinatorName),
        ) ||
        snapshot.edges.any(
          (e) => _isCoordinatorName(e.from) || _isCoordinatorName(e.to),
        );
    if (coordReferenced) {
      addNode('coordinator');
    }

    final activePosters = <String>{};
    for (final m in messages) {
      activePosters.add(m.from.toLowerCase());
      for (final target in m.mentions) {
        activePosters.add(target.toLowerCase());
      }
    }
    for (final m in snapshot.members) {
      if (m.status != OrchestratorLiveStatus.killed ||
          activePosters.contains(m.name.toLowerCase())) {
        addNode(m.name);
      }
    }
    for (final m in messages) {
      if (!isOrchestratorSystemName(m.from)) {
        addNode(m.from);
      }
      for (final target in m.mentions) {
        addNode(target);
      }
    }
    for (final e in snapshot.edges) {
      if (!isOrchestratorSystemName(e.from)) {
        addNode(e.from);
      }
      addNode(e.to);
    }

    String canonicalOf(String raw) =>
        _isCoordinatorName(raw) ? 'coordinator' : raw.trim().toLowerCase();

    final idByCanonical = <String, String>{
      for (final id in nodeIds) canonicalOf(id): id,
    };

    // Count @all broadcasts and posts per sender up to current step.
    final allBroadcasts = <String, int>{};
    final postCounts = <String, int>{};
    for (final m in visibleMessages) {
      final c = canonicalOf(m.from);
      postCounts[c] = (postCounts[c] ?? 0) + 1;
      if (m.isAll) {
        allBroadcasts[c] = (allBroadcasts[c] ?? 0) + 1;
      }
    }

    Map<(String, String), _MutableEdge> collectEdges({
      required bool useSnapshotEdges,
      required List<OrchestratorBoardMessage> sourceMessages,
    }) {
      final map = <(String, String), _MutableEdge>{};
      if (useSnapshotEdges && snapshot.edges.isNotEmpty) {
        for (final e in snapshot.edges) {
          final fromC = canonicalOf(e.from);
          final toC = canonicalOf(e.to);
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
        for (final m in sourceMessages) {
          final fromC = canonicalOf(m.from);
          if (!idByCanonical.containsKey(fromC)) continue;
          final directTargets = <String>{};
          for (final t in m.mentions) {
            final toC = canonicalOf(t);
            if (toC == fromC || !idByCanonical.containsKey(toC)) continue;
            directTargets.add(toC);
            final entry = map.putIfAbsent((
              fromC,
              toC,
            ), () => _MutableEdge(fromC, toC));
            entry.directCount += 1;
          }
          if (m.isAll) {
            for (final otherC in idByCanonical.keys) {
              if (otherC == fromC || directTargets.contains(otherC)) continue;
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

    // Full-graph direct peer pairs are used solely for stable topological
    // column placement so node positions never jump while scrubbing replay.
    final fullEdgeMap = collectEdges(
      useSnapshotEdges: true,
      sourceMessages: messages,
    );
    final topologyDirectPairs = <(String, String)>{
      for (final e in fullEdgeMap.values)
        if (e.directCount > 0) (e.from, e.to),
    };

    final edgeMap = _isLive
        ? fullEdgeMap
        : collectEdges(
            useSnapshotEdges: false,
            sourceMessages: visibleMessages,
          );

    final OrchestratorBoardMessage? activeMessage = (!_isLive && step > 0)
        ? messages[step - 1]
        : null;
    final activeEdges = <(String, String)>{};
    final activeTargets = <String>{};
    String? activeSenderCanonical;
    if (activeMessage != null) {
      final fromC = canonicalOf(activeMessage.from);
      activeSenderCanonical = fromC;
      for (final t in activeMessage.mentions) {
        final toC = canonicalOf(t);
        if (toC != fromC && idByCanonical.containsKey(toC)) {
          activeEdges.add((fromC, toC));
          activeTargets.add(toC);
        }
      }
      if (activeMessage.isAll) {
        for (final otherC in idByCanonical.keys) {
          if (otherC != fromC) {
            activeEdges.add((fromC, otherC));
            activeTargets.add(otherC);
          }
        }
      }
    }

    final nodes = <_GraphNodeData>[
      for (final id in nodeIds)
        _GraphNodeData(
          id: id,
          canonicalId: canonicalOf(id),
          displayName: _isCoordinatorName(id) ? '指挥官' : id,
          isCoordinator: _isCoordinatorName(id),
          member: membersByCanonical[canonicalOf(id)],
          allBroadcastCount: allBroadcasts[canonicalOf(id)] ?? 0,
          postsCount: postCounts[canonicalOf(id)] ?? 0,
        ),
    ];

    final edges = <_GraphEdgeData>[
      for (final e in edgeMap.values)
        if (e.directCount > 0 || e.viaAllCount > 0)
          _GraphEdgeData(
            fromCanonical: e.from,
            toCanonical: e.to,
            directCount: e.directCount,
            viaAllCount: e.viaAllCount,
            isActive: activeEdges.contains((e.from, e.to)),
          ),
    ];

    return _GraphModel(
      nodes: nodes,
      edges: edges,
      topologyDirectPairs: topologyDirectPairs,
      activeMessage: activeMessage,
      activeSenderCanonical: activeSenderCanonical,
      activeTargetCanonicals: activeTargets,
      isReplayFocus: activeMessage != null,
    );
  }

  _GraphLayout _getLayout(_GraphModel model, Size viewport) {
    final cached = _cachedLayout;
    if (cached != null &&
        identical(_cachedLayoutModel, model) &&
        _cachedLayoutViewport == viewport &&
        _cachedLayoutDragRevision == _dragRevision) {
      return cached;
    }
    final built = _computeLayout(model, viewport);
    _cachedLayoutModel = model;
    _cachedLayoutViewport = viewport;
    _cachedLayoutDragRevision = _dragRevision;
    _cachedLayout = built;
    return built;
  }

  _GraphLayout _computeLayout(_GraphModel model, Size viewport) {
    final nodes = model.nodes;
    if (nodes.isEmpty) {
      return _GraphLayout(
        rects: const {},
        portsByNode: const {},
        sceneSize: viewport,
        fitMatrix: Matrix4.identity(),
        fitScale: 1.0,
        boundaryMargin: const EdgeInsets.all(_panMargin),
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

    // Apply user drag offsets on top of base layout, tracking dragged bounds
    // so sceneSize and pan boundaries follow moved nodes without jittering
    // fitMatrix underneath the cursor.
    final rects = <String, Rect>{};
    var rectMinX = double.infinity;
    var rectMinY = double.infinity;
    var rectMaxX = double.negativeInfinity;
    var rectMaxY = double.negativeInfinity;
    for (final entry in baseRects.entries) {
      final drag = _dragOffsets[entry.key] ?? Offset.zero;
      final rect = entry.value.shift(drag);
      rects[entry.key] = rect;
      rectMinX = math.min(rectMinX, rect.left);
      rectMinY = math.min(rectMinY, rect.top);
      rectMaxX = math.max(rectMaxX, rect.right);
      rectMaxY = math.max(rectMaxY, rect.bottom);
    }
    final sceneW = math.max(
      math.max(viewport.width, contentW + _scenePad * 2),
      rectMaxX + _scenePad,
    );
    final sceneH = math.max(
      math.max(viewport.height, contentH + _scenePad * 2),
      rectMaxY + _scenePad,
    );

    // Fit matrix uses the clean base bounds so dragging a single node never
    // causes the entire camera to jitter underneath the cursor.
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final r in baseRects.values) {
      minX = math.min(minX, r.left);
      minY = math.min(minY, r.top);
      maxX = math.max(maxX, r.right);
      maxY = math.max(maxY, r.bottom);
    }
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

    // InteractiveViewer computes its pan boundary by inflating `0..sceneSize`
    // with `boundaryMargin` in post-fitMatrix space. Derive asymmetric margins
    // so the boundary covers viewport union fitted nodes (including drags)
    // plus [_panMargin] breathing room on every side.
    final boundLeft = math.min(0.0, tx + rectMinX * fitScale) - _panMargin;
    final boundTop = math.min(0.0, ty + rectMinY * fitScale) - _panMargin;
    final boundRight =
        math.max(viewport.width, tx + rectMaxX * fitScale) + _panMargin;
    final boundBottom =
        math.max(viewport.height, ty + rectMaxY * fitScale) + _panMargin;
    final boundaryMargin = EdgeInsets.fromLTRB(
      -boundLeft,
      -boundTop,
      boundRight - sceneW,
      boundBottom - sceneH,
    );

    // Precompute active port sides for each node so port dots match edges.
    final portsByNode = <String, Set<_PortSide>>{};
    for (final edge in model.edges) {
      final src = rects[edge.fromCanonical];
      final dst = rects[edge.toCanonical];
      if (src == null || dst == null) continue;
      final (:fromSide, :toSide) = _pickSmartPorts(
        src,
        dst,
        allRects: rects,
        fromId: edge.fromCanonical,
        toId: edge.toCanonical,
      );
      (portsByNode[edge.fromCanonical] ??= <_PortSide>{}).add(fromSide);
      (portsByNode[edge.toCanonical] ??= <_PortSide>{}).add(toSide);
    }

    return _GraphLayout(
      rects: rects,
      portsByNode: portsByNode,
      sceneSize: Size(sceneW, sceneH),
      fitMatrix: fitMatrix,
      fitScale: fitScale,
      boundaryMargin: boundaryMargin,
    );
  }

  String _captionText(_GraphModel model) {
    final messages = widget.snapshot.messages;
    if (messages.isEmpty) {
      return '暂无消息往来';
    }
    if (!_isLive && _replayIndex == 0) {
      return '起始状态 · 0/${messages.length} 条消息';
    }
    final msg = _isLive ? messages.last : model.activeMessage;
    if (msg == null) return '共 ${messages.length} 条消息';
    final sender = _isCoordinatorName(msg.from) ? '指挥官' : msg.from;
    final target = msg.isAll
        ? '@all'
        : msg.mentions.isNotEmpty
        ? msg.mentions
              .map((m) => '@${_isCoordinatorName(m) ? '指挥官' : m}')
              .join(' ')
        : '';
    final snippet = msg.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final prefix = target.isNotEmpty
        ? '#${msg.seq} $sender → $target'
        : '#${msg.seq} $sender';
    return snippet.isEmpty ? prefix : '$prefix: $snippet';
  }

  @override
  Widget build(BuildContext context) {
    final model = _getModel();
    final total = widget.snapshot.messages.length;
    final current = _effectiveIndex.clamp(0, total);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dotColor = AppColors.text.withValues(alpha: isDark ? 0.095 : 0.11);
    final accent = AppColors.accent;
    final pass = AppColors.added;
    final edgeBase = AppColors.textMuted;

    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final double canvasHeight = outerConstraints.maxHeight.isFinite
            ? math.min(
                _preferredCanvasHeight,
                math.max(
                  96.0,
                  outerConstraints.maxHeight - _bottomChromeReserve,
                ),
              )
            : _preferredCanvasHeight;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: canvasHeight,
              child: model.nodes.isEmpty
                  ? Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _DotGridPainter(
                                matrix: Matrix4.identity(),
                                dotColor: dotColor,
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
                          canvasHeight,
                        );
                        final layout = _getLayout(model, viewport);
                        _lastViewportSize = viewport;
                        _lastFitMatrix = layout.fitMatrix;

                        return ClipRect(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              // v2 dot-grid backdrop locked to live camera
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: ValueListenableBuilder<Matrix4>(
                                    valueListenable: _camera,
                                    builder: (context, cam, _) => CustomPaint(
                                      painter: _DotGridPainter(
                                        matrix: cam * layout.fitMatrix,
                                        dotColor: dotColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              // Interactive pan/zoom canvas with v2 optical cards
                              Listener(
                                onPointerSignal: (event) {
                                  if (event is PointerScrollEvent &&
                                      (event.kind == PointerDeviceKind.mouse ||
                                          event.kind ==
                                              PointerDeviceKind.trackpad) &&
                                      event.scrollDelta.dy != 0 &&
                                      event.buttons == 0) {
                                    final keys = HardwareKeyboard
                                        .instance
                                        .logicalKeysPressed;
                                    final modHeld =
                                        keys.contains(
                                          LogicalKeyboardKey.controlLeft,
                                        ) ||
                                        keys.contains(
                                          LogicalKeyboardKey.controlRight,
                                        ) ||
                                        keys.contains(
                                          LogicalKeyboardKey.metaLeft,
                                        ) ||
                                        keys.contains(
                                          LogicalKeyboardKey.metaRight,
                                        );
                                    if (modHeld) {
                                      _zoomBy(
                                        event.scrollDelta.dy > 0 ? 0.92 : 1.08,
                                      );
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
                                      child: Stack(
                                        clipBehavior: Clip.none,
                                        children: [
                                          Positioned.fill(
                                            child: IgnorePointer(
                                              child: CustomPaint(
                                                key: const ValueKey(
                                                  'orchestrator-graph-painter',
                                                ),
                                                painter: _GraphEdgesPainter(
                                                  rects: layout.rects,
                                                  edges: model.edges,
                                                  isReplayFocus:
                                                      model.isReplayFocus,
                                                  activeMsgIsDone:
                                                      model
                                                          .activeMessage
                                                          ?.isDone ??
                                                      false,
                                                  hoveredNodeCanonical:
                                                      _hoveredNodeCanonical,
                                                  isDark: isDark,
                                                  accentColor: accent,
                                                  passColor: pass,
                                                  edgeColor: edgeBase,
                                                  labelBgColor:
                                                      AppColors.surfaceRaised,
                                                  labelBorderColor:
                                                      AppColors.partBorder,
                                                  labelTextColor:
                                                      AppColors.textPrimary,
                                                ),
                                              ),
                                            ),
                                          ),
                                          for (final node in model.nodes)
                                            if (layout.rects[node.canonicalId]
                                                case final rect?)
                                              Positioned(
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
                                                    isReplay: !_isLive,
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
                                                    teamRunning:
                                                        !widget
                                                            .snapshot
                                                            .closed &&
                                                        widget
                                                                .snapshot
                                                                .runningCount >
                                                            0,
                                                    dragging:
                                                        _draggingNodeCanonical ==
                                                        node.canonicalId,
                                                    isActiveSender:
                                                        model
                                                            .activeSenderCanonical ==
                                                        node.canonicalId,
                                                    isActiveTarget: model
                                                        .activeTargetCanonicals
                                                        .contains(
                                                          node.canonicalId,
                                                        ),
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
                                                        if (_hoveredNodeCanonical !=
                                                            node.canonicalId) {
                                                          setState(
                                                            () => _hoveredNodeCanonical =
                                                                node.canonicalId,
                                                          );
                                                        }
                                                      } else if (_hoveredNodeCanonical ==
                                                          node.canonicalId) {
                                                        setState(
                                                          () =>
                                                              _hoveredNodeCanonical =
                                                                  null,
                                                        );
                                                      }
                                                    },
                                                  ),
                                                ),
                                              ),
                                        ],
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
                    ),
            ),

            // 1-line active message caption
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 3.5,
              ),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: AppColors.partBorder.withValues(alpha: 0.55),
                    width: 0.5,
                  ),
                ),
              ),
              child: Text(
                _captionText(model),
                key: const ValueKey('graph-replay-caption'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _isLive ? AppColors.textMuted : AppColors.textPrimary,
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),

            // Compact replay scrubber bar
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 10, 6),
              child: SizedBox(
                height: 26,
                child: Row(
                  children: [
                    _ScrubberIconButton(
                      key: const ValueKey('graph-replay-start'),
                      tooltip: '回到起点',
                      label: '|<',
                      enabled: total > 0,
                      onTap: _jumpStart,
                    ),
                    _ScrubberIconButton(
                      key: const ValueKey('graph-replay-prev'),
                      tooltip: '上一条',
                      icon: Codicons.chevronLeft,
                      enabled: total > 0 && current > 0,
                      onTap: _stepBack,
                    ),
                    _ScrubberIconButton(
                      key: const ValueKey('graph-replay-play'),
                      tooltip: _isPlaying ? '暂停回放' : '播放回放',
                      icon: _isPlaying
                          ? Codicons.debugPause
                          : Codicons.debugStart,
                      enabled: total > 0,
                      onTap: _togglePlay,
                    ),
                    _ScrubberIconButton(
                      key: const ValueKey('graph-replay-next'),
                      tooltip: '下一条',
                      icon: Codicons.chevronRight,
                      enabled: total > 0 && current < total,
                      onTap: _stepForward,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _GraphReplayScrubberTrack(
                        key: const ValueKey('graph-replay-slider'),
                        value: total > 0 ? current : 0,
                        max: total,
                        isLive: _isLive,
                        onChanged: total == 0 ? null : _setScrubIndex,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$current/$total',
                      key: const ValueKey('graph-replay-counter'),
                      style: TextStyle(
                        color: AppColors.textFaint,
                        fontSize: 10.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 6),
                    _LivePill(
                      key: const ValueKey('graph-replay-live'),
                      active: _isLive,
                      onTap: _goLive,
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Chooses non-tangling cardinal `(fromSide, toSide)` ports based on the live
/// relative geometry of [fromRect] and [toRect], ported from BaoCode v2's
/// `pickSmartOrchestratorPorts` with obstacle-aware arching for skip edges.
({_PortSide fromSide, _PortSide toSide}) _pickSmartPorts(
  Rect fromRect,
  Rect toRect, {
  required Map<String, Rect> allRects,
  required String fromId,
  required String toId,
}) {
  final gapRight = toRect.left - fromRect.right;
  final gapLeft = fromRect.left - toRect.right;
  final gapBottom = toRect.top - fromRect.bottom;
  final gapTop = fromRect.top - toRect.bottom;

  // Same-column link jumping over an intermediate sibling arches cleanly on
  // the outer right flank rather than slicing through the middle card.
  if (gapRight < 16 &&
      gapLeft < 16 &&
      (gapBottom > fromRect.height + 26 || gapTop > fromRect.height + 26)) {
    final minY = math.min(fromRect.center.dy, toRect.center.dy);
    final maxY = math.max(fromRect.center.dy, toRect.center.dy);
    final sameColObstacle = allRects.entries.any((entry) {
      if (entry.key == fromId || entry.key == toId) return false;
      final r = entry.value;
      final xOverlap =
          (r.center.dx - fromRect.center.dx).abs() < fromRect.width * 0.65;
      return xOverlap && r.center.dy > minY + 4 && r.center.dy < maxY - 4;
    });
    if (sameColObstacle) {
      return (fromSide: _PortSide.right, toSide: _PortSide.right);
    }
  }

  // Same-row skip link jumping over an intermediate column card arches
  // overhead (`top -> top`) to keep forward stage lanes clean.
  if ((gapRight >= 16 || gapLeft >= 16) &&
      (fromRect.center.dy - toRect.center.dy).abs() < fromRect.height * 0.75) {
    final minX = math.min(fromRect.right, toRect.right);
    final maxX = math.max(fromRect.left, toRect.left);
    final midY = (fromRect.center.dy + toRect.center.dy) / 2;
    final horizontalObstacle = allRects.entries.any((entry) {
      if (entry.key == fromId || entry.key == toId) return false;
      final r = entry.value;
      return r.center.dx > minX &&
          r.center.dx < maxX &&
          (r.center.dy - midY).abs() < fromRect.height * 0.85;
    });
    if (horizontalObstacle) {
      return (fromSide: _PortSide.top, toSide: _PortSide.top);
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
    required this.edges,
    required this.topologyDirectPairs,
    required this.activeMessage,
    required this.activeSenderCanonical,
    required this.activeTargetCanonicals,
    required this.isReplayFocus,
  });

  final List<_GraphNodeData> nodes;
  final List<_GraphEdgeData> edges;
  final Set<(String, String)> topologyDirectPairs;
  final OrchestratorBoardMessage? activeMessage;
  final String? activeSenderCanonical;
  final Set<String> activeTargetCanonicals;
  final bool isReplayFocus;
}

class _GraphLayout {
  const _GraphLayout({
    required this.rects,
    required this.portsByNode,
    required this.sceneSize,
    required this.fitMatrix,
    required this.fitScale,
    required this.boundaryMargin,
  });

  final Map<String, Rect> rects;
  final Map<String, Set<_PortSide>> portsByNode;
  final Size sceneSize;
  final Matrix4 fitMatrix;
  final double fitScale;
  final EdgeInsets boundaryMargin;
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
    required this.isActive,
  });

  final String fromCanonical;
  final String toCanonical;
  final int directCount;
  final int viaAllCount;
  final bool isActive;

  int get totalCount => directCount + viaAllCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _GraphEdgeData &&
          other.fromCanonical == fromCanonical &&
          other.toCanonical == toCanonical &&
          other.directCount == directCount &&
          other.viaAllCount == viaAllCount &&
          other.isActive == isActive;

  @override
  int get hashCode => Object.hash(
    fromCanonical,
    toCanonical,
    directCount,
    viaAllCount,
    isActive,
  );
}

/// v2-styled optical glass node card (`OpticalControlSurface` +
/// `ThicknessBorderDecoration.fromSurface` + `OpticalRunningBorder` + cardinal
/// port dots) showing real kernel icon, name, model subtitle, and restrained
/// live status without bee icons or strikethrough text.
class _GraphNodeCard extends StatelessWidget {
  const _GraphNodeCard({
    super.key,
    required this.node,
    required this.isReplay,
    required this.coordinatorAgent,
    required this.coordinatorModel,
    required this.coordinatorEffort,
    required this.coordinatorStreaming,
    required this.coordinatorPaused,
    required this.teamRunning,
    required this.dragging,
    required this.isActiveSender,
    required this.isActiveTarget,
    required this.clickable,
    required this.ports,
    required this.onHoverChanged,
  });

  final _GraphNodeData node;
  final bool isReplay;
  final String? coordinatorAgent;
  final String? coordinatorModel;
  final String? coordinatorEffort;
  final bool coordinatorStreaming;
  final bool coordinatorPaused;
  final bool teamRunning;
  final bool dragging;
  final bool isActiveSender;
  final bool isActiveTarget;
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
        !isReplay &&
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
    if (isActiveSender) {
      statusBorderOverride = accent.withValues(alpha: isDark ? 0.65 : 0.60);
    } else if (isActiveTarget) {
      statusBorderOverride = accent.withValues(alpha: isDark ? 0.42 : 0.38);
    } else if (hasFailure) {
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

    final selection = colors['list.activeSelectionBackground'];
    final active = isActiveSender;
    final fill = active
        ? Color.alphaBlend(selection, AppColors.bubbleFill)
        : AppColors.bubbleFill;
    final hoveredFill = active
        ? Color.alphaBlend(selection, fill)
        : Color.alphaBlend(AppColors.bubbleHover, fill);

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
          final primaryFg = active
              ? colors['list.activeSelectionForeground']
              : style != null && hovered
              ? AppColors.textPrimary
              : AppColors.text;
          final secondaryFg = active
              ? primaryFg.withValues(alpha: 0.78)
              : AppColors.textMuted;
          final faintFg = active
              ? primaryFg.withValues(alpha: 0.62)
              : AppColors.textFaint;

          final tint = active ? colors['focusBorder'] : statusBorderOverride;
          final borderStrong = AppColors.borderStrong.a > 0
              ? AppColors.borderStrong
              : AppColors.text.withValues(alpha: isDark ? 0.18 : 0.20);
          final portColor =
              tint ??
              ((isWorking || (node.isCoordinator && teamRunning && !isReplay))
                  ? accent
                  : hovered
                  ? borderStrong
                  : AppColors.partBorder);

          Widget? trailingStatus;
          if (isWorking) {
            trailingStatus = PixelLoader.subagent(
              size: 11.5,
              color: active ? primaryFg : accent,
            );
          } else if (hasFailure) {
            trailingStatus = Icon(
              Codicons.error,
              size: 11.5,
              color: active ? primaryFg : (failureIsQuota ? warn : reject),
            );
          } else if (paused) {
            trailingStatus = Icon(
              Codicons.debugPause,
              size: 11,
              color: active ? primaryFg : warn,
            );
          } else if (isDone) {
            trailingStatus = Icon(
              Codicons.check,
              size: 11.5,
              color: active ? primaryFg : pass,
            );
          }

          Widget card = OpticalControlSurface(
            tier: active ? OpticalControlTier.chip : OpticalControlTier.glass,
            hovered: hovered,
            selected: active,
            borderRadius: radius,
            width: double.infinity,
            height: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
            fallbackDecoration: ThicknessBorderDecoration.fromSurface(
              color: hovered ? hoveredFill : fill,
              borderRadius: 11,
              isDark: isDark,
              emphasized: hovered || active || isActiveTarget,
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
                          color: (active ? primaryFg : accent).withValues(
                            alpha: 0.14,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '@all ${node.allBroadcastCount}',
                          style: TextStyle(
                            color: active ? primaryFg : accent,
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
  const _DotGridPainter({required this.matrix, required this.dotColor});

  final Matrix4 matrix;
  final Color dotColor;

  @override
  void paint(Canvas canvas, Size size) {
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
      old.matrix != matrix || old.dotColor != dotColor;
}

class _GraphEdgesPainter extends CustomPainter {
  const _GraphEdgesPainter({
    required this.rects,
    required this.edges,
    required this.isReplayFocus,
    required this.activeMsgIsDone,
    required this.hoveredNodeCanonical,
    required this.isDark,
    required this.accentColor,
    required this.passColor,
    required this.edgeColor,
    required this.labelBgColor,
    required this.labelBorderColor,
    required this.labelTextColor,
  });

  final Map<String, Rect> rects;
  final List<_GraphEdgeData> edges;
  final bool isReplayFocus;
  final bool activeMsgIsDone;
  final String? hoveredNodeCanonical;
  final bool isDark;
  final Color accentColor;
  final Color passColor;
  final Color edgeColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;

  @override
  void paint(Canvas canvas, Size size) {
    final pairSet = <(String, String)>{
      for (final e in edges) (e.fromCanonical, e.toCanonical),
    };
    final hoverActive = !isReplayFocus && hoveredNodeCanonical != null;

    bool isEdgeHighlighted(_GraphEdgeData e) {
      if (isReplayFocus) return e.isActive;
      if (hoverActive) {
        return e.fromCanonical == hoveredNodeCanonical ||
            e.toCanonical == hoveredNodeCanonical;
      }
      return false;
    }

    // Paint inactive edges first, then highlighted edges cleanly on top.
    final ordered = <_GraphEdgeData>[
      ...edges.where((e) => !isEdgeHighlighted(e)),
      ...edges.where(isEdgeHighlighted),
    ];

    for (final edge in ordered) {
      final srcRect = rects[edge.fromCanonical];
      final dstRect = rects[edge.toCanonical];
      if (srcRect == null || dstRect == null) continue;

      final (:fromSide, :toSide) = _pickSmartPorts(
        srcRect,
        dstRect,
        allRects: rects,
        fromId: edge.fromCanonical,
        toId: edge.toCanonical,
      );

      // Exit cleanly from the source port dot's outer rim and land squarely on
      // the destination port dot's outer rim along its exact normal vector.
      const sourceRimOffset = 3.5;
      const targetRimOffset = 4.0;
      final start =
          fromSide.pointOn(srcRect) + fromSide.normal * sourceRimOffset;
      final tip = toSide.pointOn(dstRect) + toSide.normal * targetRimOffset;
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
          // Separate opposing edges into two graceful symmetric arcs so
          // bidirectional curves and count badges never collide.
          final u = chord / dist;
          final perp = Offset(-u.dy, u.dx);
          final laneOffset = (dist * 0.16).clamp(16.0, 28.0);
          c1 = c1 + perp * laneOffset;
          c2 = c2 + perp * laneOffset;
        }
      }

      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, tip.dx, tip.dy);

      final dashedOnly = edge.directCount == 0 && edge.viaAllCount > 0;
      final highlighted = isEdgeHighlighted(edge);
      final dimmed = (isReplayFocus || hoverActive) && !highlighted;

      final baseWeight = dashedOnly
          ? 1.15
          : 1.3 + math.min(edge.directCount - 1, 4) * 0.34;
      final strokeWidth = highlighted ? baseWeight + 0.55 : baseWeight;

      final Color baseHue;
      if (highlighted) {
        baseHue = (isReplayFocus && activeMsgIsDone && !dashedOnly)
            ? passColor
            : accentColor;
      } else {
        baseHue = edgeColor;
      }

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

      // Soft luminous under-stroke for active / hovered flow edges.
      if (highlighted) {
        final glowPaint = Paint()
          ..color = baseHue.withValues(alpha: isDark ? 0.22 : 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth + 3.2
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        if (dashedOnly) {
          _drawDashedPath(canvas, path, glowPaint, dash: 4.5, gap: 3.5);
        } else {
          canvas.drawPath(path, glowPaint);
        }
      }

      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;

      if (dashedOnly) {
        _drawDashedPath(canvas, path, paint, dash: 4.5, gap: 3.5);
      } else {
        canvas.drawPath(path, paint);
      }

      // v2 crisp open-V arrowhead aligned dead-center with arrival tangent.
      final tangent = tip - c2;
      final fallback = -toSide.normal;
      final dir = tangent.distance > 0.001 ? tangent : fallback;
      final angle = math.atan2(dir.dy, dir.dx);
      final headLen = highlighted ? 6.2 : 5.4;
      const spread = 0.50;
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
        final mid = _cubicPoint(start, c1, c2, tip, 0.5);
        _drawCountLabel(
          canvas,
          mid,
          '${edge.totalCount}',
          highlightColor: highlighted ? baseHue : null,
          dimmed: dimmed,
        );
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
      var d = 0.0;
      while (d < metric.length) {
        final next = math.min(d + dash, metric.length);
        canvas.drawPath(metric.extractPath(d, next), paint);
        d += dash + gap;
      }
    }
  }

  void _drawCountLabel(
    Canvas canvas,
    Offset center,
    String text, {
    required Color? highlightColor,
    required bool dimmed,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: (highlightColor ?? labelTextColor).withValues(
            alpha: dimmed ? 0.30 : 0.92,
          ),
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
          height: 1.1,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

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
    return oldDelegate.isReplayFocus != isReplayFocus ||
        oldDelegate.activeMsgIsDone != activeMsgIsDone ||
        oldDelegate.hoveredNodeCanonical != hoveredNodeCanonical ||
        oldDelegate.isDark != isDark ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.passColor != passColor ||
        oldDelegate.edgeColor != edgeColor ||
        oldDelegate.labelBgColor != labelBgColor ||
        oldDelegate.labelBorderColor != labelBorderColor ||
        oldDelegate.labelTextColor != labelTextColor ||
        !listEquals(oldDelegate.edges, edges) ||
        !mapEquals(oldDelegate.rects, rects);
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

class _ScrubberIconButton extends StatelessWidget {
  const _ScrubberIconButton({
    super.key,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
    this.icon,
    this.label,
  });

  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;
  final IconData? icon;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: enabled && hovered
                  ? AppColors.bubbleHover
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: icon != null
                ? Icon(
                    icon,
                    size: 13,
                    color: enabled
                        ? AppColors.textPrimary
                        : AppColors.textFaint,
                  )
                : Text(
                    label ?? '',
                    style: TextStyle(
                      color: enabled
                          ? AppColors.textPrimary
                          : AppColors.textFaint,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _LivePill extends StatelessWidget {
  const _LivePill({super.key, required this.active, required this.onTap});

  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
          decoration: BoxDecoration(
            color: active
                ? AppColors.added.withValues(alpha: 0.15)
                : hovered
                ? AppColors.bubbleHover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? AppColors.added.withValues(alpha: 0.45)
                  : AppColors.partBorder,
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: active ? AppColors.added : AppColors.textFaint,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                'Live',
                style: TextStyle(
                  color: active ? AppColors.added : AppColors.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lightweight custom replay scrubber track without Material [Slider]'s
/// permanent [OverlayPortal], preventing Flutter desktop `ui::AXTree`
/// corruption when the dock collapses and expands inside [Offstage].
class _GraphReplayScrubberTrack extends StatelessWidget {
  const _GraphReplayScrubberTrack({
    super.key,
    required this.value,
    required this.max,
    required this.isLive,
    required this.onChanged,
  });

  final int value;
  final int max;
  final bool isLive;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null && max > 0;
    final fraction = max > 0 ? (value / max).clamp(0.0, 1.0) : 0.0;
    final thumbRadius = enabled ? 4.5 : 3.5;
    final thumbColor = !enabled
        ? AppColors.partBorder
        : isLive
        ? AppColors.textMuted
        : AppColors.accent;

    void seekAt(double dx, double width) {
      if (!enabled) return;
      final usable = math.max(1.0, width - thumbRadius * 2);
      final ratio = ((dx - thumbRadius) / usable).clamp(0.0, 1.0);
      final next = (ratio * max).round().clamp(0, max);
      if (next != value) {
        onChanged!(next);
      }
    }

    void stepBy(int delta) {
      if (!enabled) return;
      final next = (value + delta).clamp(0, max);
      if (next != value) {
        onChanged!(next);
      }
    }

    return Semantics(
      slider: true,
      enabled: enabled,
      value: '$value/$max',
      increasedValue: enabled && value < max ? '${value + 1}/$max' : null,
      decreasedValue: enabled && value > 0 ? '${value - 1}/$max' : null,
      onIncrease: enabled && value < max ? () => stepBy(1) : null,
      onDecrease: enabled && value > 0 ? () => stepBy(-1) : null,
      child: Focus(
        canRequestFocus: enabled,
        onKeyEvent: enabled
            ? (_, event) {
                if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                  return KeyEventResult.ignored;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                  stepBy(-1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                  stepBy(1);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.home) {
                  if (value != 0) onChanged!(0);
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.end) {
                  if (value != max) onChanged!(max);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              }
            : null,
        child: HoverBuilder(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          builder: (context, hovered) => LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 120.0;
              final usable = math.max(0.0, width - thumbRadius * 2);
              final thumbCenterX = thumbRadius + usable * fraction;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: enabled
                    ? (d) => seekAt(d.localPosition.dx, width)
                    : null,
                onHorizontalDragUpdate: enabled
                    ? (d) => seekAt(d.localPosition.dx, width)
                    : null,
                child: SizedBox(
                  height: 20,
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Positioned(
                        left: thumbRadius,
                        right: thumbRadius,
                        child: Container(
                          height: 2,
                          decoration: BoxDecoration(
                            color: AppColors.partBorder,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ),
                      if (enabled && fraction > 0)
                        Positioned(
                          left: thumbRadius,
                          width: usable * fraction,
                          child: Container(
                            height: 2,
                            decoration: BoxDecoration(
                              color: AppColors.accent,
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                      Positioned(
                        left: thumbCenterX - thumbRadius,
                        child: Container(
                          width: thumbRadius * 2,
                          height: thumbRadius * 2,
                          decoration: BoxDecoration(
                            color: thumbColor,
                            shape: BoxShape.circle,
                            boxShadow: hovered && enabled
                                ? [
                                    BoxShadow(
                                      color: thumbColor.withValues(alpha: 0.3),
                                      spreadRadius: 2.5,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
