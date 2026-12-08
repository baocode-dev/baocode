import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../widgets/markdown_view.dart';
import '../widgets/swarm_avatar.dart';
import '../../swarm/swarm_graph_layout.dart';
import '../../swarm/swarm_export.dart';
import '../../swarm/swarm_model.dart';
import '../../swarm/swarm_timeline.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../workspace/window_controls.dart' show WindowControls;

/// Native replay view for an Antigravity swarm's shared board.
///
/// The view consumes an indexed [SwarmTimeline] once per build: every derived
/// value (visible members, completion, mention edges, per-worker posts) comes
/// from the same [SwarmFrame], so scrubbing never replays and sorts the whole
/// board in each getter. A user who scrubs or steps back pauses live follow;
/// later snapshots cannot leak into the frame being shown.
class SwarmGraphView extends StatefulWidget {
  const SwarmGraphView({
    super.key,
    required this.snapshot,
    this.onOpenMember,
    this.timeline,
  });

  final SwarmSnapshot snapshot;
  final ValueChanged<SwarmMember>? onOpenMember;

  /// Optional shared index. When omitted the view builds and owns its own.
  final SwarmTimeline? timeline;

  @override
  State<SwarmGraphView> createState() => SwarmGraphViewState();
}

@visibleForTesting
enum SwarmGraphMode { planThreads, mentions }

@visibleForTesting
enum SwarmGraphPacing { uniform, timestamps }

@visibleForTesting
class SwarmGraphViewState extends State<SwarmGraphView> {
  static const _stepInterval = Duration(milliseconds: 850);
  static const _maxTimestampPause = Duration(seconds: 4);
  static const _exportBoundaryKey = ValueKey('swarm-graph-export-boundary');
  static const _durations = [0.5, 1.0, 2.0, 4.0];

  /// Index into the board's post list: 0 is the empty frame, N is all N posts.
  late int _frameIndex;
  late SwarmTimeline _timeline;
  SwarmTimeline? _exportTimeline;
  SwarmSnapshot get _snapshot => _exportTimeline?.snapshot ?? widget.snapshot;
  bool _following = true;
  bool _playing = false;
  Timer? _playTimer;
  SwarmGraphMode _mode = SwarmGraphMode.planThreads;
  SwarmGraphPacing _pacing = SwarmGraphPacing.uniform;
  double _speed = 1;
  bool _expandAll = false;
  bool _hideInactive = false;
  bool _exporting = false;
  int _exportDone = 0;
  int _exportTotal = 0;
  bool _exportCancelled = false;
  String? _selectedId;
  String? _hoveredId;
  String? _hoveredLink;
  Future<void>? _exportFuture;
  SwarmFrame? _cachedFrame;
  int? _cachedFrameIndex;
  bool? _cachedExpandAll;

  int get _messageCount => _snapshot.messages.length;

  int get _seq =>
      _frameIndex <= 0 ? 0 : _snapshot.messages[_frameIndex - 1].seq;

  @override
  void initState() {
    super.initState();
    _timeline = widget.timeline ?? SwarmTimeline(widget.snapshot);
    _frameIndex = _messageCount;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A Timer is not a Ticker: stop playback when motion is disabled or the
    // pane is offstage.
    if (!TickerMode.valuesOf(context).enabled ||
        MediaQuery.disableAnimationsOf(context)) {
      _stopPlayback();
      if (!TickerMode.valuesOf(context).enabled) _exportCancelled = true;
    }
  }

  @override
  void didUpdateWidget(covariant SwarmGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_exporting) return;
    if (!identical(oldWidget.timeline, widget.timeline)) {
      _timeline = widget.timeline ?? SwarmTimeline(widget.snapshot);
      _cachedFrame = null;
      _cachedFrameIndex = null;
    }
    if (!identical(oldWidget.snapshot, widget.snapshot)) {
      _timeline.update(widget.snapshot);
      _cachedFrame = null;
      _cachedFrameIndex = null;
      _cachedExpandAll = null;
      if (_following) {
        _frameIndex = _messageCount;
      } else {
        final previousMessages = oldWidget.snapshot.messages;
        final selectedSeq = _frameIndex == 0 || previousMessages.isEmpty
            ? 0
            : previousMessages[(_frameIndex - 1).clamp(
                    0,
                    previousMessages.length - 1,
                  )]
                  .seq;
        var index = 0;
        for (final message in _snapshot.messages) {
          if (message.seq > selectedSeq) break;
          index++;
        }
        _frameIndex = index;
      }
      if (_frameIndex >= _messageCount && _playing) _stopPlayback();
    }
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    super.dispose();
  }

  /// Builds/returns the one projection used by every getter and painter.
  SwarmFrame get _frame {
    if (_cachedFrame != null &&
        _cachedFrameIndex == _frameIndex &&
        _cachedExpandAll == _expandAll) {
      return _cachedFrame!;
    }
    final frame = (_exportTimeline ?? _timeline).frameAt(
      _seq,
      expandAll: _expandAll,
    );
    _cachedFrame = frame;
    _cachedFrameIndex = _frameIndex;
    _cachedExpandAll = _expandAll;
    return frame;
  }

  void _stopPlayback() {
    _playTimer?.cancel();
    _playTimer = null;
    if (_playing && mounted) setState(() => _playing = false);
  }

  void _pause() {
    _following = false;
    _stopPlayback();
  }

  /// Moves to the frame whose last post has sequence [seq], pausing live follow.
  @visibleForTesting
  void seekTo(int seq) {
    if (_exporting) return;
    _pause();
    var index = 0;
    for (final message in _snapshot.messages) {
      if (message.seq > seq) break;
      index++;
    }
    setState(() => _frameIndex = index);
  }

  /// Moves to an absolute post index (0 = no posts, N = all N posts).
  @visibleForTesting
  void seekToIndex(int index) {
    if (_exporting) return;
    _pause();
    setState(() => _frameIndex = index.clamp(0, _messageCount));
  }

  @visibleForTesting
  int get frameIndexForTest => _frameIndex;

  @visibleForTesting
  int get seqForTest => _seq;

  @visibleForTesting
  bool get isPlayingForTest => _playing;

  @visibleForTesting
  bool get expandAllForTest => _expandAll;

  @visibleForTesting
  bool get hideInactiveForTest => _hideInactive;

  @visibleForTesting
  SwarmGraphMode get modeForTest => _mode;

  @visibleForTesting
  SwarmGraphPacing get pacingForTest => _pacing;

  @visibleForTesting
  double get speedForTest => _speed;

  @visibleForTesting
  String get exportKeyForTest => _exportBoundaryKey.toString();

  @visibleForTesting
  GlobalKey get exportBoundaryKey => _graphBoundaryKey;

  @visibleForTesting
  bool get isExportingForTest => _exporting;

  /// The in-flight export, so tests and hosts can pump frames while capture
  /// awaits `endOfFrame` and real I/O instead of deadlocking a fake clock.
  @visibleForTesting
  Future<void>? get exportFutureForTest => _exportFuture;

  @visibleForTesting
  (int, int) get exportProgressForTest => (_exportDone, _exportTotal);

  @visibleForTesting
  List<SwarmEdge> get visibleEdgesForTest => _frame.edges;

  @visibleForTesting
  List<SwarmMessage> get visibleMessagesForTest => [
    for (final message in _snapshot.messages)
      if (message.seq <= _seq) message,
  ];

  @visibleForTesting
  Set<String> get doneThreadIdsForTest => {
    for (final group in _frame.completion.groups)
      if (group.totalCount > 0 && group.doneCount == group.totalCount) group.id,
  };

  @visibleForTesting
  Set<String> get activeAtSeqForTest => _frame.visibleNames;

  @visibleForTesting
  SwarmFrame get frameForTest => _frame;

  final GlobalKey _graphBoundaryKey = GlobalKey();

  List<SwarmEdge> get _visibleEdges {
    if (_mode != SwarmGraphMode.mentions) return const [];
    return _frame.edges;
  }

  List<({String id, String title})> get _visibleThreads {
    return [
      for (final group in _frame.completion.groups)
        (
          id: group.id,
          title: group.title.isEmpty
              ? context.l10n.swarmOtherThread
              : group.title,
        ),
    ];
  }

  Map<String, ({int done, int total})> get _threadProgress => {
    for (final group in _frame.completion.groups)
      group.id: (done: group.doneCount, total: group.totalCount),
  };

  Map<String, String> get _taskByWorker => {
    for (final assignment in _frame.completion.assignments)
      if (assignment.task.isNotEmpty) assignment.worker: assignment.task,
  };

  Widget _buildGraph(BoxConstraints constraints) {
    final active = <String>{
      ..._frame.latestPosts.keys,
      for (final edge in _frame.edges) ...[edge.from, edge.to],
    };
    final selected = _selectedId;
    final width = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : constraints.minWidth;
    final layout = _mode == SwarmGraphMode.planThreads
        ? layoutPlanHoneycomb(
            viewport: Size(width, 360),
            threads: _visibleThreads,
            doneThreads: doneThreadIdsForTest,
            members: _frame.members,
            selectedId: selected,
            threadProgress: _threadProgress,
            assignments: _frame.completion.assignments,
            edges: _frame.edges,
            latestPosts: _frame.latestPosts,
            waitingFor: _frame.waitingFor,
            taskByWorker: _taskByWorker,
          )
        : layoutMentionGraph(
            viewport: Size(width, 340),
            members: _frame.members,
            activeNames: active,
            edges: _visibleEdges,
            expandAll: _expandAll,
            hideInactive: _hideInactive,
            selectedId: selected,
            latestPosts: _frame.latestPosts,
            waitingFor: _frame.waitingFor,
            taskByWorker: _taskByWorker,
          );

    final nodeById = {for (final node in layout.nodes) node.id: node};
    final links = _annotatedLinks(layout.links, nodeById);
    final highlighted =
        _hoveredId ??
        selected ??
        (_frame.message == null
            ? null
            : 'member:${_normalize(_frame.message!.agent)}');
    final colors = Theme.of(context).colorScheme;
    return RepaintBoundary(
      key: _graphBoundaryKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: layout.size.width,
              height: layout.size.height,
              child: Stack(
                children: [
                  if (_mode == SwarmGraphMode.planThreads)
                    for (final node in layout.nodes.where(
                      (n) => n.id.startsWith('thread:'),
                    ))
                      _positionGraphNode(node, layout.radius),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _GraphEdgesPainter(
                          nodes: nodeById,
                          links: links,
                          radius: layout.radius,
                          coordinatorId:
                              'member:${_normalize(_coordinatorName(_frame.members))}',
                          directColor: colors.primary,
                          allColor: colors.outline,
                          waitingColor: colors.tertiary,
                          highlight: highlighted,
                        ),
                      ),
                    ),
                  ),
                  for (final link in links)
                    Positioned(
                      left:
                          (nodeById[link.from]!.center.dx +
                                  nodeById[link.to]!.center.dx) /
                              2 -
                          12,
                      top:
                          (nodeById[link.from]!.center.dy +
                                  nodeById[link.to]!.center.dy) /
                              2 -
                          12,
                      child: Tooltip(
                        message: _edgeTooltip(link, nodeById),
                        child: MouseRegion(
                          onEnter: (_) =>
                              setState(() => _hoveredLink = _linkKey(link)),
                          onExit: (_) => setState(() => _hoveredLink = null),
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: Center(
                              child: Text(
                                '${link.count}',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  for (final node in layout.nodes)
                    if (_mode != SwarmGraphMode.planThreads ||
                        !node.id.startsWith('thread:'))
                      _positionGraphNode(node, layout.radius),
                ],
              ),
            ),
          ),
          if (_mode == SwarmGraphMode.mentions && links.isNotEmpty) ...[
            const SizedBox(height: 6),
            _GraphLegend(
              directCount: links.where((l) => !l.viaAllOnly).length,
              viaAllCount: links.where((l) => l.viaAllOnly).length,
              waitingCount: links.where((l) => l.isWaiting).length,
            ),
          ],
        ],
      ),
    );
  }

  Widget _positionGraphNode(SwarmGraphNode node, double radius) => Positioned(
    left: node.center.dx - (node.size?.width ?? radius * 2) / 2,
    top: node.center.dy - (node.size?.height ?? radius * 2) / 2,
    child: _GraphNodeButton(
      node: node,
      radius: radius,
      hexagonal: _mode == SwarmGraphMode.planThreads,
      fill: _nodeFill(node),
      foreground: Theme.of(context).colorScheme.onSurface,
      semanticLabel: _nodeLabel(node),
      onTap: () => _select(node.id),
      onHover: (hovered) =>
          setState(() => _hoveredId = hovered ? node.id : null),
    ),
  );

  List<SwarmGraphLink> _annotatedLinks(
    List<SwarmGraphLink> links,
    Map<String, SwarmGraphNode> nodes,
  ) {
    final result = <SwarmGraphLink>[];
    final pending = <String>{};
    for (final entry in _frame.waitingFor.entries) {
      for (final target in entry.value) {
        pending.add(
          'member:${_normalize(entry.key)}→member:${_normalize(target)}',
        );
      }
    }
    for (final link in links) {
      final key = '${link.from}→${link.to}';
      final isWaiting = pending.contains(key) || _linkKey(link) == _hoveredLink;
      result.add(link.copyWith(isWaiting: isWaiting));
    }
    return result;
  }

  String _linkKey(SwarmGraphLink link) => '${link.from}→${link.to}';

  String _edgeTooltip(SwarmGraphLink link, Map<String, SwarmGraphNode> nodes) {
    final from = nodes[link.from]?.label ?? link.from;
    final to = nodes[link.to]?.label ?? link.to;
    final base = context.l10n.swarmGraphEdgeTooltip(from, to, link.count);
    return link.isWaiting
        ? '$base · ${context.l10n.swarmGraphWaitingEdge}'
        : base;
  }

  String _coordinatorName(List<SwarmMember> members) =>
      members
          .where((m) => m.role == SwarmMemberRole.coordinator)
          .firstOrNull
          ?.name ??
      'coordinator';

  String _normalize(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Color _nodeFill(SwarmGraphNode node) {
    final colors = Theme.of(context).colorScheme;
    final tint = node.isSelected
        ? colors.primary
        : node.isDone
        ? colors.tertiary
        : colors.secondary;
    return Color.alphaBlend(
      tint.withValues(
        alpha: node.isSelected
            ? 0.18
            : node.isDone
            ? 0.12
            : 0.05,
      ),
      colors.surface,
    );
  }

  String _nodeLabel(SwarmGraphNode node) {
    final l10n = context.l10n;
    if (node.member != null && !node.isCoordinator) {
      return l10n.swarmGraphSelectMemberAccessibility(node.label);
    }
    if (node.threadTitle != null) {
      return l10n.swarmGraphSelectThreadAccessibility(node.label);
    }
    return l10n.swarmGraphSelectMemberAccessibility(node.label);
  }

  void _select(String id) => setState(() => _selectedId = id);

  Widget _buildControls(double availableWidth) {
    final l10n = context.l10n;
    final count = _messageCount;
    final atEnd = _frameIndex >= count;
    final icon = _playing
        ? Icons.pause
        : atEnd
        ? Codicons.play
        : Codicons.playCircle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _controlIcon(
                  tooltip: l10n.swarmGraphFirst,
                  icon: Icons.first_page,
                  enabled: _frameIndex != 0,
                  onPressed: () => seekToIndex(0),
                ),
                _controlIcon(
                  tooltip: l10n.swarmGraphPrevious,
                  icon: Icons.navigate_before,
                  enabled: _frameIndex != 0,
                  onPressed: () => seekToIndex(_frameIndex - 1),
                ),
                _controlIcon(
                  tooltip: _playing
                      ? l10n.swarmGraphPause
                      : l10n.swarmGraphPlay,
                  icon: icon,
                  enabled: count > 0,
                  onPressed: _togglePlay,
                ),
                _controlIcon(
                  tooltip: l10n.swarmGraphNext,
                  icon: Icons.navigate_next,
                  enabled: !atEnd,
                  onPressed: () => seekToIndex(_frameIndex + 1),
                ),
              ],
            ),
            Semantics(
              label: l10n.swarmGraphTimeline,
              child: ConstrainedBox(
                constraints: BoxConstraints.tightFor(
                  width: math.max(120, availableWidth - 320),
                ),
                child: Slider(
                  value: _frameIndex.toDouble(),
                  min: 0,
                  max: count.toDouble(),
                  divisions: count == 0 ? null : count,
                  label: '#$_seq',
                  onChanged: (value) => seekToIndex(value.round()),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _controlIcon(
                  tooltip: l10n.swarmGraphLatest,
                  icon: Icons.last_page,
                  enabled: !_following,
                  onPressed: _goLive,
                ),
                if (_exporting)
                  _controlIcon(
                    tooltip: l10n.swarmCancelExport,
                    icon: Icons.close,
                    enabled: true,
                    onPressed: _cancelExport,
                  )
                else
                  Tooltip(
                    message: l10n.swarmGraphExportGif,
                    child: TextButton.icon(
                      onPressed: _export,
                      icon: const Icon(Codicons.fileZip, size: 14),
                      label: Text(l10n.swarmGraphExportGif),
                    ),
                  ),
              ],
            ),
          ],
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 4,
          children: [
            Text(
              '${l10n.swarmGraphCurrentSeq(_seq)} · ${_frame.message?.time ?? ''}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              '${l10n.swarmGraphElapsed} $_elapsed · '
              '${_following ? l10n.swarmGraphLive : l10n.swarmGraphHistorical}',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: atEnd ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              label: l10n.swarmGraphModeLabel,
              child: Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(l10n.swarmGraphPlanThreads),
                    selected: _mode == SwarmGraphMode.planThreads,
                    onSelected: (_) =>
                        setState(() => _mode = SwarmGraphMode.planThreads),
                  ),
                  ChoiceChip(
                    label: Text(l10n.swarmGraphMentions),
                    selected: _mode == SwarmGraphMode.mentions,
                    onSelected: (_) =>
                        setState(() => _mode = SwarmGraphMode.mentions),
                  ),
                ],
              ),
            ),
            if (_mode == SwarmGraphMode.mentions) ...[
              FilterChip(
                label: Text(l10n.swarmGraphHideInactive),
                selected: _hideInactive,
                onSelected: (v) => setState(() => _hideInactive = v),
              ),
              FilterChip(
                label: Text(l10n.swarmGraphExpandAll),
                selected: _expandAll,
                onSelected: (v) {
                  setState(() {
                    _expandAll = v;
                    _cachedFrame = null;
                    _cachedExpandAll = null;
                  });
                },
              ),
            ],
            DropdownButton<double>(
              value: _speed,
              isDense: true,
              items: [
                for (final speed in _durations)
                  DropdownMenuItem(
                    value: speed,
                    child: Text(_speedLabel(speed)),
                  ),
              ],
              onChanged: (value) => setState(() => _speed = value ?? 1),
            ),
            DropdownButton<SwarmGraphPacing>(
              value: _pacing,
              isDense: true,
              items: [
                DropdownMenuItem(
                  value: SwarmGraphPacing.uniform,
                  child: Text(l10n.swarmGraphPacingUniform),
                ),
                DropdownMenuItem(
                  value: SwarmGraphPacing.timestamps,
                  child: Text(l10n.swarmGraphPacingTimestamps),
                ),
              ],
              onChanged: (value) => setState(() => _pacing = value ?? _pacing),
            ),
          ],
        ),
        if (_exporting)
          Semantics(
            label: l10n.swarmExporting,
            child: LinearProgressIndicator(
              value: _exportTotal == 0 ? null : _exportDone / _exportTotal,
            ),
          ),
      ],
    );
  }

  ColorScheme get colors => Theme.of(context).colorScheme;

  String _speedLabel(double speed) =>
      '${speed == speed.roundToDouble() ? speed.toInt() : speed}x';

  String get _elapsed {
    final first = _snapshot.messages.firstOrNull?.timestamp;
    final current = _frame.message?.timestamp;
    if (first == null || current == null) return '—';
    final diff = current.difference(first);
    if (diff < Duration.zero) return '—';
    final hours = diff.inHours;
    final minutes = diff.inMinutes % 60;
    final seconds = diff.inSeconds % 60;
    return hours > 0
        ? '${hours}h ${minutes}m'
        : minutes > 0
        ? '${minutes}m ${seconds}s'
        : '${seconds}s';
  }

  Widget _controlIcon({
    required String tooltip,
    required IconData icon,
    required bool enabled,
    required VoidCallback? onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: IconButton(
          icon: Icon(icon, size: 16),
          onPressed: enabled ? onPressed : null,
          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }

  void _goLive() {
    _pause();
    setState(() {
      _frameIndex = _messageCount;
      _following = true;
    });
  }

  Duration _nextDelay() {
    if (_pacing == SwarmGraphPacing.uniform || _frameIndex <= 0) {
      return _stepInterval;
    }
    final prev = _snapshot.messages[_frameIndex - 1].timestamp;
    final next = _snapshot.messages[_frameIndex].timestamp;
    if (prev == null || next == null) return _stepInterval;
    final gap = next.difference(prev);
    if (gap <= Duration.zero) return _stepInterval;
    final capped = gap > _maxTimestampPause ? _maxTimestampPause : gap;
    return Duration(
      milliseconds: (capped.inMilliseconds / _speed).round().clamp(60, 4000),
    );
  }

  void _togglePlay() {
    if (_playing) {
      _pause();
      return;
    }
    if (!TickerMode.valuesOf(context).enabled) return;
    final still = MediaQuery.disableAnimationsOf(context);
    if (_frameIndex >= _messageCount) {
      _pause();
      setState(() => _frameIndex = 0);
    } else {
      _following = false;
    }
    setState(() => _playing = true);
    if (still) {
      setState(() {
        _frameIndex = (_frameIndex + 1).clamp(0, _messageCount);
        _playing = false;
        if (_frameIndex >= _messageCount) _following = true;
      });
      return;
    }
    _scheduleNextStep();
  }

  void _scheduleNextStep() {
    _playTimer?.cancel();
    _playTimer = Timer(_nextDelay(), () {
      if (!mounted) return;
      setState(() => _frameIndex += 1);
      if (_frameIndex >= _messageCount) {
        _stopPlayback();
        _following = true;
        return;
      }
      if (_playing) _scheduleNextStep();
    });
  }

  void _cancelExport() {
    if (!_exporting) return;
    _exportCancelled = true;
  }

  Future<void> _showExportFrame(int seq, SwarmTimeline timeline) async {
    if (!mounted) return;
    _pause();
    final index = timeline.indexAtOrBefore(seq) + 1;
    setState(() {
      _frameIndex = index.clamp(0, timeline.indexedMessages);
    });
  }

  Future<void> _export() async {
    if (_exporting || _messageCount == 0) return;
    final path = await WindowControls.pickSaveFile(name: 'swarm-replay.gif');
    if (path == null || !mounted) return;
    // Pin the board while exporting: a live watcher must not change the
    // sequences or frame identities underneath an in-flight capture.
    final restoreSeq = _seq;
    final restoreFollowing = _following;
    final exportSnapshot = widget.snapshot;
    final exportTimeline = SwarmTimeline(exportSnapshot);
    _exportTimeline = exportTimeline;
    _cachedFrame = null;
    final sequences = [
      for (final message in exportSnapshot.messages) message.seq,
    ];
    _pause();
    setState(() {
      _exporting = true;
      _exportCancelled = false;
      _exportDone = 0;
      _exportTotal = 0;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = context.l10n;
    final future = _captureExport(
      path: path,
      sequences: sequences,
      timeline: exportTimeline,
      restoreSeq: restoreSeq,
      restoreFollowing: restoreFollowing,
      messenger: messenger,
      savedLabel: l10n.swarmExportSaved,
      failedLabel: l10n.swarmExportFailed,
    );
    _exportFuture = future;
    try {
      await future;
    } finally {
      if (identical(_exportFuture, future)) _exportFuture = null;
    }
  }

  Future<void> _captureExport({
    required String path,
    required List<int> sequences,
    required SwarmTimeline timeline,
    required int restoreSeq,
    required bool restoreFollowing,
    required ScaffoldMessengerState? messenger,
    required String savedLabel,
    required String failedLabel,
  }) async {
    try {
      final bytes = await captureSwarmGif(
        boundaryKey: _graphBoundaryKey,
        sequences: sequences,
        showFrame: (seq) => _showExportFrame(seq, timeline),
        isCancelled: () => _exportCancelled || !mounted,
        onProgress: (done, total) {
          if (mounted) {
            setState(() {
              _exportDone = done;
              _exportTotal = total;
            });
          }
        },
      );
      await exportSwarmBytes(path, bytes);
      if (mounted) {
        messenger?.showSnackBar(SnackBar(content: Text(savedLabel)));
      }
    } on SwarmExportCancelled {
      // The user's explicit cancel is not an error.
    } catch (_) {
      if (mounted) {
        messenger?.showSnackBar(SnackBar(content: Text(failedLabel)));
      }
    } finally {
      if (mounted) {
        setState(() {
          _exportTimeline = null;
          _timeline = widget.timeline ?? SwarmTimeline(widget.snapshot);
          _timeline.update(widget.snapshot);
          _cachedFrame = null;
          _cachedFrameIndex = null;
          _frameIndex = restoreFollowing
              ? _messageCount
              : (_timeline.indexAtOrBefore(restoreSeq) + 1).clamp(
                  0,
                  _messageCount,
                );
          _following = restoreFollowing;
          _exporting = false;
          _exportCancelled = false;
          _exportDone = 0;
          _exportTotal = 0;
        });
      }
    }
  }

  Widget _buildMessage() {
    final l10n = context.l10n;
    final message = _frame.message;
    if (message == null) return Text(l10n.swarmGraphNoMessagesAtSeq);
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 230, maxHeight: 300),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${l10n.swarmGraphCurrentMessage} · ${l10n.swarmGraphFrom}: ${message.agent}',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message.time != null)
                  Text(
                    '${l10n.swarmGraphCurrentTime}: ${message.time}',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                if (message.channel.isNotEmpty)
                  Text(
                    '${l10n.swarmGraphChannel}: ${message.channel}',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            MarkdownView(message.text),
          ],
        ),
      ),
    );
  }

  Widget _buildDetails() {
    final l10n = context.l10n;
    final selected = _selectedId;
    if (selected == null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Text(
          l10n.swarmGraphHoverHint,
          style: TextStyle(color: AppColors.textMuted, fontSize: 11),
        ),
      );
    }
    if (selected.startsWith('member:')) {
      final name = selected.substring('member:'.length);
      final member =
          _snapshot.memberNamed(name) ??
          _frame.members.where((m) => _normalize(m.name) == name).firstOrNull;
      if (member == null) return Text(l10n.swarmGraphNoSelection);
      final posts = _frame.latestPosts[member.name];
      return _DetailsCard(
        title: member.name,
        rows: [
          (l10n.swarmGraphRole, _roleLabel(member.role)),
          (
            l10n.swarmGraphMemberPostsShort,
            '${_snapshot.messages.where((m) => m.agent == member.name && m.seq <= _seq).length}',
          ),
          if (member.currentActivity case final activity?
              when activity.isNotEmpty)
            (l10n.swarmGraphCurrentTask, activity),
          if (posts != null) (l10n.swarmGraphMessage, posts.text),
          for (final target
              in _frame.waitingFor[member.name] ?? const <String>[])
            (l10n.swarmGraphWaitingEdge, target),
        ],
        openLabel: widget.onOpenMember == null
            ? null
            : l10n.swarmOpenMember(member.name),
        onOpen: widget.onOpenMember == null
            ? null
            : () => widget.onOpenMember!(member),
      );
    }
    if (selected.startsWith('thread:')) {
      final id = selected.substring('thread:'.length);
      final group = _frame.completion.groups
          .where((g) => g.id == id)
          .firstOrNull;
      final progress = _threadProgress[id];
      final done = doneThreadIdsForTest.contains(id);
      return _DetailsCard(
        title: group?.title ?? id,
        rows: [
          (
            l10n.swarmGraphDetails,
            done
                ? l10n.swarmGraphThreadDoneShort
                : l10n.swarmGraphThreadPendingShort,
          ),
          if (progress != null)
            (
              l10n.swarmGraphCount,
              l10n.swarmGraphTotalTasks(progress.done, progress.total),
            ),
          if (group?.goal case final goal? when goal.isNotEmpty)
            (l10n.swarmGraphDetails, goal),
          for (final assignment in group?.assignments ?? const [])
            (
              assignment.worker,
              '${assignment.isDone ? l10n.swarmGraphThreadDoneShort : l10n.swarmGraphThreadPendingShort}: '
                  '${assignment.task.isEmpty ? l10n.swarmGraphNoTask : assignment.task}',
            ),
        ],
      );
    }
    return Text(l10n.swarmGraphNoSelection);
  }

  String _roleLabel(SwarmMemberRole role) => switch (role) {
    SwarmMemberRole.coordinator => context.l10n.swarmGraphCoordinator,
    SwarmMemberRole.worker => context.l10n.swarmGraphWorker,
    SwarmMemberRole.narrator => context.l10n.swarmGraphNarrator,
    SwarmMemberRole.monitor => context.l10n.swarmGraphMonitor,
  };

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildControls(constraints.maxWidth),
              const SizedBox(height: 8),
              Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: LayoutBuilder(
                    builder: (context, graphConstraints) =>
                        _buildGraph(graphConstraints),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (_selectedId != null) ...[
                Stack(
                  children: [
                    _buildDetails(),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: IconButton(
                        key: const ValueKey('swarm-close-details'),
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () => setState(() => _selectedId = null),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              _buildMessage(),
            ],
          ),
        );
      },
    );
  }
}

class _GraphNodeButton extends StatelessWidget {
  const _GraphNodeButton({
    required this.node,
    required this.radius,
    required this.hexagonal,
    required this.fill,
    required this.foreground,
    required this.semanticLabel,
    required this.onTap,
    required this.onHover,
  });

  final SwarmGraphNode node;
  final double radius;
  final bool hexagonal;
  final Color fill;
  final Color foreground;
  final String semanticLabel;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (hexagonal && node.size != null && node.member != null) {
      return Tooltip(
        message: '${node.label}\n${node.currentTask ?? ''}',
        child: Semantics(
          button: true,
          label: semanticLabel,
          child: MouseRegion(
            onEnter: (_) => onHover(true),
            onExit: (_) => onHover(false),
            child: SizedBox.fromSize(
              size: node.size,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(6),
                child: Column(
                  children: [
                    SwarmAvatar(
                      name: node.member!.name,
                      size: math.max(14, node.size!.height - 14),
                      inactive: node.member!.isKilled || node.isDone,
                    ),
                    Text(
                      node.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 9, color: foreground),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final beeSize = math.max(18.0, radius * (hexagonal ? 0.62 : 0.55));
    final bee = node.member != null
        ? SwarmAvatar(
            name: node.member!.name,
            coordinator: node.isCoordinator,
            size: beeSize,
            inactive: !node.isActive && !node.isDone,
          )
        : (node.assignment != null
              ? SwarmAvatar(
                  name: node.assignment!.worker,
                  size: beeSize,
                  inactive: !node.isActive && !node.isDone,
                )
              : const SizedBox.shrink());
    final label = Text(
      node.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: foreground, fontSize: hexagonal ? 11 : 10),
    );
    final progress = node.totalCount != null && node.totalCount! > 0
        ? Text(
            '${node.doneCount ?? 0}/${node.totalCount}',
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: foreground, fontSize: 10),
          )
        : const SizedBox.shrink();
    return Semantics(
      button: true,
      selected: node.isSelected,
      label: semanticLabel,
      child: MouseRegion(
        onEnter: (_) => onHover(true),
        onExit: (_) => onHover(false),
        child: SizedBox(
          width: node.size?.width ?? radius * 2,
          height: node.size?.height ?? radius * 2,
          child: InkWell(
            onTap: onTap,
            customBorder: hexagonal
                ? _HexagonBorder(radius: radius)
                : const StadiumBorder(),
            child: CustomPaint(
              painter: _HexagonPainter(
                radius: radius,
                hexagonal: hexagonal,
                fill: fill,
                border: node.isSelected
                    ? colors.primary
                    : node.isDone
                    ? colors.tertiary
                    : node.isActive
                    ? colors.outline
                    : colors.outlineVariant,
                borderWidth: node.isSelected ? 3 : 1.5,
              ),
              child: hexagonal
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: node.isCoordinator
                          ? MainAxisAlignment.center
                          : MainAxisAlignment.start,
                      children: [
                        if (node.isCoordinator)
                          bee
                        else
                          SizedBox(height: radius * 0.24),
                        const SizedBox(height: 2),
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: radius * .18,
                          ),
                          child: label,
                        ),
                        progress,
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.max,
                        children: [
                          bee,
                          const SizedBox(width: 4),
                          Expanded(child: label),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HexagonBorder extends ShapeBorder {
  const _HexagonBorder({required this.radius});

  final double radius;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _hexPath(rect, radius: radius - 2);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      _hexPath(rect, radius: radius);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => _HexagonBorder(radius: radius * t);
}

Path _hexPath(Rect rect, {required double radius}) {
  final cx = rect.center.dx;
  final cy = rect.center.dy;
  final path = Path();
  for (var i = 0; i < 6; i++) {
    final angle = math.pi / 6 + i * math.pi / 3;
    final x = cx + radius * math.cos(angle);
    final y = cy + radius * math.sin(angle);
    if (i == 0) {
      path.moveTo(x, y);
    } else {
      path.lineTo(x, y);
    }
  }
  path.close();
  return path;
}

class _HexagonPainter extends CustomPainter {
  const _HexagonPainter({
    required this.radius,
    required this.hexagonal,
    required this.fill,
    required this.border,
    required this.borderWidth,
  });

  final double radius;
  final bool hexagonal;
  final Color fill;
  final Color border;
  final double borderWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = hexagonal
        ? _hexPath(rect, radius: radius)
        : (Path()..addRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(14)),
          ));
    canvas.drawPath(
      path,
      Paint()
        ..color = fill
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = borderWidth,
    );
  }

  @override
  bool shouldRepaint(covariant _HexagonPainter old) =>
      old.fill != fill ||
      old.border != border ||
      old.radius != radius ||
      old.hexagonal != hexagonal;
}

class _GraphEdgesPainter extends CustomPainter {
  const _GraphEdgesPainter({
    required this.nodes,
    required this.links,
    required this.radius,
    required this.coordinatorId,
    required this.directColor,
    required this.allColor,
    required this.waitingColor,
    required this.highlight,
  });

  final Map<String, SwarmGraphNode> nodes;
  final List<SwarmGraphLink> links;
  final double radius;
  final String coordinatorId;
  final Color directColor;
  final Color allColor;
  final Color waitingColor;
  final String? highlight;

  @override
  void paint(Canvas canvas, Size size) {
    for (final link in links) {
      final from = nodes[link.from]?.center;
      final to = nodes[link.to]?.center;
      if (from == null || to == null) continue;
      final dx = to.dx - from.dx;
      final dy = to.dy - from.dy;
      final length = math.sqrt(dx * dx + dy * dy);
      if (length <= 0) continue;
      final ux = dx / length;
      final uy = dy / length;
      final fromPad =
          (nodes[link.from]!.size?.shortestSide ?? radius * .75) / 2 + 4;
      final toPad =
          (nodes[link.to]!.size?.shortestSide ?? radius * .75) / 2 + 4;
      final start = Offset(from.dx + ux * fromPad, from.dy + uy * fromPad);
      final end = Offset(to.dx - ux * toPad, to.dy - uy * toPad);
      final highlighted =
          highlight != null && (link.from == highlight || link.to == highlight);
      final color = link.isWaiting
          ? waitingColor
          : link.viaAllOnly
          ? allColor
          : directColor;
      final paint = Paint()
        ..color = color.withValues(alpha: highlighted ? 1 : 0.55)
        ..strokeWidth = highlighted ? 2.4 : 1.4
        ..style = PaintingStyle.stroke;

      if (link.isWaiting) {
        final segment = (end.dx - start.dx) * ux + (end.dy - start.dy) * uy;
        for (var d = 0.0; d < segment; d += 10) {
          final b = (d + 5).clamp(0.0, segment);
          canvas.drawLine(
            Offset(start.dx + ux * d, start.dy + uy * d),
            Offset(start.dx + ux * b, start.dy + uy * b),
            paint,
          );
        }
      } else {
        final control = link.isBidirectional
            ? Offset(
                (start.dx + end.dx) / 2 - uy * 18,
                (start.dy + end.dy) / 2 + ux * 18,
              )
            : null;
        if (control != null) {
          canvas.drawPath(
            Path()
              ..moveTo(start.dx, start.dy)
              ..quadraticBezierTo(control.dx, control.dy, end.dx, end.dy),
            paint,
          );
        } else {
          canvas.drawLine(start, end, paint);
        }
      }
      final arrow = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(
          end.dx - 8 * math.cos(math.atan2(uy, ux) - 0.5),
          end.dy - 8 * math.sin(math.atan2(uy, ux) - 0.5),
        )
        ..lineTo(
          end.dx - 8 * math.cos(math.atan2(uy, ux) + 0.5),
          end.dy - 8 * math.sin(math.atan2(uy, ux) + 0.5),
        )
        ..close();
      canvas.drawPath(
        arrow,
        Paint()..color = color.withValues(alpha: highlighted ? 1 : 0.7),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GraphEdgesPainter old) =>
      old.links != links ||
      old.nodes != nodes ||
      old.radius != radius ||
      old.highlight != highlight;
}

class _GraphLegend extends StatelessWidget {
  const _GraphLegend({
    required this.directCount,
    required this.viaAllCount,
    required this.waitingCount,
  });

  final int directCount;
  final int viaAllCount;
  final int waitingCount;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: l10n.swarmGraphLegend,
      child: Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 18, height: 2, color: colors.primary),
              const SizedBox(width: 4),
              Text('${l10n.swarmGraphLegendDirect} ($directCount)'),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 18,
                height: 2,
                child: CustomPaint(
                  painter: _DashedLinePainter(color: colors.outline),
                ),
              ),
              const SizedBox(width: 4),
              Text('${l10n.swarmGraphLegendViaAll} ($viaAllCount)'),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 18,
                height: 2,
                child: CustomPaint(
                  painter: _DashedLinePainter(color: colors.tertiary),
                ),
              ),
              const SizedBox(width: 4),
              Text('${l10n.swarmGraphWaitingEdge} ($waitingCount)'),
            ],
          ),
        ],
      ),
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  const _DashedLinePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    for (var x = 0.0; x < size.width; x += 6) {
      canvas.drawLine(
        Offset(x, size.height / 2),
        Offset(math.min(x + 3, size.width), size.height / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DashedLinePainter old) => old.color != color;
}

class _DetailsCard extends StatelessWidget {
  const _DetailsCard({
    required this.title,
    required this.rows,
    this.openLabel,
    this.onOpen,
  });

  final String title;
  final List<(String label, String value)> rows;
  final String? openLabel;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Wrap(
                  spacing: 8,
                  children: [
                    Text(
                      row.$1,
                      style: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: Text(
                        row.$2,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            if (openLabel != null && onOpen != null) ...[
              const SizedBox(height: 4),
              OutlinedButton.icon(
                onPressed: onOpen,
                icon: const Icon(Codicons.linkExternal, size: 14),
                label: Text(openLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
