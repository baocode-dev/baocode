import 'dart:math' as math;
import 'dart:ui' show ImageByteFormat;

import 'package:baocode/chat/widgets/edge_fade_mask.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_board.dart';
import 'package:baocode/orchestrator/ui/orchestrator_graph_view.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart'
    show ThemeSettingDefaults, WorkbenchThemeService;
import 'package:baocode/workspace/islands.dart' show IslandSurface;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer, ShaderMaskLayer;
import 'package:flutter_test/flutter_test.dart';

Rect _unionRects(Iterable<Rect> rects) {
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  for (final r in rects) {
    if (r.left < minX) minX = r.left;
    if (r.top < minY) minY = r.top;
    if (r.right > maxX) maxX = r.right;
    if (r.bottom > maxY) maxY = r.bottom;
  }
  return Rect.fromLTRB(minX, minY, maxX, maxY);
}

void _expectZeroNodeOverlaps(Map<String, Rect> rects) {
  final entries = rects.entries.toList();
  for (var i = 0; i < entries.length; i++) {
    for (var j = i + 1; j < entries.length; j++) {
      final a = entries[i];
      final b = entries[j];
      expect(
        a.value.overlaps(b.value),
        isFalse,
        reason:
            'Nodes ${a.key} (${a.value}) and ${b.key} (${b.value}) overlap!',
      );
    }
  }
}

Widget _wrapGraph(
  OrchestratorSnapshot snapshot, {
  double width = 580,
  double height = 520,
  bool fillHeight = true,
  Object? boardKey,
  Locale? locale,
  ValueChanged<String>? onTapNode,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    localizationsDelegates: locale != null
        ? AppLocalizations.localizationsDelegates
        : null,
    supportedLocales: locale != null
        ? AppLocalizations.supportedLocales
        : const [Locale('en')],
    home: Scaffold(
      body: SizedBox(
        width: width,
        height: height,
        child: OrchestratorGraphView(
          snapshot: snapshot,
          fillHeight: fillHeight,
          boardKey: boardKey,
          onTapNode: onTapNode,
          coordinatorAgent: 'antigravity',
          coordinatorModel: '@plugin:antigravity/gemini-4-neon',
          coordinatorEffort: 'xhigh',
          coordinatorStreaming: snapshot.runningCount > 0,
        ),
      ),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 5]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Builds a realistic 302-worker + 625-edge snapshot matching the production
/// board screenshot (`3 working · 4 waiting · 295 historical`).
OrchestratorSnapshot _buildScreenshotScaleSnapshot() {
  final baseTs = DateTime.utc(2026, 12, 30, 10, 0, 0);
  final members = <OrchestratorMemberView>[];
  final messages = <OrchestratorBoardMessage>[];
  final edges = <OrchestratorEdge>[];

  // 295 historical workers (stopped, paused, done, or killed).
  for (var i = 1; i <= 295; i++) {
    final name = 'hist-${i.toString().padLeft(3, '0')}';
    final isPaused = i % 11 == 0;
    final isKilled = i % 7 == 0;
    final status = isKilled
        ? OrchestratorLiveStatus.killed
        : (isPaused
              ? OrchestratorLiveStatus.waiting
              : OrchestratorLiveStatus.stopped);
    members.add(
      OrchestratorMemberView(
        name: name,
        sessionId: 'sid-$name',
        agent: i.isEven ? 'antigravity' : 'codex',
        agentLabel: i.isEven ? 'Antigravity' : 'Codex',
        model: i.isEven ? 'gemini-4-neon' : 'gpt-5.4-codex',
        effort: 'high',
        status: status,
        paused: isPaused,
        taskDone: !isPaused,
        postsCount: 2,
        lastPostSeq: i * 2,
      ),
    );
    messages.add(
      OrchestratorBoardMessage(
        seq: i * 2 - 1,
        ts: baseTs.add(Duration(seconds: i * 2 - 1)),
        from: orchestratorCoordinatorName,
        text: '@$name brief $i',
        mentions: [name],
        isBrief: true,
      ),
    );
    messages.add(
      OrchestratorBoardMessage(
        seq: i * 2,
        ts: baseTs.add(Duration(seconds: i * 2)),
        from: name,
        text: '@指挥官 [done] finished $i',
        mentions: const [orchestratorCoordinatorName],
        isDone: true,
      ),
    );
    // Coordinator <-> historical worker edges (590 edges total).
    edges.add(
      OrchestratorEdge(
        from: orchestratorCoordinatorName,
        to: name,
        directCount: 1,
      ),
    );
    edges.add(
      OrchestratorEdge(
        from: name,
        to: orchestratorCoordinatorName,
        directCount: 1,
      ),
    );
  }

  // Add 15 historical peer-to-peer edges (same-batch pairs).
  for (var i = 1; i <= 15; i++) {
    final a = 'hist-${(i * 10).toString().padLeft(3, '0')}';
    final b = 'hist-${(i * 10 + 1).toString().padLeft(3, '0')}';
    edges.add(OrchestratorEdge(from: a, to: b, directCount: 2));
  }

  // 3 working + 4 waiting = 7 active workers.
  const activeNames = [
    'opt-orch-graph',
    'comm-ui',
    'comm-core',
    'rev-client-neon',
    'rev-client-ds',
    'rev-infra-neon',
    'rev-infra-ds',
  ];
  var seq = 600;
  for (var i = 0; i < activeNames.length; i++) {
    final name = activeNames[i];
    final working = i < 3;
    members.add(
      OrchestratorMemberView(
        name: name,
        sessionId: 'sid-$name',
        agent: working ? 'antigravity' : 'codex',
        agentLabel: working ? 'Antigravity' : 'Codex',
        model: working ? 'gemini-4-neon' : 'gpt-5.4-codex',
        effort: 'xhigh',
        status: working
            ? OrchestratorLiveStatus.working
            : OrchestratorLiveStatus.waiting,
        postsCount: 3,
        lastPostSeq: ++seq,
      ),
    );
    messages.add(
      OrchestratorBoardMessage(
        seq: seq,
        ts: baseTs.add(Duration(seconds: seq)),
        from: orchestratorCoordinatorName,
        text: '@$name active brief',
        mentions: [name],
        isBrief: true,
      ),
    );
    edges.add(
      OrchestratorEdge(
        from: orchestratorCoordinatorName,
        to: name,
        directCount: 2,
      ),
    );
    edges.add(
      OrchestratorEdge(
        from: name,
        to: orchestratorCoordinatorName,
        directCount: 1,
      ),
    );
  }
  // 6 active peer edges -> total 590 + 15 + 14 + 6 = 625 edges!
  edges.addAll(const [
    OrchestratorEdge(from: 'comm-ui', to: 'rev-client-neon', directCount: 2),
    OrchestratorEdge(from: 'comm-ui', to: 'rev-client-ds', directCount: 2),
    OrchestratorEdge(from: 'comm-core', to: 'rev-infra-neon', directCount: 1),
    OrchestratorEdge(from: 'comm-core', to: 'rev-infra-ds', directCount: 1),
    OrchestratorEdge(from: 'opt-orch-graph', to: 'comm-ui', directCount: 1),
    OrchestratorEdge(from: 'rev-client-neon', to: 'comm-ui', directCount: 1),
  ]);

  assert(members.length == 302);
  assert(edges.length == 625);

  return OrchestratorSnapshot(
    title: '社区插件市场：官网代理+302',
    head: seq,
    members: members,
    messages: messages,
    edges: edges,
  );
}

void main() {
  group('OrchestratorGraphView smart multi-scale layout', () {
    testWidgets(
      'small graph (3 workers) lays out cleanly top-down with downstream sink, zero overlaps, and no scope toggle',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 9, 0);
        final snap = OrchestratorSnapshot(
          title: '小团队拓扑',
          head: 3,
          members: [
            OrchestratorMemberView(
              name: 'core-bus',
              agent: 'claude-code',
              agentLabel: 'Claude Code',
              model: 'claude-opus-4-6',
              status: OrchestratorLiveStatus.working,
            ),
            OrchestratorMemberView(
              name: 'dock-ui',
              agent: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
              status: OrchestratorLiveStatus.waiting,
            ),
            OrchestratorMemberView(
              name: 'verifier',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              model: 'gemini-4-neon',
              status: OrchestratorLiveStatus.waiting,
            ),
          ],
          messages: [
            OrchestratorBoardMessage(
              seq: 1,
              ts: ts,
              from: orchestratorCoordinatorName,
              text: '@core-bus @dock-ui 启动',
              mentions: const ['core-bus', 'dock-ui'],
            ),
            OrchestratorBoardMessage(
              seq: 2,
              ts: ts.add(const Duration(seconds: 5)),
              from: 'core-bus',
              text: '@dock-ui 接口就绪',
              mentions: const ['dock-ui'],
            ),
            OrchestratorBoardMessage(
              seq: 3,
              ts: ts.add(const Duration(seconds: 10)),
              from: 'dock-ui',
              text: '@verifier 请验收',
              mentions: const ['verifier'],
            ),
          ],
          edges: const [
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'core-bus',
              directCount: 1,
            ),
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'dock-ui',
              directCount: 1,
            ),
            OrchestratorEdge(from: 'core-bus', to: 'dock-ui', directCount: 1),
            OrchestratorEdge(from: 'dock-ui', to: 'verifier', directCount: 1),
          ],
        );

        await tester.pumpWidget(_wrapGraph(snap, width: 560, height: 500));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        final state = tester.state(find.byType(OrchestratorGraphView));
        final rects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(rects.length, 4);
        _expectZeroNodeOverlaps(rects);

        // No historical workers -> scope toggle is hidden.
        expect(find.byKey(const ValueKey('graph-scope-toggle')), findsNothing);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);

        // Top-down tier geometry: coordinator -> primary workers -> downstream verifier.
        final coord = rects['coordinator']!;
        final coreBus = rects['core-bus']!;
        final dockUi = rects['dock-ui']!;
        final verifier = rects['verifier']!;
        expect(coreBus.top, greaterThan(coord.bottom));
        expect(coreBus.top - coord.bottom, lessThanOrEqualTo(64.0));
        expect(dockUi.top, closeTo(coreBus.top, 0.5));
        expect(verifier.top, greaterThan(coreBus.bottom));

        // High readable scale (100% at 560x500).
        expect(
          OrchestratorGraphView.debugFitScaleFor(state),
          closeTo(1.0, 0.01),
        );

        // Also check short wide bounded dock (`fillHeight: false`) keeps zero overlaps.
        await tester.pumpWidget(
          _wrapGraph(snap, width: 520, height: 208, fillHeight: false),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        final wideRects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(wideRects.length, 4);
        _expectZeroNodeOverlaps(wideRects);
        // Compact left-to-right flow puts coordinator to the left of primary workers.
        expect(
          wideRects['coordinator']!.right,
          lessThan(wideRects['core-bus']!.left),
        );
      },
    );

    testWidgets(
      'medium graph (16 workers: 4 active + 12 historical) auto-focuses active cluster, expands cleanly to balanced grid, and clusters communicating peers',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 10, 0);
        final members = <OrchestratorMemberView>[];
        final edges = <OrchestratorEdge>[];
        final messages = <OrchestratorBoardMessage>[];

        for (var i = 1; i <= 12; i++) {
          final name = 'old-${i.toString().padLeft(2, '0')}';
          members.add(
            OrchestratorMemberView(
              name: name,
              agent: 'codex',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.stopped,
              taskDone: true,
              lastPostSeq: i,
            ),
          );
          edges.add(
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: name,
              directCount: 1,
            ),
          );
        }
        // Strong peer chat between old-02 and old-11 (far apart by spawn order).
        edges.add(
          const OrchestratorEdge(from: 'old-02', to: 'old-11', directCount: 5),
        );
        edges.add(
          const OrchestratorEdge(from: 'old-11', to: 'old-02', directCount: 4),
        );

        for (var i = 1; i <= 4; i++) {
          final name = 'live-$i';
          members.add(
            OrchestratorMemberView(
              name: name,
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              status: i <= 2
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.waiting,
              lastPostSeq: 20 + i,
            ),
          );
          messages.add(
            OrchestratorBoardMessage(
              seq: 20 + i,
              ts: ts.add(Duration(seconds: i)),
              from: orchestratorCoordinatorName,
              text: '@$name go',
              mentions: [name],
            ),
          );
          edges.add(
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: name,
              directCount: 2,
            ),
          );
        }

        final snap = OrchestratorSnapshot(
          title: '中规模 16 节点',
          head: 24,
          members: members,
          messages: messages,
          edges: edges,
        );

        await tester.pumpWidget(_wrapGraph(snap, width: 580, height: 520));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        final state = tester.state(find.byType(OrchestratorGraphView));
        // Auto-focuses active cluster because historicalWorkerCount == 12 >= threshold.
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);
        expect(
          find.byKey(const ValueKey('graph-scope-toggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-coordinator')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('graph-node-live-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('graph-node-old-01')), findsNothing);

        final focusedRects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(focusedRects.length, 5); // coordinator + 4 active
        _expectZeroNodeOverlaps(focusedRects);

        // Toggle to "全部 16" -> all 17 nodes laid out cleanly with balanced ratio.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);

        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        final allRects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(allRects.length, 17);
        _expectZeroNodeOverlaps(allRects);

        final bounds = _unionRects(allRects.values);
        final aspect = bounds.width / bounds.height;
        expect(aspect, greaterThan(0.5));
        expect(aspect, lessThan(2.2));

        // Active tier sits strictly between coordinator and historical tier.
        final coord = allRects['coordinator']!;
        final activeBottom = [
          for (var i = 1; i <= 4; i++) allRects['live-$i']!.bottom,
        ].reduce(math.max);
        final activeTop = [
          for (var i = 1; i <= 4; i++) allRects['live-$i']!.top,
        ].reduce(math.min);
        final histTop = [
          for (var i = 1; i <= 12; i++)
            allRects['old-${i.toString().padLeft(2, '0')}']!.top,
        ].reduce(math.min);
        expect(activeTop - coord.bottom, lessThanOrEqualTo(64.0));
        expect(histTop, greaterThan(activeBottom));

        // Strongly chatting historical peers old-02 & old-11 land adjacent.
        final peerDist =
            (allRects['old-02']!.center - allRects['old-11']!.center).distance;
        expect(peerDist, lessThan(260.0));
      },
    );

    testWidgets(
      'mega graph (302 workers + 625 edges: 3 working, 4 waiting, 295 historical) focuses active cluster by default, eliminates 3x100 ribbon & sky-high arches in All mode, supports overview fit/reset and hover spotlight',
      (tester) async {
        final snap = _buildScreenshotScaleSnapshot();
        OrchestratorGraphView.debugLayoutComputeCount = 0;

        await tester.pumpWidget(_wrapGraph(snap, width: 580, height: 520));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        final state = tester.state(find.byType(OrchestratorGraphView));
        final viewportRect = tester.getRect(find.byType(InteractiveViewer));

        // 1. Default view MUST auto-focus the 7 active workers + coordinator.
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);
        expect(
          find.byKey(const ValueKey('graph-scope-active')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('graph-scope-all')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('graph-scope-active')),
            matching: find.text('7'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('graph-scope-all')),
            matching: find.text('302'),
          ),
          findsOneWidget,
        );

        final activeRects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(activeRects.length, 8);
        _expectZeroNodeOverlaps(activeRects);
        expect(
          OrchestratorGraphView.debugFitScaleFor(state),
          greaterThanOrEqualTo(0.70),
        );

        // Coordinator and all 7 active nodes are immediately visible on screen.
        expect(
          find.byKey(const ValueKey('graph-node-coordinator')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-opt-orch-graph')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-rev-infra-ds')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('graph-node-hist-001')), findsNothing);

        // 2. Switch to "全部 302" -> balanced 2D layout, ZERO 3x100 ribbon,
        //    ZERO black-hole gap, ZERO sky-high arches, smart top focus!
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);

        final allRects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(allRects.length, 303);
        _expectZeroNodeOverlaps(allRects);

        // Aspect ratio MUST be near-square / balanced (old layout was ~125:1!).
        final graphBounds = _unionRects(allRects.values);
        final aspectRatio = graphBounds.width / graphBounds.height;
        expect(aspectRatio, greaterThan(0.55));
        expect(aspectRatio, lessThan(1.85));

        // Coordinator sits right above the active cluster (no vertical black hole).
        final coordRect = allRects['coordinator']!;
        final activeCluster = [
          allRects['opt-orch-graph']!,
          allRects['comm-ui']!,
          allRects['comm-core']!,
          allRects['rev-client-neon']!,
          allRects['rev-client-ds']!,
          allRects['rev-infra-neon']!,
          allRects['rev-infra-ds']!,
        ];
        final activeMinY = activeCluster.map((r) => r.top).reduce(math.min);
        final activeMaxY = activeCluster.map((r) => r.bottom).reduce(math.max);
        final histMinY = [
          for (var i = 1; i <= 295; i++)
            allRects['hist-${i.toString().padLeft(3, '0')}']!.top,
        ].reduce(math.min);

        expect(activeMinY - coordRect.bottom, greaterThan(20.0));
        expect(activeMinY - coordRect.bottom, lessThanOrEqualTo(64.0));
        expect(histMinY, greaterThan(activeMaxY));

        // All 625 edges are prepared and bounded (no 2200px sky-high arches!).
        expect(OrchestratorGraphView.debugPreparedEdgeCountFor(state), 625);
        final edgeBounds = OrchestratorGraphView.debugPreparedEdgeBoundsFor(
          state,
        );
        final minEdgeTop = edgeBounds.map((r) => r.top).reduce(math.min);
        expect(
          coordRect.top - minEdgeTop,
          lessThan(145.0),
          reason: 'Edges must not shoot sky-high above the coordinator!',
        );

        // Smart first-frame focus in All mode: readable scale (>= 0.80),
        // coordinator + active nodes visible inside viewport, and viewport
        // culling keeps mounted widgets bounded (< 45).
        expect(
          OrchestratorGraphView.debugFitScaleFor(state),
          greaterThanOrEqualTo(0.80),
        );
        final coordScreen = tester.getRect(
          find.byKey(const ValueKey('graph-node-coordinator')),
        );
        expect(coordScreen.top, greaterThanOrEqualTo(viewportRect.top));
        expect(coordScreen.bottom, lessThanOrEqualTo(viewportRect.bottom));
        expect(
          find.byKey(const ValueKey('graph-node-opt-orch-graph')),
          findsOneWidget,
        );

        final mountedCount = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('graph-node-'),
            )
            .evaluate()
            .length;
        expect(mountedCount, greaterThan(4));
        expect(mountedCount, lessThan(45));

        // 3. Hovering a node updates hovered state with ZERO layout recomputes.
        final layoutBeforeHover = OrchestratorGraphView.debugLayoutComputeCount;
        final activeCard = find.byKey(
          const ValueKey('graph-node-opt-orch-graph'),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(activeCard));
        await tester.pump();
        expect(
          OrchestratorGraphView.debugHoveredNodeFor(state),
          'opt-orch-graph',
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutBeforeHover,
        );

        // 4. Overview Fit button zooms out to full 302-node overview, then
        //    Reset restores smart focus cleanly.
        expect(
          find.byKey(const ValueKey('canvas-zoom-fit-btn')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('canvas-zoom-reset-btn')),
          findsOneWidget,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutBeforeHover,
        );

        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('canvas-zoom-reset-btn')),
          findsNothing,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutBeforeHover,
        );

        // 5. Toggling back to Active clears hover cleanly if hovered node leaves.
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        expect(OrchestratorGraphView.debugHoveredNodeFor(state), isNull);
        await tester.tap(find.byKey(const ValueKey('graph-scope-active')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);
      },
    );

    testWidgets(
      'historical-only board (36 stopped workers, 0 active) shows all nodes without empty active trap, and working<->waiting transition triggers zero layout recomputes',
      (tester) async {
        final members = [
          for (var i = 1; i <= 36; i++)
            OrchestratorMemberView(
              name: 'w-${i.toString().padLeft(2, '0')}',
              agent: 'codex',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.stopped,
              taskDone: true,
              lastPostSeq: i,
            ),
        ];
        final histOnlySnap = OrchestratorSnapshot(
          title: '纯历史回看',
          head: 36,
          members: members,
        );

        await tester.pumpWidget(
          _wrapGraph(histOnlySnap, boardKey: const Object()),
        );
        await _pumpFrames(tester);

        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        expect(find.byKey(const ValueKey('graph-scope-toggle')), findsNothing);
        final rects = OrchestratorGraphView.debugNodeRectsFor(state);
        expect(rects.length, 37);
        _expectZeroNodeOverlaps(rects);
        final bounds = _unionRects(rects.values);
        expect(bounds.width / bounds.height, lessThan(2.0));

        // Now verify working <-> waiting on active nodes produces ZERO layout
        // recomputes and preserves exact coordinates.
        final sharedKey = Object();
        OrchestratorSnapshot makeActiveSnap({required bool w1Working}) =>
            OrchestratorSnapshot(
              title: '稳定性守卫',
              head: 2,
              members: [
                OrchestratorMemberView(
                  name: 'w1',
                  agent: 'codex',
                  agentLabel: 'Codex',
                  status: w1Working
                      ? OrchestratorLiveStatus.working
                      : OrchestratorLiveStatus.waiting,
                ),
                OrchestratorMemberView(
                  name: 'w2',
                  agent: 'antigravity',
                  agentLabel: 'Antigravity',
                  status: OrchestratorLiveStatus.waiting,
                ),
              ],
            );

        OrchestratorGraphView.debugLayoutComputeCount = 0;
        await tester.pumpWidget(
          _wrapGraph(makeActiveSnap(w1Working: true), boardKey: sharedKey),
        );
        await _pumpFrames(tester);
        final countAfterInit = OrchestratorGraphView.debugLayoutComputeCount;
        final rectsBefore = OrchestratorGraphView.debugNodeRectsFor(state);

        await tester.pumpWidget(
          _wrapGraph(makeActiveSnap(w1Working: false), boardKey: sharedKey),
        );
        await tester.pump();
        expect(OrchestratorGraphView.debugLayoutComputeCount, countAfterInit);
        expect(
          OrchestratorGraphView.debugNodeRectsFor(state),
          equals(rectsBefore),
        );
      },
    );

    testWidgets(
      'falls back to All automatically when the last active worker stops and resets scope override when boardKey changes',
      (tester) async {
        final boardA = Object();
        final boardB = Object();

        OrchestratorSnapshot buildMixed({required bool activeAlive}) =>
            OrchestratorSnapshot(
              title: '动态回退测试',
              head: 20,
              members: [
                for (var i = 1; i <= 14; i++)
                  OrchestratorMemberView(
                    name: 'h-$i',
                    agent: 'codex',
                    agentLabel: 'Codex',
                    status: OrchestratorLiveStatus.stopped,
                    taskDone: true,
                    lastPostSeq: i,
                  ),
                OrchestratorMemberView(
                  name: 'solo-live',
                  agent: 'antigravity',
                  agentLabel: 'Antigravity',
                  status: activeAlive
                      ? OrchestratorLiveStatus.working
                      : OrchestratorLiveStatus.stopped,
                  lastPostSeq: 20,
                ),
              ],
            );

        await tester.pumpWidget(
          _wrapGraph(buildMixed(activeAlive: true), boardKey: boardA),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);
        expect(OrchestratorGraphView.debugNodeRectsFor(state).length, 2);

        // User switches explicitly to All on boardA.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);

        // Switching to a different boardKey resets the manual All override ->
        // auto-focuses Active again on boardB!
        await tester.pumpWidget(
          _wrapGraph(buildMixed(activeAlive: true), boardKey: boardB),
        );
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);

        // Last active worker stops -> immediately falls back to showing all 16
        // nodes instead of trapping the user with a lone coordinator.
        await tester.pumpWidget(
          _wrapGraph(buildMixed(activeAlive: false), boardKey: boardB),
        );
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        expect(OrchestratorGraphView.debugNodeRectsFor(state).length, 16);
      },
    );

    testWidgets(
      'P0 regression: switching boardKey after pan/overview/hover resets camera safely without setState-during-build error',
      (tester) async {
        final boardA = Object();
        final boardB = Object();
        final snapA = _buildScreenshotScaleSnapshot();
        final snapB = OrchestratorSnapshot(
          title: 'Board B',
          head: 2,
          members: [
            OrchestratorMemberView(
              name: 'b-worker',
              agent: 'codex',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.working,
            ),
          ],
        );

        await tester.pumpWidget(_wrapGraph(snapA, boardKey: boardA));
        await _pumpFrames(tester);

        final state = tester.state(find.byType(OrchestratorGraphView));
        // Switch to All -> enter Overview (camera != identity) -> verify Canvas
        // LOD mode (0 mounted `_GraphNodeCard` widgets) and LOD hover on
        // coordinator.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          isNot(equals(Matrix4.identity())),
        );
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isTrue);
        expect(OrchestratorGraphView.debugMountedNodeCardCountFor(state), 0);

        final coordOverviewPos = OrchestratorGraphView.debugNodeGlobalCenterFor(
          state,
          'coordinator',
        )!;
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(coordOverviewPos);
        await tester.pump();
        expect(OrchestratorGraphView.debugHoveredNodeFor(state), 'coordinator');

        // Switch boardKey mid-tree update -> MUST throw zero FlutterError and
        // reset camera & hover cleanly on the same frame.
        await tester.pumpWidget(_wrapGraph(snapB, boardKey: boardB));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          equals(Matrix4.identity()),
        );
        expect(OrchestratorGraphView.debugHoveredNodeFor(state), isNull);
        expect(
          find.byKey(const ValueKey('graph-node-b-worker')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'P1 regression: auto-flipping activeOnly (crossing threshold or last active stopping) safely resets non-identity camera without crashing',
      (tester) async {
        final boardKey = Object();
        OrchestratorSnapshot buildSnap({
          required int histCount,
          required bool activeAlive,
        }) => OrchestratorSnapshot(
          title: 'Auto-flip camera guard',
          head: histCount + 2,
          members: [
            for (var i = 1; i <= histCount; i++)
              OrchestratorMemberView(
                name: 'h-${i.toString().padLeft(2, '0')}',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.stopped,
                taskDone: true,
                lastPostSeq: i,
              ),
            OrchestratorMemberView(
              name: 'live-worker',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              status: activeAlive
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.stopped,
              lastPostSeq: histCount + 1,
            ),
          ],
        );

        // Start with 11 historical + 1 active -> below threshold (All mode),
        // large enough at compact height to enable Overview toggle.
        await tester.pumpWidget(
          _wrapGraph(
            buildSnap(histCount: 11, activeAlive: true),
            width: 460,
            height: 360,
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);

        // Enter Overview so camera scale != 1.0 & translation != 0.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          isNot(equals(Matrix4.identity())),
        );

        // Adding 12th historical worker triggers auto-flip All -> Active-only.
        await tester.pumpWidget(
          _wrapGraph(
            buildSnap(histCount: 12, activeAlive: true),
            width: 460,
            height: 360,
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          equals(Matrix4.identity()),
        );

        // Pan camera off-identity while in Active-only, then stop the last
        // active worker to trigger auto-flip Active-only -> All.
        final viewport = tester.getRect(find.byType(InteractiveViewer));
        await tester.dragFrom(
          Offset(viewport.left + 12, viewport.top + 12),
          const Offset(90, 60),
        );
        await _pumpFrames(tester);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          isNot(equals(Matrix4.identity())),
        );

        await tester.pumpWidget(
          _wrapGraph(
            buildSnap(histCount: 12, activeAlive: false),
            width: 460,
            height: 360,
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        expect(
          OrchestratorGraphView.debugCameraMatrixFor(state),
          equals(Matrix4.identity()),
        );
      },
    );

    testWidgets(
      'P1 regression: renders localized en/vi/zh labels and refreshes archive divider dynamically on locale switch without layout recompute',
      (tester) async {
        final boardKey = Object();
        final snap = OrchestratorSnapshot(
          title: 'L10n graph',
          head: 50,
          members: [
            for (var i = 1; i <= 36; i++)
              OrchestratorMemberView(
                name: 'hist-$i',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.stopped,
                taskDone: true,
                lastPostSeq: i,
              ),
            OrchestratorMemberView(
              name: 'active-1',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              status: OrchestratorLiveStatus.working,
              lastPostSeq: 40,
            ),
            OrchestratorMemberView(
              name: 'active-2',
              agent: 'codex',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.waiting,
              lastPostSeq: 41,
            ),
          ],
        );

        // 1. English locale.
        await tester.pumpWidget(
          _wrapGraph(snap, locale: const Locale('en'), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(find.text('Active'), findsOneWidget);
        expect(find.text('All'), findsOneWidget);

        // Switch to All -> check Overview / Focus / Reset & archive divider.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        expect(find.text('Overview'), findsOneWidget);
        expect(
          OrchestratorGraphView.debugArchiveDividerLabelFor(state),
          'Archived · 36',
        );

        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(find.text('Focus'), findsOneWidget);
        expect(find.text('Reset'), findsOneWidget);

        // 2. Hot-switch to Vietnamese locale -> labels & archive divider update
        //    immediately with ZERO extra layout recomputes!
        final layoutsBeforeLocaleSwitch =
            OrchestratorGraphView.debugLayoutComputeCount;
        await tester.pumpWidget(
          _wrapGraph(snap, locale: const Locale('vi'), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        expect(find.text('Đang hoạt động'), findsOneWidget);
        expect(find.text('Tất cả'), findsOneWidget);
        expect(find.text('Tập trung'), findsOneWidget);
        expect(find.text('Đặt lại'), findsOneWidget);
        expect(
          OrchestratorGraphView.debugArchiveDividerLabelFor(state),
          'Đã lưu trữ · 36',
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsBeforeLocaleSwitch,
        );

        // Reset back to Focused view to verify Vietnamese "Tổng quan" label.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(find.text('Tổng quan'), findsOneWidget);

        // 3. Hot-switch to Chinese locale -> verifies zh labels & divider too.
        await tester.pumpWidget(
          _wrapGraph(snap, locale: const Locale('zh'), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        expect(find.text('活跃'), findsOneWidget);
        expect(find.text('全部'), findsOneWidget);
        expect(find.text('全景'), findsOneWidget);
        expect(
          OrchestratorGraphView.debugArchiveDividerLabelFor(state),
          '历史归档 · 36',
        );
      },
    );

    testWidgets(
      'P2 regression: manual All override persists across new messages, new historical members, and status ticks; empty, single-node, and tiny viewports (maxHeight 40 / 0) never overflow or produce NaN',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 12, 0);
        final boardKey = Object();

        OrchestratorSnapshot makeBoard({
          required int histCount,
          required bool liveWorking,
          int msgCount = 1,
        }) => OrchestratorSnapshot(
          title: 'Sticky All test',
          head: histCount + msgCount,
          members: [
            for (var i = 1; i <= histCount; i++)
              OrchestratorMemberView(
                name: 'hist-$i',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.stopped,
                taskDone: true,
                lastPostSeq: i,
              ),
            OrchestratorMemberView(
              name: 'live-1',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              status: liveWorking
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.waiting,
              lastPostSeq: histCount + msgCount,
            ),
          ],
          messages: [
            for (var m = 1; m <= msgCount; m++)
              OrchestratorBoardMessage(
                seq: m,
                ts: ts.add(Duration(seconds: m)),
                from: 'live-1',
                text: '@指挥官 update $m',
                mentions: const [orchestratorCoordinatorName],
              ),
          ],
        );

        await tester.pumpWidget(
          _wrapGraph(
            makeBoard(histCount: 14, liveWorking: true),
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);

        // User manually picks All.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);

        // Push new message, add 15th historical member, and flip working->waiting:
        // manual All choice MUST stay sticky and never snap back to Active.
        await tester.pumpWidget(
          _wrapGraph(
            makeBoard(histCount: 15, liveWorking: false, msgCount: 3),
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        expect(OrchestratorGraphView.debugNodeRectsFor(state).length, 17);

        // Edge cases: 0 nodes, 1 node, tiny bounded heights (40px & 0px),
        // and narrow viewport (60x40) with fillHeight: false.
        final emptySnap = OrchestratorSnapshot.empty;
        final coordOnlySnap = OrchestratorSnapshot(
          title: 'Coordinator Only',
          head: 1,
          messages: [
            OrchestratorBoardMessage(
              seq: 1,
              ts: ts,
              from: orchestratorCoordinatorName,
              text: 'booting',
            ),
          ],
        );
        final singleWorkerSnap = OrchestratorSnapshot(
          title: 'Solo',
          head: 1,
          members: [
            OrchestratorMemberView(
              name: 'only-one',
              agent: 'codex',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.working,
            ),
          ],
        );

        for (final (snap, w, h) in [
          (emptySnap, 480.0, 200.0),
          (emptySnap, 60.0, 40.0),
          (coordOnlySnap, 480.0, 200.0),
          (coordOnlySnap, 60.0, 40.0),
          (singleWorkerSnap, 480.0, 200.0),
          (singleWorkerSnap, 320.0, 40.0),
          (singleWorkerSnap, 60.0, 40.0),
          (singleWorkerSnap, 320.0, 0.0),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: w, maxHeight: h),
                    child: OrchestratorGraphView(
                      snapshot: snap,
                      fillHeight: false,
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 3);
          expect(
            tester.takeException(),
            isNull,
            reason:
                'Unexpected error for nodes=${snap.members.length} at ${w}x$h',
          );
          final graphBox = tester.renderObject<RenderBox>(
            find.byType(OrchestratorGraphView),
          );
          expect(graphBox.size.height, lessThanOrEqualTo(h + 0.01));
          expect(graphBox.size.width, lessThanOrEqualTo(w + 0.01));

          final st = tester.state(find.byType(OrchestratorGraphView));
          final scale = OrchestratorGraphView.debugFitScaleFor(st);
          expect(scale.isFinite && !scale.isNaN && scale > 0, isTrue);
          for (final r in OrchestratorGraphView.debugNodeRectsFor(st).values) {
            expect(r.isFinite && !r.hasNaN, isTrue);
          }
        }
      },
    );

    testWidgets(
      'closed 304-node + 629-edge mega-graph opens centered at 85% readable focus, enters zero-widget Canvas LOD on Overview with zero Picture/layout rebuilds during pan & zoom, supports LOD hover/tap, and restores bounded widget cards on zoom-in',
      (tester) async {
        final baseTs = DateTime.utc(2026, 12, 30, 14, 0);
        final members = <OrchestratorMemberView>[];
        final messages = <OrchestratorBoardMessage>[];
        final edges = <OrchestratorEdge>[];

        // 303 historical workers + 1 coordinator = 304 nodes, 0 active, closed.
        for (var i = 1; i <= 303; i++) {
          final name = 'arch-${i.toString().padLeft(3, '0')}';
          final isKilled = i % 9 == 0;
          members.add(
            OrchestratorMemberView(
              name: name,
              sessionId: 'sid-$name',
              agent: i % 3 == 0
                  ? 'codex'
                  : (i % 3 == 1 ? 'antigravity' : 'claude-code'),
              agentLabel: i % 3 == 0
                  ? 'Codex'
                  : (i % 3 == 1 ? 'Antigravity' : 'Claude Code'),
              model: i % 3 == 0 ? 'gpt-5.4-codex' : 'gemini-4-neon',
              effort: 'high',
              status: isKilled
                  ? OrchestratorLiveStatus.killed
                  : OrchestratorLiveStatus.stopped,
              taskDone: !isKilled,
              postsCount: 2,
              lastPostSeq: i * 2,
            ),
          );
          messages.add(
            OrchestratorBoardMessage(
              seq: i * 2,
              ts: baseTs.add(Duration(seconds: i)),
              from: name,
              text: '@指挥官 [done] $name',
              mentions: const [orchestratorCoordinatorName],
              isDone: true,
            ),
          );
          edges.add(
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: name,
              directCount: 1,
            ),
          );
          edges.add(
            OrchestratorEdge(
              from: name,
              to: orchestratorCoordinatorName,
              directCount: 1,
            ),
          );
        }
        // Add 23 peer-to-peer edges -> 606 + 23 = 629 edges!
        for (var i = 1; i <= 23; i++) {
          final a = 'arch-${(i * 12).toString().padLeft(3, '0')}';
          final b = 'arch-${(i * 12 + 1).toString().padLeft(3, '0')}';
          edges.add(OrchestratorEdge(from: a, to: b, directCount: 2));
        }
        expect(members.length, 303);
        expect(edges.length, 629);

        final closedMegaSnap = OrchestratorSnapshot(
          title: '已关闭 304 节点超大图',
          head: 606,
          closed: true,
          members: members,
          messages: messages,
          edges: edges,
        );

        int countMountedCards() => find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('graph-node-'),
            )
            .evaluate()
            .length;

        final tapped = <String>[];
        OrchestratorGraphView.debugLayoutComputeCount = 0;
        OrchestratorGraphView.debugStaticPictureBuildCount = 0;

        await tester.pumpWidget(
          _wrapGraph(
            closedMegaSnap,
            width: 580,
            height: 520,
            onTapNode: tapped.add,
          ),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        final state = tester.state(find.byType(OrchestratorGraphView));
        final viewport = tester.getRect(find.byType(InteractiveViewer));

        // 1. Default first-frame view: readable 85% focus centered on
        //    coordinator + leading rows, strictly <= 32 mounted cards.
        expect(OrchestratorGraphView.debugNodeRectsFor(state).length, 304);
        expect(OrchestratorGraphView.debugPreparedEdgeCountFor(state), 629);
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isFalse);
        expect(find.byKey(const ValueKey('graph-scope-toggle')), findsNothing);
        expect(
          OrchestratorGraphView.debugFitScaleFor(state),
          closeTo(0.85, 0.02),
        );
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isFalse);

        final coordCard = find.byKey(const ValueKey('graph-node-coordinator'));
        expect(coordCard, findsOneWidget);
        final coordScreen = tester.getRect(coordCard);
        expect(coordScreen.left, greaterThanOrEqualTo(viewport.left));
        expect(coordScreen.right, lessThanOrEqualTo(viewport.right));
        expect(coordScreen.top, greaterThanOrEqualTo(viewport.top));
        expect(
          (coordScreen.center.dx - viewport.center.dx).abs(),
          lessThan(4.0),
          reason: 'Coordinator must stay dead-center horizontally on 304-node historical-only board!',
        );

        final initialMounted = countMountedCards();
        expect(initialMounted, greaterThan(4));
        expect(initialMounted, lessThanOrEqualTo(32));
        expect(
          OrchestratorGraphView.debugMountedNodeCardCountFor(state),
          initialMounted,
        );

        // 2. Tap Overview -> Canvas LOD mode with ZERO mounted `_GraphNodeCard`
        //    widgets (never exploding to 304!).
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isTrue);
        expect(OrchestratorGraphView.debugLodTierNameFor(state), 'canvasMicro');
        expect(countMountedCards(), 0);
        expect(OrchestratorGraphView.debugMountedNodeCardCountFor(state), 0);

        // 3. Continuous pan & zoom in Overview LOD (including crossing the
        //    16px card-height micro <-> detail boundary) MUST trigger ZERO
        //    layout recomputes and ZERO static Picture rebuilds!
        final layoutsInOverview = OrchestratorGraphView.debugLayoutComputeCount;
        final picturesInOverview =
            OrchestratorGraphView.debugStaticPictureBuildCount;

        // Pan repeatedly across the 304-node overview.
        for (final delta in const [
          Offset(60, 40),
          Offset(-90, -50),
          Offset(30, 10),
        ]) {
          await tester.dragFrom(viewport.center, delta);
          await tester.pump();
        }

        // Zoom smoothly in across micro (<16px card height) -> detail (>=16px
        // card height) LOD boundary and back out while remaining in Canvas LOD.
        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewport.center,
              scrollDelta: const Offset(0, -40),
            ),
          );
          await tester.pump();
        }
        expect(
          OrchestratorGraphView.debugLodTierNameFor(state),
          'canvasDetail',
        );
        expect(countMountedCards(), 0);

        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewport.center,
              scrollDelta: const Offset(0, 40),
            ),
          );
          await tester.pump();
        }
        expect(OrchestratorGraphView.debugLodTierNameFor(state), 'canvasMicro');

        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsInOverview,
        );
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          picturesInOverview,
        );
        expect(countMountedCards(), 0);

        // 4. Hover & tap in 304-node Overview LOD: O(log N) spatial hit-test
        //    sets hovered node cleanly (zero Picture/layout rebuilds) and fires
        //    `onTapNode(name)` accurately for worker cards (not coordinator).
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);

        for (final target in const ['coordinator', 'arch-150', 'arch-001']) {
          final pos = OrchestratorGraphView.debugNodeGlobalCenterFor(
            state,
            target,
          )!;
          await mouse.moveTo(pos);
          await tester.pump();
          expect(OrchestratorGraphView.debugHoveredNodeFor(state), target);
        }
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsInOverview,
        );
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          picturesInOverview,
        );

        // Tapping worker cards in LOD fires onTapNode; tapping coordinator does not.
        await tester.tapAt(
          OrchestratorGraphView.debugNodeGlobalCenterFor(state, 'arch-150')!,
        );
        await tester.pump();
        await tester.tapAt(
          OrchestratorGraphView.debugNodeGlobalCenterFor(state, 'arch-001')!,
        );
        await tester.pump();
        await tester.tapAt(
          OrchestratorGraphView.debugNodeGlobalCenterFor(state, 'coordinator')!,
        );
        await tester.pump();
        expect(tapped, ['arch-150', 'arch-001']);

        // 5. Return to near-view focus -> restores interactive `_GraphNodeCard`
        //    widgets cleanly and remains strictly <= 32, with 0 Picture rebuilds!
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isFalse);
        final restoredCount = countMountedCards();
        expect(restoredCount, greaterThan(4));
        expect(restoredCount, lessThanOrEqualTo(32));
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          picturesInOverview,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsInOverview,
        );
        expect(
          OrchestratorGraphView.debugActivePictureCountFor(state),
          lessThanOrEqualTo(3),
        );

        // 6. Theme brightness change retires old `ui.Picture`s safely post-frame
        //    and keeps live picture count strictly bounded, then unmount
        //    disposes all native `ui.Picture` instances cleanly.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: SizedBox(
                width: 580,
                height: 520,
                child: OrchestratorGraphView(
                  snapshot: closedMegaSnap,
                  fillHeight: true,
                  onTapNode: tapped.add,
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        final darkState = tester.state(find.byType(OrchestratorGraphView));
        expect(
          OrchestratorGraphView.debugActivePictureCountFor(darkState),
          lessThanOrEqualTo(3),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P1-1 regression: removing a dragged node mid-drag or flipping activeOnly clears active drag state, prevents stale offsets on respawn, and preserves 304-node Overview LOD',
      (tester) async {
        final boardKey = Object();
        final baseTs = DateTime.utc(2026, 12, 30, 15, 0);

        OrchestratorSnapshot buildSnap({
          required bool includeVictim,
          bool victimWorking = true,
          bool keepSecondActive = true,
        }) {
          final members = <OrchestratorMemberView>[
            for (var i = 1; i <= 301; i++)
              OrchestratorMemberView(
                name: 'h-${i.toString().padLeft(3, '0')}',
                sessionId: 'sid-h-$i',
                agent: 'codex',
                agentLabel: 'Codex',
                model: 'gpt-5.4-codex',
                status: OrchestratorLiveStatus.stopped,
                taskDone: true,
                lastPostSeq: i,
              ),
            if (keepSecondActive)
              OrchestratorMemberView(
                name: 'active-anchor',
                sessionId: 'sid-anchor',
                agent: 'antigravity',
                agentLabel: 'Antigravity',
                model: 'gemini-4-neon',
                status: OrchestratorLiveStatus.working,
                lastPostSeq: 400,
              ),
            if (includeVictim)
              OrchestratorMemberView(
                name: 'drag-victim',
                sessionId: 'sid-victim',
                agent: 'antigravity',
                agentLabel: 'Antigravity',
                model: 'gemini-4-neon',
                status: victimWorking
                    ? OrchestratorLiveStatus.working
                    : OrchestratorLiveStatus.stopped,
                taskDone: !victimWorking,
                lastPostSeq: 401,
              ),
          ];
          final edges = <OrchestratorEdge>[
            for (var i = 1; i <= 301; i++)
              OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'h-${i.toString().padLeft(3, '0')}',
                directCount: 1,
              ),
            if (keepSecondActive)
              const OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'active-anchor',
                directCount: 2,
              ),
            if (includeVictim)
              const OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'drag-victim',
                directCount: 2,
              ),
            if (includeVictim && keepSecondActive)
              const OrchestratorEdge(
                from: 'drag-victim',
                to: 'active-anchor',
                directCount: 1,
              ),
          ];
          return OrchestratorSnapshot(
            title: 'Drag eviction guard',
            head: 402,
            members: members,
            messages: [
              OrchestratorBoardMessage(
                seq: 400,
                ts: baseTs,
                from: orchestratorCoordinatorName,
                text: '@active-anchor start',
                mentions: const ['active-anchor'],
              ),
            ],
            edges: edges,
          );
        }

        int countMountedCards() => find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('graph-node-'),
            )
            .evaluate()
            .length;

        // 1. Mount in Active-only focus (coordinator + active-anchor + drag-victim).
        await tester.pumpWidget(
          _wrapGraph(buildSnap(includeVictim: true), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsActiveOnlyFor(state), isTrue);

        final victimFinder = find.byKey(
          const ValueKey('graph-node-drag-victim'),
        );
        expect(victimFinder, findsOneWidget);
        final victimBaseRect = OrchestratorGraphView.debugNodeRectsFor(
          state,
        )['drag-victim']!;

        // 2. Press & drag `drag-victim` and KEEP pointer held down (no `up()`).
        final drag = await tester.startGesture(
          tester.getCenter(victimFinder),
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(12, 0));
        await tester.pump();
        final staticPainterBefore = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-painter')),
            )
            .painter!;
        await drag.moveBy(const Offset(40, 28));
        await tester.pump();
        final staticPainterDuring = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-painter')),
            )
            .painter!;
        expect(
          OrchestratorGraphView.debugDraggingNodeFor(state),
          'drag-victim',
        );
        // P2 guard: `_StaticGraphEdgesPainter` must NOT repaint per drag pixel!
        expect(staticPainterDuring.shouldRepaint(staticPainterBefore), isFalse);

        // 3. While still holding the drag gesture, remove `drag-victim` from
        //    the snapshot -> Flutter unmounts its GestureDetector without
        //    firing `onPanEnd`; drag state MUST clear immediately!
        await tester.pumpWidget(
          _wrapGraph(buildSnap(includeVictim: false), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
        expect(OrchestratorGraphView.debugDraggingNodeFor(state), isNull);
        await drag.up();
        await drag.removePointer();
        await _pumpFrames(tester);

        // 4. Respawn `drag-victim` -> MUST NOT inherit stale drag offset!
        await tester.pumpWidget(
          _wrapGraph(buildSnap(includeVictim: true), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        final respawnedRect = OrchestratorGraphView.debugNodeRectsFor(
          state,
        )['drag-victim']!;
        expect(respawnedRect, equals(victimBaseRect));

        // 5. Demote `drag-victim` out of activeOnly scope mid-drag -> drag
        //    state also clears cleanly even though node remains in historical!
        final drag2 = await tester.startGesture(
          tester.getCenter(victimFinder),
          kind: PointerDeviceKind.mouse,
        );
        await drag2.moveBy(const Offset(18, 12));
        await tester.pump();
        expect(
          OrchestratorGraphView.debugDraggingNodeFor(state),
          'drag-victim',
        );
        await tester.pumpWidget(
          _wrapGraph(
            buildSnap(includeVictim: true, victimWorking: false),
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugDraggingNodeFor(state), isNull);
        await drag2.up();
        await drag2.removePointer();
        await _pumpFrames(tester);

        // 6. Switch to All (304 nodes) and tap Overview -> MUST enter Canvas
        //    LOD with 0 mounted cards (never stuck with LOD disabled!).
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugNodeRectsFor(state).length, 304);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isTrue);
        expect(countMountedCards(), 0);
        expect(OrchestratorGraphView.debugMountedNodeCardCountFor(state), 0);

        // 7. Reset back to near-view and verify another node (`active-anchor`)
        //    still drags smoothly.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isFalse);
        final anchorFinder = find.byKey(
          const ValueKey('graph-node-active-anchor'),
        );
        expect(anchorFinder, findsOneWidget);
        final anchorBefore = tester.getCenter(anchorFinder);
        final drag3 = await tester.startGesture(
          anchorBefore,
          kind: PointerDeviceKind.mouse,
        );
        await drag3.moveBy(const Offset(10, 0));
        await tester.pump();
        await drag3.moveBy(const Offset(24, 14));
        await tester.pump();
        await drag3.up();
        await drag3.removePointer();
        await _pumpFrames(tester);
        expect(
          tester.getCenter(anchorFinder).dx,
          greaterThan(anchorBefore.dx + 12),
        );
        expect(OrchestratorGraphView.debugDraggingNodeFor(state), isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P1-2 regression: hover overlay and LOD hover card painters invalidate cleanly when geometry or hovered node status changes while pointer stays stationary',
      (tester) async {
        final boardKey = Object();

        OrchestratorSnapshot makeSnap({
          required bool workerWorking,
          bool includeExtraNode = false,
        }) => OrchestratorSnapshot(
          title: 'Hover invalidation guard',
          head: 350,
          members: [
            for (var i = 1; i <= 300; i++)
              OrchestratorMemberView(
                name: 'hist-${i.toString().padLeft(3, '0')}',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.stopped,
                taskDone: true,
                lastPostSeq: i,
              ),
            OrchestratorMemberView(
              name: 'watched-worker',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              status: workerWorking
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.stopped,
              taskDone: !workerWorking,
              lastPostSeq: 310,
            ),
            if (includeExtraNode)
              OrchestratorMemberView(
                name: 'late-arrival',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.working,
                lastPostSeq: 320,
              ),
          ],
          edges: [
            for (var i = 1; i <= 300; i++)
              OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'hist-${i.toString().padLeft(3, '0')}',
                directCount: 1,
              ),
            const OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'watched-worker',
              directCount: 2,
            ),
            if (includeExtraNode)
              const OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'late-arrival',
                directCount: 1,
              ),
          ],
        );

        await tester.pumpWidget(
          _wrapGraph(makeSnap(workerWorking: true), boardKey: boardKey),
        );
        await _pumpFrames(tester);
        final state = tester.state(find.byType(OrchestratorGraphView));

        // Switch to All -> Overview LOD so both hover overlay and LOD hover
        // card painters are active when hovering `watched-worker`.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isTrue);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(
          OrchestratorGraphView.debugNodeGlobalCenterFor(
            state,
            'watched-worker',
          )!,
        );
        await tester.pump();
        expect(
          OrchestratorGraphView.debugHoveredNodeFor(state),
          'watched-worker',
        );

        final hoverPainter1 = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-hover-painter')),
            )
            .painter!;
        final lodCardPainter1 = tester
            .widget<CustomPaint>(
              find.byKey(
                const ValueKey('orchestrator-graph-lod-hover-card-painter'),
              ),
            )
            .painter!;

        // 1. Add a new member while pointer stays stationary -> layout geometry
        //    changes -> hover overlay painter MUST report shouldRepaint == true!
        await tester.pumpWidget(
          _wrapGraph(
            makeSnap(workerWorking: true, includeExtraNode: true),
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        final hoverPainter2 = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-hover-painter')),
            )
            .painter!;
        expect(hoverPainter2.shouldRepaint(hoverPainter1), isTrue);

        // 2. Transition `watched-worker` working -> done (stopped + taskDone)
        //    while hovering -> LOD hover card painter MUST report shouldRepaint!
        final lodCardPainterBeforeStatus = tester
            .widget<CustomPaint>(
              find.byKey(
                const ValueKey('orchestrator-graph-lod-hover-card-painter'),
              ),
            )
            .painter!;
        await tester.pumpWidget(
          _wrapGraph(
            makeSnap(workerWorking: false, includeExtraNode: true),
            boardKey: boardKey,
          ),
        );
        await _pumpFrames(tester);
        final lodCardPainterAfterStatus = tester
            .widget<CustomPaint>(
              find.byKey(
                const ValueKey('orchestrator-graph-lod-hover-card-painter'),
              ),
            )
            .painter!;
        expect(
          lodCardPainterAfterStatus.shouldRepaint(lodCardPainterBeforeStatus),
          isTrue,
        );
        expect(
          lodCardPainterAfterStatus.shouldRepaint(lodCardPainter1),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'active edge flow animates exclusively on coordinator <-> working curves (routed + synthesized), follows drags live with zero layout/Picture rebuilds, and stops on idle / disableAnimations / TickerMode(false)',
      (tester) async {
        final boardKey = Object();
        final ts = DateTime.utc(2026, 12, 31, 0, 10);

        OrchestratorSnapshot makeFlowSnap({
          required bool linkedWorking,
          required bool freshWorking,
        }) => OrchestratorSnapshot(
          title: 'Active edge flow',
          head: 4,
          members: [
            OrchestratorMemberView(
              name: 'worker-linked',
              sessionId: 'sid-linked',
              agent: 'antigravity',
              agentLabel: 'Antigravity',
              model: 'gemini-4-neon',
              status: linkedWorking
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.waiting,
              lastPostSeq: 3,
            ),
            OrchestratorMemberView(
              name: 'worker-fresh',
              sessionId: 'sid-fresh',
              agent: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
              status: freshWorking
                  ? OrchestratorLiveStatus.working
                  : OrchestratorLiveStatus.stopped,
              taskDone: !freshWorking,
              lastPostSeq: 4,
            ),
            OrchestratorMemberView(
              name: 'worker-waiting',
              sessionId: 'sid-waiting',
              agent: 'claude-code',
              agentLabel: 'Claude Code',
              model: 'claude-sonnet-4-6',
              status: OrchestratorLiveStatus.waiting,
              lastPostSeq: 2,
            ),
            OrchestratorMemberView(
              name: 'worker-stopped',
              sessionId: 'sid-stopped',
              agent: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
              status: OrchestratorLiveStatus.stopped,
              taskDone: true,
              lastPostSeq: 1,
            ),
          ],
          messages: [
            OrchestratorBoardMessage(
              seq: 1,
              ts: ts,
              from: orchestratorCoordinatorName,
              text: '@worker-linked @worker-waiting start',
              mentions: const ['worker-linked', 'worker-waiting'],
            ),
          ],
          edges: const [
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'worker-linked',
              directCount: 2,
            ),
            OrchestratorEdge(
              from: 'worker-linked',
              to: 'worker-waiting',
              directCount: 1,
            ),
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'worker-waiting',
              directCount: 1,
            ),
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'worker-stopped',
              directCount: 1,
            ),
          ],
        );

        Widget buildHost({
          required OrchestratorSnapshot snap,
          bool disableAnimations = false,
          bool tickerEnabled = true,
        }) => MaterialApp(
          theme: buildAppTheme(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: TickerMode(
              enabled: tickerEnabled,
              child: Scaffold(
                body: SizedBox(
                  width: 580,
                  height: 500,
                  child: OrchestratorGraphView(
                    snapshot: snap,
                    fillHeight: true,
                    boardKey: boardKey,
                    coordinatorAgent: 'antigravity',
                    coordinatorModel: '@plugin:antigravity/gemini-4-neon',
                    coordinatorStreaming: snap.runningCount > 0,
                  ),
                ),
              ),
            ),
          ),
        );

        OrchestratorGraphView.debugLayoutComputeCount = 0;
        OrchestratorGraphView.debugStaticPictureBuildCount = 0;

        await tester.pumpWidget(
          buildHost(
            snap: makeFlowSnap(linkedWorking: true, freshWorking: true),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('orchestrator-graph-active-flow-painter')),
          findsOneWidget,
        );

        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(state),
          isTrue,
        );

        // Strictly coordinator <-> `working` nodes ONLY: `worker-linked`
        // (matching existing routed edge) + `worker-fresh` (synthesized arc).
        // `worker-waiting` and `worker-stopped` MUST NOT receive flow tracks.
        final tracks = OrchestratorGraphView.debugActiveFlowTracksFor(state);
        expect(tracks.length, 2);
        final linkedTrack = tracks.singleWhere(
          (t) => t.workerId == 'worker-linked',
        );
        final freshTrack = tracks.singleWhere(
          (t) => t.workerId == 'worker-fresh',
        );
        expect(linkedTrack.synthesized, isFalse);
        expect(freshTrack.synthesized, isTrue);
        expect(
          tracks.any(
            (t) =>
                t.workerId == 'worker-waiting' ||
                t.workerId == 'worker-stopped',
          ),
          isFalse,
        );

        // Advance multiple animation frames -> phase advances smoothly with
        // ZERO layout recomputes, ZERO static Picture rebuilds, and ZERO
        // `_GraphNodeCard` widget rebuilds!
        final layoutsBeforeAnim = OrchestratorGraphView.debugLayoutComputeCount;
        final picsBeforeAnim =
            OrchestratorGraphView.debugStaticPictureBuildCount;
        final linkedWidgetBefore = tester.widget(
          find.byKey(const ValueKey('graph-node-worker-linked')),
        );
        final phase0 = OrchestratorGraphView.debugActiveFlowPhaseFor(state);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final phase1 = OrchestratorGraphView.debugActiveFlowPhaseFor(state);
        expect(phase1, isNot(closeTo(phase0, 1e-4)));
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsBeforeAnim,
        );
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          picsBeforeAnim,
        );
        expect(
          identical(
            tester.widget(
              find.byKey(const ValueKey('graph-node-worker-linked')),
            ),
            linkedWidgetBefore,
          ),
          isTrue,
        );

        // Dragging a `working` worker shifts its flow track tip live.
        final linkedTipBefore = linkedTrack.tip;
        final linkedCard = find.byKey(
          const ValueKey('graph-node-worker-linked'),
        );
        final workerDrag = await tester.startGesture(
          tester.getCenter(linkedCard),
          kind: PointerDeviceKind.mouse,
        );
        await workerDrag.moveBy(const Offset(12, 0));
        await tester.pump();
        await workerDrag.moveBy(const Offset(48, 20));
        await tester.pump();
        final linkedAfterWorkerDrag =
            OrchestratorGraphView.debugActiveFlowTracksFor(state)
                .singleWhere((t) => t.workerId == 'worker-linked');
        expect(
          (linkedAfterWorkerDrag.tip - linkedTipBefore).distance,
          greaterThan(25.0),
        );
        await workerDrag.up();
        await workerDrag.removePointer();
        await tester.pump();

        // Dragging Coordinator shifts BOTH routed and synthesized tracks live.
        final coordStartBefore = OrchestratorGraphView.debugActiveFlowTracksFor(
          state,
        ).singleWhere((t) => t.workerId == 'worker-fresh').start;
        final coordCard = find.byKey(const ValueKey('graph-node-coordinator'));
        final coordDrag = await tester.startGesture(
          tester.getCenter(coordCard),
          kind: PointerDeviceKind.mouse,
        );
        await coordDrag.moveBy(const Offset(0, 12));
        await tester.pump();
        await coordDrag.moveBy(const Offset(36, 18));
        await tester.pump();
        final freshAfterCoordDrag =
            OrchestratorGraphView.debugActiveFlowTracksFor(state)
                .singleWhere((t) => t.workerId == 'worker-fresh');
        expect(
          (freshAfterCoordDrag.start - coordStartBefore).distance,
          greaterThan(20.0),
        );
        await coordDrag.up();
        await coordDrag.removePointer();
        await tester.pump();

        // MediaQuery(disableAnimations: true) immediately stops the loop.
        await tester.pumpWidget(
          buildHost(
            snap: makeFlowSnap(linkedWorking: true, freshWorking: true),
            disableAnimations: true,
          ),
        );
        await tester.pump();
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(state),
          isFalse,
        );

        // Re-enabling animations resumes cleanly; disabling TickerMode stops it.
        await tester.pumpWidget(
          buildHost(
            snap: makeFlowSnap(linkedWorking: true, freshWorking: true),
            disableAnimations: false,
            tickerEnabled: true,
          ),
        );
        await tester.pump();
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(state),
          isTrue,
        );

        await tester.pumpWidget(
          buildHost(
            snap: makeFlowSnap(linkedWorking: true, freshWorking: true),
            tickerEnabled: false,
          ),
        );
        await tester.pump();
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(state),
          isFalse,
        );

        // Stopping all `working` workers (-> waiting / stopped) clears tracks
        // and stops the loop completely (0% CPU).
        await tester.pumpWidget(
          buildHost(
            snap: makeFlowSnap(linkedWorking: false, freshWorking: false),
            tickerEnabled: true,
          ),
        );
        await tester.pump();
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(state),
          isFalse,
        );
        expect(OrchestratorGraphView.debugActiveFlowTrackCountFor(state), 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P0-1 regression: LOD uses bounded GPU ui.Image rasters (<=2048/2560px) with memory-pressure & dispose cleanup, while widgets tier uses viewport-culled batched edge paths',
      (tester) async {
        final snap = _buildScreenshotScaleSnapshot();
        OrchestratorGraphView.debugLayoutComputeCount = 0;
        OrchestratorGraphView.debugStaticPictureBuildCount = 0;

        await tester.pumpWidget(_wrapGraph(snap, width: 580, height: 520));
        await _pumpFrames(tester);

        // Switch to All (303 nodes, 625 edges) at 85% near-view `widgets` tier.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        final state = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isFalse);
        expect(OrchestratorGraphView.debugPreparedEdgeCountFor(state), 625);

        // Widgets tier MUST NOT bake full-world LOD textures and MUST cull
        // off-screen edges into a small number of batched `drawPath` calls.
        expect(OrchestratorGraphView.debugActivePictureCountFor(state), 0);
        expect(OrchestratorGraphView.debugRasterImageCountFor(state), 0);
        final drawnInWidgets =
            OrchestratorGraphView.debugLastWidgetsDrawnEdgeCountFor(state);
        final drawCallsInWidgets =
            OrchestratorGraphView.debugLastWidgetsEdgeDrawCallCountFor(state);
        expect(drawnInWidgets, greaterThan(0));
        expect(drawnInWidgets, lessThan(625));
        expect(drawCallsInWidgets, greaterThan(0));
        expect(drawCallsInWidgets, lessThanOrEqualTo(10));

        // Default 85% focus has top margin > 24px -> EdgeFadeMask bypasses
        // both ShaderMaskLayer and opaque overlay cleanly.
        final mask = tester.renderObject<RenderEdgeFadeMask>(
          find.byType(EdgeFadeMask),
        );
        expect(mask.debugLayer, isNull);
        expect(mask.debugPaintedOpaqueOverlay, isFalse);

        // Enter Overview (`canvasMicro` LOD): bakes 3 bounded GPU `ui.Image`
        // textures (static edges <= 2048px, micro <= 2048px, detail <= 2560px).
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isTrue);
        expect(OrchestratorGraphView.debugLodTierNameFor(state), 'canvasMicro');
        expect(OrchestratorGraphView.debugActivePictureCountFor(state), 3);
        expect(OrchestratorGraphView.debugRasterImageCountFor(state), 3);

        final sizes = OrchestratorGraphView.debugRasterImageSizesFor(state);
        expect(sizes.edges, isNotNull);
        expect(sizes.lodMicro, isNotNull);
        expect(sizes.lodDetail, isNotNull);
        expect(
          math.max(sizes.edges!.width, sizes.edges!.height),
          lessThanOrEqualTo(2048.0),
        );
        expect(
          math.max(sizes.lodMicro!.width, sizes.lodMicro!.height),
          lessThanOrEqualTo(2048.0),
        );
        expect(
          math.max(sizes.lodDetail!.width, sizes.lodDetail!.height),
          lessThanOrEqualTo(2560.0),
        );

        // Panning and zooming micro <-> detail <-> micro triggers 0 texture
        // rebuilds and keeps active count strictly <= 3.
        final buildsSteady = OrchestratorGraphView.debugStaticPictureBuildCount;
        final viewport = tester.getRect(find.byType(InteractiveViewer));
        await tester.dragFrom(viewport.center, const Offset(50, 30));
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewport.center,
              scrollDelta: const Offset(0, -40),
            ),
          );
          await tester.pump();
        }
        expect(
          OrchestratorGraphView.debugLodTierNameFor(state),
          'canvasDetail',
        );
        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewport.center,
              scrollDelta: const Offset(0, 40),
            ),
          );
          await tester.pump();
        }
        expect(OrchestratorGraphView.debugLodTierNameFor(state), 'canvasMicro');
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          buildsSteady,
        );
        expect(
          OrchestratorGraphView.debugActivePictureCountFor(state),
          lessThanOrEqualTo(3),
        );

        // Memory pressure while in `canvasMicro` releases the inactive
        // `detail` texture immediately while keeping visible textures alive.
        tester.binding.handleMemoryPressure();
        await _pumpFrames(tester, 2);
        expect(OrchestratorGraphView.debugActivePictureCountFor(state), 2);
        expect(
          OrchestratorGraphView.debugRasterImageSizesFor(state).lodDetail,
          isNull,
        );

        // Returning to `widgets` mode and receiving memory pressure drops all
        // LOD textures to 0.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(state), isFalse);
        tester.binding.handleMemoryPressure();
        await _pumpFrames(tester, 2);
        expect(OrchestratorGraphView.debugActivePictureCountFor(state), 0);
        expect(OrchestratorGraphView.debugRasterImageCountFor(state), 0);

        // Re-enter Overview then unmount -> `dispose` zeroes all active layers.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugRasterImageCountFor(state), 3);

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 2);
        expect(OrchestratorGraphView.debugActivePictureCountFor(state), 0);
        expect(OrchestratorGraphView.debugRasterImageCountFor(state), 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Task B & P0-2 regression: scope toggle sits top-left (>=14px) outside EdgeFadeMask, solid IslandSurface uses zero-saveLayer opaque top fade strip when scrolled into top 24px, and glass theme uses gated ShaderMaskLayer',
      (tester) async {
        final previous = WorkbenchThemeService.instance;
        final themes = WorkbenchThemeService();
        WorkbenchThemeService.instance = themes;
        addTearDown(() {
          WorkbenchThemeService.instance = previous;
          themes.dispose();
        });

        final snap = _buildScreenshotScaleSnapshot();

        Future<void> pumpInIsland({required String themeName}) async {
          themes.restore(setting: themeName);
          await tester.runAsync(themes.initialize);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('island-$themeName'),
              theme: buildAppTheme(),
              home: Scaffold(
                body: SizedBox(
                  width: 580,
                  height: 520,
                  child: IslandSurface(
                    color: AppColors.code,
                    child: OrchestratorGraphView(
                      snapshot: snap,
                      fillHeight: true,
                      coordinatorAgent: 'antigravity',
                      coordinatorModel: '@plugin:antigravity/gemini-4-neon',
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester);
        }

        // 1. Solid theme (Bao Dark) inside IslandSurface.
        await pumpInIsland(themeName: ThemeSettingDefaults.colorThemeDark);
        expect(ThemeSurfaceStyle.current, isNull);
        expect(tester.takeException(), isNull);

        final canvasRect = tester.getRect(find.byType(OrchestratorGraphView));
        final toggleFinder = find.byKey(const ValueKey('graph-scope-toggle'));
        expect(toggleFinder, findsOneWidget);
        final toggleRect = tester.getRect(toggleFinder);

        // Task B geometry: left side (`left < width / 2`) & `top >= 14`, and
        // strictly outside `EdgeFadeMask` (as is `_CanvasZoomControls`).
        expect(
          toggleRect.left - canvasRect.left,
          lessThan(canvasRect.width / 2),
        );
        expect(toggleRect.left - canvasRect.left, closeTo(12.0, 0.5));
        expect(toggleRect.top - canvasRect.top, greaterThanOrEqualTo(14.0));
        expect(
          find.ancestor(of: toggleFinder, matching: find.byType(EdgeFadeMask)),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey('canvas-zoom-controls')),
            matching: find.byType(EdgeFadeMask),
          ),
          findsNothing,
        );

        // Switch to All (85% focus, top margin 34px > 24px): EdgeFadeMask is
        // bypassed with 0 ShaderMaskLayer and 0 opaque overlay.
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        final solidMask = tester.renderObject<RenderEdgeFadeMask>(
          find.byType(EdgeFadeMask),
        );
        expect(solidMask.debugLayer, isNull);
        expect(solidMask.debugPaintedOpaqueOverlay, isFalse);

        // Pan canvas UP so nodes scroll into the top 24px fade band:
        // Solid theme paints ONLY the 24px opaque backdrop strip (0 saveLayer!).
        final viewport = tester.getRect(find.byType(InteractiveViewer));
        await tester.dragFrom(viewport.center, const Offset(0, -120));
        await _pumpFrames(tester);
        expect(solidMask.debugLayer, isNull);
        expect(solidMask.debugPaintedOpaqueOverlay, isTrue);

        // 2. Optical glass theme (Obsidian Indigo) uses gated ShaderMaskLayer
        //    when content enters top 24px and bypasses when clear.
        await pumpInIsland(
          themeName: ThemeSettingDefaults.colorThemeObsidianIndigo,
        );
        expect(ThemeSurfaceStyle.current, isNotNull);
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        final glassMask = tester.renderObject<RenderEdgeFadeMask>(
          find.byType(EdgeFadeMask),
        );
        expect(glassMask.debugLayer, isNull);
        expect(glassMask.debugPaintedOpaqueOverlay, isFalse);

        await tester.dragFrom(viewport.center, const Offset(0, -120));
        await _pumpFrames(tester);
        expect(glassMask.debugLayer, isA<ShaderMaskLayer>());
        expect(glassMask.debugPaintedOpaqueOverlay, isFalse);

        // 3. Pixel-level verification of `EdgeFadeMask(opaqueBackdropColor: ...)`:
        //    blends smoothly from backdrop at y=0 to untouched child below fadeLen
        //    with zero ShaderMaskLayer (`debugLayer == null`).
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(200, 120);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          const ColoredBox(
            color: Color(0xFF000000),
            child: EdgeFadeMask(
              top: true,
              bottom: false,
              fadeLength: 24,
              fadeOffset: 0,
              opaqueBackdropColor: Color(0xFF000000),
              child: SizedBox.expand(
                child: ColoredBox(color: Color(0xFFFFFFFF)),
              ),
            ),
          ),
        );
        await tester.pump();
        final pixelMask = tester.renderObject<RenderEdgeFadeMask>(
          find.byType(EdgeFadeMask),
        );
        expect(pixelMask.debugLayer, isNull);
        expect(pixelMask.debugPaintedOpaqueOverlay, isTrue);

        final layer =
            tester.binding.renderViews.first.debugLayer! as OffsetLayer;
        final image = (await tester.runAsync(
          () => layer.toImage(const Rect.fromLTWH(0, 0, 200, 60)),
        ))!;
        addTearDown(image.dispose);
        final bytes = (await tester.runAsync(
          () => image.toByteData(format: ImageByteFormat.rawRgba),
        ))!;
        int greenAt(int y) => bytes.getUint8((y * image.width + 100) * 4 + 1);
        expect(greenAt(0), lessThan(20));
        expect(greenAt(12), inInclusiveRange(95, 165));
        expect(greenAt(30), 255);
      },
    );
  });
}
