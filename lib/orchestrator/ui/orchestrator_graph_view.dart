import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../orchestrator_board.dart';
import 'pixel_bee_avatar.dart';

/// Communication graph + timeline replay scrubber for the Orchestrator dock's
/// `关系图` tab.
///
/// Renders neutral pill nodes (mini bee icon + status dot + member short name +
/// optional `@all N` badge) connected by curved Bézier directional edges with
/// arrowheads weighted by `directCount` and dashed for `viaAllCount`-only
/// links. Includes a compact replay scrubber (`|<`, `<`, `▶/❚❚`, `>`, slider,
/// `Live`) that steps through `messages` 1..k and highlights the active
/// message's edge(s) alongside a 1-line `#seq` caption.
class OrchestratorGraphView extends StatefulWidget {
  const OrchestratorGraphView({
    super.key,
    required this.snapshot,
    this.onTapNode,
  });

  final OrchestratorSnapshot snapshot;
  final ValueChanged<String>? onTapNode;

  @override
  State<OrchestratorGraphView> createState() => _OrchestratorGraphViewState();
}

class _OrchestratorGraphViewState extends State<OrchestratorGraphView> {
  static const double _canvasHeight = 186.0;
  static const double _pillHeight = 26.0;

  bool _isLive = true;
  int _replayIndex = 0;
  bool _isPlaying = false;
  Timer? _playTimer;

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
      if (_isLive || _replayIndex >= total) {
        _replayIndex = 1;
      } else if (_replayIndex == 0) {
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

  _GraphModel _buildModel() {
    final snapshot = widget.snapshot;
    final messages = snapshot.messages;
    final step = _effectiveIndex.clamp(0, messages.length);
    final visibleMessages = messages.take(step).toList();

    final membersByCanonical = <String, OrchestratorMemberView>{};
    for (final m in snapshot.members) {
      membersByCanonical[m.name.toLowerCase()] = m;
    }

    // Collect node ids in stable order: coordinator first if referenced or
    // workers exist, then members, then any extra names referenced by posts.
    final nodeIds = <String>[];
    final seen = <String>{};

    void addNode(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      final canon = isCoordinatorMemberName(trimmed)
          ? 'coordinator'
          : trimmed.toLowerCase();
      if (seen.add(canon)) {
        nodeIds.add(isCoordinatorMemberName(trimmed) ? 'coordinator' : trimmed);
      }
    }

    final coordReferenced =
        snapshot.members.isNotEmpty ||
        messages.any(
          (m) =>
              isCoordinatorMemberName(m.from) ||
              m.mentions.any(isCoordinatorMemberName),
        ) ||
        snapshot.edges.any(
          (e) =>
              isCoordinatorMemberName(e.from) || isCoordinatorMemberName(e.to),
        );
    if (coordReferenced) {
      addNode('coordinator');
    }

    // Active / non-killed members first, plus killed members that have posts.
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
      addNode(m.from);
      for (final target in m.mentions) {
        addNode(target);
      }
    }
    for (final e in snapshot.edges) {
      addNode(e.from);
      addNode(e.to);
    }

    String canonicalOf(String raw) =>
        isCoordinatorMemberName(raw) ? 'coordinator' : raw.trim().toLowerCase();

    final idByCanonical = <String, String>{
      for (final id in nodeIds) canonicalOf(id): id,
    };

    // Count @all broadcasts per sender up to current replay step.
    final allBroadcasts = <String, int>{};
    for (final m in visibleMessages) {
      if (m.isAll) {
        final c = canonicalOf(m.from);
        allBroadcasts[c] = (allBroadcasts[c] ?? 0) + 1;
      }
    }

    // Build edges: live uses snapshot.edges (fallback to message derivation if
    // snapshot.edges is empty while messages have mentions/isAll); replay
    // derives strictly from visibleMessages.
    final edgeMap = <(String, String), _MutableEdge>{};
    void accumulateMessage(OrchestratorBoardMessage m) {
      final fromC = canonicalOf(m.from);
      if (!idByCanonical.containsKey(fromC)) return;
      final directTargets = <String>{};
      for (final t in m.mentions) {
        final toC = canonicalOf(t);
        if (toC == fromC || !idByCanonical.containsKey(toC)) continue;
        directTargets.add(toC);
        final entry = edgeMap.putIfAbsent(
          (fromC, toC),
          () => _MutableEdge(fromC, toC),
        );
        entry.directCount += 1;
      }
      if (m.isAll) {
        for (final otherC in idByCanonical.keys) {
          if (otherC == fromC || directTargets.contains(otherC)) continue;
          final entry = edgeMap.putIfAbsent(
            (fromC, otherC),
            () => _MutableEdge(fromC, otherC),
          );
          entry.viaAllCount += 1;
        }
      }
    }

    if (_isLive && snapshot.edges.isNotEmpty) {
      for (final e in snapshot.edges) {
        final fromC = canonicalOf(e.from);
        final toC = canonicalOf(e.to);
        if (fromC == toC ||
            !idByCanonical.containsKey(fromC) ||
            !idByCanonical.containsKey(toC)) {
          continue;
        }
        final entry = edgeMap.putIfAbsent(
          (fromC, toC),
          () => _MutableEdge(fromC, toC),
        );
        entry.directCount += e.directCount;
        entry.viaAllCount += e.viaAllCount;
      }
    } else {
      for (final m in visibleMessages) {
        accumulateMessage(m);
      }
    }

    // Determine active message & highlighted edges during replay.
    final OrchestratorBoardMessage? activeMessage =
        (!_isLive && step > 0) ? messages[step - 1] : null;
    final activeEdges = <(String, String)>{};
    if (activeMessage != null) {
      final fromC = canonicalOf(activeMessage.from);
      for (final t in activeMessage.mentions) {
        final toC = canonicalOf(t);
        if (toC != fromC) activeEdges.add((fromC, toC));
      }
      if (activeMessage.isAll) {
        for (final otherC in idByCanonical.keys) {
          if (otherC != fromC) activeEdges.add((fromC, otherC));
        }
      }
    }

    final nodes = <_GraphNodeData>[
      for (final id in nodeIds)
        _GraphNodeData(
          id: id,
          canonicalId: canonicalOf(id),
          displayName: isCoordinatorMemberName(id) ? '指挥官' : id,
          isCoordinator: isCoordinatorMemberName(id),
          member: membersByCanonical[canonicalOf(id)],
          allBroadcastCount: allBroadcasts[canonicalOf(id)] ?? 0,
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
      activeMessage: activeMessage,
      isReplayFocus: activeMessage != null,
    );
  }

  Map<String, Rect> _layoutNodes(List<_GraphNodeData> nodes, Size size) {
    final rects = <String, Rect>{};
    if (nodes.isEmpty || size.width <= 0 || size.height <= 0) return rects;

    const padX = 12.0;
    const padY = 12.0;
    final availableW = math.max(66.0, size.width - padX * 2);
    final maxAllowedPillW = math.min(
      availableW,
      math.max(96.0, math.min(144.0, size.width * 0.36)),
    );

    double estimateWidth(_GraphNodeData node) {
      // Bee (14) + dot (6) + label + optional @all badge + horizontal padding
      var charUnits = 0.0;
      for (final code in node.displayName.codeUnits) {
        charUnits += code > 127 ? 11.5 : 6.8;
      }
      final hasAll = node.allBroadcastCount > 0;
      final badgeExtra = hasAll ? 40.0 : 0.0;
      final minW = math.min(availableW, hasAll ? 96.0 : 66.0);
      return (42.0 + charUnits + badgeExtra).clamp(minW, maxAllowedPillW);
    }

    final widths = <String, double>{
      for (final n in nodes) n.canonicalId: estimateWidth(n),
    };
    final maxPillW = widths.values.fold<double>(66.0, math.max);

    final coord = nodes.where((n) => n.isCoordinator).firstOrNull;
    final workers = nodes.where((n) => !n.isCoordinator).toList();

    final centers = <String, Offset>{};
    final cx = size.width / 2;
    final cy = size.height / 2;
    final rx = math.max(24.0, size.width / 2 - maxPillW / 2 - padX);
    final ry = math.max(24.0, size.height / 2 - _pillHeight / 2 - padY);

    if (nodes.length == 1) {
      centers[nodes.first.canonicalId] = Offset(cx, cy);
    } else if (coord != null && workers.length == 1) {
      centers[coord.canonicalId] = Offset(cx - rx * 0.56, cy);
      centers[workers.first.canonicalId] = Offset(cx + rx * 0.56, cy);
    } else if (coord != null && workers.length == 2) {
      centers[coord.canonicalId] = Offset(cx, padY + _pillHeight / 2 + 8);
      centers[workers[0].canonicalId] = Offset(
        cx - rx * 0.62,
        size.height - padY - _pillHeight / 2 - 8,
      );
      centers[workers[1].canonicalId] = Offset(
        cx + rx * 0.62,
        size.height - padY - _pillHeight / 2 - 8,
      );
    } else if (coord != null && workers.length >= 3) {
      centers[coord.canonicalId] = Offset(cx, cy);
      final k = workers.length;
      final startAngle = switch (k) {
        3 => -math.pi / 2,
        4 => -3 * math.pi / 4,
        _ => k.isEven ? (-math.pi / 2 + math.pi / k) : -math.pi / 2,
      };
      for (var i = 0; i < k; i++) {
        final angle = startAngle + (2 * math.pi * i) / k;
        centers[workers[i].canonicalId] = Offset(
          cx + rx * math.cos(angle),
          cy + ry * math.sin(angle),
        );
      }
    } else {
      // No coordinator node: balance all nodes on an ellipse.
      final k = workers.length;
      final startAngle = k == 2 ? math.pi : -math.pi / 2;
      for (var i = 0; i < k; i++) {
        final angle = startAngle + (2 * math.pi * i) / k;
        centers[workers[i].canonicalId] = Offset(
          cx + rx * math.cos(angle),
          cy + ry * math.sin(angle),
        );
      }
    }

    for (final node in nodes) {
      final w = widths[node.canonicalId]!;
      final raw = centers[node.canonicalId] ?? Offset(cx, cy);
      final minX = math.min(cx, padX + w / 2);
      final maxX = math.max(cx, size.width - padX - w / 2);
      final minY = math.min(cy, padY + _pillHeight / 2);
      final maxY = math.max(cy, size.height - padY - _pillHeight / 2);
      final clamped = Offset(
        raw.dx.clamp(minX, maxX),
        raw.dy.clamp(minY, maxY),
      );
      rects[node.canonicalId] = Rect.fromCenter(
        center: clamped,
        width: w,
        height: _pillHeight,
      );
    }
    return rects;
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
    final sender = isCoordinatorMemberName(msg.from) ? '指挥官' : msg.from;
    final target = msg.isAll
        ? '@all'
        : msg.mentions.isNotEmpty
        ? msg.mentions
              .map((m) => '@${isCoordinatorMemberName(m) ? '指挥官' : m}')
              .join(' ')
        : '';
    final snippet = msg.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final prefix = target.isNotEmpty ? '#${msg.seq} $sender → $target' : '#${msg.seq} $sender';
    return snippet.isEmpty ? prefix : '$prefix: $snippet';
  }

  @override
  Widget build(BuildContext context) {
    final model = _buildModel();
    final total = widget.snapshot.messages.length;
    final current = _effectiveIndex.clamp(0, total);
    final brightness = Theme.of(context).brightness;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: _canvasHeight,
          child: model.nodes.isEmpty
              ? Center(
                  child: Text(
                    '暂无协作成员',
                    style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final size = Size(constraints.maxWidth, _canvasHeight);
                    final rects = _layoutNodes(model.nodes, size);
                    return Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            key: const ValueKey('orchestrator-graph-painter'),
                            painter: _GraphEdgesPainter(
                              rects: rects,
                              edges: model.edges,
                              isReplayFocus: model.isReplayFocus,
                              accentColor: AppColors.accent,
                              edgeColor: AppColors.textMuted,
                              labelBgColor: AppColors.surface,
                              labelBorderColor: AppColors.partBorder,
                              labelTextColor: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        for (final node in model.nodes)
                          if (rects[node.canonicalId] case final rect?)
                            Positioned(
                              left: rect.left,
                              top: rect.top,
                              width: rect.width,
                              height: rect.height,
                              child: _GraphNodePill(
                                key: ValueKey('graph-node-${node.id}'),
                                node: node,
                                brightness: brightness,
                                coordinatorPaused:
                                    widget.snapshot.coordinatorPaused,
                                isActiveSender:
                                    model.activeMessage != null &&
                                    (isCoordinatorMemberName(
                                          model.activeMessage!.from,
                                        )
                                        ? node.isCoordinator
                                        : model.activeMessage!.from
                                                  .toLowerCase() ==
                                              node.canonicalId),
                                onTap:
                                    node.isCoordinator ||
                                        widget.onTapNode == null
                                    ? null
                                    : () => widget.onTapNode!(node.id),
                              ),
                            ),
                      ],
                    );
                  },
                ),
        ),
        // 1-line active message caption
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3.5),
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
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 4.5,
                        disabledThumbRadius: 3.5,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 10,
                      ),
                      activeTrackColor: AppColors.accent,
                      inactiveTrackColor: AppColors.partBorder,
                      thumbColor: _isLive
                          ? AppColors.textMuted
                          : AppColors.accent,
                    ),
                    child: Slider(
                      key: const ValueKey('graph-replay-slider'),
                      min: 0,
                      max: math.max(1, total).toDouble(),
                      divisions: total > 0 ? total : null,
                      value: total > 0 ? current.toDouble() : 0,
                      onChanged: total == 0
                          ? null
                          : (v) => _setScrubIndex(v.round()),
                    ),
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
  }
}

class _GraphModel {
  const _GraphModel({
    required this.nodes,
    required this.edges,
    required this.activeMessage,
    required this.isReplayFocus,
  });

  final List<_GraphNodeData> nodes;
  final List<_GraphEdgeData> edges;
  final OrchestratorBoardMessage? activeMessage;
  final bool isReplayFocus;
}

class _GraphNodeData {
  const _GraphNodeData({
    required this.id,
    required this.canonicalId,
    required this.displayName,
    required this.isCoordinator,
    required this.member,
    required this.allBroadcastCount,
  });

  final String id;
  final String canonicalId;
  final String displayName;
  final bool isCoordinator;
  final OrchestratorMemberView? member;
  final int allBroadcastCount;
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
}

class _GraphNodePill extends StatelessWidget {
  const _GraphNodePill({
    super.key,
    required this.node,
    required this.brightness,
    required this.coordinatorPaused,
    required this.isActiveSender,
    this.onTap,
  });

  final _GraphNodeData node;
  final Brightness brightness;
  final bool coordinatorPaused;
  final bool isActiveSender;
  final VoidCallback? onTap;

  BeeAvatarState get _avatarState {
    if (node.isCoordinator) {
      return coordinatorPaused
          ? BeeAvatarState.stopped
          : BeeAvatarState.working;
    }
    final m = node.member;
    if (m == null) return BeeAvatarState.waiting;
    if (m.status == OrchestratorLiveStatus.killed) {
      return BeeAvatarState.killed;
    }
    if (m.paused) return BeeAvatarState.stopped;
    return switch (m.status) {
      OrchestratorLiveStatus.working => BeeAvatarState.working,
      OrchestratorLiveStatus.waiting => BeeAvatarState.waiting,
      OrchestratorLiveStatus.stopped => BeeAvatarState.stopped,
      OrchestratorLiveStatus.killed => BeeAvatarState.killed,
    };
  }

  Color _statusDotColor() {
    if (node.isCoordinator) {
      return coordinatorPaused ? AppColors.caution : AppColors.accent;
    }
    final m = node.member;
    if (m == null) return AppColors.textFaint;
    if (m.failure != null && m.failure!.trim().isNotEmpty) {
      return AppColors.removed;
    }
    if (m.paused && m.status != OrchestratorLiveStatus.killed) {
      return AppColors.caution;
    }
    return switch (m.status) {
      OrchestratorLiveStatus.working => AppColors.added,
      OrchestratorLiveStatus.waiting => AppColors.caution,
      OrchestratorLiveStatus.stopped => AppColors.textFaint,
      OrchestratorLiveStatus.killed => AppColors.textFaint.withValues(
        alpha: 0.45,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final clickable = onTap != null;
    final killed = node.member?.status == OrchestratorLiveStatus.killed;

    return HoverBuilder(
      cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
      builder: (context, hovered) {
        final borderColor = isActiveSender
            ? AppColors.accent.withValues(alpha: 0.85)
            : hovered && clickable
            ? AppColors.accent.withValues(alpha: 0.55)
            : AppColors.bubbleBorder();

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: hovered && clickable
                  ? AppColors.surfaceRaised
                  : AppColors.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: borderColor,
                width: isActiveSender ? 1.25 : 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                PixelBeeAvatar(
                  name: node.id,
                  isCoordinator: node.isCoordinator,
                  state: _avatarState,
                  width: 14,
                  height: 11,
                  animate: false,
                ),
                const SizedBox(width: 4),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: _statusDotColor(),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    node.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: killed
                          ? AppColors.textFaint
                          : AppColors.textPrimary,
                      fontSize: 11,
                      fontWeight: node.isCoordinator
                          ? FontWeight.w600
                          : FontWeight.w500,
                      decoration: killed ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                if (node.allBroadcastCount > 0) ...[
                  const SizedBox(width: 3),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3.5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '@all ${node.allBroadcastCount}',
                      style: TextStyle(
                        color: AppColors.accent,
                        fontSize: 9,
                        fontWeight: FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        height: 1.15,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _GraphEdgesPainter extends CustomPainter {
  const _GraphEdgesPainter({
    required this.rects,
    required this.edges,
    required this.isReplayFocus,
    required this.accentColor,
    required this.edgeColor,
    required this.labelBgColor,
    required this.labelBorderColor,
    required this.labelTextColor,
  });

  final Map<String, Rect> rects;
  final List<_GraphEdgeData> edges;
  final bool isReplayFocus;
  final Color accentColor;
  final Color edgeColor;
  final Color labelBgColor;
  final Color labelBorderColor;
  final Color labelTextColor;

  @override
  void paint(Canvas canvas, Size size) {
    final pairSet = <(String, String)>{
      for (final e in edges) (e.fromCanonical, e.toCanonical),
    };

    // Draw inactive edges first, then highlighted active edges on top.
    final ordered = <_GraphEdgeData>[
      ...edges.where((e) => !e.isActive),
      ...edges.where((e) => e.isActive),
    ];

    for (final edge in ordered) {
      final srcRect = rects[edge.fromCanonical];
      final dstRect = rects[edge.toCanonical];
      if (srcRect == null || dstRect == null) continue;

      final p0 = srcRect.center;
      final p1 = dstRect.center;
      final delta = p1 - p0;
      final dist = delta.distance;
      if (dist < 2) continue;

      final u = delta / dist;
      var normal = Offset(-u.dy, u.dx);
      final isBidirectional = pairSet.contains((
        edge.toCanonical,
        edge.fromCanonical,
      ));

      double bend;
      if (isBidirectional) {
        bend = (dist * 0.16).clamp(14.0, 32.0);
      } else {
        bend = (dist * 0.08).clamp(7.0, 18.0);
        // Bow away from any intermediate node sitting near the straight chord.
        final mid = Offset((p0.dx + p1.dx) / 2, (p0.dy + p1.dy) / 2);
        for (final entry in rects.entries) {
          if (entry.key == edge.fromCanonical ||
              entry.key == edge.toCanonical) {
            continue;
          }
          final c = entry.value.center;
          final dMid = (c - mid).distance;
          if (dMid < 34) {
            final side = (c - mid).dx * normal.dx + (c - mid).dy * normal.dy;
            if (side >= 0) normal = -normal;
            bend = math.max(bend, 28.0);
            break;
          }
        }
      }

      final ctrl = Offset(
        (p0.dx + p1.dx) / 2 + normal.dx * bend,
        (p0.dy + p1.dy) / 2 + normal.dy * bend,
      );

      final start = _intersectPill(srcRect.inflate(1.5), p0, ctrl);
      final end = _intersectPill(dstRect.inflate(2.5), p1, ctrl);
      if ((end - start).distance < 4) continue;

      final dashedOnly = edge.directCount == 0 && edge.viaAllCount > 0;
      final baseWeight = dashedOnly
          ? 1.15
          : 1.25 + math.min(edge.directCount - 1, 4) * 0.42;
      final strokeWidth = edge.isActive ? baseWeight + 0.8 : baseWeight;

      final double alpha;
      if (edge.isActive) {
        alpha = 0.95;
      } else if (isReplayFocus) {
        alpha = 0.22;
      } else if (dashedOnly) {
        alpha = 0.46;
      } else {
        alpha = 0.62;
      }

      final color = (edge.isActive ? accentColor : edgeColor).withValues(
        alpha: alpha,
      );
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;

      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..quadraticBezierTo(ctrl.dx, ctrl.dy, end.dx, end.dy);

      if (dashedOnly) {
        _drawDashedPath(canvas, path, paint, dash: 4.5, gap: 3.5);
      } else {
        canvas.drawPath(path, paint);
      }

      // Arrowhead oriented along the Bézier arrival tangent (end - ctrl).
      final tangent = end - ctrl;
      final tLen = tangent.distance;
      if (tLen > 0.5) {
        final dir = tangent / tLen;
        final arrowLen = edge.isActive ? 7.2 : 6.0;
        final arrowHalfW = edge.isActive ? 3.5 : 2.9;
        final perp = Offset(-dir.dy, dir.dx);
        final tip = end;
        final base = tip - dir * arrowLen;
        final arrow = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(base.dx + perp.dx * arrowHalfW, base.dy + perp.dy * arrowHalfW)
          ..lineTo(base.dx - perp.dx * arrowHalfW, base.dy - perp.dy * arrowHalfW)
          ..close();
        canvas.drawPath(
          arrow,
          Paint()
            ..color = color
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }

      // Count pill at quadratic midpoint t = 0.5 when count > 1.
      if (edge.totalCount > 1) {
        final midPt = Offset(
          0.25 * start.dx + 0.5 * ctrl.dx + 0.25 * end.dx,
          0.25 * start.dy + 0.5 * ctrl.dy + 0.25 * end.dy,
        );
        _drawCountLabel(
          canvas,
          midPt,
          '${edge.totalCount}',
          highlighted: edge.isActive,
          dimmed: isReplayFocus && !edge.isActive,
        );
      }
    }
  }

  /// Finds the exit point from [rect] starting at [center] toward [toward].
  Offset _intersectPill(Rect rect, Offset center, Offset toward) {
    final dx = toward.dx - center.dx;
    final dy = toward.dy - center.dy;
    if (dx.abs() < 1e-4 && dy.abs() < 1e-4) return center;
    final halfW = rect.width / 2;
    final halfH = rect.height / 2;
    final tx = dx.abs() < 1e-4 ? double.infinity : halfW / dx.abs();
    final ty = dy.abs() < 1e-4 ? double.infinity : halfH / dy.abs();
    final t = math.min(tx, ty);
    return Offset(center.dx + dx * t, center.dy + dy * t);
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
    required bool highlighted,
    required bool dimmed,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: (highlighted ? accentColor : labelTextColor).withValues(
            alpha: dimmed ? 0.35 : 0.92,
          ),
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final pillRect = Rect.fromCenter(
      center: center,
      width: math.max(15.0, tp.width + 7),
      height: 14,
    );
    final rrect = RRect.fromRectAndRadius(pillRect, const Radius.circular(7));
    canvas.drawRRect(
      rrect,
      Paint()..color = labelBgColor.withValues(alpha: dimmed ? 0.65 : 0.96),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = (highlighted ? accentColor : labelBorderColor).withValues(
          alpha: dimmed ? 0.3 : 0.75,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75,
    );
    tp.paint(
      canvas,
      Offset(center.dx - tp.width / 2, center.dy - tp.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _GraphEdgesPainter oldDelegate) {
    return oldDelegate.rects != rects ||
        oldDelegate.edges != edges ||
        oldDelegate.isReplayFocus != isReplayFocus ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.edgeColor != edgeColor;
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
                    color: enabled ? AppColors.textPrimary : AppColors.textFaint,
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
