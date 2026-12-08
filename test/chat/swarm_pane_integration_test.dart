import 'dart:async';

import 'package:baocode/chat/agent_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/panels/swarm_pane.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/sidebar/sidebar.dart' show SidebarIconButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fixtures/swarm_fixture.dart';

class _Kernel implements AgentKernel {
  _Kernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;
  final controller = StreamController<KernelEvent>.broadcast(sync: true);

  @override
  Stream<KernelEvent> get events => controller.stream;
  @override
  KernelHealth get health => KernelHealth.ready;
  @override
  String get sessionId => 'swarm-integration';
  @override
  Future<void> get stopped => Future<void>.value();
  @override
  void prepare() {}
  @override
  void release() {}
  @override
  void restart() {}
  @override
  void cancel() {}
  @override
  void answer(String requestId, InteractionAnswer answer) {}
  @override
  void send(KernelTurn turn) {}
  @override
  void dispose() => unawaited(controller.close());
}

Future<({ChatSession session, _Kernel kernel})> _mount(
  WidgetTester tester, {
  VoidCallback? onOpenSwarm,
  bool follow = true,
}) async {
  tester.view.physicalSize = const Size(1100, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late _Kernel kernel;
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'swarm-integration',
    label: 'Antigravity fixture',
    icon: Icons.hub_outlined,
    description: '',
    create: (_) => kernel = _Kernel(descriptor),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    historyCount: 0,
  );
  addTearDown(session.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Material(
        child: ChatScreen(
          session: session,
          embedded: true,
          onOpenSwarm: onOpenSwarm,
          followPlan: () => follow,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (session: session, kernel: kernel);
}

void main() {
  testWidgets('opens a newly reported swarm once, and reopens by its entry', (
    tester,
  ) async {
    var opens = 0;
    final (:session, :kernel) = await _mount(
      tester,
      onOpenSwarm: () => opens++,
    );
    expect(find.byKey(const ValueKey('open-swarm-pane')), findsNothing);
    kernel.controller.add(SwarmReported(1, demoSwarmSnapshot()));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(find.byKey(const ValueKey('open-swarm-pane')), findsOneWidget);

    kernel.controller.add(SwarmReported(2, demoSwarmSnapshot()));
    await tester.pumpAndSettle();
    expect(opens, 1, reason: 'board updates must not steal the selected pane');
    await tester.tap(find.byKey(const ValueKey('open-swarm-pane')));
    await tester.pumpAndSettle();
    expect(opens, 2);
    expect(session.swarm, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('background conversations do not open a side panel', (
    tester,
  ) async {
    var opens = 0;
    final (:kernel, session: _) = await _mount(
      tester,
      onOpenSwarm: () => opens++,
      follow: false,
    );
    kernel.controller.add(SwarmReported(1, demoSwarmSnapshot()));
    await tester.pumpAndSettle();
    expect(opens, 0);
    await tester.tap(find.byKey(const ValueKey('open-swarm-pane')));
    await tester.pumpAndSettle();
    expect(opens, 1, reason: 'explicit navigation remains available');
  });

  testWidgets('embedded swarm opens an existing worker without a new session', (
    tester,
  ) async {
    final (:session, :kernel) = await _mount(tester);
    final snapshot = demoSwarmSnapshot();
    final member = snapshot.members.firstWhere(
      (m) => m.name != 'coordinator' && !m.role.isAuxiliary,
    );
    final id = '${ClaudeTranslator.swarmWorkerPrefix}${member.name}';
    kernel.controller.add(
      ItemUpserted(
        1,
        id,
        AgentItem(
          id: id,
          description: '@${member.name}',
          prompt: 'Fixture worker transcript',
          status: CommandStatus.running,
        ),
      ),
    );
    kernel.controller.add(SwarmReported(2, snapshot));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-swarm-pane')));
    await tester.pumpAndSettle();
    expect(find.byType(SwarmPane), findsOneWidget);
    await tester.tap(find.text('Members'));
    await tester.pumpAndSettle();
    final exited = find.byKey(const ValueKey('swarm-exited-toggle'));
    if (exited.evaluate().isNotEmpty) {
      await tester.ensureVisible(exited);
      await tester.tap(exited);
      await tester.pumpAndSettle();
    }
    final open = find.byKey(ValueKey('swarm-open-${member.name}'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SubagentHeader), findsOneWidget);
    expect(find.byType(SwarmWorkerComposer), findsOneWidget);
    expect(session.openAgents, [id]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the side rail offers swarm only when the session has one', (
    tester,
  ) async {
    final (:session, kernel: _) = await _mount(tester);
    SidePanelSection? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: Center(
            child: SidePanelRail(
              session: session,
              onSelect: (section) => selected = section,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final swarmEntry = find.byWidgetPredicate(
      (widget) => widget is SidebarIconButton && widget.tooltip == 'Swarm',
    );
    expect(swarmEntry, findsNothing);
    session.setSwarmForTest(demoSwarmSnapshot());
    await tester.pumpAndSettle();
    await tester.tap(swarmEntry);
    expect(selected, SidePanelSection.swarm);
    final panel = AgentSidePanel();
    addTearDown(panel.dispose);
    panel.showSection(session, SidePanelSection.swarm);
    expect(panel.tabsOf(session).current, isNull);
    panel.closeCurrent(session);
    expect(panel.shown, isFalse);
  });
}
