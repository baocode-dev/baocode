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
}) {
  final runtime = OrchestratorRuntime(
    runtimeId: 'rt-$id',
    sessionId: 'sess-$id',
    host: host,
    boardStore: OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    ),
    clock: () => DateTime.utc(2026, 12, 30, 12, 0),
  );
  runtime.enter();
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
      'flips 3D ticker when another running worker updates currentActivity or posts a board message, and falls back deterministically when owner stops',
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
      'skips extra rebuilds on pure stepsCount ticks when activity and board messages do not change',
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

        // Actual activity change triggers exactly one rebuild and switches cleanly
        // under disableAnimations: true (instant swap, no 3D Transform).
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
      'shrinks and hides badge stack on narrow widths so right running count and left ticker never overflow',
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

        // Mid-narrow width (340px): badge stack shrinks below 5 and updates +n.
        await tester.pumpWidget(
          _wrapBar(
            width: 340,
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
        expect(
          find.byKey(const ValueKey('orchestrator-running-ticker')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Very narrow width (220px): hides badge stack + +n completely to keep
        // right running count intact and left ticker readable without overflow.
        await tester.pumpWidget(
          _wrapBar(
            width: 220,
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
        expect(find.text('正在运行 2'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-running-ticker')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Extreme narrow + 2.0x textScale: zero layout exceptions, count stays visible.
        await tester.pumpWidget(
          _wrapBar(
            width: 160,
            textScale: 2.0,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);
        expect(_badgeCount(), 0);
        expect(find.text('正在运行 2'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
