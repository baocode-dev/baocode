import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin,
        ScrollCacheExtent;

import '../../base/give_way_row.dart';
import '../../chat/panels/panel_card.dart' show DockBar, DockRadius;
import '../../chat/session_links.dart';
import '../../chat/widgets/agent_message_block.dart'
    show ChatKernelAvatar, extractMessagePreview;
import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/pixel_loader.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../orchestrator_runtime.dart';
import 'orchestrator_board_feed.dart';
import 'orchestrator_graph_view.dart';

/// Remembers each conversation's collapse choice across switches, matching
/// [TodoDock].
final Expando<bool> _rememberedOpen = Expando('orchestrator board dock open');

enum _BoardDockTab { overview, board, graph }

@immutable
class _DockHeaderSummary {
  const _DockHeaderSummary({
    required this.visible,
    required this.title,
    required this.counts,
    required this.warning,
  });

  static const hidden = _DockHeaderSummary(
    visible: false,
    title: '',
    counts: '',
    warning: null,
  );

  final bool visible;
  final String title;
  final String counts;
  final String? warning;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _DockHeaderSummary &&
          other.visible == visible &&
          other.title == title &&
          other.counts == counts &&
          other.warning == warning;

  @override
  int get hashCode => Object.hash(visible, title, counts, warning);
}

_DockHeaderSummary _computeHeaderSummary(
  OrchestratorSnapshot? snapshot, {
  bool enabled = true,
}) {
  if (!enabled ||
      snapshot == null ||
      (snapshot.members.isEmpty && snapshot.messages.isEmpty)) {
    return _DockHeaderSummary.hidden;
  }
  final t = snapshot.title.trim();
  final title = t.isNotEmpty ? t : '编排协作';

  final working = snapshot.runningCount;
  final waiting = snapshot.waitingCount;
  final paused = snapshot.pausedCount;
  final coordPaused = snapshot.coordinatorPaused;
  final activeMembers = snapshot.activeMemberCount;
  final msgCount = snapshot.messages.length;

  final String counts;
  if (working > 0) {
    if (paused > 0) {
      counts = '$working 工作中 · $paused 已暂停';
    } else if (waiting > 0) {
      counts = '$working 工作中 · $waiting 等待';
    } else {
      counts = '$working 工作中';
    }
  } else if (paused > 0) {
    counts = activeMembers > 0
        ? '$paused 已暂停 · $activeMembers 成员'
        : '$paused 已暂停';
  } else if (coordPaused) {
    counts = activeMembers > 0
        ? '主控已暂停 · $activeMembers 成员'
        : '主控已暂停 · $msgCount 条消息';
  } else if (activeMembers > 0 && msgCount > 0) {
    counts = '$activeMembers 成员 · $msgCount 条消息';
  } else if (activeMembers > 0) {
    counts = '$activeMembers 成员';
  } else if (snapshot.members.isNotEmpty && msgCount > 0) {
    counts = '${snapshot.members.length} 成员 · $msgCount 条消息';
  } else {
    counts = '$msgCount 条消息';
  }

  String? warning;
  if (snapshot.coordinatorBlock case final block?) {
    warning = block.isQuota ? '额度受限' : '需登录';
  } else if (snapshot.stallAlert != null) {
    warning = '停滞';
  } else if (snapshot.failedActiveCount > 0) {
    warning = snapshot.hasQuotaFailure
        ? '额度告警'
        : '${snapshot.failedActiveCount} 异常';
  }

  return _DockHeaderSummary(
    visible: true,
    title: title,
    counts: counts,
    warning: warning,
  );
}

/// Swarm-inspired, high-density Orchestrator board dock sitting directly above
/// the composer.
///
/// Mirrors [TodoDock]'s visual grammar ([OpticalHoverRim.card],
/// [DockBar.innerHeight], [DockBar.fontSize], [DockRadius.pill] /
/// [DockRadius.card], [AnimatedSize], [AnimatedSwitcher], and [Expando]
/// per-session open memory) while expanding into a bounded 3-tab panel
/// (`总览` / `消息板` / `关系图`).
class OrchestratorBoardDock extends StatefulWidget {
  const OrchestratorBoardDock({
    super.key,
    required this.runtime,
    this.stateKey,
    this.onOpenMember,
    this.onStopAll,
  });

  final OrchestratorRuntime? runtime;
  final Object? stateKey;
  final ValueChanged<OrchestratorMemberView>? onOpenMember;
  final VoidCallback? onStopAll;

  /// Bounded expanded body height so the dock never hijacks the chat viewport.
  static const double maxExpandedHeight = 340.0;

  @visibleForTesting
  static Widget debugBuildNameActivityRow({
    required Widget name,
    required Widget dot,
    required Widget activity,
  }) => _OverviewNameActivityRow(children: [name, dot, activity]);

  @override
  State<OrchestratorBoardDock> createState() => _OrchestratorBoardDockState();
}

class _OrchestratorBoardDockState extends State<OrchestratorBoardDock> {
  late bool _open;
  late bool _cardBodyActive;
  _BoardDockTab _activeTab = _BoardDockTab.overview;
  OrchestratorSnapshot _snapshot = OrchestratorSnapshot.empty;
  _DockHeaderSummary _headerSummary = _DockHeaderSummary.hidden;
  int _lastStructureRevision = -1;
  bool _lastCoordinatorStreaming = false;
  Widget? _cachedChild;
  Brightness? _cachedBrightness;

  bool _savedOpenFor(Object? key) =>
      key == null ? false : (_rememberedOpen[key] ?? false);

  @override
  void initState() {
    super.initState();
    _open = _savedOpenFor(widget.stateKey);
    _cardBodyActive = _open;
    _attachRuntime(widget.runtime);
  }

  void _attachRuntime(OrchestratorRuntime? runtime) {
    runtime?.addListener(_onRuntimeChanged);
    _snapshot = runtime?.snapshot ?? OrchestratorSnapshot.empty;
    _headerSummary = _computeHeaderSummary(
      runtime == null ? null : _snapshot,
      enabled: runtime?.isEnabled ?? false,
    );
    _lastStructureRevision = runtime?.structureRevision ?? -1;
    _lastCoordinatorStreaming = runtime?.host.isCoordinatorWorking() ?? false;
  }

  void _onRuntimeChanged() {
    if (!mounted) return;
    final runtime = widget.runtime;
    if (runtime == null) return;
    final nextSnapshot = runtime.snapshot;
    final nextSummary = _computeHeaderSummary(
      nextSnapshot,
      enabled: runtime.isEnabled,
    );
    final nextStructureRev = runtime.structureRevision;
    final nextCoordStreaming = runtime.host.isCoordinatorWorking();

    // When fully collapsed and offstage, skip rebuilds unless the compact
    // header summary (visibility, title, counts, or warning) actually changed.
    if (!_open && !_cardBodyActive) {
      if (nextSummary == _headerSummary) {
        _snapshot = nextSnapshot;
        _lastStructureRevision = nextStructureRev;
        _lastCoordinatorStreaming = nextCoordStreaming;
        return;
      }
      setState(() {
        _snapshot = nextSnapshot;
        _headerSummary = nextSummary;
        _lastStructureRevision = nextStructureRev;
        _lastCoordinatorStreaming = nextCoordStreaming;
        _cachedChild = null;
      });
      return;
    }

    // Board feed and graph tabs never render live `currentActivity` or
    // `stepsCount` ticks; skip full dock rebuilds when only non-structural
    // live ticks fire while viewing those tabs.
    if (_activeTab != _BoardDockTab.overview &&
        nextStructureRev == _lastStructureRevision &&
        nextCoordStreaming == _lastCoordinatorStreaming &&
        nextSummary == _headerSummary) {
      _snapshot = nextSnapshot;
      return;
    }

    setState(() {
      _snapshot = nextSnapshot;
      _headerSummary = nextSummary;
      _lastStructureRevision = nextStructureRev;
      _lastCoordinatorStreaming = nextCoordStreaming;
      _cachedChild = null;
    });
  }

  void _refreshSnapshot() {
    if (!mounted) return;
    final runtime = widget.runtime;
    if (runtime == null) return;
    final nextSnapshot = runtime.snapshot;
    final nextSummary = _computeHeaderSummary(
      nextSnapshot,
      enabled: runtime.isEnabled,
    );
    final nextStructureRev = runtime.structureRevision;
    final nextCoordStreaming = runtime.host.isCoordinatorWorking();
    if ((identical(nextSnapshot, _snapshot) || nextSnapshot == _snapshot) &&
        nextSummary == _headerSummary &&
        nextStructureRev == _lastStructureRevision &&
        nextCoordStreaming == _lastCoordinatorStreaming) {
      return;
    }
    setState(() {
      _snapshot = nextSnapshot;
      _headerSummary = nextSummary;
      _lastStructureRevision = nextStructureRev;
      _lastCoordinatorStreaming = nextCoordStreaming;
      _cachedChild = null;
    });
  }

  void _onCardBodyActiveChanged(bool active) {
    _cardBodyActive = active;
  }

  void _onCardActiveTabChanged(_BoardDockTab tab) {
    _activeTab = tab;
  }

  @override
  void didUpdateWidget(covariant OrchestratorBoardDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime?.removeListener(_onRuntimeChanged);
      _attachRuntime(widget.runtime);
      _cachedChild = null;
    }
    if (!identical(oldWidget.stateKey, widget.stateKey)) {
      _open = _savedOpenFor(widget.stateKey);
      _cardBodyActive = _open;
      _activeTab = _BoardDockTab.overview;
      _cachedChild = null;
    }
    if (oldWidget.onOpenMember != widget.onOpenMember ||
        oldWidget.onStopAll != widget.onStopAll) {
      _cachedChild = null;
    }
  }

  @override
  void dispose() {
    widget.runtime?.removeListener(_onRuntimeChanged);
    super.dispose();
  }

  void _toggle() {
    final nextOpen = !_open;
    final runtime = widget.runtime;
    final latestSnapshot = runtime?.snapshot ?? OrchestratorSnapshot.empty;
    final latestSummary = _computeHeaderSummary(
      runtime == null ? null : latestSnapshot,
      enabled: runtime?.isEnabled ?? false,
    );
    setState(() {
      _open = nextOpen;
      if (nextOpen) {
        _cardBodyActive = true;
      }
      _snapshot = latestSnapshot;
      _headerSummary = latestSummary;
      _lastStructureRevision = runtime?.structureRevision ?? -1;
      _lastCoordinatorStreaming = runtime?.host.isCoordinatorWorking() ?? false;
      if (widget.stateKey case final key?) {
        _rememberedOpen[key] = _open;
      }
      _cachedChild = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    if (_cachedBrightness != brightness) {
      _cachedBrightness = brightness;
      _cachedChild = null;
    }
    final cached = _cachedChild;
    if (cached != null) return cached;

    final runtime = widget.runtime;
    if (runtime != null) {
      _snapshot = runtime.snapshot;
      _headerSummary = _computeHeaderSummary(
        _snapshot,
        enabled: runtime.isEnabled,
      );
      _lastStructureRevision = runtime.structureRevision;
      _lastCoordinatorStreaming = runtime.host.isCoordinatorWorking();
    } else {
      _snapshot = OrchestratorSnapshot.empty;
      _headerSummary = _DockHeaderSummary.hidden;
      _lastStructureRevision = -1;
      _lastCoordinatorStreaming = false;
    }
    final visible = runtime != null && _headerSummary.visible;
    return _cachedChild = _wrapVisibility(
      shown: visible,
      child: visible
          ? _OrchestratorBoardCard(
              key: ValueKey(widget.stateKey ?? runtime),
              runtime: runtime,
              snapshot: _snapshot,
              headerSummary: _headerSummary,
              open: _open,
              onToggle: _toggle,
              onBodyActiveChanged: _onCardBodyActiveChanged,
              onActiveTabChanged: _onCardActiveTabChanged,
              onRefreshSnapshot: _refreshSnapshot,
              onOpenMember: widget.onOpenMember,
              onStopAll: widget.onStopAll,
            )
          : null,
    );
  }

  Widget _wrapVisibility({required bool shown, required Widget? child}) {
    if (!shown || child == null) {
      return const SizedBox(
        width: double.infinity,
        key: ValueKey('orchestrator-board-dock-none'),
      );
    }
    return Padding(
      key: const ValueKey('orchestrator-board-dock'),
      padding: const EdgeInsets.only(bottom: 8),
      child: child,
    );
  }
}

class _OrchestratorBoardCard extends StatefulWidget {
  const _OrchestratorBoardCard({
    super.key,
    required this.runtime,
    required this.snapshot,
    required this.headerSummary,
    required this.open,
    required this.onToggle,
    required this.onBodyActiveChanged,
    required this.onActiveTabChanged,
    required this.onRefreshSnapshot,
    this.onOpenMember,
    this.onStopAll,
  });

  final OrchestratorRuntime runtime;
  final OrchestratorSnapshot snapshot;
  final _DockHeaderSummary headerSummary;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<bool> onBodyActiveChanged;
  final ValueChanged<_BoardDockTab> onActiveTabChanged;
  final VoidCallback onRefreshSnapshot;
  final ValueChanged<OrchestratorMemberView>? onOpenMember;
  final VoidCallback? onStopAll;

  @override
  State<_OrchestratorBoardCard> createState() => _OrchestratorBoardCardState();
}

class _OrchestratorBoardCardState extends State<_OrchestratorBoardCard> {
  static const _headerHeight = DockBar.innerHeight;
  static const _expandedHeaderHeight = 34.0;
  static const _collapsedRadius = DockRadius.pill;
  static const _expandedRadius = DockRadius.card;
  static const _overviewShrinkWrapThreshold = 10;
  static const _overviewCacheExtent = 220.0;
  static const _titleStyle = TextStyle(
    fontSize: DockBar.fontSize,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  static const _memberRowStrut = StrutStyle(
    fontSize: DockBar.fontSize,
    height: 1.35,
    forceStrutHeight: true,
  );
  static final RegExp _leadingPostNoisePattern = RegExp(
    r'^(?:(?:@[\p{L}\p{N}_-]+|\[(?:done|brief|close|更正)\])[\s,:：，。!！-]*)+',
    unicode: true,
    caseSensitive: false,
  );
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static const String _workersControlKey = '__workers__';
  static const String _coordinatorControlKey = '__coordinator__';

  late bool _hasBeenOpened = widget.open;
  late OrchestratorSnapshot _bodySnapshot = widget.snapshot;
  Widget? _lastExpandedChild;

  _BoardDockTab _activeTab = _BoardDockTab.overview;
  bool _showKilled = false;
  final Set<String> _pendingControls = <String>{};
  String? _controlError;
  Timer? _controlErrorTimer;

  // Incremental cache of latest cleaned board-post preview per member.
  List<OrchestratorBoardMessage>? _latestPostMessagesRef;
  int _latestPostCount = 0;
  OrchestratorBoardMessage? _latestPostFirstMsg;
  OrchestratorBoardMessage? _latestPostLastMsg;
  final Map<String, String> _latestPostByMember = <String, String>{};

  // Cached Overview tab partition (`liveOrdered`, `killed`, `alerts`, and
  // O(1) key->index maps for SliverChildBuilderDelegate.findChildIndexCallback).
  List<OrchestratorMemberView>? _partitionMembersRef;
  OrchestratorStallAlert? _partitionStallAlert;
  _OverviewPartition? _overviewPartition;

  // Stable members list reference passed to `OrchestratorBoardFeed`, updated
  // only when member visual metadata (name/agent/model/effort) changes.
  List<OrchestratorMemberView> _feedMembersRef = const [];

  void _resetDerivedCaches() {
    _latestPostMessagesRef = null;
    _latestPostCount = 0;
    _latestPostFirstMsg = null;
    _latestPostLastMsg = null;
    _latestPostByMember.clear();
    _partitionMembersRef = null;
    _partitionStallAlert = null;
    _overviewPartition = null;
    _feedMembersRef = const [];
    _memberModelLabelCache.clear();
    _lastExpandedChild = null;
  }

  @override
  void didUpdateWidget(covariant _OrchestratorBoardCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      _resetDerivedCaches();
      _bodySnapshot = widget.snapshot;
    }
    if (widget.open) {
      _hasBeenOpened = true;
      _bodySnapshot = widget.snapshot;
    }
    if (widget.open != oldWidget.open) {
      widget.onBodyActiveChanged(widget.open);
    }
  }

  void _selectTab(_BoardDockTab tab) {
    if (_activeTab == tab) return;
    widget.onActiveTabChanged(tab);
    setState(() {
      _activeTab = tab;
      _bodySnapshot = widget.runtime.snapshot;
    });
    widget.onRefreshSnapshot();
  }

  List<OrchestratorMemberView> _stableFeedMembers(
    List<OrchestratorMemberView> members,
  ) {
    final prev = _feedMembersRef;
    if (identical(prev, members)) return prev;
    if (prev.length == members.length) {
      var metaEqual = true;
      for (var i = 0; i < members.length; i++) {
        final a = prev[i];
        final b = members[i];
        if (a.name != b.name ||
            a.agent != b.agent ||
            a.model != b.model ||
            a.effort != b.effort) {
          metaEqual = false;
          break;
        }
      }
      if (metaEqual) return prev;
    }
    _feedMembersRef = members;
    return members;
  }

  @override
  void dispose() {
    _controlErrorTimer?.cancel();
    super.dispose();
  }

  String _memberControlKey(String name) => name.trim().toLowerCase();

  void _showControlError(String message) {
    final cleaned = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty || !mounted) return;
    _controlErrorTimer?.cancel();
    setState(() => _controlError = cleaned);
    _controlErrorTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      setState(() => _controlError = null);
    });
  }

  void _clearControlError() {
    _controlErrorTimer?.cancel();
    _controlErrorTimer = null;
    if (_controlError != null && mounted) {
      setState(() => _controlError = null);
    }
  }

  Future<void> _runControl(
    String controlKey,
    Future<Object?> Function() action,
  ) async {
    if (_pendingControls.contains(controlKey)) return;
    _controlErrorTimer?.cancel();
    _controlErrorTimer = null;
    setState(() {
      _pendingControls.add(controlKey);
      _controlError = null;
    });
    try {
      await action();
    } on OrchestratorGateException catch (e) {
      if (!mounted) return;
      _showControlError(e.message);
    } on Object catch (e) {
      if (!mounted) return;
      _showControlError(e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _pendingControls.remove(controlKey);
          if (widget.open) {
            _bodySnapshot = widget.runtime.snapshot;
          }
        });
        widget.onRefreshSnapshot();
      } else {
        _pendingControls.remove(controlKey);
      }
    }
  }

  void _openMember(BuildContext context, OrchestratorMemberView member) {
    if (widget.onOpenMember case final cb?) {
      cb(member);
      return;
    }
    final sid = member.sessionId?.trim();
    final target = (sid != null && sid.isNotEmpty) ? sid : member.name;
    SessionLinks.of(context)?.open(target);
  }

  void _openByName(BuildContext context, String name) {
    final match = widget.runtime.snapshot.memberByNameOrSession(name);
    if (match != null) {
      _openMember(context, match);
      return;
    }
    if (!isOrchestratorCoordinatorName(name) &&
        !isOrchestratorSystemName(name)) {
      SessionLinks.of(context)?.open(name);
    }
  }

  Future<void> _handlePauseWorkers() async {
    if (widget.onStopAll case final cb?) {
      cb();
      return;
    }
    await _runControl(_workersControlKey, () => widget.runtime.pauseWorkers());
  }

  Future<void> _handleResumeWorkers() async {
    await _runControl(_workersControlKey, () => widget.runtime.resumeWorkers());
  }

  Future<void> _handlePauseCoordinator() async {
    await _runControl(
      _coordinatorControlKey,
      () => widget.runtime.pauseMember(orchestratorCoordinatorName),
    );
  }

  Future<void> _handleResumeCoordinator() async {
    await _runControl(
      _coordinatorControlKey,
      () => widget.runtime.resumeMember(orchestratorCoordinatorName),
    );
  }

  Future<void> _handlePauseMember(String name) async {
    await _runControl(
      _memberControlKey(name),
      () => widget.runtime.pauseMember(name),
    );
  }

  Future<void> _handleResumeMember(String name) async {
    await _runControl(
      _memberControlKey(name),
      () => widget.runtime.resumeMember(name),
    );
  }

  // Lightweight cache for formatted `(agent, model, effort, agentLabel)` ->
  // `(kernelId, modelLabel)` so member row builds during Overview scrolling
  // avoid repeating regex-based model prefix stripping.
  final Map<
    (String, String, String, String),
    ({String? kernelId, String label})
  >
  _memberModelLabelCache =
      <(String, String, String, String), ({String? kernelId, String label})>{};

  ({String? kernelId, String label}) _memberDisplayMeta(
    OrchestratorMemberView member,
  ) {
    final key = (member.agent, member.model, member.effort, member.agentLabel);
    final cached = _memberModelLabelCache[key];
    if (cached != null) return cached;
    if (_memberModelLabelCache.length >= 256) {
      _memberModelLabelCache.remove(_memberModelLabelCache.keys.first);
    }
    final modelText = formatOrchestratorModelAndEffort(
      member.model,
      member.effort,
    );
    final result = (
      kernelId: resolveOrchestratorKernelId(
        agent: member.agent,
        model: member.model,
      ),
      label: modelText.isNotEmpty ? modelText : member.agentLabel,
    );
    _memberModelLabelCache[key] = result;
    return result;
  }

  String _collapseWhitespace(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!trimmed.contains('\n') &&
        !trimmed.contains('\r') &&
        !trimmed.contains('\t') &&
        !trimmed.contains('  ')) {
      return trimmed;
    }
    return trimmed.replaceAll(_whitespacePattern, ' ');
  }

  String _cleanBoardPostSummary(String raw) {
    final preview = extractMessagePreview(raw);
    if (preview.isEmpty) return '';
    return preview.replaceFirst(_leadingPostNoisePattern, '').trim();
  }

  Map<String, String> _getLatestPostByMember(
    List<OrchestratorBoardMessage> messages,
  ) {
    if (identical(_latestPostMessagesRef, messages)) {
      return _latestPostByMember;
    }
    final isAppendOnly =
        _latestPostCount > 0 &&
        messages.length >= _latestPostCount &&
        identical(messages[0], _latestPostFirstMsg) &&
        identical(messages[_latestPostCount - 1], _latestPostLastMsg);

    if (isAppendOnly) {
      for (var i = _latestPostCount; i < messages.length; i++) {
        final msg = messages[i];
        final key = msg.from.toLowerCase();
        final cleaned = _cleanBoardPostSummary(msg.text);
        if (cleaned.isNotEmpty) {
          _latestPostByMember[key] = cleaned;
        } else if (msg.isDone) {
          _latestPostByMember.remove(key);
        }
      }
      _latestPostMessagesRef = messages;
      _latestPostCount = messages.length;
      _latestPostLastMsg = messages.last;
      return _latestPostByMember;
    }

    // Cold load or reset: walk backwards so each member's regex runs once on
    // its latest meaningful post instead of every historical message.
    _latestPostByMember.clear();
    final resolved = <String>{};
    for (var i = messages.length - 1; i >= 0; i--) {
      final msg = messages[i];
      final key = msg.from.toLowerCase();
      if (resolved.contains(key)) continue;
      final cleaned = _cleanBoardPostSummary(msg.text);
      if (cleaned.isNotEmpty) {
        _latestPostByMember[key] = cleaned;
        resolved.add(key);
      } else if (msg.isDone) {
        resolved.add(key);
      }
    }
    _latestPostMessagesRef = messages;
    _latestPostCount = messages.length;
    _latestPostFirstMsg = messages.isEmpty ? null : messages.first;
    _latestPostLastMsg = messages.isEmpty ? null : messages.last;
    return _latestPostByMember;
  }

  _OverviewPartition _getOverviewPartition(OrchestratorSnapshot snapshot) {
    final cached = _overviewPartition;
    if (cached != null &&
        identical(_partitionMembersRef, snapshot.members) &&
        _partitionStallAlert == snapshot.stallAlert) {
      return cached;
    }

    final working = <OrchestratorMemberView>[];
    final waitingOrStopped = <OrchestratorMemberView>[];
    final killed = <OrchestratorMemberView>[];
    final alerts = <_AlertEntry>[];

    if (snapshot.stallAlert case final stall?) {
      final target = stall.targetName?.trim();
      final prefix = (target != null && target.isNotEmpty)
          ? '停滞 ($target)'
          : '停滞';
      alerts.add(_AlertEntry(text: '$prefix：${stall.reason}', isSevere: false));
    }

    for (final m in snapshot.members) {
      if (m.status == OrchestratorLiveStatus.killed) {
        killed.add(m);
      } else {
        final failure = m.failure?.trim();
        if (failure != null && failure.isNotEmpty) {
          final tag = m.failureIsQuota ? '额度受限' : '错误';
          alerts.add(
            _AlertEntry(
              text: '${m.name} $tag：$failure',
              isSevere: !m.failureIsQuota,
            ),
          );
        }
        if (m.status == OrchestratorLiveStatus.working && !m.paused) {
          working.add(m);
        } else {
          waitingOrStopped.add(m);
        }
      }
    }

    final liveOrdered = <OrchestratorMemberView>[
      ...working,
      ...waitingOrStopped,
    ];
    final liveKeyToIndex = <Key, int>{
      for (var i = 0; i < liveOrdered.length; i++)
        ValueKey('orchestrator-member-slot-${liveOrdered[i].name}'): i,
    };
    final killedKeyToIndex = <Key, int>{
      for (var i = 0; i < killed.length; i++)
        ValueKey('orchestrator-member-slot-${killed[i].name}'): i,
    };

    final built = _OverviewPartition(
      liveOrdered: liveOrdered,
      killed: killed,
      alerts: alerts,
      liveKeyToIndex: liveKeyToIndex,
      killedKeyToIndex: killedKeyToIndex,
    );
    _partitionMembersRef = snapshot.members;
    _partitionStallAlert = snapshot.stallAlert;
    _overviewPartition = built;
    return built;
  }

  String _memberActivitySummary(
    OrchestratorMemberView m,
    Map<String, String> latestPostByMember,
  ) {
    if (m.paused && m.status != OrchestratorLiveStatus.killed) {
      final failure = m.failure == null ? '' : _collapseWhitespace(m.failure!);
      if (failure.isNotEmpty) {
        return '已暂停 · $failure';
      }
      return '已暂停';
    }
    if (m.failure case final rawFailure? when rawFailure.trim().isNotEmpty) {
      return _collapseWhitespace(rawFailure);
    }
    final activity = _collapseWhitespace(m.currentActivity);
    if (activity.isNotEmpty) return activity;
    final latestPost = latestPostByMember[m.name.toLowerCase()];
    if (latestPost != null && latestPost.isNotEmpty) return latestPost;
    if (m.taskDone && m.status != OrchestratorLiveStatus.killed) {
      return m.merged ? '已完成 · 已合并' : '已完成';
    }
    return switch (m.status) {
      OrchestratorLiveStatus.working => '工作中',
      OrchestratorLiveStatus.waiting => '等待中',
      OrchestratorLiveStatus.stopped => '已休眠',
      OrchestratorLiveStatus.killed => '已终止',
    };
  }

  String _memberCounters(OrchestratorMemberView m) {
    final parts = <String>[];
    if (m.stepsCount > 0) parts.add('${m.stepsCount} 步');
    if (m.postsCount > 0) parts.add('${m.postsCount} 帖');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.headerSummary;
    final isCollapsed = !widget.open;
    final Widget? expandedChild;
    if (!_hasBeenOpened) {
      expandedChild = null;
    } else if (isCollapsed && _lastExpandedChild != null) {
      expandedChild = _lastExpandedChild;
    } else {
      expandedChild = ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: OrchestratorBoardDock.maxExpandedHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Divider(
              height: 0.5,
              thickness: 0.5,
              color: AppColors.partBorder.withValues(alpha: 0.38),
            ),
            if (_controlError != null) _buildControlErrorStrip(),
            Flexible(child: _buildActiveTabBody(context, _bodySnapshot)),
          ],
        ),
      );
      _lastExpandedChild = expandedChild;
    }

    final radius = BorderRadius.circular(
      isCollapsed ? _collapsedRadius : _expandedRadius,
    );
    return OpticalHoverRim.card(
      borderRadius: radius,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      showInnerTopHighlight: true,
      enabled: true,
      clipBehavior: Clip.antiAlias,
      fallbackDecoration: BoxDecoration(
        color: AppColors.bubbleFill,
        borderRadius: radius,
        border: Border.all(color: AppColors.bubbleBorder()),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(
            context,
            snapshot: _bodySnapshot,
            title: header.title,
            counts: header.counts,
            warning: header.warning,
          ),
          if (_hasBeenOpened && expandedChild != null)
            Offstage(
              offstage: isCollapsed,
              child: TickerMode(
                enabled: !isCollapsed,
                child: ExcludeFocus(
                  excluding: isCollapsed,
                  child: expandedChild,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildControlErrorStrip() {
    final error = _controlError;
    if (error == null || error.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('orchestrator-control-error'),
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 2),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
      decoration: BoxDecoration(
        color: AppColors.removed.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: AppColors.removed.withValues(alpha: 0.35),
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          Icon(Codicons.error, size: 12, color: AppColors.removed),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              error,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.textPrimary, fontSize: 11),
            ),
          ),
          const SizedBox(width: 4),
          HoverBuilder(
            cursor: SystemMouseCursors.click,
            builder: (context, hovered) => GestureDetector(
              key: const ValueKey('orchestrator-control-error-dismiss'),
              behavior: HitTestBehavior.opaque,
              onTap: _clearControlError,
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Codicons.close,
                  size: 11,
                  color: hovered ? AppColors.textPrimary : AppColors.textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required OrchestratorSnapshot snapshot,
    required String title,
    required String counts,
    required String? warning,
  }) {
    if (!widget.open) {
      return HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Semantics(
          button: true,
          label: '展开编排协作面板',
          child: GestureDetector(
            key: const ValueKey('orchestrator-board-dock-header'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onToggle,
            child: OpticalControlSurface(
              tier: OpticalControlTier.row,
              hovered: hovered,
              enableHoverRim: false,
              showSelectedOutline: false,
              height: _headerHeight,
              padding: const EdgeInsets.only(left: 11, right: 12),
              borderRadius: BorderRadius.zero,
              fallbackDecoration: hovered
                  ? BoxDecoration(color: AppColors.bubbleHover)
                  : null,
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
                      title,
                      key: const ValueKey('orchestrator-board-dock-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _titleStyle.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (warning != null) ...[
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      key: const ValueKey('orchestrator-board-dock-warning'),
                      children: [
                        Icon(
                          Codicons.warning,
                          size: 12,
                          color: AppColors.caution,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          warning,
                          style: TextStyle(
                            color: AppColors.caution,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(width: 8),
                  Text(
                    counts,
                    key: const ValueKey('orchestrator-board-dock-counts'),
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Codicons.chevronUp,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final activeCount = snapshot.activeMemberCount;
    final msgCount = snapshot.messages.length;
    final edgeCount = snapshot.edges.length;
    final hasRunningWorkers = snapshot.hasRunningUnpausedWorkers;
    final hasPausedWorkers = snapshot.pausedCount > 0;
    final showCoordControl =
        snapshot.coordinatorPaused ||
        (!snapshot.closed && (hasRunningWorkers || activeCount > 0));
    final coordPending = _pendingControls.contains(_coordinatorControlKey);
    final workersPending = _pendingControls.contains(_workersControlKey);

    Widget buildTitleChip(double maxWidth) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Semantics(
          button: true,
          label: '收起编排协作面板',
          child: GestureDetector(
            key: const ValueKey('orchestrator-board-dock-header'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onToggle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Codicons.typeHierarchySub,
                  size: 13.5,
                  color: hovered ? AppColors.textPrimary : AppColors.textMuted,
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Text(
                    title,
                    key: const ValueKey('orchestrator-board-dock-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _titleStyle.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    Widget buildCoordButton({required bool compact}) => Padding(
      padding: const EdgeInsets.only(right: 4),
      child: _CompactActionButton(
        key: ValueKey(
          snapshot.coordinatorPaused
              ? 'orchestrator-coordinator-resume'
              : 'orchestrator-coordinator-pause',
        ),
        icon: snapshot.coordinatorPaused
            ? Codicons.debugStart
            : Codicons.debugPause,
        label: compact ? null : (snapshot.coordinatorPaused ? '恢复主控' : '暂停主控'),
        tooltip: snapshot.coordinatorPaused ? '恢复主控对话' : '暂停主控对话',
        accentColor: snapshot.coordinatorPaused
            ? AppColors.added
            : AppColors.caution,
        pending: coordPending,
        onTap: snapshot.coordinatorPaused
            ? _handleResumeCoordinator
            : _handlePauseCoordinator,
      ),
    );

    Widget buildWorkersButton({required bool compact}) => Padding(
      padding: const EdgeInsets.only(right: 4),
      child: hasRunningWorkers
          ? _CompactActionButton(
              key: const ValueKey('orchestrator-dock-pause-all'),
              icon: Codicons.debugPause,
              label: compact ? null : '暂停全部',
              tooltip: '暂停全部工作节点',
              accentColor: AppColors.caution,
              pending: workersPending,
              onTap: _handlePauseWorkers,
            )
          : _CompactActionButton(
              key: const ValueKey('orchestrator-dock-resume-all'),
              icon: Codicons.debugStart,
              label: compact ? null : '恢复全部',
              tooltip: '恢复已暂停工作节点',
              accentColor: AppColors.added,
              pending: workersPending,
              onTap: _handleResumeWorkers,
            ),
    );

    return SizedBox(
      height: _expandedHeaderHeight,
      child: Padding(
        padding: const EdgeInsets.only(left: 11, right: 10),
        child: GiveWayRow(
          children: [
            GiveWay(
              buildTitleChip(140),
              priority: 3,
              compact: buildTitleChip(64),
            ),
            GiveWay(
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: _TabPill(
                  key: const ValueKey('orchestrator-tab-overview'),
                  label: '总览',
                  count: activeCount > 0
                      ? activeCount
                      : snapshot.members.length,
                  selected: _activeTab == _BoardDockTab.overview,
                  onTap: () => _selectTab(_BoardDockTab.overview),
                ),
              ),
            ),
            GiveWay(
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: _TabPill(
                  key: const ValueKey('orchestrator-tab-board'),
                  label: '消息板',
                  count: msgCount,
                  selected: _activeTab == _BoardDockTab.board,
                  onTap: () => _selectTab(_BoardDockTab.board),
                ),
              ),
            ),
            GiveWay(
              _TabPill(
                key: const ValueKey('orchestrator-tab-graph'),
                label: '关系图',
                count: edgeCount > 0 ? edgeCount : null,
                selected: _activeTab == _BoardDockTab.graph,
                onTap: () => _selectTab(_BoardDockTab.graph),
              ),
            ),
            GiveWay.fill(
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggle,
                child: const SizedBox(height: _expandedHeaderHeight),
              ),
            ),
            if (warning != null)
              GiveWay(
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    key: const ValueKey('orchestrator-board-dock-warning'),
                    children: [
                      Icon(
                        Codicons.warning,
                        size: 12,
                        color: AppColors.caution,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        warning,
                        style: TextStyle(
                          color: AppColors.caution,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (showCoordControl)
              GiveWay(
                buildCoordButton(compact: false),
                priority: 0,
                compact: buildCoordButton(compact: true),
              ),
            if (hasRunningWorkers || hasPausedWorkers)
              GiveWay(
                buildWorkersButton(compact: false),
                priority: 2,
                compact: buildWorkersButton(compact: true),
              ),
            GiveWay(
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onToggle,
                  child: Text(
                    counts,
                    key: const ValueKey('orchestrator-board-dock-counts'),
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              priority: 1,
            ),
            GiveWay(
              HoverBuilder(
                cursor: SystemMouseCursors.click,
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onToggle,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Codicons.chevronDown,
                      size: 14,
                      color: hovered
                          ? AppColors.textPrimary
                          : AppColors.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveTabBody(
    BuildContext context,
    OrchestratorSnapshot snapshot,
  ) {
    final coordDefaults = widget.runtime.host.coordinatorDefaults();
    return switch (_activeTab) {
      _BoardDockTab.overview => _buildOverviewTab(context, snapshot),
      _BoardDockTab.board => OrchestratorBoardFeed(
        key: const ValueKey('orchestrator-board-feed-view'),
        messages: snapshot.messages,
        members: _stableFeedMembers(snapshot.members),
        onOpenSender: (name) => _openByName(context, name),
        coordinatorAgent: coordDefaults?.agentId,
        coordinatorModel: coordDefaults?.modelId,
        coordinatorEffort: coordDefaults?.effort,
      ),
      _BoardDockTab.graph => OrchestratorGraphView(
        key: const ValueKey('orchestrator-graph-tab-view'),
        snapshot: snapshot,
        onTapNode: (name) => _openByName(context, name),
        coordinatorAgent: coordDefaults?.agentId,
        coordinatorModel: coordDefaults?.modelId,
        coordinatorEffort: coordDefaults?.effort,
        coordinatorStreaming: widget.runtime.host.isCoordinatorWorking(),
      ),
    };
  }

  Widget _buildOverviewTab(
    BuildContext context,
    OrchestratorSnapshot snapshot,
  ) {
    final latestPostByMember = _getLatestPostByMember(snapshot.messages);
    final partition = _getOverviewPartition(snapshot);
    final liveOrdered = partition.liveOrdered;
    final killed = partition.killed;
    final alerts = partition.alerts;

    final visibleRows =
        liveOrdered.length +
        (_showKilled ? killed.length : 0) +
        (alerts.isNotEmpty ? alerts.length : 0) +
        (snapshot.coordinatorPaused ? 1 : 0) +
        (killed.isNotEmpty ? 1 : 0);
    final shrinkWrap = visibleRows <= _overviewShrinkWrapThreshold;
    final textScaler = MediaQuery.textScalerOf(context);
    final rowHeight = math.max(
      29.0,
      textScaler.scale(DockBar.fontSize) * 1.35 + 10.0,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final rowWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 540.0;
        return CustomScrollView(
          key: const ValueKey('orchestrator-overview-scroll'),
          shrinkWrap: shrinkWrap,
          scrollCacheExtent: const ScrollCacheExtent.pixels(
            _overviewCacheExtent,
          ),
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 3)),
            if (alerts.isNotEmpty)
              SliverToBoxAdapter(child: _buildAlertStrip(alerts)),
            if (snapshot.coordinatorPaused)
              SliverToBoxAdapter(child: _buildCoordinatorPausedStrip()),
            if (liveOrdered.isEmpty &&
                killed.isEmpty &&
                !snapshot.coordinatorPaused)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  child: Text(
                    '暂无已派发成员',
                    style: TextStyle(color: AppColors.textFaint, fontSize: 12),
                  ),
                ),
              ),
            if (liveOrdered.isNotEmpty)
              SliverFixedExtentList(
                itemExtent: rowHeight,
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _buildMemberRow(
                    context,
                    liveOrdered[index],
                    latestPostByMember,
                    rowWidth: rowWidth,
                  ),
                  childCount: liveOrdered.length,
                  findChildIndexCallback: (key) =>
                      partition.liveKeyToIndex[key],
                  addAutomaticKeepAlives: false,
                  addRepaintBoundaries: true,
                ),
              ),
            if (killed.isNotEmpty)
              SliverToBoxAdapter(child: _buildKilledToggle(killed.length)),
            if (killed.isNotEmpty && _showKilled)
              SliverFixedExtentList(
                itemExtent: rowHeight,
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _buildMemberRow(
                    context,
                    killed[index],
                    latestPostByMember,
                    rowWidth: rowWidth,
                  ),
                  childCount: killed.length,
                  findChildIndexCallback: (key) =>
                      partition.killedKeyToIndex[key],
                  addAutomaticKeepAlives: false,
                  addRepaintBoundaries: true,
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 6)),
          ],
        );
      },
    );
  }

  Widget _buildCoordinatorPausedStrip() {
    final coordDefaults = widget.runtime.host.coordinatorDefaults();
    final coordKernelId = resolveOrchestratorKernelId(
      agent: coordDefaults?.agentId,
      model: coordDefaults?.modelId,
    );
    final coordModel = formatOrchestratorModelAndEffort(
      coordDefaults?.modelId ?? '',
      coordDefaults?.effort ?? '',
    );
    return Container(
      key: const ValueKey('orchestrator-coordinator-paused-row'),
      margin: const EdgeInsets.fromLTRB(10, 3, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
      decoration: BoxDecoration(
        color: AppColors.caution.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: AppColors.caution.withValues(alpha: 0.30),
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 14,
            child: Center(
              child: Icon(
                Codicons.debugPause,
                size: 13,
                color: AppColors.caution,
              ),
            ),
          ),
          const SizedBox(width: 6),
          ChatKernelAvatar(
            kernelId: coordKernelId,
            outbound: true,
            size: 13,
            tooltip: coordModel.isNotEmpty
                ? coordModel
                : orchestratorCoordinatorName,
          ),
          const SizedBox(width: 7),
          Text(
            orchestratorCoordinatorName,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: DockBar.fontSize,
              fontWeight: FontWeight.w500,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 5, right: 4),
            child: Text(
              '·',
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: DockBar.fontSize,
              ),
            ),
          ),
          Expanded(
            child: Text(
              '已暂停',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.caution,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (coordModel.isNotEmpty) ...[
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 136),
              child: Text(
                coordModel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFonts.uiCodeStyle(10.5).copyWith(
                  color: AppColors.textFaint,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          _CompactActionButton(
            key: const ValueKey('orchestrator-coordinator-resume-inline'),
            icon: Codicons.debugStart,
            label: '恢复',
            tooltip: '恢复主控对话',
            accentColor: AppColors.added,
            pending: _pendingControls.contains(_coordinatorControlKey),
            onTap: _handleResumeCoordinator,
          ),
        ],
      ),
    );
  }

  Widget _buildAlertStrip(List<_AlertEntry> alerts) {
    final severe = alerts.any((a) => a.isSevere);
    final accent = severe ? AppColors.removed : AppColors.caution;
    return Container(
      key: const ValueKey('orchestrator-dock-alert'),
      margin: const EdgeInsets.fromLTRB(10, 3, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: accent.withValues(alpha: 0.35), width: 0.75),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < alerts.length; i++) ...[
            if (i > 0) const SizedBox(height: 2),
            Row(
              children: [
                Icon(
                  alerts[i].isSevere ? Codicons.error : Codicons.warning,
                  size: 12,
                  color: alerts[i].isSevere
                      ? AppColors.removed
                      : AppColors.caution,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    alerts[i].text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget? _buildMemberStatusIndicator(
    OrchestratorMemberView member, {
    required bool killed,
    required bool hasFailure,
  }) {
    if (killed) return null;
    if (member.paused) {
      return SizedBox.square(
        dimension: 14,
        child: Center(
          child: Icon(Codicons.debugPause, size: 13, color: AppColors.caution),
        ),
      );
    }
    if (member.status == OrchestratorLiveStatus.working) {
      return const SizedBox.square(
        dimension: 14,
        child: PixelLoader.subagent(),
      );
    }
    if (hasFailure) {
      return SizedBox.square(
        dimension: 14,
        child: Center(
          child: Icon(
            member.failureIsQuota
                ? Codicons.warning
                : Icons.error_outline_rounded,
            size: 14,
            color: member.failureIsQuota
                ? AppColors.caution
                : AppColors.removed,
          ),
        ),
      );
    }
    return null;
  }

  Widget _buildMemberRow(
    BuildContext context,
    OrchestratorMemberView member,
    Map<String, String> latestPostByMember, {
    required double rowWidth,
  }) {
    final displayMeta = _memberDisplayMeta(member);
    final modelLabel = displayMeta.label;
    final kernelId = displayMeta.kernelId;
    final activity = _memberActivitySummary(member, latestPostByMember);
    final counters = _memberCounters(member);
    final killed = member.status == OrchestratorLiveStatus.killed;
    final hasFailure =
        member.failure != null && member.failure!.trim().isNotEmpty;
    final canPause =
        !killed &&
        member.status == OrchestratorLiveStatus.working &&
        !member.paused;
    final canResume =
        !killed &&
        !canPause &&
        (member.paused ||
            (!member.taskDone &&
                member.status == OrchestratorLiveStatus.stopped));
    final memberPending =
        _pendingControls.contains(_memberControlKey(member.name)) ||
        _pendingControls.contains(_workersControlKey);
    final activityColor = member.paused && !killed
        ? AppColors.caution
        : hasFailure
        ? (member.failureIsQuota ? AppColors.caution : AppColors.removed)
        : member.status == OrchestratorLiveStatus.working
        ? AppColors.textMuted
        : AppColors.textFaint;

    final maxW = math.max(0.0, rowWidth - 22.0);
    final showModel = modelLabel.isNotEmpty && maxW >= 240;
    final modelMaxW = math.min(136.0, math.max(44.0, maxW * 0.24));
    final statusIndicator = _buildMemberStatusIndicator(
      member,
      killed: killed,
      hasFailure: hasFailure,
    );

    Widget row = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: ValueKey('orchestrator-member-${member.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _openMember(context, member),
        child: OpticalControlSurface(
          tier: OpticalControlTier.row,
          hovered: hovered,
          enableHoverRim: false,
          showSelectedOutline: false,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
          borderRadius: BorderRadius.zero,
          fallbackDecoration: hovered
              ? BoxDecoration(color: AppColors.bubbleHover)
              : null,
          child: Row(
            children: [
              if (statusIndicator != null) ...[
                statusIndicator,
                const SizedBox(width: 6),
              ],
              ChatKernelAvatar(
                kernelId: kernelId,
                outbound: false,
                size: 13.5,
                tooltip: modelLabel.isNotEmpty ? modelLabel : member.agentLabel,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: activity.isEmpty
                    ? Text(
                        member.name,
                        strutStyle: _memberRowStrut,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: DockBar.fontSize,
                          fontWeight: FontWeight.w500,
                        ),
                      )
                    : _OverviewNameActivityRow(
                        children: [
                          Text(
                            member.name,
                            strutStyle: _memberRowStrut,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: DockBar.fontSize,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(left: 5, right: 4),
                            child: Text(
                              '·',
                              strutStyle: _memberRowStrut,
                              style: TextStyle(
                                color: AppColors.textFaint,
                                fontSize: DockBar.fontSize,
                              ),
                            ),
                          ),
                          Text(
                            activity,
                            strutStyle: _memberRowStrut,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: activityColor,
                              fontSize: DockBar.fontSize,
                              fontWeight: member.paused && !killed
                                  ? FontWeight.w500
                                  : FontWeight.normal,
                            ),
                          ),
                        ],
                      ),
              ),
              if (showModel) ...[
                const SizedBox(width: 8),
                Tooltip(
                  message: member.model.trim().isNotEmpty
                      ? member.model.trim()
                      : modelLabel,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: modelMaxW),
                    child: Text(
                      modelLabel,
                      strutStyle: _memberRowStrut,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.uiCodeStyle(10.5).copyWith(
                        color: AppColors.textFaint,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ],
              if (counters.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  counters,
                  strutStyle: _memberRowStrut,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (canPause) ...[
                const SizedBox(width: 6),
                _InlineMemberActionIcon(
                  key: ValueKey('orchestrator-member-pause-${member.name}'),
                  icon: Codicons.debugPause,
                  tooltip: '暂停 ${member.name}',
                  accentColor: AppColors.caution,
                  pending: memberPending,
                  onTap: () => _handlePauseMember(member.name),
                ),
              ] else if (canResume) ...[
                const SizedBox(width: 6),
                _InlineMemberActionIcon(
                  key: ValueKey('orchestrator-member-resume-${member.name}'),
                  icon: Codicons.debugStart,
                  tooltip: '恢复 ${member.name}',
                  accentColor: AppColors.added,
                  pending: memberPending,
                  onTap: () => _handleResumeMember(member.name),
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
              ),
            ],
          ),
        ),
      ),
    );

    if (killed) {
      row = Opacity(opacity: 0.54, child: row);
    }
    return KeyedSubtree(
      key: ValueKey('orchestrator-member-slot-${member.name}'),
      child: row,
    );
  }

  Widget _buildKilledToggle(int count) {
    final label = _showKilled ? '隐藏已终止 ($count)' : '显示已终止 ($count)';
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        key: const ValueKey('orchestrator-toggle-killed'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _showKilled = !_showKilled),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 5, 12, 3),
          child: Row(
            children: [
              Icon(
                _showKilled ? Codicons.chevronDown : Codicons.chevronRight,
                size: 11,
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: hovered ? AppColors.textMuted : AppColors.textFaint,
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlertEntry {
  const _AlertEntry({required this.text, required this.isSevere});
  final String text;
  final bool isSevere;
}

class _OverviewPartition {
  const _OverviewPartition({
    required this.liveOrdered,
    required this.killed,
    required this.alerts,
    required this.liveKeyToIndex,
    required this.killedKeyToIndex,
  });

  final List<OrchestratorMemberView> liveOrdered;
  final List<OrchestratorMemberView> killed;
  final List<_AlertEntry> alerts;
  final Map<Key, int> liveKeyToIndex;
  final Map<Key, int> killedKeyToIndex;
}

/// Zero-`LayoutBuilder` single-pass layout for `name · activity` in Overview
/// rows that drops `· activity` when width < 56px and otherwise clamps `name`
/// cleanly while giving `activity` all exact remaining width.
class _OverviewNameActivityRow extends MultiChildRenderObjectWidget {
  const _OverviewNameActivityRow({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOverviewNameActivityRow();
}

class _NameActivityParentData extends ContainerBoxParentData<RenderBox> {
  bool visible = true;
}

class _RenderOverviewNameActivityRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _NameActivityParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _NameActivityParentData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _NameActivityParentData) {
      child.parentData = _NameActivityParentData();
    }
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final avail = constraints.maxWidth.isFinite ? constraints.maxWidth : 240.0;
    final maxH = constraints.maxHeight;
    final name = firstChild;
    final dot = name != null ? childAfter(name) : null;
    final activity = dot != null ? childAfter(dot) : null;
    if (name == null || dot == null || activity == null) {
      return constraints.constrain(Size.zero);
    }

    if (avail < 56.0) {
      final nameSize = name.getDryLayout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
      );
      return constraints.constrain(Size(avail, nameSize.height));
    }

    final dotSize = dot.getDryLayout(
      BoxConstraints(maxWidth: avail, maxHeight: maxH),
    );
    final remainingAfterDot = avail - dotSize.width;
    if (remainingAfterDot < 24.0) {
      final nameSize = name.getDryLayout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
      );
      return constraints.constrain(Size(avail, nameSize.height));
    }

    final nameMaxW = math.min(
      140.0,
      math.min(remainingAfterDot, math.max(24.0, remainingAfterDot * 0.44)),
    );
    final nameSize = name.getDryLayout(
      BoxConstraints(maxWidth: nameMaxW, maxHeight: maxH),
    );
    final actW = math.max(0.0, avail - nameSize.width - dotSize.width);
    final actSize = activity.getDryLayout(
      BoxConstraints(minWidth: actW, maxWidth: actW, maxHeight: maxH),
    );
    final h = math.max(
      nameSize.height,
      math.max(dotSize.height, actSize.height),
    );
    return constraints.constrain(Size(avail, h));
  }

  @override
  void performLayout() {
    final avail = constraints.maxWidth.isFinite ? constraints.maxWidth : 240.0;
    final maxH = constraints.maxHeight;
    final name = firstChild;
    final dot = name != null ? childAfter(name) : null;
    final activity = dot != null ? childAfter(dot) : null;
    if (name == null || dot == null || activity == null) {
      size = constraints.constrain(Size.zero);
      return;
    }

    final nameData = name.parentData! as _NameActivityParentData;
    final dotData = dot.parentData! as _NameActivityParentData;
    final actData = activity.parentData! as _NameActivityParentData;

    void layoutNarrow() {
      name.layout(
        BoxConstraints(maxWidth: avail, maxHeight: maxH),
        parentUsesSize: true,
      );
      dot.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
      activity.layout(BoxConstraints.tight(Size.zero), parentUsesSize: true);
      size = constraints.constrain(Size(avail, name.size.height));
      nameData
        ..visible = true
        ..offset = Offset(0, (size.height - name.size.height) / 2);
      dotData
        ..visible = false
        ..offset = Offset.zero;
      actData
        ..visible = false
        ..offset = Offset.zero;
    }

    if (avail < 56.0) {
      layoutNarrow();
      return;
    }

    dot.layout(
      BoxConstraints(maxWidth: avail, maxHeight: maxH),
      parentUsesSize: true,
    );
    final dotW = dot.size.width;
    final remainingAfterDot = avail - dotW;
    if (remainingAfterDot < 24.0) {
      layoutNarrow();
      return;
    }

    final nameMaxW = math.min(
      140.0,
      math.min(remainingAfterDot, math.max(24.0, remainingAfterDot * 0.44)),
    );
    name.layout(
      BoxConstraints(maxWidth: nameMaxW, maxHeight: maxH),
      parentUsesSize: true,
    );
    final actW = math.max(0.0, avail - name.size.width - dotW);
    activity.layout(
      BoxConstraints(minWidth: actW, maxWidth: actW, maxHeight: maxH),
      parentUsesSize: true,
    );
    final h = math.max(
      name.size.height,
      math.max(dot.size.height, activity.size.height),
    );
    size = constraints.constrain(Size(avail, h));
    nameData
      ..visible = true
      ..offset = Offset(0, (size.height - name.size.height) / 2);
    dotData
      ..visible = true
      ..offset = Offset(name.size.width, (size.height - dot.size.height) / 2);
    actData
      ..visible = true
      ..offset = Offset(
        name.size.width + dotW,
        (size.height - activity.size.height) / 2,
      );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final pd = child.parentData! as _NameActivityParentData;
      if (pd.visible) {
        context.paintChild(child, offset + pd.offset);
      }
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (var child = lastChild; child != null; child = childBefore(child)) {
      final pd = child.parentData! as _NameActivityParentData;
      if (!pd.visible) continue;
      final isHit = result.addWithPaintOffset(
        offset: pd.offset,
        position: position,
        hitTest: (BoxHitTestResult result, Offset transformed) {
          return child!.hitTest(result, position: transformed);
        },
      );
      if (isHit) return true;
    }
    return false;
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.bubbleHover
                : hovered
                ? AppColors.bubbleHover.withValues(alpha: 0.5)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(5.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: selected ? AppColors.textPrimary : AppColors.textMuted,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 4),
                Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? AppColors.textMuted : AppColors.textFaint,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactActionButton extends StatelessWidget {
  const _CompactActionButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.accentColor,
    required this.onTap,
    this.label,
    this.pending = false,
  });

  final IconData icon;
  final String? label;
  final String tooltip;
  final Color accentColor;
  final VoidCallback onTap;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(
        cursor: pending ? SystemMouseCursors.basic : SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: pending ? () {} : onTap,
          child: Opacity(
            opacity: pending ? 0.65 : 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: label == null ? 5 : 7,
                vertical: 2.5,
              ),
              decoration: BoxDecoration(
                color: !pending && hovered
                    ? accentColor.withValues(alpha: 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: !pending && hovered
                      ? accentColor.withValues(alpha: 0.45)
                      : AppColors.partBorder,
                  width: 0.75,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (pending)
                    SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.4,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          accentColor.withValues(alpha: 0.8),
                        ),
                      ),
                    )
                  else
                    Icon(
                      icon,
                      size: 11.5,
                      color: hovered ? accentColor : AppColors.textMuted,
                    ),
                  if (label != null) ...[
                    const SizedBox(width: 3),
                    Text(
                      label!,
                      style: TextStyle(
                        color: !pending && hovered
                            ? accentColor
                            : AppColors.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InlineMemberActionIcon extends StatelessWidget {
  const _InlineMemberActionIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.accentColor,
    required this.onTap,
    this.pending = false,
  });

  final IconData icon;
  final String tooltip;
  final Color accentColor;
  final VoidCallback onTap;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: HoverBuilder(
        cursor: pending ? SystemMouseCursors.basic : SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: pending ? () {} : onTap,
          child: Opacity(
            opacity: pending ? 0.65 : 1.0,
            child: Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: !pending && hovered
                    ? accentColor.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: !pending && hovered
                      ? accentColor.withValues(alpha: 0.45)
                      : Colors.transparent,
                  width: 0.75,
                ),
              ),
              child: pending
                  ? SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.4,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          accentColor.withValues(alpha: 0.8),
                        ),
                      ),
                    )
                  : Icon(
                      icon,
                      size: 11.5,
                      color: hovered ? accentColor : AppColors.textMuted,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
