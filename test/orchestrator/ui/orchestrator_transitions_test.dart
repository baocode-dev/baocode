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
import 'package:baocode/orchestrator/orchestrator_store.dart';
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

ChatSession _makeSession(
  OrchestratorStore store, {
  String cwd = '/workspace/tr',
}) {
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
    orchestratorStore: store,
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
    'entering and exiting orchestrator mode smoothly animates top dock, dot-grid backdrop, and floating rail in lockstep without blank exit flash',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final session = _makeSession(store);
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

      final dockReveal = find.byKey(
        const ValueKey('orchestrator-top-dock-reveal'),
      );
      final railFinder = find.byKey(const ValueKey('tr-rail'));
      final baseRailY = tester.getTopLeft(railFinder).dy;
      expect(tester.getSize(dockReveal).height, 0.0);
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // 1) Enter Standby orchestrator mode -> smooth mid-flight reveal.
      final mode = store.byId(OrchestratorStore.customDefaultId)!;
      session.selectOrchestratorMode(mode);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final midEnterDockH = tester.getSize(dockReveal).height;
      final midEnterOpacity = _backdropOpacity(tester);
      final midEnterRailY = tester.getTopLeft(railFinder).dy;
      expect(midEnterDockH, greaterThan(20.0));
      expect(midEnterDockH, lessThan(225.0));
      expect(midEnterOpacity, greaterThan(0.05));
      expect(midEnterOpacity, lessThan(0.98));
      expect(midEnterRailY, greaterThan(baseRailY + 10.0));

      // Settled open.
      await tester.pumpAndSettle();
      final settledDockH = tester.getSize(dockReveal).height;
      final settledRailY = tester.getTopLeft(railFinder).dy;
      expect(settledDockH, greaterThan(midEnterDockH));
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));
      expect(settledRailY, greaterThan(midEnterRailY));
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);

      // 2) Exit orchestrator mode -> backdrop fades out (does not vanish on
      // frame 0), dock collapses smoothly while freezing existing nodes
      // (no blank-canvas flash), and rail glides back up in lockstep.
      session.selectOrchestratorMode(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));

      final midExitDockH = tester.getSize(dockReveal).height;
      final midExitOpacity = _backdropOpacity(tester);
      final midExitRailY = tester.getTopLeft(railFinder).dy;
      expect(midExitDockH, greaterThan(10.0));
      expect(midExitDockH, lessThan(settledDockH - 10.0));
      expect(midExitOpacity, greaterThan(0.05));
      expect(midExitOpacity, lessThan(0.95));
      expect(midExitRailY, greaterThan(baseRailY + 5.0));
      expect(midExitRailY, lessThan(settledRailY - 5.0));
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);
      expect(find.textContaining('描述你想组建的跨模型团队'), findsNothing);

      // Settled closed -> unmounted cleanly.
      await tester.pumpAndSettle();
      expect(tester.getSize(dockReveal).height, 0.0);
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);
      expect(tester.getTopLeft(railFinder).dy, closeTo(baseRailY, 1.0));
    },
  );

  testWidgets(
    'Design Studio cross-dissolves cleanly on enter/cancel without empty-canvas flash and keeps dot-grid continuous on save-to-standby',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final session = _makeSession(store);
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(
            session: session,
            title: '设计层过渡',
            island: const Color(0xFF1E2025),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter Design Studio for an existing mode -> mid-transition has both
      // base conversation and overlay cross-dissolving.
      session.startOrchestratorDesign(
        existingModeId: OrchestratorStore.customDefaultId,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));

      expect(
        find.byKey(const ValueKey('orchestrator-stage-base')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-stage-overlay')),
        findsOneWidget,
      );
      expect(_backdropOpacity(tester), greaterThan(0.05));
      expect(_backdropOpacity(tester), lessThan(0.98));

      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-stage-base')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);

      // Cancel Design Studio -> freezes blueprint nodes while fading out (no
      // blank empty-design flash).
      session.cancelOrchestratorDesign();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);
      expect(find.textContaining('描述你想组建的跨模型团队'), findsNothing);
      expect(_backdropOpacity(tester), greaterThan(0.05));
      expect(_backdropOpacity(tester), lessThan(0.95));

      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // Direct transition Design Studio -> Save & Enable -> Standby Top Dock:
      // dot-grid stays unbroken at 1.0 throughout!
      session.startOrchestratorDesign(
        existingModeId: OrchestratorStore.customDefaultId,
      );
      await tester.pumpAndSettle();
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));

      await tester.tap(find.byKey(const ValueKey('canvas-save-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));

      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));
    },
  );

  testWidgets(
    'empty start screen glides composer smoothly when entering/exiting orchestrator mode and honors disableAnimations & session switches',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final sessionA = _makeSession(store, cwd: '/workspace/a');
      final sessionB = _makeSession(store, cwd: '/workspace/b');
      addTearDown(sessionA.dispose);
      addTearDown(sessionB.dispose);

      final mode = store.byId(OrchestratorStore.customDefaultId)!;
      sessionB.selectOrchestratorMode(mode);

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

      final startHero = find.text('欢迎开始新对话');
      expect(startHero, findsOneWidget);
      final initialHeroY = tester.getTopLeft(startHero).dy;
      expect(initialHeroY, greaterThan(220.0));

      // Enter orchestrator mode on empty chat -> composer glides downward
      // smoothly instead of teleporting in 1 frame.
      sessionA.selectOrchestratorMode(mode);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));

      final dockReveal = find.byKey(
        const ValueKey('orchestrator-top-dock-reveal'),
      );
      expect(tester.getSize(dockReveal).height, greaterThan(20.0));
      expect(tester.getSize(dockReveal).height, lessThan(225.0));

      await tester.pumpAndSettle();
      expect(startHero, findsNothing);

      // Reduced motion: exit snaps cleanly on a single pump.
      setHostState(() => disableAnimations = true);
      await tester.pump();
      sessionA.selectOrchestratorMode(null);
      await tester.pump();
      expect(tester.getSize(dockReveal).height, 0.0);
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // Re-enable animations, then switch from normal sessionA to already-active
      // sessionB -> resetKey snaps immediately with zero replay animation!
      setHostState(() => disableAnimations = false);
      await tester.pump();
      setHostState(() => currentSession = sessionB);
      await tester.pump();
      expect(tester.getSize(dockReveal).height, greaterThan(225.0));
      expect(_backdropOpacity(tester), closeTo(1.0, 0.001));
    },
  );
}
