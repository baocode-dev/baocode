import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_board_dock.dart';
import 'package:baocode/orchestrator/ui/pixel_bee_avatar.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingSessionLinkHost extends ChangeNotifier
    implements SessionLinkHost {
  final List<String> opened = [];

  @override
  String? titleOf(String id) => id;

  @override
  HandedStatus? statusOf(String id) => HandedStatus.running;

  @override
  String? modelOf(String id) => null;

  @override
  Listenable get statuses => this;

  @override
  void open(String id) => opened.add(id);

  @override
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session) =>
      ValueNotifier(const []);
}

class _TestHostDelegate extends NoopOrchestratorHostDelegate {
  _TestHostDelegate({Map<String, OrchestratorLiveProbe>? probes})
    : _mutableProbes = Map<String, OrchestratorLiveProbe>.of(probes ?? const {});

  final Map<String, OrchestratorLiveProbe> _mutableProbes;
  int stopAllCalls = 0;
  final List<String> pausedMembers = [];
  final List<String> resumedMembers = [];
  int pauseCoordinatorCalls = 0;
  int resumeCoordinatorCalls = 0;

  void setProbe(String name, OrchestratorLiveProbe probe) {
    _mutableProbes[name] = probe;
  }

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      _mutableProbes[name] ??
      (sessionId != null ? _mutableProbes[sessionId] : null) ??
      OrchestratorLiveProbe.empty;

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    pausedMembers.add(member.name);
    final p = _mutableProbes[member.name] ?? OrchestratorLiveProbe.empty;
    _mutableProbes[member.name] = OrchestratorLiveProbe(
      isOpen: p.isOpen,
      isStreaming: false,
      stepsCount: p.stepsCount,
      currentActivity: p.currentActivity,
      failure: p.failure,
      failureIsQuota: p.failureIsQuota,
    );
  }

  @override
  Future<void> pauseCoordinator() async {
    pauseCoordinatorCalls += 1;
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    resumedMembers.add(member.name);
    final p = _mutableProbes[member.name] ?? OrchestratorLiveProbe.empty;
    _mutableProbes[member.name] = OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: true,
      stepsCount: p.stepsCount,
      currentActivity: '继续执行',
      failure: p.failure,
      failureIsQuota: p.failureIsQuota,
    );
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    resumeCoordinatorCalls += 1;
  }

  @override
  void stopAllMembers() {
    stopAllCalls += 1;
    for (final key in _mutableProbes.keys.toList()) {
      final p = _mutableProbes[key]!;
      if (p.isStreaming) {
        _mutableProbes[key] = OrchestratorLiveProbe(
          isOpen: p.isOpen,
          isStreaming: false,
          stepsCount: p.stepsCount,
          currentActivity: '',
          failure: p.failure,
          failureIsQuota: p.failureIsQuota,
        );
      }
    }
  }
}

Widget _wrapDock({
  required Widget child,
  SessionLinkHost? linkHost,
  double width = 620,
  double height = 540,
}) {
  Widget body = Align(
    alignment: Alignment.bottomCenter,
    child: SizedBox(width: width, child: child),
  );
  if (linkHost != null) {
    body = SessionLinks(host: linkHost, child: body);
  }
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: SizedBox(width: width, height: height, child: body),
    ),
  );
}

OrchestratorRuntime _makeRuntime({
  required _TestHostDelegate host,
  String sessionId = 'coord-sess-1',
}) {
  return OrchestratorRuntime(
    runtimeId: 'test-$sessionId',
    sessionId: sessionId,
    host: host,
    boardStore: OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    ),
    clock: () => DateTime.utc(2026, 12, 25, 9, 15, 30),
  );
}

/// Pumps enough discrete frames to finish expand/collapse + outer AnimatedSize
/// transitions even when working [PixelBeeAvatar] widgets run repeating frames.
Future<void> _settleDock(WidgetTester tester) async {
  for (var i = 0; i < 7; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  group('OrchestratorBoardDock visibility & open-state persistence', () {
    testWidgets('hidden when runtime is null or empty; appears on spawn/post', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapDock(child: const OrchestratorBoardDock(runtime: null)),
      );
      expect(
        find.byKey(const ValueKey('orchestrator-board-dock-none')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-board-dock-header')),
        findsNothing,
      );

      final host = _TestHostDelegate();
      final runtime = _makeRuntime(host: host, sessionId: 'vis-1');
      addTearDown(runtime.dispose);

      await tester.pumpWidget(
        _wrapDock(child: OrchestratorBoardDock(runtime: runtime)),
      );
      expect(
        find.byKey(const ValueKey('orchestrator-board-dock-none')),
        findsOneWidget,
      );

      // Spawning a member brings the collapsed pill into view.
      host.setProbe(
        'core-bus',
        const OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: true,
          stepsCount: 3,
          currentActivity: '编写核心总线',
        ),
      );
      await runtime.setTitle('重构编排器');
      await runtime.recordSpawn(
        name: 'core-bus',
        sessionId: 'sid-core',
        agent: 'codex',
        model: '@plugin:codex/gpt-5.4-codex',
        effort: 'high',
        brief: '实现 event-sourced board',
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('orchestrator-board-dock-header')),
        findsOneWidget,
      );
      expect(find.text('重构编排器'), findsOneWidget);
      expect(find.text('1 工作中'), findsOneWidget);
    });

    testWidgets('persists expanded/collapsed state per stateKey', (
      tester,
    ) async {
      final keyA = Object();
      final keyB = Object();
      final host = _TestHostDelegate(
        probes: {
          'alpha': const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: false,
          ),
        },
      );
      final runtimeA = _makeRuntime(host: host, sessionId: 'persist-a');
      final runtimeB = _makeRuntime(host: host, sessionId: 'persist-b');
      addTearDown(() {
        runtimeA.dispose();
        runtimeB.dispose();
      });

      await runtimeA.recordSpawn(
        name: 'alpha',
        sessionId: 'sid-a',
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'task A',
      );
      await runtimeB.recordSpawn(
        name: 'alpha',
        sessionId: 'sid-b',
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'task B',
      );

      await tester.pumpWidget(
        _wrapDock(
          child: OrchestratorBoardDock(runtime: runtimeA, stateKey: keyA),
        ),
      );
      await tester.pumpAndSettle();
      // Collapsed by default.
      expect(
        find.byKey(const ValueKey('orchestrator-tab-overview')),
        findsNothing,
      );

      // Expand session A.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-board-dock-header')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-tab-overview')),
        findsOneWidget,
      );

      // Switch to session B -> starts collapsed.
      await tester.pumpWidget(
        _wrapDock(
          child: OrchestratorBoardDock(runtime: runtimeB, stateKey: keyB),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-tab-overview')),
        findsNothing,
      );

      // Switch back to session A -> remembered open.
      await tester.pumpWidget(
        _wrapDock(
          child: OrchestratorBoardDock(runtime: runtimeA, stateKey: keyA),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-tab-overview')),
        findsOneWidget,
      );
    });
  });

  group('OrchestratorBoardDock Overview tab', () {
    testWidgets(
      'orders working first, hides killed until toggled, opens member via callback & SessionLinks, shows alerts & stop button',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'waiter': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
              stepsCount: 2,
              currentActivity: '',
            ),
            'worker': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 7,
              currentActivity: '运行 widget 测试',
            ),
            'broken': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
              failure: '429 rate limited',
              failureIsQuota: true,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'overview-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'waiter',
          sessionId: 'sid-waiter',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '等待接口',
        );
        await runtime.recordSpawn(
          name: 'worker',
          sessionId: 'sid-worker',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          effort: 'high',
          brief: '编写测试',
        );
        await runtime.recordSpawn(
          name: 'broken',
          sessionId: 'sid-broken',
          agent: 'antigravity',
          model: '@plugin:antigravity/gemini-4-neon',
          brief: '检查日志',
        );
        await runtime.recordSpawn(
          name: 'old-helper',
          sessionId: 'sid-old',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '临时排查',
        );
        await runtime.recordKill('old-helper', reason: 'done');
        await runtime.postMessage(from: 'waiter', text: '接口已就绪，等待下游确认');
        runtime.recordStallAlert(
          OrchestratorStallAlert(
            seq: 5,
            reason: '所有成员已静默 4 秒',
            targetName: 'waiter',
            createdAt: DateTime.utc(2026, 12, 25, 9, 16, 0),
          ),
        );

        final openedCallbacks = <OrchestratorMemberView>[];
        var stopAllTapped = 0;
        final sessionKey = Object();

        await tester.pumpWidget(
          _wrapDock(
            child: OrchestratorBoardDock(
              runtime: runtime,
              stateKey: sessionKey,
              onOpenMember: openedCallbacks.add,
              onStopAll: () => stopAllTapped += 1,
            ),
          ),
        );
        await _settleDock(tester);

        // Header shows default title, warning, and factual working/waiting counts.
        expect(find.text('编排协作'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-board-dock-warning')),
          findsOneWidget,
        );
        expect(find.text('1 工作中 · 2 等待'), findsOneWidget);

        // Expand dock.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _settleDock(tester);

        // Alert strip renders stall + quota alerts.
        expect(
          find.byKey(const ValueKey('orchestrator-dock-alert')),
          findsOneWidget,
        );
        expect(find.textContaining('所有成员已静默 4 秒'), findsOneWidget);
        expect(find.text('broken 额度受限：429 rate limited'), findsOneWidget);
        expect(find.text('429 rate limited'), findsOneWidget);

        // Working member ordered above waiting member.
        final workerY = tester
            .getTopLeft(find.byKey(const ValueKey('orchestrator-member-worker')))
            .dy;
        final waiterY = tester
            .getTopLeft(find.byKey(const ValueKey('orchestrator-member-waiter')))
            .dy;
        expect(workerY, lessThan(waiterY));

        // PixelBeeAvatar + formatted model/effort + activity + counters rendered.
        expect(find.byType(PixelBeeAvatar), findsWidgets);
        expect(find.text('gpt-5.4-codex · High'), findsOneWidget);
        expect(find.text('运行 widget 测试'), findsOneWidget);
        expect(find.text('7 步'), findsOneWidget);
        expect(find.text('接口已就绪，等待下游确认'), findsOneWidget);

        // Killed member hidden behind toggle until tapped.
        expect(
          find.byKey(const ValueKey('orchestrator-member-old-helper')),
          findsNothing,
        );
        expect(find.text('显示已终止 (1)'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-toggle-killed')),
        );
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-member-old-helper')),
          findsOneWidget,
        );
        expect(find.text('隐藏已终止 (1)'), findsOneWidget);

        // Clicking member triggers onOpenMember.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-worker')),
        );
        expect(openedCallbacks.map((m) => m.name), ['worker']);

        // Pause-all button fires onStopAll when runningCount > 0.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        expect(stopAllTapped, 1);

        // Fallback to SessionLinks when onOpenMember is omitted.
        final linkHost = _RecordingSessionLinkHost();
        addTearDown(linkHost.dispose);
        await tester.pumpWidget(
          _wrapDock(
            linkHost: linkHost,
            child: OrchestratorBoardDock(
              runtime: runtime,
              stateKey: sessionKey,
            ),
          ),
        );
        await _settleDock(tester);
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-worker')),
        );
        expect(linkHost.opened, ['sid-worker']);
      },
    );
  });

  group('OrchestratorBoardDock Board tab', () {
    testWidgets(
      'filters by poster, highlights @mentions, and clicking #seq citation scrolls & highlights target post',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'core-bus': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'dock-ui': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'board-tab-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'core-bus',
          sessionId: 'sid-core',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '初始化核心总线',
        );
        await runtime.recordSpawn(
          name: 'dock-ui',
          sessionId: 'sid-ui',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '初始化 UI 面板',
        );
        // Add enough posts to make the board scroll.
        for (var i = 1; i <= 8; i++) {
          await runtime.postMessage(
            from: i.isOdd ? 'core-bus' : 'dock-ui',
            text: i == 8
                ? '@core-bus [done] 已按 #1 的规范完成全部面板并验证'
                : '@dock-ui 中间进度更新第 $i 轮，保持同步',
          );
        }

        await tester.pumpWidget(
          _wrapDock(child: OrchestratorBoardDock(runtime: runtime)),
        );
        await tester.pumpAndSettle();

        // Open dock and switch to 消息板 tab.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-board')));
        await tester.pumpAndSettle();

        // Filter chips rendered because > 1 poster exists.
        expect(find.byKey(const ValueKey('board-filter-all')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('board-filter-core-bus')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('board-filter-dock-ui')),
          findsOneWidget,
        );

        // Filter to dock-ui only -> #1 (from 指挥官) hidden.
        await tester.tap(find.byKey(const ValueKey('board-filter-dock-ui')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('board-msg-1')), findsNothing);
        expect(find.byKey(const ValueKey('board-msg-10')), findsOneWidget);

        // Click #1 citation inside post #10 -> clears filter, reveals & highlights #1!
        final citeFinder = find.byKey(const ValueKey('board-cite-10-1'));
        expect(citeFinder, findsOneWidget);
        await tester.ensureVisible(citeFinder);
        await tester.pumpAndSettle();
        await tester.tap(citeFinder);
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.byKey(const ValueKey('board-msg-1')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('board-msg-highlight-1')),
          findsOneWidget,
        );

        // Let highlight settle cleanly (no leaked timers).
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('board-msg-highlight-1')),
          findsNothing,
        );
      },
    );
  });

  group('OrchestratorBoardDock Graph tab & Replay scrubber', () {
    testWidgets(
      'renders nodes/edges, opens member on node tap, and replay scrubber steps cleanly without overflow',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'core-bus': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'dock-ui': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'verifier': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'graph-tab-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'core-bus',
          sessionId: 'sid-core',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '核心事件总线',
        );
        await runtime.recordSpawn(
          name: 'dock-ui',
          sessionId: 'sid-ui',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '面板 UI',
        );
        await runtime.recordSpawn(
          name: 'verifier',
          sessionId: 'sid-ver',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '只读校验',
        );
        await runtime.postMessage(
          from: '指挥官',
          text: '@all 统一使用事件溯源接口并跑 targeted tests',
        );
        await runtime.postMessage(
          from: 'core-bus',
          text: '@dock-ui 接口已冻结，请对接',
        );
        await runtime.postMessage(
          from: 'dock-ui',
          text: '@verifier [done] 面板完成，请验证',
        );

        final opened = <OrchestratorMemberView>[];
        // Test at a narrow 360px viewport to catch any flex/layout overflow!
        await tester.pumpWidget(
          _wrapDock(
            width: 360,
            child: OrchestratorBoardDock(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Expand and switch to 关系图 tab.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('orchestrator-graph-painter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-coordinator')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-core-bus')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('graph-node-dock-ui')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('graph-node-verifier')),
          findsOneWidget,
        );
        // Coordinator sent 1 @all broadcast.
        expect(find.text('@all 1'), findsOneWidget);

        // Tapping a worker node opens its conversation.
        await tester.tap(find.byKey(const ValueKey('graph-node-dock-ui')));
        expect(opened.map((m) => m.name), ['dock-ui']);

        // Live counter shows 6/6.
        expect(find.text('6/6'), findsOneWidget);

        // Jump to start -> 0/6.
        await tester.tap(find.byKey(const ValueKey('graph-replay-start')));
        await tester.pump();
        expect(find.text('0/6'), findsOneWidget);
        expect(find.textContaining('起始状态'), findsOneWidget);

        // Step forward twice -> 2/6 (#2).
        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
        await tester.pump();
        expect(find.text('1/6'), findsOneWidget);
        expect(find.textContaining('#1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
        await tester.pump();
        expect(find.text('2/6'), findsOneWidget);
        expect(find.textContaining('#2'), findsOneWidget);

        // Step back -> 1/6.
        await tester.tap(find.byKey(const ValueKey('graph-replay-prev')));
        await tester.pump();
        expect(find.text('1/6'), findsOneWidget);

        // Play advances timer and stops cleanly when Live is tapped.
        await tester.tap(find.byKey(const ValueKey('graph-replay-play')));
        await tester.pump(const Duration(milliseconds: 950));
        expect(find.text('2/6'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('graph-replay-live')));
        await tester.pumpAndSettle();
        expect(find.text('6/6'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('OrchestratorBoardDock Pause & Resume controls', () {
    testWidgets(
      'per-member inline pause/resume updates 已暂停 status without opening member conversation',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'builder': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 4,
              currentActivity: '构建中',
            ),
            'idle-dev': const OrchestratorLiveProbe(
              isOpen: false,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'pause-member-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'builder',
          sessionId: 'sid-builder',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '构建任务',
        );
        await runtime.recordSpawn(
          name: 'idle-dev',
          sessionId: 'sid-idle',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '待恢复任务',
        );

        final opened = <OrchestratorMemberView>[];
        await tester.pumpWidget(
          _wrapDock(
            child: OrchestratorBoardDock(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await _settleDock(tester);

        // Expand dock.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _settleDock(tester);

        // Working member has inline pause; stopped unfinished member has inline resume.
        expect(
          find.byKey(const ValueKey('orchestrator-member-pause-builder')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-member-resume-idle-dev')),
          findsOneWidget,
        );

        // Tap inline pause on builder -> pauses builder without opening conversation.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-pause-builder')),
        );
        await _settleDock(tester);

        expect(opened, isEmpty);
        expect(host.pausedMembers, ['builder']);
        expect(runtime.snapshot.memberByNameOrSession('builder')?.paused, true);
        expect(find.text('已暂停'), findsOneWidget);
        expect(find.text('1 已暂停 · 2 成员'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-member-resume-builder')),
          findsOneWidget,
        );

        // Tap inline resume on builder -> resumes without opening conversation.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-resume-builder')),
        );
        await _settleDock(tester);

        expect(opened, isEmpty);
        expect(host.resumedMembers, ['builder']);
        expect(
          runtime.snapshot.memberByNameOrSession('builder')?.paused,
          false,
        );
        expect(find.text('已暂停'), findsNothing);
        expect(find.text('继续执行'), findsOneWidget);
      },
    );

    testWidgets(
      'pause-all / resume-all toggle and coordinator pause/resume controls work cleanly',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'fe': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '前端开发中',
            ),
            'be': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '后端开发中',
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'pause-all-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'fe',
          sessionId: 'sid-fe',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '前端实现',
        );
        await runtime.recordSpawn(
          name: 'be',
          sessionId: 'sid-be',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '后端实现',
        );

        await tester.pumpWidget(
          _wrapDock(child: OrchestratorBoardDock(runtime: runtime)),
        );
        await _settleDock(tester);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-board-dock-header')),
        );
        await _settleDock(tester);

        // Tab bar shows coordinator pause + 暂停全部 while running.
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
          findsOneWidget,
        );
        expect(find.text('暂停全部'), findsOneWidget);

        // Tap 暂停全部 -> pauses both workers and coordinator.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        await _settleDock(tester);

        expect(host.pauseCoordinatorCalls, 1);
        expect(host.pausedMembers, containsAll(['fe', 'be']));
        expect(runtime.snapshot.coordinatorPaused, true);
        expect(runtime.snapshot.pausedCount, 2);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsOneWidget,
        );
        expect(find.text('恢复全部'), findsOneWidget);

        // Tap 恢复全部 -> resumes coordinator and both workers.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
        );
        await _settleDock(tester);

        expect(host.resumeCoordinatorCalls, 1);
        expect(host.resumedMembers, containsAll(['fe', 'be']));
        expect(runtime.snapshot.coordinatorPaused, false);
        expect(runtime.snapshot.pausedCount, 0);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsNothing,
        );

        // Pause coordinator individually, then resume via inline coordinator row.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
        );
        await _settleDock(tester);
        expect(runtime.snapshot.coordinatorPaused, true);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-resume-inline')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-coordinator-resume-inline')),
        );
        await _settleDock(tester);
        expect(runtime.snapshot.coordinatorPaused, false);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsNothing,
        );
      },
    );
  });
}
