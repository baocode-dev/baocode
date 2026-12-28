import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_board.dart';
import 'package:baocode/orchestrator/ui/orchestrator_coordinator_blocked_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child, {Locale locale = const Locale('zh', 'CN')}) =>
    MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh', 'CN'), Locale('vi')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  final fixedNow = DateTime.utc(2026, 12, 28, 10, 0);

  group('OrchestratorCoordinatorBlockedBanner', () {
    test('shows() reflects running, closed, paused, and block states', () {
      final block = OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.quota,
        reason: 'Individual quota reached',
        detectedAt: fixedNow,
      );
      expect(
        OrchestratorCoordinatorBlockedBanner.shows(
          OrchestratorSnapshot(coordinatorBlock: block),
          isRunning: false,
        ),
        isTrue,
      );
      expect(
        OrchestratorCoordinatorBlockedBanner.shows(
          OrchestratorSnapshot(coordinatorBlock: block),
          isRunning: true,
        ),
        isFalse,
      );
      expect(
        OrchestratorCoordinatorBlockedBanner.shows(
          OrchestratorSnapshot(closed: true, coordinatorBlock: block),
          isRunning: false,
        ),
        isFalse,
      );
      expect(
        OrchestratorCoordinatorBlockedBanner.shows(
          OrchestratorSnapshot(
            coordinatorPaused: true,
            coordinatorBlock: block,
          ),
          isRunning: false,
        ),
        isFalse,
      );
      expect(
        OrchestratorCoordinatorBlockedBanner.shows(
          OrchestratorSnapshot(),
          isRunning: false,
        ),
        isFalse,
      );
    });

    testWidgets('renders quota reason, future reset time, and manual actions', (
      tester,
    ) async {
      var switchTapped = 0;
      var retryTapped = 0;
      final block = OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.quota,
        reason: 'Individual quota reached ... Resets in 54m',
        resetsAt: fixedNow.add(const Duration(minutes: 54)),
        modelId: '@plugin:antigravity/gemini-4-neon',
        detectedAt: fixedNow,
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorCoordinatorBlockedBanner(
            block: block,
            canSend: true,
            clock: () => fixedNow,
            onSwitchModel: () => switchTapped++,
            onRetry: () => retryTapped++,
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('orchestrator-coordinator-blocked-banner')),
        findsOneWidget,
      );
      expect(find.text('指挥官已停止：额度受限（预计 54分钟后恢复）'), findsOneWidget);
      expect(
        find.text('Individual quota reached ... Resets in 54m'),
        findsOneWidget,
      );

      await tester.tap(find.text('切换模型'));
      await tester.tap(find.text('重试'));
      await tester.pump();

      expect(switchTapped, 1);
      expect(retryTapped, 1);
    });

    testWidgets('omits reset countdown when reset time has already passed', (
      tester,
    ) async {
      final block = OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.quota,
        reason: 'Quota exhausted',
        resetsAt: fixedNow.subtract(const Duration(minutes: 2)),
        detectedAt: fixedNow.subtract(const Duration(hours: 1)),
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorCoordinatorBlockedBanner(
            block: block,
            canSend: false,
            clock: () => fixedNow,
            onRetry: () {},
          ),
          locale: const Locale('en'),
        ),
      );

      expect(find.text('Coordinator stopped: quota reached'), findsOneWidget);
      expect(find.text('Switch model'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('renders auth failure banner in English', (tester) async {
      var retryTapped = 0;
      final block = OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.auth,
        reason: '401 Unauthorized: token expired',
        detectedAt: fixedNow,
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorCoordinatorBlockedBanner(
            block: block,
            canSend: true,
            clock: () => fixedNow,
            onRetry: () => retryTapped++,
          ),
          locale: const Locale('en'),
        ),
      );

      expect(
        find.text('Coordinator stopped: sign-in required'),
        findsOneWidget,
      );
      expect(find.text('401 Unauthorized: token expired'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retryTapped, 1);
    });

    testWidgets('disables retry action when canSend is false', (tester) async {
      var retryTapped = 0;
      final block = OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.quota,
        reason: 'Quota reached',
        detectedAt: fixedNow,
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorCoordinatorBlockedBanner(
            block: block,
            canSend: false,
            clock: () => fixedNow,
            onRetry: () => retryTapped++,
          ),
          locale: const Locale('en'),
        ),
      );

      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(retryTapped, 0);
    });
  });
}
