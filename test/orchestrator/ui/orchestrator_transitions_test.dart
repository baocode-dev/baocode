import 'dart:async';

import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubKernel implements AgentKernel {
  _StubKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  Future<void> get stopped => Future.value();

  @override
  String? get sessionId => 'stub-tr-session';

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

ChatSession _makeSession({String cwd = '/workspace/tr'}) {
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'stub-tr',
    label: 'Stub',
    icon: Icons.smart_toy,
    description: '',
    create: (_) => _StubKernel(descriptor),
  );
  return ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: KernelContext(cwd: cwd),
    historyCount: 0,
    schedulerFile: SchedulerFile(storage: MemorySchedulerFileStorage()),
    orchestratorSessionStore: OrchestratorSessionStore(
      storage: MemoryOrchestratorSessionStorage(),
    ),
  );
}

double _backdropOpacity(WidgetTester tester) {
  final backdrop = find.byType(OrchestratorDotGridBackdrop);
  expect(backdrop, findsOneWidget);
  final fade = tester.widget<FadeTransition>(
    find.ancestor(of: backdrop, matching: find.byType(FadeTransition)).first,
  );
  return fade.opacity.value;
}

void main() {
  testWidgets(
    'entering and exiting Orchestrator v2 mode smoothly animates full-bleed dot-grid backdrop without disturbing floating side-panel rail',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final session = _makeSession();
      addTearDown(session.dispose);
      final panel = AgentSidePanel();
      addTearDown(panel.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AgentSidePanelArea(
            panel: panel,
            railTop: 50,
            rail: const SizedBox(
              key: ValueKey('tr-rail'),
              width: 32,
              height: 96,
            ),
            builder: (_) => const SizedBox.shrink(),
            child: ChatScreen(
              session: session,
              title: '过渡动画测试',
              island: const Color(0xFF1E2025),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final railFinder = find.byKey(const ValueKey('tr-rail'));
      final baseRailY = tester.getTopLeft(railFinder).dy;
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // 1) Enter Orchestrator v2 mode -> dot-grid smoothly reveals, rail stays fixed.
      session.enterOrchestratorMode();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final midEnterOpacity = _backdropOpacity(tester);
      expect(midEnterOpacity, greaterThan(0.05));
      expect(midEnterOpacity, lessThan(0.98));
      expect(tester.getTopLeft(railFinder).dy, closeTo(baseRailY, 0.5));

      // Settled open.
      await tester.pumpAndSettle();
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));
      expect(tester.getTopLeft(railFinder).dy, closeTo(baseRailY, 0.5));

      // 2) Exit Orchestrator v2 mode -> dot-grid fades out smoothly and unmounts.
      session.exitOrchestratorMode();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));

      final midExitOpacity = _backdropOpacity(tester);
      expect(midExitOpacity, greaterThan(0.05));
      expect(midExitOpacity, lessThan(0.95));

      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);
      expect(tester.getTopLeft(railFinder).dy, closeTo(baseRailY, 0.5));
    },
  );

  testWidgets(
    'dot-grid backdrop honors disableAnimations and snaps immediately on conversation switches',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final sessionA = _makeSession(cwd: '/workspace/a');
      final sessionB = _makeSession(cwd: '/workspace/b');
      addTearDown(sessionA.dispose);
      addTearDown(sessionB.dispose);

      sessionB.enterOrchestratorMode();

      var currentSession = sessionA;
      var disableAnimations = false;
      late StateSetter setHostState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return MediaQuery(
              data: MediaQueryData(
                size: const Size(1100, 820),
                disableAnimations: disableAnimations,
              ),
              child: MaterialApp(
                theme: buildAppTheme(),
                locale: const Locale('zh'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ChatScreen(
                  key: ObjectKey(currentSession),
                  session: currentSession,
                  start: const Text('欢迎开始新对话'),
                  island: const Color(0xFF1E2025),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('欢迎开始新对话'), findsOneWidget);
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // Reduced motion: enter and exit snap on a single pump.
      setHostState(() => disableAnimations = true);
      await tester.pump();
      sessionA.enterOrchestratorMode();
      await tester.pump();
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));

      sessionA.exitOrchestratorMode();
      await tester.pump();
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // Re-enable animations, then switch from normal sessionA to already-active
      // sessionB -> resetKey snaps immediately with zero replay animation!
      setHostState(() => disableAnimations = false);
      await tester.pump();
      setHostState(() => currentSession = sessionB);
      await tester.pump();
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));
    },
  );
}
