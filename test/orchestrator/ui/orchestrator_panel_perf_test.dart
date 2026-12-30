import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_board_dock.dart';
import 'package:baocode/orchestrator/ui/orchestrator_graph_view.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart'
    show ThemeSettingDefaults, WorkbenchThemeService;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _PerfHostDelegate extends NoopOrchestratorHostDelegate {
  _PerfHostDelegate([Map<String, OrchestratorLiveProbe>? probes])
    : _probes = Map<String, OrchestratorLiveProbe>.of(probes ?? const {});

  final Map<String, OrchestratorLiveProbe> _probes;

  void setProbe(String name, OrchestratorLiveProbe probe) {
    _probes[name] = probe;
  }

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      _probes[name] ??
      (sessionId != null ? _probes[sessionId] : null) ??
      OrchestratorLiveProbe.empty;
}

/// Builds a deterministic large-scale board fixture with [memberCount] workers
/// (including [workingCount] streaming workers and [killedCount] killed
/// workers) and [totalEvents] total board events, loaded directly via store
/// restore so fixture construction stays fast in widget tests.
Future<({OrchestratorRuntime runtime, _PerfHostDelegate host})>
_buildLargeBoardFixture({
  required String sessionId,
  int memberCount = 250,
  int workingCount = 5,
  int killedCount = 50,
  int totalEvents = 3000,
  bool includeHugeTailMessage = false,
}) async {
  final storage = MemoryOrchestratorBoardStorage();
  final store = OrchestratorBoardStore(storage: storage);
  final baseTs = DateTime.utc(2026, 12, 30, 8, 0, 0);

  final probes = <String, OrchestratorLiveProbe>{};
  var seq = 0;

  Future<void> addEvent(OrchestratorEvent e) async {
    await storage.appendLine(sessionId, e.toJsonLine());
  }

  // Event 1: title
  await addEvent(
    OrchestratorEvent(
      seq: ++seq,
      ts: baseTs,
      type: OrchestratorEventType.title,
      title: '大规模性能压测看板',
    ),
  );

  // Events 2..(memberCount + 1): spawn 250 workers
  for (var i = 1; i <= memberCount; i++) {
    final name = 'w-${i.toString().padLeft(3, '0')}';
    final isKilled = i > memberCount - killedCount;
    final isWorking = i <= workingCount;
    if (!isKilled) {
      probes[name] = OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: isWorking,
        stepsCount: isWorking ? 12 : 4,
        currentActivity: isWorking ? '执行切片 $i 编译与单测' : '',
      );
    }
    await addEvent(
      OrchestratorEvent(
        seq: ++seq,
        ts: baseTs.add(Duration(seconds: seq)),
        type: OrchestratorEventType.spawn,
        name: name,
        sessionId: 'sid-$name',
        agent: i % 3 == 0
            ? 'codex'
            : (i % 3 == 1 ? 'antigravity' : 'claude-code'),
        model: i % 3 == 0
            ? '@plugin:codex/gpt-5.4-codex'
            : (i % 3 == 1
                  ? '@plugin:antigravity/gemini-4-neon'
                  : 'claude-sonnet-4-6'),
        effort: i.isEven ? 'high' : '',
        brief: '负责模块 $name 的实现与回归校验',
      ),
    );
  }

  // Kill the trailing [killedCount] workers.
  for (var i = memberCount - killedCount + 1; i <= memberCount; i++) {
    final name = 'w-${i.toString().padLeft(3, '0')}';
    await addEvent(
      OrchestratorEvent(
        seq: ++seq,
        ts: baseTs.add(Duration(seconds: seq)),
        type: OrchestratorEventType.kill,
        name: name,
        reason: 'completed',
      ),
    );
  }

  // Fill remaining events up to [totalEvents] with realistic cross-worker and
  // coordinator posts (including citations and peer mentions).
  final liveCount = memberCount - killedCount;
  while (seq < totalEvents) {
    final nextSeq = seq + 1;
    final isLast = nextSeq == totalEvents;
    final senderIdx = (nextSeq % liveCount) + 1;
    final targetIdx = ((nextSeq + 1) % liveCount) + 1;
    final sender = 'w-${senderIdx.toString().padLeft(3, '0')}';
    final target = nextSeq % 5 == 0
        ? orchestratorCoordinatorName
        : 'w-${targetIdx.toString().padLeft(3, '0')}';
    final text = isLast && includeHugeTailMessage
        ? '@$target [done] 参考 #2 完成全量收尾：\n${List.filled(400, '长日志片段\t包含换行\n和多空格   测试正文').join(' ')}'
        : '@$target 第 $nextSeq 条同步进展，参考 #2 并验证模块输出';
    await addEvent(
      OrchestratorEvent(
        seq: ++seq,
        ts: baseTs.add(Duration(seconds: seq)),
        type: OrchestratorEventType.post,
        from: sender,
        text: text,
        mentions: [target],
        isDone: isLast && includeHugeTailMessage,
      ),
    );
  }

  final host = _PerfHostDelegate(probes);
  final runtime = OrchestratorRuntime(
    runtimeId: 'perf-$sessionId',
    sessionId: sessionId,
    host: host,
    boardStore: store,
    clock: () => baseTs.add(Duration(seconds: ++seq)),
  );
  await runtime.loadFromDisk(sessionId);
  runtime.enter();
  return (runtime: runtime, host: host);
}

Widget _wrapLargeDock(
  OrchestratorRuntime runtime, {
  double width = 620,
  double height = 540,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: SizedBox(
        width: width,
        height: height,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: width,
            child: OrchestratorBoardDock(runtime: runtime),
          ),
        ),
      ),
    ),
  );
}

int _countKeyPrefix(WidgetTester tester, String prefix) {
  return find
      .byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(prefix),
      )
      .evaluate()
      .length;
}

int _countRenderObjects(RenderObject root) {
  var total = 1;
  void visit(RenderObject child) {
    total += 1;
    child.visitChildren(visit);
  }

  root.visitChildren(visit);
  return total;
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 5]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  group('Orchestrator panel performance & virtualization (250 members, 3000 events)', () {
    test('OrchestratorEventFolder matches full foldOrchestratorBoard and preserves messages/edges identity across live probe ticks', () async {
      final fixture = await _buildLargeBoardFixture(sessionId: 'perf-folder-1');
      final runtime = fixture.runtime;
      final host = fixture.host;
      addTearDown(runtime.dispose);

      final snap0 = runtime.snapshot;
      expect(snap0.members.length, 250);
      expect(snap0.head, 3000);
      expect(snap0.messages.length, greaterThan(2900));

      // Verify incremental folder output is 100% identical to reference fold.
      final refSnap = foldOrchestratorBoard(
        runtime.events,
        probeMember: host.probeMember,
      );
      expect(snap0, equals(refSnap));

      // 50 consecutive streaming live ticks must reuse exact `messages` and
      // `edges` references (zero event replay) and finish swiftly.
      final sw = Stopwatch()..start();
      for (var tick = 1; tick <= 50; tick++) {
        host.setProbe(
          'w-001',
          OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 12 + tick,
            currentActivity: 'streaming batch $tick',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        final snap = runtime.snapshot;
        expect(identical(snap.messages, snap0.messages), isTrue);
        expect(identical(snap.edges, snap0.edges), isTrue);
        expect(snap.memberByNameOrSession('w-001')?.stepsCount, 12 + tick);
      }
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));

      // Appending 1 new post stays consistent with full reference fold.
      await runtime.postMessage(from: 'w-001', text: '@w-002 增量追加事件校验');
      final afterPost = runtime.snapshot;
      final refAfterPost = foldOrchestratorBoard(
        runtime.events,
        probeMember: host.probeMember,
        lastReadSeq: {for (final m in afterPost.members) m.name: m.lastReadSeq},
      );
      expect(afterPost.head, 3001);
      expect(afterPost.messages.length, snap0.messages.length + 1);
      expect(afterPost.members, equals(refAfterPost.members));
      expect(afterPost.edges, equals(refAfterPost.edges));
    });

    testWidgets(
      'Overview tab virtually scrolls 250 members (active + killed) mounting only viewport rows',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-overview-1',
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargeDock(runtime));
        await _pumpFrames(tester);

        // Expand dock -> lands on Overview tab.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        // Must mount only a bounded viewport slice, NOT all 200 live members.
        final mountedLive = _countKeyPrefix(tester, 'orchestrator-member-w-');
        expect(mountedLive, greaterThan(5));
        expect(mountedLive, lessThan(35));

        // First working member is visible; far-down member is NOT mounted yet.
        expect(
          find.byKey(const ValueKey('orchestrator-member-w-001')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-member-w-180')),
          findsNothing,
        );

        // Scroll far down -> later members mount while top member unmounts.
        final overviewScroll = find.byKey(
          const ValueKey('orchestrator-overview-scroll'),
        );
        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: overviewScroll,
            matching: find.byType(Scrollable),
          ),
        );
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await _pumpFrames(tester);

        expect(
          find.byKey(const ValueKey('orchestrator-member-w-001')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-toggle-killed')),
          findsOneWidget,
        );

        // Expand 50 killed members -> still mounts only a bounded slice.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-toggle-killed')),
        );
        await _pumpFrames(tester);
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await _pumpFrames(tester);

        final mountedWithKilled = _countKeyPrefix(
          tester,
          'orchestrator-member-w-',
        );
        expect(mountedWithKilled, greaterThan(5));
        expect(mountedWithKilled, lessThan(35));
        expect(
          find.byKey(const ValueKey('orchestrator-member-w-250')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Board tab virtually scrolls 3000 messages & 250 filter chips, auto-follows bottom, filters, and jumps to #seq citations',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-board-1',
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargeDock(runtime));
        await _pumpFrames(tester);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-board')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        // Vertical feed mounts only a small slice near the bottom (#3000),
        // NEVER all ~2950 messages!
        final mountedMsgs = _countKeyPrefix(tester, 'board-msg-');
        // Note: `board-msg-model-<seq>` also starts with `board-msg-`, so count
        // strictly row keys (`board-msg-<digits>`).
        final mountedRows = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  RegExp(r'^board-msg-\d+$')
                      .hasMatch((w.key! as ValueKey<String>).value),
            )
            .evaluate()
            .length;
        expect(mountedMsgs, greaterThan(0));
        expect(mountedRows, greaterThan(2));
        expect(mountedRows, lessThan(30));

        // Horizontal poster filter strip also mounts only visible chips, NOT
        // all 251 posters!
        final mountedChips = _countKeyPrefix(tester, 'board-filter-');
        expect(mountedChips, greaterThan(2));
        expect(mountedChips, lessThan(25));

        // Auto-scrolled to the latest message (#3000); earliest (#2) is NOT
        // mounted.
        expect(find.byKey(const ValueKey('board-msg-3000')), findsOneWidget);
        expect(find.byKey(const ValueKey('board-msg-2')), findsNothing);

        // Appending a new message while at bottom auto-follows to #3001.
        await runtime.postMessage(
          from: 'w-001',
          text: '@w-002 新增消息验证自动追底，引用 #2',
        );
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-3001')), findsOneWidget);

        // Scroll up to top -> #2 mounts, #3001 unmounts, jump-latest appears.
        final boardScroll = find.byKey(
          const ValueKey('orchestrator-board-scroll'),
        );
        final scrollView = tester.widget<BoxScrollView>(boardScroll);
        scrollView.controller!.jumpTo(0);
        await _pumpFrames(tester);

        expect(find.byKey(const ValueKey('board-msg-2')), findsOneWidget);
        expect(find.byKey(const ValueKey('board-msg-3001')), findsNothing);
        expect(find.byKey(const ValueKey('board-jump-latest')), findsOneWidget);

        // Appending #3002 while scrolled up shows `最新 (+1)`.
        await runtime.postMessage(from: 'w-002', text: '@w-001 验证未读计数与引用跳转 #2');
        await _pumpFrames(tester);
        expect(find.text('最新 (+1)'), findsOneWidget);

        // Tapping `最新 (+1)` jumps straight back to #3002 cleanly.
        await tester.tap(find.byKey(const ValueKey('board-jump-latest')));
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-3002')), findsOneWidget);
        expect(find.byKey(const ValueKey('board-jump-latest')), findsNothing);

        // Clicking `#2` citation inside `#3002` jumps directly to `#2` and
        // highlights it without mounting all 3000 rows!
        final cite = find.byKey(const ValueKey('board-cite-3002-2'));
        expect(cite, findsOneWidget);
        await tester.tap(cite);
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-2')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('board-msg-highlight-2')),
          findsOneWidget,
        );
        final mountedAfterJump = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  RegExp(r'^board-msg-\d+$')
                      .hasMatch((w.key! as ValueKey<String>).value),
            )
            .evaluate()
            .length;
        expect(mountedAfterJump, lessThan(30));

        // Poster filter narrows messages and resets cleanly to `全部`.
        // Note: `w-103` is the first worker poster in chronological order
        // (while `w-001` is far right and lazily culled until scrolled).
        expect(find.byKey(const ValueKey('board-filter-w-001')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('board-filter-w-103')));
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-3002')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('board-filter-all')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Graph tab viewport-culls 250 nodes and skips caption regex & layout recomputation on live ticks, hover, and status changes',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-graph-1',
          includeHugeTailMessage: true,
        );
        final runtime = fixture.runtime;
        final host = fixture.host;
        addTearDown(runtime.dispose);

        OrchestratorGraphView.debugCaptionComputeCount = 0;
        OrchestratorGraphView.debugLayoutComputeCount = 0;

        await tester.pumpWidget(_wrapLargeDock(runtime));
        await _pumpFrames(tester);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        // Viewport culling: mounts only a bounded subset of the 251 nodes.
        final mountedNodes = _countKeyPrefix(tester, 'graph-node-');
        expect(mountedNodes, greaterThan(4));
        expect(mountedNodes, lessThan(45));

        final captionCountAfterInit =
            OrchestratorGraphView.debugCaptionComputeCount;
        final layoutCountAfterInit =
            OrchestratorGraphView.debugLayoutComputeCount;
        expect(captionCountAfterInit, greaterThan(0));
        expect(layoutCountAfterInit, greaterThan(0));

        // 25 live streaming activity / step-count ticks MUST trigger ZERO
        // caption regex recomputes and ZERO graph layout recomputes.
        for (var i = 1; i <= 25; i++) {
          host.setProbe(
            'w-001',
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 20 + i,
              currentActivity: 'token burst $i',
            ),
          );
          runtime.notifyLiveChanged(structural: false);
          await tester.pump();
        }
        expect(
          OrchestratorGraphView.debugCaptionComputeCount,
          captionCountAfterInit,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Hovering a visible node and leaving MUST trigger ZERO caption regex
        // recomputes and ZERO layout recomputes (hover paints via notifier).
        final visibleNode = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('graph-node-'),
            )
            .first;
        final hoverGesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(hoverGesture.removePointer);
        await hoverGesture.addPointer(location: Offset.zero);
        await hoverGesture.moveTo(tester.getCenter(visibleNode));
        await tester.pump();
        await hoverGesture.moveTo(Offset.zero);
        await tester.pump();

        expect(
          OrchestratorGraphView.debugCaptionComputeCount,
          captionCountAfterInit,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Single member status change (working -> waiting) with no new board
        // messages MUST NOT re-run caption regex or full graph layout!
        host.setProbe(
          'w-002',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: false,
            stepsCount: 15,
            currentActivity: '',
          ),
        );
        runtime.notifyLiveChanged();
        await tester.pump();

        expect(
          OrchestratorGraphView.debugCaptionComputeCount,
          captionCountAfterInit,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Panning across the 250-node canvas keeps mounted nodes bounded and
        // never re-runs caption regex or layout!
        final viewerRect = tester.getRect(find.byType(InteractiveViewer));
        await tester.dragFrom(
          Offset(viewerRect.left + 20, viewerRect.top + 12),
          const Offset(360, 0),
        );
        await _pumpFrames(tester);

        expect(_countKeyPrefix(tester, 'graph-node-'), lessThan(45));
        expect(
          OrchestratorGraphView.debugCaptionComputeCount,
          captionCountAfterInit,
        );
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Replay stepping works cleanly on a 3000-event board.
        await tester.tap(find.byKey(const ValueKey('graph-replay-start')));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('graph-replay-counter')))
              .data,
          startsWith('0/'),
        );

        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('graph-replay-counter')))
              .data,
          startsWith('1/'),
        );

        await tester.tap(find.byKey(const ValueKey('graph-replay-live')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'keeps RenderObject count bounded across Overview/Board/Graph in both Bao Light and Obsidian Indigo themes',
      (tester) async {
        final previous = WorkbenchThemeService.instance;
        final themes = WorkbenchThemeService();
        WorkbenchThemeService.instance = themes;
        addTearDown(() {
          WorkbenchThemeService.instance = previous;
          themes.dispose();
        });

        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-themes-1',
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        for (final themeName in const [
          ThemeSettingDefaults.colorThemeLight,
          ThemeSettingDefaults.colorThemeObsidianIndigo,
        ]) {
          themes.restore(setting: themeName);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('app-$themeName'),
              theme: buildAppTheme(),
              home: Scaffold(
                body: SizedBox(
                  width: 620,
                  height: 540,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SizedBox(
                      width: 620,
                      child: OrchestratorBoardDock(
                        key: ValueKey('dock-$themeName'),
                        runtime: runtime,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester);

          // Expand to Overview
          await tester.tap(
            find.byKey(const ValueKey('orchestrator-board-dock-header')),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          final dockRoot = tester.renderObject(
            find.byKey(const ValueKey('orchestrator-board-dock')),
          );
          expect(_countRenderObjects(dockRoot), lessThan(1400));

          // Switch to Board
          await tester.tap(
            find.byKey(const ValueKey('orchestrator-tab-board')),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          expect(_countRenderObjects(dockRoot), lessThan(1400));

          // Switch to Graph
          await tester.tap(
            find.byKey(const ValueKey('orchestrator-tab-graph')),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          expect(_countRenderObjects(dockRoot), lessThan(1400));
        }
      },
    );
  });
}
