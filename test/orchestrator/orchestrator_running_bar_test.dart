import 'package:baocode/base/give_way_row.dart';
import 'package:baocode/chat/panels/panel_card.dart' show DockBar;
import 'package:baocode/chat/widgets/flip_switcher.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/chat/widgets/web_step_icons.dart' show StepWebIcons;
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProbeHost extends NoopOrchestratorHostDelegate {
  final Map<String, OrchestratorLiveProbe> _probes = {};

  void setProbe(String name, OrchestratorLiveProbe probe) {
    _probes[name] = probe;
  }

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      _probes[name] ??
      (sessionId != null ? _probes[sessionId] : null) ??
      OrchestratorLiveProbe.empty;
}

OrchestratorRuntime _makeRuntime({
  required _ProbeHost host,
  required String id,
  MemoryOrchestratorBoardStorage? storage,
  bool enter = true,
}) {
  final runtime = OrchestratorRuntime(
    runtimeId: 'rt-$id',
    sessionId: id,
    host: host,
    boardStore: OrchestratorBoardStore(
      storage: storage ?? MemoryOrchestratorBoardStorage(),
    ),
    clock: () => DateTime.utc(2026, 12, 30, 12, 0),
  );
  if (enter) runtime.enter();
  return runtime;
}

Widget _wrapBar({
  required Widget child,
  double width = 620,
  Locale locale = const Locale('zh'),
  bool disableAnimations = false,
  double textScale = 1.0,
}) => MaterialApp(
  theme: buildAppTheme(),
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: MediaQuery(
    data: MediaQueryData(
      disableAnimations: disableAnimations,
      textScaler: TextScaler.linear(textScale),
    ),
    child: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

int _badgeCount() => find
    .byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith(
            'orchestrator-running-badge-',
          ),
    )
    .evaluate()
    .length;

String _tickerPlainText(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.byKey(const ValueKey('orchestrator-running-ticker-text')),
  );
  return text.data ?? text.textSpan!.toPlainText();
}

void main() {
  tearDown(OrchestratorRuntimeRegistry.clear);

  group('OrchestratorRunningBar 3D flip ticker, +n overflow and shimmer label', () {
    test('maxVisibleIcons matches StepWebIcons.defaultMax (5)', () {
      expect(OrchestratorRunningBar.maxVisibleIcons, StepWebIcons.defaultMax);
      expect(OrchestratorRunningBar.maxVisibleIcons, 5);
    });

    testWidgets(
      'omits +n when active teammates do not exceed maxVisibleIcons (5) and places 3D ticker left of right status cluster',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'within-cap');
        addTearDown(runtime.dispose);

        // 2 running + 3 waiting = 5 active teammates (exact cap), plus 1 killed
        // member that must not count toward overflow.
        for (var i = 1; i <= 2; i++) {
          final name = 'run-$i';
          host.setProbe(
            name,
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: i == 1 ? '正在分析渲染性能' : '编写单元测试',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i == 1 ? 'antigravity' : 'claude-code',
            model: 'default',
            brief: 'active $i',
          );
        }
        for (var i = 1; i <= 3; i++) {
          final name = 'wait-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'codex',
            model: 'gpt-5.4-codex',
            brief: 'waiting $i',
          );
        }
        await runtime.recordSpawn(
          name: 'killed-1',
          sessionId: 'sid-killed-1',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'done',
        );
        await runtime.recordKill('killed-1', reason: 'done');

        await tester.pumpWidget(
          _wrapBar(child: OrchestratorRunningBar(runtime: runtime)),
        );
        await _settle(tester);

        // Left side renders FlipSwitcher with active worker icon + message.
        final tickerFinder = find.byKey(
          const ValueKey('orchestrator-running-ticker'),
        );
        expect(tickerFinder, findsOneWidget);
        expect(tester.widget<FlipSwitcher>(tickerFinder), isA<FlipSwitcher>());
        final tickerIcon = tester.widget<OrchestratorKernelIcon>(
          find.descendant(
            of: tickerFinder,
            matching: find.byType(OrchestratorKernelIcon),
          ),
        );
        expect(tickerIcon.kernelId, 'antigravity');
        expect(tickerIcon.size, 14.0);
        expect(_tickerPlainText(tester), 'run-1 · 正在分析渲染性能');

        // Right side renders 5 badges (no +n) and shimmering running count.
        expect(_badgeCount(), 5);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );
        expect(find.text('正在运行 2'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is ShimmerText &&
                w.key == const ValueKey('orchestrator-running-label') &&
                w.text == '正在运行 2',
          ),
          findsOneWidget,
        );

        // Left-to-right geometry: ticker < badge stack < shimmer running label.
        final tickerRect = tester.getRect(tickerFinder);
        final stackRect = tester.getRect(
          find.byKey(const ValueKey('orchestrator-running-icon-stack')),
        );
        final labelRect = tester.getRect(
          find.byKey(const ValueKey('orchestrator-running-label')),
        );
        expect(tickerRect.right, lessThanOrEqualTo(stackRect.left));
        expect(stackRect.right, lessThan(labelRect.left));
      },
    );

    testWidgets(
      'flips 3D ticker on activity/board posts, ignores empty noise-only posts, and falls back deterministically when owner stops',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'flip-live');
        addTearDown(runtime.dispose);
        await runtime.setTitle('默认编排标题');

        host.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 1,
            currentActivity: '读取  核心状态\n分析依赖',
          ),
        );
        host.setProbe(
          'beta',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 1,
            currentActivity: '',
          ),
        );
        await runtime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-alpha',
          agent: 'antigravity',
          model: 'gemini-4-neon',
          brief: '### 第一行 Alpha 简报\n第二行详情',
        );
        await runtime.recordSpawn(
          name: 'beta',
          sessionId: 'sid-beta',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '第一行 Beta 简报\n第二行详情',
        );

        await tester.pumpWidget(
          _wrapBar(
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);

        final tickerFinder = find.byKey(
          const ValueKey('orchestrator-running-ticker'),
        );
        // Newlines and repeated whitespace are collapsed to a single line.
        expect(_tickerPlainText(tester), 'alpha · 读取 核心状态 分析依赖');
        final initialChildKey = tester
            .widget<FlipSwitcher>(tickerFinder)
            .child
            .key;
        expect(
          initialChildKey,
          const ValueKey(('antigravity', 'alpha', '读取 核心状态 分析依赖')),
        );

        // 0) Pure noise-only board posts (empty after stripping @mention/[done])
        //    are skipped without clearing or flipping the active ticker.
        await runtime.postMessage(from: 'alpha', text: '@指挥官 [done]');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.widget<FlipSwitcher>(tickerFinder).child.key,
          initialChildKey,
        );
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsNothing,
        );
        expect(_tickerPlainText(tester), 'alpha · 读取 核心状态 分析依赖');

        // 1) beta emits a new currentActivity -> FlipSwitcher child key changes
        //    and triggers 3D X-axis flip (Transform present mid-flight).
        host.setProbe(
          'beta',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 2,
            currentActivity: '运行 flutter test',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        await tester.pump();
        final secondChildKey = tester
            .widget<FlipSwitcher>(tickerFinder)
            .child
            .key;
        expect(
          secondChildKey,
          const ValueKey(('claude-code', 'beta', '运行 flutter test')),
        );
        expect(secondChildKey, isNot(initialChildKey));

        // Mid-flip frame shows 3D perspective Transform inside FlipSwitcher.
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsWidgets,
        );

        // Settle past flip duration (280ms) + dwell (600ms).
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'beta · 运行 flutter test');
        expect(
          tester
              .widget<OrchestratorKernelIcon>(
                find.descendant(
                  of: tickerFinder,
                  matching: find.byType(OrchestratorKernelIcon),
                ),
              )
              .kernelId,
          'claude-code',
        );

        // 2) alpha posts a board message with leading @mention and newline ->
        //    cleaned summary flips to the front immediately.
        await runtime.postMessage(
          from: 'alpha',
          text: '@指挥官 @beta [done] 已完成状态机重构\n准备进入收尾验证',
        );
        await tester.pump();
        expect(
          tester.widget<FlipSwitcher>(tickerFinder).child.key,
          const ValueKey(('antigravity', 'alpha', '已完成状态机重构 准备进入收尾验证')),
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'alpha · 已完成状态机重构 准备进入收尾验证');

        // 3) alpha finishes working -> ticker falls back to beta's active
        //    currentActivity.
        host.setProbe(
          'alpha',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        runtime.notifyLiveChanged();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'beta · 运行 flutter test');

        // 4) beta clears currentActivity while still working -> falls back to
        //    beta's first brief line (since beta has no non-brief board post).
        host.setProbe(
          'beta',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'beta · 第一行 Beta 简报');
      },
    );

    testWidgets(
      'skips extra rebuilds on pure stepsCount ticks and swaps instantly without 3D Transform when disableAnimations is true',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'zero-rebuild');
        addTearDown(runtime.dispose);

        for (var i = 1; i <= 6; i++) {
          final name = 'w-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 1,
              currentActivity: '持续执行中',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i.isOdd ? 'claude-code' : 'codex',
            model: 'default',
            brief: 'slice $i',
          );
        }

        OrchestratorRunningBar.debugBuildCount = 0;
        await tester.pumpWidget(
          _wrapBar(
            disableAnimations: true,
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await tester.pump();

        final tickerFinder = find.byKey(
          const ValueKey('orchestrator-running-ticker'),
        );
        final buildsBefore = OrchestratorRunningBar.debugBuildCount;
        expect(buildsBefore, greaterThan(0));
        expect(_tickerPlainText(tester), 'w-1 · 持续执行中');

        // Pure stepsCount ticks with unchanged currentActivity -> 0 extra rebuilds.
        for (var step = 2; step <= 12; step++) {
          host.setProbe(
            'w-1',
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: step,
              currentActivity: '持续执行中',
            ),
          );
          runtime.notifyLiveChanged(structural: false);
        }
        await tester.pump();
        expect(OrchestratorRunningBar.debugBuildCount, buildsBefore);

        // Actual activity change triggers exactly one rebuild and switches
        // instantaneously with NO 3D Transform under disableAnimations: true.
        host.setProbe(
          'w-2',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 5,
            currentActivity: '执行最终检查',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        await tester.pump();
        expect(OrchestratorRunningBar.debugBuildCount, buildsBefore + 1);
        expect(_tickerPlainText(tester), 'w-2 · 执行最终检查');
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsNothing,
        );
        expect(_tickerPlainText(tester), 'w-2 · 执行最终检查');
      },
    );

    testWidgets(
      'isolates cross-board state and resets FlipSwitcher on runtime swap, same-runtime loadFromDisk boardKey switch, seq rollback, and out-of-order seqs',
      (tester) async {
        // 1) Runtime instance replacement while mid-dwell settles silently
        //    with no cross-board 3D Transform or leftover dwell block.
        final hostA = _ProbeHost();
        final runtimeA = _makeRuntime(host: hostA, id: 'swap-board-a');
        final hostB = _ProbeHost();
        final runtimeB = _makeRuntime(host: hostB, id: 'swap-board-b');
        addTearDown(() {
          runtimeA.dispose();
          runtimeB.dispose();
        });

        hostA.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: 'Board A 初始任务',
          ),
        );
        await runtimeA.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-a-alpha',
          agent: 'antigravity',
          model: 'default',
          brief: 'A brief',
        );
        hostB.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '',
          ),
        );
        await runtimeB.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-b-alpha',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'Board B 独立简报',
        );

        await tester.pumpWidget(
          _wrapBar(
            child: OrchestratorRunningBar(runtime: runtimeA, onTap: () {}),
          ),
        );
        await _settle(tester);
        expect(_tickerPlainText(tester), 'alpha · Board A 初始任务');

        // Trigger a fresh board post on A so FlipSwitcher enters its 600ms dwell.
        await runtimeA.postMessage(from: 'alpha', text: 'Board A 高水位消息');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Immediately swap to runtimeB (same worker name 'alpha', lower seq).
        await tester.pumpWidget(
          _wrapBar(
            child: OrchestratorRunningBar(runtime: runtimeB, onTap: () {}),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final tickerFinder = find.byKey(
          const ValueKey('orchestrator-running-ticker'),
        );
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsNothing,
        );
        expect(_tickerPlainText(tester), 'alpha · Board B 独立简报');

        // Because FlipSwitcher was reset (no stale dwell from A), a new
        // activity on B starts flipping right away instead of being delayed.
        hostB.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: 'Board B 立刻推进',
          ),
        );
        runtimeB.notifyLiveChanged(structural: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsWidgets,
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'alpha · Board B 立刻推进');

        // 2) Same runtime switching boardKey via loadFromDisk resets tracker
        //    and FlipSwitcher cleanly without leaking Board 1 posts to Board 2.
        final sharedStorage = MemoryOrchestratorBoardStorage();
        final seedHost = _ProbeHost();
        final seedRuntime = _makeRuntime(
          host: seedHost,
          id: 'disk-board-2',
          storage: sharedStorage,
        );
        await seedRuntime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-disk-2',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '磁盘看板二简报',
        );
        seedRuntime.dispose();

        final mainHost = _ProbeHost();
        final mainRuntime = _makeRuntime(
          host: mainHost,
          id: 'disk-board-1',
          storage: sharedStorage,
        );
        addTearDown(mainRuntime.dispose);
        mainHost.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '',
          ),
        );
        await mainRuntime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-disk-1',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '磁盘看板一简报',
        );
        await mainRuntime.postMessage(from: 'alpha', text: '看板一第2条消息');
        await mainRuntime.postMessage(from: 'alpha', text: '看板一第3条消息');
        await mainRuntime.postMessage(from: 'alpha', text: '看板一第4条消息');

        await tester.pumpWidget(
          _wrapBar(
            child: OrchestratorRunningBar(runtime: mainRuntime, onTap: () {}),
          ),
        );
        await _settle(tester);
        expect(_tickerPlainText(tester), 'alpha · 看板一第4条消息');

        // Switch same runtime to disk-board-2 (lower seq, same worker name).
        expect(await mainRuntime.loadFromDisk('disk-board-2'), isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsNothing,
        );
        expect(_tickerPlainText(tester), 'alpha · 磁盘看板二简报');

        // 3) Same boardKey seq rollback (latestSeq < _lastSeenBoardSeq) while
        //    runningCount > 0 AND while runningCount <= 0 resets high-water
        //    mark so new low-seq posts are never swallowed; out-of-order seqs
        //    still select the true max seq without premature early break.
        await mainRuntime.postMessage(from: 'alpha', text: '高水位消息 #1');
        await mainRuntime.postMessage(from: 'alpha', text: '高水位消息 #2');
        await mainRuntime.postMessage(from: 'alpha', text: '高水位消息 #3');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'alpha · 高水位消息 #3');

        // Overwrite same boardKey with a shorter history (maxSeq = 1 < 4)
        // while alpha stays working -> old ghost post must not stay pinned.
        sharedStorage.clear();
        await sharedStorage.appendLine(
          'disk-board-2',
          OrchestratorEvent(
            seq: 1,
            ts: DateTime.utc(2026, 12, 30, 12, 1),
            type: OrchestratorEventType.spawn,
            name: 'alpha',
            sessionId: 'sid-disk-2-reset',
            agent: 'codex',
            model: 'gpt-5.4-codex',
            brief: '重载后的新简报',
          ).toJsonLine(),
        );
        expect(await mainRuntime.loadFromDisk('disk-board-2'), isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(of: tickerFinder, matching: find.byType(Transform)),
          findsNothing,
        );
        expect(_tickerPlainText(tester), 'alpha · 重载后的新简报');

        // Push high-water mark to seq 5 with out-of-order seqs (1, 5, 2) ->
        // must select seq 5 rather than stopping early at seq 2.
        await sharedStorage.appendLine(
          'disk-board-2',
          OrchestratorEvent(
            seq: 5,
            ts: DateTime.utc(2026, 12, 30, 12, 2),
            type: OrchestratorEventType.post,
            from: 'alpha',
            text: '乱序中最大的 seq5 消息',
          ).toJsonLine(),
        );
        await sharedStorage.appendLine(
          'disk-board-2',
          OrchestratorEvent(
            seq: 2,
            ts: DateTime.utc(2026, 12, 30, 12, 3),
            type: OrchestratorEventType.post,
            from: 'alpha',
            text: '乱序后到达的较早 seq2 消息',
          ).toJsonLine(),
        );
        expect(await mainRuntime.loadFromDisk('disk-board-2'), isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'alpha · 乱序中最大的 seq5 消息');

        // Stop alpha (runningCount <= 0) and reload a reset shorter board
        // (maxSeq = 1 < 5), then resume alpha and post seq 2 (< 5) -> seq 2
        // must be detected as a fresh post (high-water mark was reset!).
        mainHost.setProbe(
          'alpha',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        sharedStorage.clear();
        await sharedStorage.appendLine(
          'disk-board-2',
          OrchestratorEvent(
            seq: 1,
            ts: DateTime.utc(2026, 12, 30, 12, 4),
            type: OrchestratorEventType.spawn,
            name: 'alpha',
            sessionId: 'sid-disk-2-empty',
            agent: 'codex',
            model: 'gpt-5.4-codex',
            brief: '停机重载简报',
          ).toJsonLine(),
        );
        expect(await mainRuntime.loadFromDisk('disk-board-2'), isTrue);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );

        mainHost.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '',
          ),
        );
        mainRuntime.notifyLiveChanged();
        await tester.pump();
        expect(_tickerPlainText(tester), 'alpha · 停机重载简报');

        await mainRuntime.postMessage(from: 'alpha', text: '重置后的低序号新消息');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(_tickerPlainText(tester), 'alpha · 重置后的低序号新消息');
      },
    );

    testWidgets(
      'caps stacked icons at 5 and shows exact +n for hidden active teammates with StepWebIcons styling',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'over-cap');
        addTearDown(runtime.dispose);

        // 2 actively running + 8 waiting/stopped teammates = 10 active teammates
        // -> 5 badges + "+5" on the right.
        for (var i = 1; i <= 2; i++) {
          final name = 'run-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '处理任务',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i == 1 ? 'antigravity' : 'claude-code',
            model: 'default',
            brief: 'active $i',
          );
        }
        for (var i = 1; i <= 5; i++) {
          final name = 'wait-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'antigravity',
            model: 'default',
            brief: 'wait $i',
          );
        }
        for (var i = 1; i <= 3; i++) {
          final name = 'stop-$i';
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'claude-code',
            model: 'claude-opus-4-6',
            brief: 'stop $i',
          );
        }
        await runtime.recordSpawn(
          name: 'killed-extra',
          sessionId: 'sid-killed-extra',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'retired',
        );
        await runtime.recordKill('killed-extra', reason: 'done');

        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);

        expect(_badgeCount(), 5);
        final overflowFinder = find.byKey(
          const ValueKey('orchestrator-running-overflow'),
        );
        expect(overflowFinder, findsOneWidget);
        final overflowText = tester.widget<Text>(overflowFinder);
        expect(overflowText.data, '+5');
        expect(overflowText.style?.color, AppColors.textFaint);
        expect(overflowText.style?.fontSize, DockBar.fontSize);

        // "+5" sits right after the icon stack and before the shimmer label.
        final stackRect = tester.getRect(
          find.byKey(const ValueKey('orchestrator-running-icon-stack')),
        );
        final overflowRect = tester.getRect(overflowFinder);
        final labelRect = tester.getRect(
          find.byKey(const ValueKey('orchestrator-running-label')),
        );
        expect(overflowRect.left, greaterThan(stackRect.right));
        expect(labelRect.left, greaterThan(overflowRect.right));
        expect(find.text('正在运行 2'), findsOneWidget);

        // Spawning another inactive teammate updates +n immediately even while
        // runningCount and the 5 visible icons remain unchanged.
        await runtime.recordSpawn(
          name: 'stop-4',
          sessionId: 'sid-stop-4',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'extra',
        );
        await _settle(tester);
        expect(_badgeCount(), 5);
        expect(find.text('+6'), findsOneWidget);
        expect(find.text('正在运行 2'), findsOneWidget);
      },
    );

    testWidgets(
      'renders localized shimmering running copy across zh, en, and vi',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'l10n-copy');
        addTearDown(runtime.dispose);

        for (var i = 1; i <= 7; i++) {
          final name = 'w-$i';
          host.setProbe(
            name,
            OrchestratorLiveProbe(isOpen: true, isStreaming: i <= 3),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i.isOdd ? 'claude-code' : 'codex',
            model: 'default',
            brief: 'slice $i',
          );
        }

        for (final (locale, expectedLabel) in const [
          (Locale('zh'), '正在运行 3'),
          (Locale('en'), 'Running 3'),
          (Locale('vi'), 'Đang chạy 3'),
        ]) {
          await tester.pumpWidget(
            _wrapBar(
              locale: locale,
              child: OrchestratorRunningBar(runtime: runtime),
            ),
          );
          await _settle(tester);

          expect(_badgeCount(), 5);
          expect(find.text('+2'), findsOneWidget);
          expect(
            find.byWidgetPredicate(
              (w) =>
                  w is ShimmerText &&
                  w.key == const ValueKey('orchestrator-running-label') &&
                  w.text == expectedLabel,
            ),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets(
      'enforces textScale-aware narrow geometry: never clips right count at 340/220/160px @ 2.0x or 104 workers, and avoids mid-flip overflow',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'narrow-overflow');
        addTearDown(runtime.dispose);

        for (var i = 1; i <= 8; i++) {
          final name = 'm-$i';
          host.setProbe(
            name,
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: i <= 2,
              currentActivity: i == 1 ? '超长窄宽防溢出活动描述验证文本' : '',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'antigravity',
            model: 'default',
            brief: 'slice $i',
          );
        }

        void expectCountUnclipped() {
          final rowRect = tester.getRect(find.byType(GiveWayRow));
          final labelRect = tester.getRect(
            find.byKey(const ValueKey('orchestrator-running-label')),
          );
          expect(labelRect.left, greaterThanOrEqualTo(rowRect.left - 0.01));
          expect(labelRect.right, lessThanOrEqualTo(rowRect.right + 0.01));
        }

        // 1) 340px @ 1.0x: badge stack shrinks below 5, updates +n, unclipped.
        await tester.pumpWidget(
          _wrapBar(
            width: 340,
            textScale: 1.0,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);
        final displayed340 = _badgeCount();
        expect(displayed340, lessThan(5));
        expect(displayed340, greaterThanOrEqualTo(1));
        expect(find.text('+${8 - displayed340}'), findsOneWidget);
        expect(find.text('正在运行 2'), findsOneWidget);
        expectCountUnclipped();
        expect(tester.takeException(), isNull);

        // 2) 340px @ 2.0x: badge stack yields/hides first so left ticker stays
        //    readable (>= 24px) and right count is unclipped.
        await tester.pumpWidget(
          _wrapBar(
            width: 340,
            textScale: 2.0,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);
        expect(_badgeCount(), 0);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );
        final tickerFinder = find.byKey(
          const ValueKey('orchestrator-running-ticker'),
        );
        expect(tickerFinder, findsOneWidget);
        final tickerRect340 = tester.getRect(tickerFinder);
        final labelRect340 = tester.getRect(
          find.byKey(const ValueKey('orchestrator-running-label')),
        );
        expect(tickerRect340.width, greaterThanOrEqualTo(24.0));
        expect(
          tickerRect340.right,
          lessThanOrEqualTo(labelRect340.left + 0.01),
        );
        expectCountUnclipped();
        expect(tester.takeException(), isNull);

        // 3) 220px @ 2.0x and 160px @ 2.0x: right count fits inside row bounds
        //    with zero silent clipping or overflow, even mid-flip!
        for (final width in const [220.0, 160.0]) {
          await tester.pumpWidget(
            _wrapBar(
              width: width,
              textScale: 2.0,
              locale: const Locale('zh'),
              child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
            ),
          );
          await _settle(tester);
          expect(_badgeCount(), 0);
          expect(find.text('正在运行 2'), findsOneWidget);
          expectCountUnclipped();
          expect(tester.takeException(), isNull);
        }

        // Mid-flip narrow shrink guard: start a 3D flip at wide width then
        // shrink to 160px @ 2.0x while _leaving (showText: true) is in flight.
        await tester.pumpWidget(
          _wrapBar(
            width: 420,
            textScale: 1.0,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));
        host.setProbe(
          'm-2',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '中段翻转窄宽防1px溢出',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pumpWidget(
          _wrapBar(
            width: 160,
            textScale: 2.0,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull);
        expectCountUnclipped();

        // 4) 104 running workers @ 340px (1.0x & 2.0x) and 160px @ 2.0x:
        //    multi-digit count ("正在运行 104") never clips past rowRect.right.
        final host104 = _ProbeHost();
        final runtime104 = _makeRuntime(host: host104, id: 'narrow-104');
        addTearDown(runtime104.dispose);
        for (var i = 1; i <= 104; i++) {
          final name = 'w-$i';
          host104.setProbe(
            name,
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: i == 1 ? '百人并发运行中' : '',
            ),
          );
          await runtime104.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'claude-code',
            model: 'claude-opus-4-6',
            brief: 'task $i',
          );
        }

        for (final (width, scale) in const [
          (340.0, 1.0),
          (340.0, 2.0),
          (220.0, 2.0),
          (160.0, 2.0),
        ]) {
          await tester.pumpWidget(
            _wrapBar(
              width: width,
              textScale: scale,
              locale: const Locale('zh'),
              child: OrchestratorRunningBar(runtime: runtime104, onTap: () {}),
            ),
          );
          await _settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('正在运行 104'), findsOneWidget);
          expectCountUnclipped();
          if (width == 340.0 && scale == 2.0) {
            expect(_badgeCount(), 0);
            expect(
              tester.getRect(tickerFinder).width,
              greaterThanOrEqualTo(24.0),
            );
          }
        }
      },
    );
  });
}
