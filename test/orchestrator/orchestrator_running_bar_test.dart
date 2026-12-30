import 'package:baocode/chat/panels/panel_card.dart' show DockBar;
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
}) => MaterialApp(
  theme: buildAppTheme(),
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(width: width, child: child),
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

void main() {
  tearDown(OrchestratorRuntimeRegistry.clear);

  group('OrchestratorRunningBar +n overflow and shimmer label', () {
    test('maxVisibleIcons matches StepWebIcons.defaultMax (5)', () {
      expect(OrchestratorRunningBar.maxVisibleIcons, StepWebIcons.defaultMax);
      expect(OrchestratorRunningBar.maxVisibleIcons, 5);
    });

    testWidgets(
      'omits +n when active teammates do not exceed maxVisibleIcons (5)',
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
            const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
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

        expect(_badgeCount(), 5);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );
        expect(find.text('·'), findsNothing);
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
      },
    );

    testWidgets(
      'caps stacked icons at 5 and shows exact +n for hidden active teammates with StepWebIcons styling',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'over-cap');
        addTearDown(runtime.dispose);

        // Mirrors the real multi-member screenshot: 2 actively running +
        // 8 waiting/stopped teammates = 10 active teammates -> 5 badges + "+5".
        for (var i = 1; i <= 2; i++) {
          final name = 'run-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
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
        expect(find.text('·'), findsNothing);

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
      'updates +n dynamically when narrow width trims visible badges below 5',
      (tester) async {
        final host = _ProbeHost();
        final runtime = _makeRuntime(host: host, id: 'narrow-overflow');
        addTearDown(runtime.dispose);
        await runtime.setTitle('窄宽测试标题');

        for (var i = 1; i <= 8; i++) {
          final name = 'm-$i';
          host.setProbe(
            name,
            OrchestratorLiveProbe(isOpen: true, isStreaming: i <= 2),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'antigravity',
            model: 'default',
            brief: 'slice $i',
          );
        }

        await tester.pumpWidget(
          _wrapBar(
            width: 240,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settle(tester);

        final displayed = _badgeCount();
        expect(displayed, lessThan(5));
        expect(displayed, greaterThanOrEqualTo(1));
        expect(find.text('+${8 - displayed}'), findsOneWidget);
        expect(find.text('正在运行 2'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
