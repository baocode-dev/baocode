import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_board_feed.dart';
import 'package:baocode/orchestrator/ui/orchestrator_graph_view.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart'
    show ThemeSettingDefaults, WorkbenchThemeService;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ContainerBoxParentData;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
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

Widget _wrapLargePanel(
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
        child: OrchestratorSidePanel(runtime: runtime),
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
      'Agents tab virtually scrolls 250 members (active + killed) mounting only viewport rows',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-overview-1',
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        // Must mount only a bounded viewport slice, NOT all 200 live members.
        final mountedLive = _countKeyPrefix(tester, 'orchestrator-member-w-');
        expect(mountedLive, greaterThan(5));
        expect(mountedLive, lessThan(45));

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
        expect(mountedWithKilled, lessThan(45));
        expect(
          find.byKey(const ValueKey('orchestrator-member-w-250')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Activity tab virtually scrolls 3000 messages & 250 filter chips, auto-follows bottom, filters, and jumps to #seq citations',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-board-1',
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-tab-activity')),
        );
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

        // Poster filter strip is removed.
        expect(_countKeyPrefix(tester, 'board-filter-'), 0);

        bool isJumpVisible() =>
            tester
                    .widget<AnimatedOpacity>(
                      find.byKey(const ValueKey('board-jump-latest-opacity')),
                    )
                    .opacity ==
                1.0 &&
            !tester
                .widget<IgnorePointer>(
                  find.byKey(const ValueKey('board-jump-latest-ignore')),
                )
                .ignoring;

        // Auto-scrolled to the latest message (#3000); earliest (#2) is NOT
        // mounted and scroll-to-bottom button is hidden.
        expect(find.byKey(const ValueKey('board-msg-3000')), findsOneWidget);
        expect(find.byKey(const ValueKey('board-msg-2')), findsNothing);
        expect(isJumpVisible(), isFalse);

        // Appending a new message while at bottom auto-follows to #3001.
        await runtime.postMessage(
          from: 'w-001',
          text: '@w-002 新增消息验证自动追底，引用 #2',
        );
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-3001')), findsOneWidget);

        // Scroll up to top -> #2 mounts, #3001 unmounts, jump-to-bottom appears.
        final boardScroll = find.byKey(
          const ValueKey('orchestrator-board-scroll'),
        );
        final scrollView = tester.widget<BoxScrollView>(boardScroll);
        scrollView.controller!.jumpTo(0);
        await _pumpFrames(tester);

        expect(find.byKey(const ValueKey('board-msg-2')), findsOneWidget);
        expect(find.byKey(const ValueKey('board-msg-3001')), findsNothing);
        expect(isJumpVisible(), isTrue);

        // Appending #3002 while scrolled up keeps button visible without yanking.
        await runtime.postMessage(from: 'w-002', text: '@w-001 验证未读计数与引用跳转 #2');
        await _pumpFrames(tester);
        expect(isJumpVisible(), isTrue);

        // Tapping circular jump-to-bottom jumps straight back to #3002 cleanly.
        await tester.tap(find.byKey(const ValueKey('board-jump-latest')));
        await _pumpFrames(tester);
        expect(find.byKey(const ValueKey('board-msg-3002')), findsOneWidget);
        expect(isJumpVisible(), isFalse);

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
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Overview (Graph) tab viewport-culls 250 nodes and skips layout recomputation on live ticks, hover, and status changes',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-graph-1',
          includeHugeTailMessage: true,
        );
        final runtime = fixture.runtime;
        final host = fixture.host;
        addTearDown(runtime.dispose);

        OrchestratorGraphView.debugLayoutComputeCount = 0;

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-graph-tab-view')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Viewport culling: mounts only a bounded subset of the 251 nodes.
        final mountedNodes = _countKeyPrefix(tester, 'graph-node-');
        expect(mountedNodes, greaterThan(4));
        expect(mountedNodes, lessThan(45));

        final layoutCountAfterInit =
            OrchestratorGraphView.debugLayoutComputeCount;
        expect(layoutCountAfterInit, greaterThan(0));

        // 25 live streaming activity / step-count ticks MUST trigger ZERO
        // graph layout recomputes.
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
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Hovering a visible node and leaving MUST trigger ZERO layout
        // recomputes (hover paints via notifier).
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
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Single member status change (working -> waiting) with no new board
        // messages MUST NOT re-run full graph layout!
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
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Panning across the 250-node canvas keeps mounted nodes bounded and
        // never re-runs layout!
        final viewerRect = tester.getRect(find.byType(InteractiveViewer));
        await tester.dragFrom(
          Offset(viewerRect.left + 20, viewerRect.top + 12),
          const Offset(360, 0),
        );
        await _pumpFrames(tester);

        expect(_countKeyPrefix(tester, 'graph-node-'), lessThan(45));
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutCountAfterInit,
        );

        // Replay scrubber bar is removed on the 3000-event board as well.
        expect(
          find.byKey(const ValueKey('graph-replay-caption')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('graph-replay-slider')), findsNothing);
        expect(find.byKey(const ValueKey('graph-replay-live')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'keeps RenderObject count bounded across Overview/Agents/Activity in both Bao Light and Obsidian Indigo themes',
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
                body: Column(
                  children: [
                    SizedBox(
                      width: 620,
                      child: OrchestratorRunningBar(
                        key: ValueKey('bar-$themeName'),
                        runtime: runtime,
                      ),
                    ),
                    Expanded(
                      child: SizedBox(
                        width: 620,
                        child: OrchestratorSidePanel(
                          key: ValueKey('panel-$themeName'),
                          runtime: runtime,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          final panelRoot = tester.renderObject(
            find.byKey(const ValueKey('orchestrator-side-panel')),
          );
          expect(_countRenderObjects(panelRoot), lessThan(1600));

          // Switch to Agents
          await tester.tap(
            find.byKey(const ValueKey('orchestrator-tab-agents')),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          expect(_countRenderObjects(panelRoot), lessThan(1600));

          // Switch to Activity
          await tester.tap(
            find.byKey(const ValueKey('orchestrator-tab-activity')),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);
          expect(_countRenderObjects(panelRoot), lessThan(1600));
        }
      },
    );
  });

  group('Review regression guards', () {
    test('OrchestratorEventFolder matches foldOrchestratorBoard across all event types, edge cases, clear/reload, and out-of-order seqs', () {
      final baseTs = DateTime.utc(2026, 12, 30, 10, 0, 0);
      DateTime ts(int s) => baseTs.add(Duration(seconds: s));

      final probes = <String, OrchestratorLiveProbe>{
        'Alpha': const OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: true,
          stepsCount: 3,
          currentActivity: 'working',
        ),
        'Alpha-2': const OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: false,
        ),
        'beta': const OrchestratorLiveProbe(isOpen: false),
        'gamma': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        'alpha': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      };
      OrchestratorLiveProbe probeFn(String name, String? sid) =>
          probes[name] ??
          (sid != null ? probes[sid] : null) ??
          OrchestratorLiveProbe.empty;

      final events = <OrchestratorEvent>[
        // Empty title ignored, then valid title applied.
        OrchestratorEvent(
          seq: 1,
          ts: ts(1),
          type: OrchestratorEventType.title,
          title: '   ',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: ts(2),
          type: OrchestratorEventType.title,
          title: '全事件等价校验',
        ),
        // Spawn active members including duplicate active name (`Alpha` -> `Alpha-2`).
        OrchestratorEvent(
          seq: 3,
          ts: ts(3),
          type: OrchestratorEventType.spawn,
          name: 'Alpha',
          sessionId: 'sid-alpha-1',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          effort: 'high',
          filesOwned: const ['lib/a.dart'],
          brief: 'Alpha task',
        ),
        OrchestratorEvent(
          seq: 4,
          ts: ts(4),
          type: OrchestratorEventType.spawn,
          name: 'Alpha',
          sessionId: 'sid-alpha-2',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'Duplicate active spawn -> Alpha-2',
        ),
        OrchestratorEvent(
          seq: 5,
          ts: ts(5),
          type: OrchestratorEventType.spawn,
          name: 'beta',
          sessionId: 'sid-beta-1',
          agent: 'antigravity',
          model: '@plugin:antigravity/gemini-4-neon',
          brief: 'Beta task',
        ),
        // Legacy `isAll` (broadcastTargets == null) BEFORE gamma spawns.
        OrchestratorEvent(
          seq: 6,
          ts: ts(6),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@all 历史无 broadcastTargets 广播',
          isAll: true,
        ),
        // Spawn gamma AFTER legacy isAll (must trigger legacy edge rebuild).
        OrchestratorEvent(
          seq: 7,
          ts: ts(7),
          type: OrchestratorEventType.spawn,
          name: 'gamma',
          sessionId: 'sid-gamma-1',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'Gamma task',
        ),
        // Self-post + multi-mention + [done].
        OrchestratorEvent(
          seq: 8,
          ts: ts(8),
          type: OrchestratorEventType.post,
          from: 'Alpha',
          text: '@Alpha @beta @gamma [done] 自发+多提及完成',
          mentions: const ['Alpha', 'beta', 'gamma'],
          isDone: true,
        ),
        // Explicit broadcastTargets reopens Alpha's taskDone.
        OrchestratorEvent(
          seq: 9,
          ts: ts(9),
          type: OrchestratorEventType.post,
          from: 'gamma',
          text: '@all 显式目标广播',
          isAll: true,
          broadcastTargets: const ['Alpha', 'beta'],
        ),
        // System post.
        OrchestratorEvent(
          seq: 10,
          ts: ts(10),
          type: OrchestratorEventType.post,
          from: orchestratorSystemName,
          text: 'system notice',
        ),
        // Model failover updates agent/model/effort/sessionId + failedOverFrom.
        OrchestratorEvent(
          seq: 11,
          ts: ts(11),
          type: OrchestratorEventType.model,
          name: 'Alpha',
          sessionId: 'sid-alpha-handover',
          agent: 'antigravity',
          model: '@plugin:antigravity/gemini-4-neon',
          effort: 'xhigh',
          reason: 'rate limit',
        ),
        // Pause single, workers, coordinator, all.
        OrchestratorEvent(
          seq: 12,
          ts: ts(12),
          type: OrchestratorEventType.pause,
          name: 'beta',
        ),
        OrchestratorEvent(
          seq: 13,
          ts: ts(13),
          type: OrchestratorEventType.pause,
          name: 'coordinator',
        ),
        OrchestratorEvent(
          seq: 14,
          ts: ts(14),
          type: OrchestratorEventType.pause,
          name: 'workers',
        ),
        OrchestratorEvent(
          seq: 15,
          ts: ts(15),
          type: OrchestratorEventType.pause,
          name: 'all',
        ),
        // Resume single without steering, then Mark done + resume with steering.
        OrchestratorEvent(
          seq: 16,
          ts: ts(16),
          type: OrchestratorEventType.resume,
          name: 'coordinator',
        ),
        OrchestratorEvent(
          seq: 17,
          ts: ts(17),
          type: OrchestratorEventType.post,
          from: 'gamma',
          text: '[done] gamma done',
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 18,
          ts: ts(18),
          type: OrchestratorEventType.resume,
          name: 'gamma',
          text: '继续处理边界用例',
        ),
        OrchestratorEvent(
          seq: 19,
          ts: ts(19),
          type: OrchestratorEventType.resume,
          name: 'workers',
          text: '恢复全部工人',
        ),
        OrchestratorEvent(
          seq: 20,
          ts: ts(20),
          type: OrchestratorEventType.resume,
          name: 'all',
        ),
        // Merge + kill + respawn over killed member with different casing (`Alpha` -> `alpha`).
        OrchestratorEvent(
          seq: 21,
          ts: ts(21),
          type: OrchestratorEventType.merge,
          name: 'Alpha',
          worktreeBranch: 'feat/alpha',
        ),
        OrchestratorEvent(
          seq: 22,
          ts: ts(22),
          type: OrchestratorEventType.kill,
          name: 'Alpha',
          reason: 'retired',
        ),
        OrchestratorEvent(
          seq: 23,
          ts: ts(23),
          type: OrchestratorEventType.spawn,
          name: 'alpha',
          sessionId: 'sid-alpha-reborn',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Reborn lowercase alpha replacing killed Alpha',
        ),
        // Close with summary.
        OrchestratorEvent(
          seq: 24,
          ts: ts(24),
          type: OrchestratorEventType.close,
          summary: '全部完成并关闭看板',
        ),
      ];

      final folder = OrchestratorEventFolder();
      final applied = <OrchestratorEvent>[];

      for (final event in events) {
        folder.apply(event);
        applied.add(event);

        // Compare BOTH with `lastReadSeq == 0` (empty map) and explicit cursors.
        for (final readCursors in const [
          <String, int>{},
          <String, int>{'Alpha': 0, 'alpha': 0, 'beta': 5, 'gamma': 10},
        ]) {
          final inc = folder.project(
            probeMember: probeFn,
            lastReadSeq: readCursors,
          );
          final ref = foldOrchestratorBoard(
            applied,
            probeMember: probeFn,
            lastReadSeq: readCursors,
          );
          expect(inc, equals(ref), reason: 'mismatch at seq=${event.seq}');
        }
      }

      // Verify `clear()` + reload with out-of-order `seq` events matches
      // `foldOrchestratorBoard` identically.
      final outOfOrder = <OrchestratorEvent>[
        OrchestratorEvent(
          seq: 10,
          ts: ts(10),
          type: OrchestratorEventType.spawn,
          name: 'z-worker',
          sessionId: 'sid-z',
          agent: 'codex',
          brief: 'late seq spawn',
        ),
        OrchestratorEvent(
          seq: 5,
          ts: ts(5),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@z-worker 乱序消息 5',
          mentions: const ['z-worker'],
        ),
        OrchestratorEvent(
          seq: 15,
          ts: ts(15),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@z-worker 乱序消息 15',
          mentions: const ['z-worker'],
        ),
        OrchestratorEvent(
          seq: 2,
          ts: ts(2),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@z-worker 乱序消息 2',
          mentions: const ['z-worker'],
        ),
      ];

      folder
        ..clear()
        ..applyAll(outOfOrder);
      final reloadedInc = folder.project(
        probeMember: (_, _) =>
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        lastReadSeq: const {'z-worker': 0},
      );
      final reloadedRef = foldOrchestratorBoard(
        outOfOrder,
        probeMember: (_, _) =>
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        lastReadSeq: const {'z-worker': 0},
      );
      expect(reloadedInc, equals(reloadedRef));
    });

    testWidgets(
      'cross-board switch and same-seq reload never leak stale messages, posters, or Overview previews',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 11, 0, 0);

        // 1. Direct OrchestratorBoardFeed switch with identical seq 1..2 and
        //    even longer seq 1..3 using brand-new message objects.
        final boardAMessages = <OrchestratorBoardMessage>[
          OrchestratorBoardMessage(
            seq: 1,
            ts: ts,
            from: 'alpha',
            text: 'Board A 原始消息 1',
          ),
          OrchestratorBoardMessage(
            seq: 2,
            ts: ts.add(const Duration(seconds: 1)),
            from: 'alpha',
            text: 'Board A 原始消息 2',
          ),
        ];
        final boardBMessages = <OrchestratorBoardMessage>[
          OrchestratorBoardMessage(
            seq: 1,
            ts: ts,
            from: 'beta',
            text: 'Board B 全新消息 1',
          ),
          OrchestratorBoardMessage(
            seq: 2,
            ts: ts.add(const Duration(seconds: 1)),
            from: 'beta',
            text: 'Board B 全新消息 2',
          ),
          OrchestratorBoardMessage(
            seq: 3,
            ts: ts.add(const Duration(seconds: 2)),
            from: 'gamma',
            text: 'Board B 全新消息 3',
          ),
        ];

        Widget wrapFeed(List<OrchestratorBoardMessage> msgs) => MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 480,
              height: 260,
              child: OrchestratorBoardFeed(messages: msgs, members: const []),
            ),
          ),
        );

        await tester.pumpWidget(wrapFeed(boardAMessages));
        await _pumpFrames(tester);
        expect(find.textContaining('Board A 原始消息 2'), findsOneWidget);

        // Replace with Board B (same seq 1,2 + extra seq 3) -> MUST rebuild
        // cleanly with zero Board A text remaining.
        await tester.pumpWidget(wrapFeed(boardBMessages));
        await _pumpFrames(tester);
        expect(find.textContaining('Board A'), findsNothing);
        expect(find.textContaining('Board B 全新消息 3'), findsOneWidget);

        // 2. OrchestratorSidePanel runtime swap under the SAME stateKey with
        //    identical seq 1..3 MUST clear cached Overview `latestPostByMember`.
        final sharedStateKey = Object();
        final hostA = _PerfHostDelegate({
          'worker': const OrchestratorLiveProbe(isOpen: true),
        });
        final rtA = OrchestratorRuntime(
          runtimeId: 'swap-a',
          sessionId: 'swap-a',
          host: hostA,
          boardStore: OrchestratorBoardStore(
            storage: MemoryOrchestratorBoardStorage(),
          ),
          clock: () => ts,
        )..enter();
        addTearDown(rtA.dispose);
        await rtA.recordSpawn(
          name: 'worker',
          sessionId: 'sid-wa',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Board A brief',
        );
        await rtA.postMessage(from: 'worker', text: 'Board A 旧预览内容');

        final hostB = _PerfHostDelegate({
          'worker': const OrchestratorLiveProbe(isOpen: true),
        });
        final rtB = OrchestratorRuntime(
          runtimeId: 'swap-b',
          sessionId: 'swap-b',
          host: hostB,
          boardStore: OrchestratorBoardStore(
            storage: MemoryOrchestratorBoardStorage(),
          ),
          clock: () => ts,
        )..enter();
        addTearDown(rtB.dispose);
        await rtB.recordSpawn(
          name: 'worker',
          sessionId: 'sid-wb',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Board B brief',
        );
        await rtB.postMessage(from: 'worker', text: 'Board B 新预览内容');

        Widget wrapPanelWithKey(OrchestratorRuntime rt) => MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 620,
              height: 460,
              child: OrchestratorSidePanel(
                runtime: rt,
                stateKey: sharedStateKey,
              ),
            ),
          ),
        );

        await tester.pumpWidget(wrapPanelWithKey(rtA));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
        await _pumpFrames(tester);
        expect(find.text('Board A 旧预览内容'), findsOneWidget);

        // Swap to rtB keeping the exact same stateKey (both have seq 1..2).
        await tester.pumpWidget(wrapPanelWithKey(rtB));
        await _pumpFrames(tester);
        expect(find.text('Board A 旧预览内容'), findsNothing);
        expect(find.text('Board B 新预览内容'), findsOneWidget);
      },
    );

    testWidgets(
      'forward #seq citation upgrades when target arrives and 256-entry eviction prunes _unresolvedCiteDependents cleanly',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 12, 0, 0);
        final messages = <OrchestratorBoardMessage>[
          OrchestratorBoardMessage(
            seq: 1,
            ts: ts,
            from: 'alice',
            text: '等待前向引用 #3 到达',
          ),
          OrchestratorBoardMessage(
            seq: 2,
            ts: ts.add(const Duration(seconds: 1)),
            from: 'bob',
            text: '普通进展',
          ),
        ];

        Widget wrapFeed(
          List<OrchestratorBoardMessage> list, {
          ThemeData? theme,
        }) => MaterialApp(
          theme: theme ?? buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 480,
              height: 260,
              child: OrchestratorBoardFeed(messages: list, members: const []),
            ),
          ),
        );

        await tester.pumpWidget(wrapFeed(List.of(messages)));
        await _pumpFrames(tester);

        final feedState = tester.state(find.byType(OrchestratorBoardFeed));
        expect(find.byKey(const ValueKey('board-cite-1-3')), findsNothing);
        expect(
          OrchestratorBoardFeed.debugUnresolvedCiteBucketCount(feedState),
          1,
        );
        expect(OrchestratorBoardFeed.debugUnresolvedCiteKeyCount(feedState), 1);

        // Target #3 arrives -> #1 upgrades to clickable citation & unresolved
        // tracking drops cleanly to 0.
        messages.add(
          OrchestratorBoardMessage(
            seq: 3,
            ts: ts.add(const Duration(seconds: 2)),
            from: 'bob',
            text: '目标消息 #3 已到达',
          ),
        );
        await tester.pumpWidget(wrapFeed(List.of(messages)));
        await _pumpFrames(tester);

        expect(find.byKey(const ValueKey('board-cite-1-3')), findsOneWidget);
        expect(
          OrchestratorBoardFeed.debugUnresolvedCiteBucketCount(feedState),
          0,
        );
        expect(OrchestratorBoardFeed.debugUnresolvedCiteKeyCount(feedState), 0);

        // Stress 320 messages each citing non-existent external numbers while
        // scrolling through all of them and toggling themes -> eviction must
        // keep `_unresolvedCiteDependents` strictly bounded with zero leaks.
        for (var seq = 4; seq <= 320; seq++) {
          messages.add(
            OrchestratorBoardMessage(
              seq: seq,
              ts: ts.add(Duration(seconds: seq)),
              from: seq.isEven ? 'alice' : 'bob',
              text: '引用外部未解析编号 #${990000 + seq} 与 #${995000 + seq}',
            ),
          );
        }

        final lightTheme = ThemeData.light();
        final darkTheme = ThemeData.dark();
        for (final theme in [lightTheme, darkTheme, lightTheme]) {
          await tester.pumpWidget(wrapFeed(List.of(messages), theme: theme));
          await _pumpFrames(tester);
          final scrollView = tester.widget<BoxScrollView>(
            find.byKey(const ValueKey('orchestrator-board-scroll')),
          );
          final ctrl = scrollView.controller!;
          final maxExt = ctrl.position.maxScrollExtent;
          for (var step = 0; step <= 40; step++) {
            ctrl.jumpTo(maxExt * (step / 40));
            await tester.pump();
          }
        }

        // At most 256 cached span entries exist, each citing 2 unresolved seqs,
        // and bucket count is capped at 512.
        expect(
          OrchestratorBoardFeed.debugUnresolvedCiteBucketCount(feedState),
          lessThanOrEqualTo(512),
        );
        expect(
          OrchestratorBoardFeed.debugUnresolvedCiteKeyCount(feedState),
          lessThanOrEqualTo(512),
        );
      },
    );

    testWidgets(
      '_RenderOverviewNameActivityRow and _RenderHeaderMiddleRow support computeDryLayout and never overflow at 16px/56px under 2.5x textScaler',
      (tester) async {
        void verifyRenderBoxDryAndBounds(RenderBox box, double expectedWidth) {
          expect(box.size.width, closeTo(expectedWidth, 0.01));
          for (final w in const [0.0, 16.0, 56.0, 120.0, 320.0]) {
            final c = BoxConstraints(maxWidth: w, maxHeight: 120);
            final dry = box.getDryLayout(c);
            expect(dry.width.isFinite, isTrue);
            expect(dry.height.isFinite, isTrue);
            expect(dry.width, lessThanOrEqualTo(w + 0.01));
            expect(dry.height, greaterThanOrEqualTo(0.0));
          }
          // Dry layout under live constraints must match real performed size.
          final liveDry = box.getDryLayout(box.constraints);
          expect(liveDry.width, closeTo(box.size.width, 0.01));
          expect(liveDry.height, closeTo(box.size.height, 0.01));

          // Every child must have been laid out (no un-laid-out child) and stay
          // strictly within [0, box.size.width].
          box.visitChildren((child) {
            final childBox = child as RenderBox;
            expect(childBox.hasSize, isTrue);
            final pd =
                childBox.parentData! as ContainerBoxParentData<RenderBox>;
            expect(pd.offset.dx, greaterThanOrEqualTo(-0.01));
            expect(
              pd.offset.dx + childBox.size.width,
              lessThanOrEqualTo(box.size.width + 0.01),
            );
          });
        }

        const textStyle = TextStyle(fontSize: 12, height: 1.2);

        // 1. Test `_RenderOverviewNameActivityRow` directly at exact widths
        // (0, 16, 56, 140) under 2.5x textScaler — including the 56px case
        // where `avail >= 56` yet `avail - dotW < 24` must fall back to narrow.
        for (final width in const [0.0, 16.0, 56.0, 140.0]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2.5)),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width,
                      child: OrchestratorSidePanel.debugBuildNameActivityRow(
                        name: const Text(
                          'long-worker-name-for-narrow-test',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle,
                        ),
                        dot: const Text(
                          ' · ',
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.clip,
                          style: textStyle,
                        ),
                        activity: const Text(
                          '很长的实时活动描述用于测试极窄宽度与 2.5x 大字号下的边界裁切',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester);
          expect(tester.takeException(), isNull);

          final finder = find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_OverviewNameActivityRow',
          );
          expect(finder, findsOneWidget);
          verifyRenderBoxDryAndBounds(
            finder.evaluate().single.renderObject! as RenderBox,
            width,
          );
        }

        // 2. Test `_RenderHeaderMiddleRow` across all 4 `(hasModel, hasMentions)`
        // branches at exact widths (0, 16, 56, 180) under 2.5x textScaler.
        Widget textLeaf(String s, {bool clip = false}) => Text(
          s,
          maxLines: 1,
          softWrap: false,
          overflow: clip ? TextOverflow.clip : TextOverflow.ellipsis,
          style: textStyle,
        );

        final headerCases =
            <({bool hasModel, bool hasMentions, List<Widget> children})>[
              (
                hasModel: true,
                hasMentions: true,
                children: [
                  textLeaf('long-worker-name-for-narrow-test'),
                  textLeaf('@plugin:codex/gpt-5.4-codex'),
                  textLeaf(' → ', clip: true),
                  textLeaf('@指挥官 @peer-1 @peer-2'),
                ],
              ),
              (
                hasModel: true,
                hasMentions: false,
                children: [
                  textLeaf('long-worker-name-for-narrow-test'),
                  textLeaf('@plugin:codex/gpt-5.4-codex'),
                ],
              ),
              (
                hasModel: false,
                hasMentions: true,
                children: [
                  textLeaf('long-worker-name-for-narrow-test'),
                  textLeaf(' → ', clip: true),
                  textLeaf('@指挥官 @peer-1'),
                ],
              ),
              (
                hasModel: false,
                hasMentions: false,
                children: [textLeaf('long-worker-name-for-narrow-test')],
              ),
            ];

        for (final width in const [0.0, 16.0, 56.0, 180.0]) {
          for (final c in headerCases) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(),
                home: MediaQuery(
                  data: const MediaQueryData(
                    textScaler: TextScaler.linear(2.5),
                  ),
                  child: Scaffold(
                    body: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: width,
                        child: OrchestratorBoardFeed.debugBuildHeaderMiddleRow(
                          hasModel: c.hasModel,
                          hasMentions: c.hasMentions,
                          children: c.children,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester);
            expect(tester.takeException(), isNull);

            final finder = find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_HeaderMiddleRow',
            );
            expect(finder, findsOneWidget);
            verifyRenderBoxDryAndBounds(
              finder.evaluate().single.renderObject! as RenderBox,
              width,
            );
          }
        }
      },
    );

    testWidgets(
      'OrchestratorGraphView clears stale hovered node when hovered member is removed from graph',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 30, 13, 0, 0);
        OrchestratorSnapshot buildSnap({required bool includeTemp}) {
          return OrchestratorSnapshot(
            title: 'Hover cleanup',
            head: 1,
            members: [
              OrchestratorMemberView(
                name: 'keeper',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.waiting,
              ),
              OrchestratorMemberView(
                name: 'temp-worker',
                agent: 'claude-code',
                agentLabel: 'Claude Code',
                status: includeTemp
                    ? OrchestratorLiveStatus.waiting
                    : OrchestratorLiveStatus.killed,
              ),
            ],
            messages: [
              OrchestratorBoardMessage(
                seq: 1,
                ts: ts,
                from: orchestratorCoordinatorName,
                text: '@keeper task',
                mentions: const ['keeper'],
                isBrief: true,
              ),
            ],
            edges: const [
              OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'keeper',
                directCount: 1,
              ),
            ],
          );
        }

        Widget wrapGraph(OrchestratorSnapshot snap) => MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 520,
              height: 300,
              child: OrchestratorGraphView(snapshot: snap),
            ),
          ),
        );

        await tester.pumpWidget(wrapGraph(buildSnap(includeTemp: true)));
        await _pumpFrames(tester);

        final graphState = tester.state(find.byType(OrchestratorGraphView));
        final tempNode = find.byKey(const ValueKey('graph-node-temp-worker'));
        expect(tempNode, findsOneWidget);

        // Hover `temp-worker` and keep pointer stationary there.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(tempNode));
        await tester.pump();
        expect(
          OrchestratorGraphView.debugHoveredNodeFor(graphState),
          'temp-worker',
        );

        // Kill `temp-worker` (never posted, so it disappears from graph nodes).
        await tester.pumpWidget(wrapGraph(buildSnap(includeTemp: false)));
        await tester.pump();
        await tester.pump();

        expect(tempNode, findsNothing);
        expect(OrchestratorGraphView.debugHoveredNodeFor(graphState), isNull);
      },
    );

    testWidgets(
      '304-node + 629-edge graph overview stays in zero-widget Canvas LOD with bounded RenderObjects, zero Picture/layout rebuilds on pan/zoom/ticks, and incremental node drag without 629-edge full reroutes',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-lod-304',
          memberCount: 303,
          workingCount: 3,
          killedCount: 40,
          totalEvents: 1200,
        );
        final runtime = fixture.runtime;
        final host = fixture.host;
        addTearDown(runtime.dispose);

        OrchestratorGraphView.debugLayoutComputeCount = 0;
        OrchestratorGraphView.debugStaticPictureBuildCount = 0;

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);
        expect(tester.takeException(), isNull);

        // Switch from auto-focused Active to All (304 nodes total).
        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);

        final graphFinder = find.byType(OrchestratorGraphView);
        final graphState = tester.state(graphFinder);
        expect(OrchestratorGraphView.debugNodeRectsFor(graphState).length, 304);

        // Near-view default focus mounts strictly <= 32 interactive cards.
        final nearMounted = _countKeyPrefix(tester, 'graph-node-');
        expect(nearMounted, greaterThan(4));
        expect(nearMounted, lessThanOrEqualTo(32));

        // Drag a single visible worker node 6 steps -> MUST use incremental
        // drag update (0 full layout recomputes, 0 static Picture rebuilds
        // during pointer move updates!).
        final dragTargetFinder = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(
                    'graph-node-w-',
                  ),
            )
            .first;
        expect(dragTargetFinder, findsOneWidget);
        final dragStartCenter = tester.getCenter(dragTargetFinder);
        final dragGesture = await tester.startGesture(
          dragStartCenter,
          kind: PointerDeviceKind.mouse,
        );
        await dragGesture.moveBy(const Offset(12, 0));
        await tester.pump();
        final layoutsDuringDragStart =
            OrchestratorGraphView.debugLayoutComputeCount;
        final picsDuringDragStart =
            OrchestratorGraphView.debugStaticPictureBuildCount;
        for (var step = 0; step < 6; step++) {
          await dragGesture.moveBy(const Offset(8, 4));
          await tester.pump();
        }
        expect(
          OrchestratorGraphView.debugLayoutComputeCount,
          layoutsDuringDragStart,
          reason: 'Dragging 1 node must not rerun full 304-node layout per px!',
        );
        expect(
          OrchestratorGraphView.debugStaticPictureBuildCount,
          picsDuringDragStart,
          reason: 'Dragging 1 node must not rebuild static Picture per px!',
        );
        await dragGesture.up();
        await dragGesture.removePointer();
        await _pumpFrames(tester);

        // Reset before entering 304-node Overview LOD.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);

        // Enter 304-node Overview -> zero mounted `_GraphNodeCard` widgets and
        // drastically bounded RenderObject count (far below 304-card explosion!).
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(graphState), isTrue);
        expect(_countKeyPrefix(tester, 'graph-node-'), 0);
        expect(
          OrchestratorGraphView.debugMountedNodeCardCountFor(graphState),
          0,
        );
        final graphRenderObj = tester.renderObject(graphFinder);
        expect(_countRenderObjects(graphRenderObj), lessThan(220));

        // Continuous pan + Ctrl+scroll zoom + 20 live streaming ticks in
        // 304-node Overview MUST trigger ZERO layout recomputes and ZERO static
        // Picture rebuilds!
        final layoutsSteady = OrchestratorGraphView.debugLayoutComputeCount;
        final picsSteady = OrchestratorGraphView.debugStaticPictureBuildCount;
        final viewerRect = tester.getRect(find.byType(InteractiveViewer));

        await tester.dragFrom(viewerRect.center, const Offset(70, -35));
        await tester.pump();
        await tester.dragFrom(viewerRect.center, const Offset(-50, 25));
        await tester.pump();

        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewerRect.center,
              scrollDelta: const Offset(0, -35),
            ),
          );
          await tester.pump();
        }
        for (var i = 0; i < 3; i++) {
          tester.binding.handlePointerEvent(
            PointerScrollEvent(
              position: viewerRect.center,
              scrollDelta: const Offset(0, 35),
            ),
          );
          await tester.pump();
        }

        for (var tick = 1; tick <= 20; tick++) {
          host.setProbe(
            'w-001',
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 100 + tick,
              currentActivity: 'streaming burst $tick',
            ),
          );
          runtime.notifyLiveChanged(structural: false);
          await tester.pump();
        }

        expect(OrchestratorGraphView.debugLayoutComputeCount, layoutsSteady);
        expect(OrchestratorGraphView.debugStaticPictureBuildCount, picsSteady);
        expect(_countKeyPrefix(tester, 'graph-node-'), 0);

        // Hover any node in 304-node Overview LOD -> sets hover with 0 rebuilds.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        final w150Pos = OrchestratorGraphView.debugNodeGlobalCenterFor(
          graphState,
          'w-150',
        )!;
        await mouse.moveTo(w150Pos);
        await tester.pump();
        expect(OrchestratorGraphView.debugHoveredNodeFor(graphState), 'w-150');
        expect(OrchestratorGraphView.debugStaticPictureBuildCount, picsSteady);

        // Zoom back to near-view focus -> restores <= 32 interactive cards.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await _pumpFrames(tester);
        expect(OrchestratorGraphView.debugIsLodModeFor(graphState), isFalse);
        final restored = _countKeyPrefix(tester, 'graph-node-');
        expect(restored, greaterThan(4));
        expect(restored, lessThanOrEqualTo(32));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'active edge flow on 304-node graph ticks with zero layout/Picture/widget rebuilds in Overview LOD and stops cleanly once all working agents finish',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-edge-flow-304',
          memberCount: 303,
          workingCount: 3,
          killedCount: 40,
          totalEvents: 1200,
        );
        final runtime = fixture.runtime;
        final host = fixture.host;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const ValueKey('graph-scope-all')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);

        final graphState = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsLodModeFor(graphState), isTrue);
        expect(_countKeyPrefix(tester, 'graph-node-'), 0);
        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(graphState),
          isTrue,
        );
        final activeWorkerIds = {
          for (final t in OrchestratorGraphView.debugActiveFlowTracksFor(
            graphState,
          ))
            t.workerId,
        };
        expect(activeWorkerIds, {'w-001', 'w-002', 'w-003'});

        final layoutsBefore = OrchestratorGraphView.debugLayoutComputeCount;
        final picsBefore = OrchestratorGraphView.debugStaticPictureBuildCount;
        final phaseStart = OrchestratorGraphView.debugActiveFlowPhaseFor(
          graphState,
        );

        for (var f = 0; f < 15; f++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(
          OrchestratorGraphView.debugActiveFlowPhaseFor(graphState),
          isNot(closeTo(phaseStart, 1e-4)),
        );
        expect(OrchestratorGraphView.debugLayoutComputeCount, layoutsBefore);
        expect(OrchestratorGraphView.debugStaticPictureBuildCount, picsBefore);
        expect(_countKeyPrefix(tester, 'graph-node-'), 0);

        // Transition all 3 working agents to waiting -> flow stops at 0 ticks/s.
        for (final name in const ['w-001', 'w-002', 'w-003']) {
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
          );
        }
        runtime.notifyLiveChanged();
        await tester.pump();

        expect(
          OrchestratorGraphView.debugIsActiveFlowAnimatingFor(graphState),
          isFalse,
        );
        expect(
          OrchestratorGraphView.debugActiveFlowTrackCountFor(graphState),
          0,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P0-3 & P1-1 regression: viewport RepaintBoundary isolates scroll, interaction clears hover, pure pan causes 0 _CanvasZoomControls rebuilds, and mouse/Cmd+scroll fires 1 atomic camera update',
      (tester) async {
        final fixture = await _buildLargeBoardFixture(
          sessionId: 'perf-scroll-hud-304',
          memberCount: 303,
          workingCount: 0,
          killedCount: 40,
          totalEvents: 900,
        );
        final runtime = fixture.runtime;
        addTearDown(runtime.dispose);

        await tester.pumpWidget(_wrapLargePanel(runtime));
        await _pumpFrames(tester);

        // Enter 304-node Overview LOD.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await _pumpFrames(tester);
        final graphState = tester.state(find.byType(OrchestratorGraphView));
        expect(OrchestratorGraphView.debugIsLodModeFor(graphState), isTrue);

        // 1. Viewport-level RepaintBoundary matches viewport size (never
        //    inflated to the 2818x2044 world scene).
        final boundaryFinder = find.byKey(
          const ValueKey('orchestrator-graph-viewport-boundary'),
        );
        expect(boundaryFinder, findsOneWidget);
        final boundarySize = tester.getSize(boundaryFinder);
        final viewerRect = tester.getRect(find.byType(InteractiveViewer));
        expect(boundarySize.width, closeTo(viewerRect.width, 0.5));
        expect(boundarySize.height, closeTo(viewerRect.height, 0.5));

        // 2. Starting an interaction immediately clears hover and suppresses
        //    LOD hover while dragging.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        final coordPos = OrchestratorGraphView.debugNodeGlobalCenterFor(
          graphState,
          'coordinator',
        )!;
        await mouse.moveTo(coordPos);
        await tester.pump();
        expect(
          OrchestratorGraphView.debugHoveredNodeFor(graphState),
          'coordinator',
        );

        final pan = await tester.startGesture(
          viewerRect.center,
          kind: PointerDeviceKind.touch,
        );
        await pan.moveBy(const Offset(24, 18));
        await tester.pump();
        expect(OrchestratorGraphView.debugHoveredNodeFor(graphState), isNull);
        expect(OrchestratorGraphView.debugIsInteractingFor(graphState), isTrue);
        // Hover over coordinator while still panning stays suppressed.
        await mouse.moveTo(coordPos);
        await tester.pump();
        expect(OrchestratorGraphView.debugHoveredNodeFor(graphState), isNull);
        await pan.up();
        await pan.removePointer();
        await tester.pump();
        expect(
          OrchestratorGraphView.debugIsInteractingFor(graphState),
          isFalse,
        );

        // 3. Pure panning (off overview so `inOverview == false` and
        //    `showReset == true` remain constant) triggers ZERO rebuilds of
        //    `_CanvasZoomControls`.
        await tester.dragFrom(viewerRect.center, const Offset(30, 20));
        await tester.pump();
        final zoomHudBuildsBeforePan =
            OrchestratorGraphView.debugZoomControlsBuildCount;
        for (final delta in const [
          Offset(45, 25),
          Offset(-60, -30),
          Offset(35, -15),
          Offset(-25, 40),
          Offset(15, -20),
        ]) {
          await tester.dragFrom(viewerRect.center, delta);
          await tester.pump();
        }
        expect(
          OrchestratorGraphView.debugZoomControlsBuildCount,
          zoomHudBuildsBeforePan,
        );

        // 4. Single mouse wheel, Cmd+mouse wheel, and Cmd+trackpad scroll each
        //    emit EXACTLY 1 atomic camera notification and clear active hover.
        final cam = OrchestratorGraphView.debugCameraControllerFor(graphState);
        var camNotifications = 0;
        void onCam() => camNotifications += 1;
        cam.addListener(onCam);
        addTearDown(() => cam.removeListener(onCam));

        // Plain mouse wheel clears hover + notifies exactly once.
        final coordAfterPan = OrchestratorGraphView.debugNodeGlobalCenterFor(
          graphState,
          'coordinator',
        )!;
        await mouse.moveTo(coordAfterPan);
        await tester.pump();
        expect(
          OrchestratorGraphView.debugHoveredNodeFor(graphState),
          'coordinator',
        );

        camNotifications = 0;
        final scaleBeforeMouse = cam.value.getMaxScaleOnAxis();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: viewerRect.center,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(camNotifications, 1);
        expect(cam.value.getMaxScaleOnAxis(), greaterThan(scaleBeforeMouse));
        expect(OrchestratorGraphView.debugHoveredNodeFor(graphState), isNull);

        // Cmd + mouse wheel notifies exactly once (no outer double-zoom).
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        addTearDown(() => tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft));
        camNotifications = 0;
        final scaleBeforeCmdMouse = cam.value.getMaxScaleOnAxis();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: viewerRect.center,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(camNotifications, 1);
        expect(cam.value.getMaxScaleOnAxis(), greaterThan(scaleBeforeCmdMouse));

        // Cmd + trackpad PointerScrollEvent zooms atomically in 1 notification.
        camNotifications = 0;
        final scaleBeforeCmdTrackpad = cam.value.getMaxScaleOnAxis();
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            kind: PointerDeviceKind.trackpad,
            position: viewerRect.center,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(camNotifications, 1);
        expect(
          cam.value.getMaxScaleOnAxis(),
          greaterThan(scaleBeforeCmdTrackpad),
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
