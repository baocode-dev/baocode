import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/workbench.dart';
import 'package:baocode/workspace/chat_grid.dart' show PaneSide;
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MutableProbeHost extends NoopOrchestratorHostDelegate {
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

Future<void> _pumpWorkbench(
  WidgetTester tester,
  Workspace workspace, {
  Size size = const Size(1400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Workbench(workspace: workspace),
    ),
  );
  await _settleFrames(tester);
}

Future<void> _settleFrames(WidgetTester tester, [int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _teardownWorkbench(
  WidgetTester tester,
  Workspace workspace,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  workspace.dispose();
  await tester.pump(const Duration(milliseconds: 200));
}

AgentSidePanel _panelOf(WidgetTester tester) =>
    tester.widget<AgentSidePanelArea>(find.byType(AgentSidePanelArea)).panel;

void main() {
  tearDown(() {
    OrchestratorRuntime.defaultHostBuilder = null;
    OrchestratorRuntimeRegistry.clear();
  });

  group('hasRoomToAutoOpenOrchestratorPanel', () {
    const minContent =
        AgentSidePanelArea.minChat + AgentSidePanelArea.sashWidth + 320.0;
    const handleWidth = 5.0;

    test(
      'wide window with docked sidebar returns true at or above threshold',
      () {
        const sidebar = 260.0;
        const exactThreshold = sidebar + handleWidth + minContent;

        expect(
          hasRoomToAutoOpenOrchestratorPanel(
            narrow: false,
            windowWidth: 1400,
            sidebarDocked: true,
            sidebarWidth: sidebar,
            roomForSides: true,
            paneCount: 1,
          ),
          isTrue,
        );
        expect(
          hasRoomToAutoOpenOrchestratorPanel(
            narrow: false,
            windowWidth: exactThreshold,
            sidebarDocked: true,
            sidebarWidth: sidebar,
            roomForSides: true,
            paneCount: 1,
          ),
          isTrue,
        );
        expect(
          hasRoomToAutoOpenOrchestratorPanel(
            narrow: false,
            windowWidth: exactThreshold - 0.5,
            sidebarDocked: true,
            sidebarWidth: sidebar,
            roomForSides: true,
            paneCount: 1,
          ),
          isFalse,
        );
      },
    );

    test('wide window with collapsed sidebar uses full window width', () {
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: 760,
          sidebarDocked: false,
          sidebarWidth: 260,
          roomForSides: false,
          paneCount: 1,
        ),
        isTrue,
      );
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: minContent,
          sidebarDocked: false,
          sidebarWidth: 260,
          roomForSides: false,
          paneCount: 1,
        ),
        isTrue,
      );
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: minContent - 0.5,
          sidebarDocked: false,
          sidebarWidth: 260,
          roomForSides: false,
          paneCount: 1,
        ),
        isFalse,
      );
    });

    test('medium window that would displace docked sidebar returns false', () {
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: 960,
          sidebarDocked: true,
          sidebarWidth: 200,
          roomForSides: false,
          paneCount: 1,
        ),
        isFalse,
      );
    });

    test('narrow window returns false even when sidebar is not docked', () {
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: true,
          windowWidth: 700,
          sidebarDocked: false,
          sidebarWidth: 260,
          roomForSides: false,
          paneCount: 1,
        ),
        isFalse,
      );
    });

    test('multi-pane split returns false even on ultra-wide window', () {
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: 2400,
          sidebarDocked: true,
          sidebarWidth: 260,
          roomForSides: true,
          paneCount: 2,
        ),
        isFalse,
      );
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: 2400,
          sidebarDocked: false,
          sidebarWidth: 260,
          roomForSides: true,
          paneCount: 3,
        ),
        isFalse,
      );
    });

    test('non-finite dimensions return false', () {
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: double.infinity,
          sidebarDocked: true,
          sidebarWidth: 260,
          roomForSides: true,
          paneCount: 1,
        ),
        isFalse,
      );
      expect(
        hasRoomToAutoOpenOrchestratorPanel(
          narrow: false,
          windowWidth: 1400,
          sidebarDocked: true,
          sidebarWidth: double.nan,
          roomForSides: true,
          paneCount: 1,
        ),
        isFalse,
      );
    });
  });

  group('Workbench Orchestrator auto-open side panel', () {
    testWidgets(
      'auto-opens Orchestrator side panel once on first member spawn in wide window and never re-opens after manual close',
      (tester) async {
        final workspace = Workspace.mock();
        final thread = workspace.current!;
        final otherThread = workspace.threads.firstWhere(
          (t) => !identical(t, thread),
        );
        final session = thread.session;

        await _pumpWorkbench(tester, workspace, size: const Size(1400, 900));

        final panel = _panelOf(tester);
        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // Entering orchestrator mode without members/edges keeps panel closed.
        session.enterOrchestratorMode();
        await _settleFrames(tester);
        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // First member spawn creates the graph -> auto-opens Orchestrator tab.
        await session.orchestrator.recordSpawn(
          name: 'backend',
          sessionId: 'sid-auto-open-backend',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'implement api',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isTrue);
        expect(panel.tabsOf(session).section, SidePanelSection.orchestrator);
        expect(find.byType(OrchestratorSidePanel), findsOneWidget);

        // User manually closes the side panel.
        panel.hideFor(session);
        await _settleFrames(tester);
        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // Subsequent spawns and board messages must NOT auto-open again.
        await session.orchestrator.recordSpawn(
          name: 'frontend',
          sessionId: 'sid-auto-open-frontend',
          agent: 'claude',
          model: 'claude-sonnet-4-6',
          brief: 'implement ui',
        );
        await session.orchestrator.postMessage(
          from: orchestratorCoordinatorName,
          text: '@backend @frontend sync interfaces',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // Switching away and coming back must also stay closed.
        workspace.select(otherThread);
        await _settleFrames(tester);
        workspace.select(thread);
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets(
      'does not hijack an already-open side panel on terminal or files tab',
      (tester) async {
        final workspace = Workspace.mock();
        final threads = workspace.threads.toList();
        final threadA = threads[0];
        final threadB = threads[1];

        await _pumpWorkbench(tester, workspace, size: const Size(1400, 900));
        final panel = _panelOf(tester);

        // Case 1: user has Terminal tab open on threadA.
        panel.showSection(threadA.session, SidePanelSection.terminal);
        await _settleFrames(tester);
        expect(panel.isShown, isTrue);
        expect(
          panel.tabsOf(threadA.session).section,
          SidePanelSection.terminal,
        );

        threadA.session.enterOrchestratorMode();
        await threadA.session.orchestrator.recordSpawn(
          name: 'worker-a',
          sessionId: 'sid-hijack-a',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'task a',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isTrue);
        expect(
          panel.tabsOf(threadA.session).section,
          SidePanelSection.terminal,
        );
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // Even after manually closing Terminal and spawning again, stays quiet.
        panel.hideFor(threadA.session);
        await _settleFrames(tester);
        await threadA.session.orchestrator.recordSpawn(
          name: 'worker-a2',
          sessionId: 'sid-hijack-a2',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'task a2',
        );
        await _settleFrames(tester);
        expect(panel.isShown, isFalse);

        // Case 2: user has Files tab open on threadB.
        workspace.select(threadB);
        await _settleFrames(tester);
        panel.showSection(threadB.session, SidePanelSection.files);
        await _settleFrames(tester);
        expect(panel.isShown, isTrue);
        expect(panel.tabsOf(threadB.session).section, SidePanelSection.files);

        threadB.session.enterOrchestratorMode();
        await threadB.session.orchestrator.recordSpawn(
          name: 'worker-b',
          sessionId: 'sid-hijack-b',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'task b',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isTrue);
        expect(panel.tabsOf(threadB.session).section, SidePanelSection.files);
        expect(find.byType(OrchestratorSidePanel), findsNothing);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets(
      'stays collapsed on narrow window and stays quiet even after widening later',
      (tester) async {
        final workspace = Workspace.mock();
        final thread = workspace.current!;
        final session = thread.session;

        await _pumpWorkbench(tester, workspace, size: const Size(640, 900));
        final panel = _panelOf(tester);

        session.enterOrchestratorMode();
        await session.orchestrator.recordSpawn(
          name: 'narrow-worker',
          sessionId: 'sid-narrow-worker',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'narrow task',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);

        // Widening the window later must not jump-open a previously handled session.
        tester.view.physicalSize = const Size(1500, 900);
        await _settleFrames(tester);
        await session.orchestrator.recordSpawn(
          name: 'narrow-worker-2',
          sessionId: 'sid-narrow-worker-2',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'second task',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets(
      'stays collapsed on medium window with insufficient room beside docked sidebar',
      (tester) async {
        final workspace = Workspace.mock();
        final thread = workspace.current!;
        final session = thread.session;

        // 900px wide with default 260px docked sidebar leaves 635px < 360+6+320.
        await _pumpWorkbench(tester, workspace, size: const Size(900, 900));
        final panel = _panelOf(tester);

        session.enterOrchestratorMode();
        await session.orchestrator.recordSpawn(
          name: 'medium-worker',
          sessionId: 'sid-medium-worker',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'medium task',
        );
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets('stays collapsed in multi-pane split layout', (tester) async {
      final workspace = Workspace.mock();
      final first = workspace.current!;
      final second = workspace.threads.firstWhere((t) => !identical(t, first));

      await _pumpWorkbench(tester, workspace, size: const Size(1600, 900));
      workspace.openBeside(second, first, PaneSide.right);
      workspace.select(first);
      await _settleFrames(tester);
      expect(workspace.grid.length, 2);

      first.session.enterOrchestratorMode();
      await first.session.orchestrator.recordSpawn(
        name: 'split-worker',
        sessionId: 'sid-split-worker',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'split task',
      );
      await _settleFrames(tester);

      expect(find.byType(OrchestratorSidePanel), findsNothing);
      expect(tester.takeException(), isNull);
      await _teardownWorkbench(tester, workspace);
    });

    testWidgets(
      'does not auto-open when switching to historical closed, finished, or disabled orchestrator threads',
      (tester) async {
        final workspace = Workspace.mock();
        final project = workspace.projects.first;
        final initial = workspace.current!;

        // 1. Historical closed orchestration.
        final closedThread = workspace.create(project: project);
        closedThread.session.enterOrchestratorMode();
        await closedThread.session.orchestrator.recordSpawn(
          name: 'hist-closed-worker',
          sessionId: 'sid-hist-closed',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'done',
        );
        await closedThread.session.orchestrator.postMessage(
          from: orchestratorCoordinatorName,
          text: '[done] all finished',
        );
        expect(closedThread.session.orchestrator.snapshot.closed, isTrue);

        // 2. Historical finished (idle, runningCount == 0) orchestration.
        final idleThread = workspace.create(project: project);
        idleThread.session.enterOrchestratorMode();
        await idleThread.session.orchestrator.recordSpawn(
          name: 'hist-idle-worker',
          sessionId: 'sid-hist-idle',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'idle',
        );
        expect(idleThread.session.orchestrator.snapshot.closed, isFalse);
        expect(idleThread.session.orchestrator.snapshot.runningCount, 0);

        // 3. Historical exited (isEnabled == false) orchestration.
        final exitedThread = workspace.create(project: project);
        exitedThread.session.enterOrchestratorMode();
        await exitedThread.session.orchestrator.recordSpawn(
          name: 'hist-exited-worker',
          sessionId: 'sid-hist-exited',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'exited',
        );
        exitedThread.session.exitOrchestratorMode();
        expect(exitedThread.session.orchestrator.isEnabled, isFalse);

        workspace.select(initial);
        await _pumpWorkbench(tester, workspace, size: const Size(1400, 900));
        final panel = _panelOf(tester);
        expect(panel.isShown, isFalse);

        for (final historical in [closedThread, idleThread, exitedThread]) {
          workspace.select(historical);
          await _settleFrames(tester);
          expect(panel.isShown, isFalse);
          expect(find.byType(OrchestratorSidePanel), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets(
      'auto-opens once on first attach when switching to an actively running orchestrator thread',
      (tester) async {
        final probeHost = _MutableProbeHost();
        final previousBuilder = OrchestratorRuntime.defaultHostBuilder;
        OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
            probeHost;
        addTearDown(() {
          OrchestratorRuntime.defaultHostBuilder = previousBuilder;
        });

        final workspace = Workspace.mock();
        final initial = workspace.current!;
        final activeThread = workspace.create(
          project: workspace.projects.first,
        );

        probeHost.setProbe(
          'live-worker',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: 'running tests',
          ),
        );
        activeThread.session.enterOrchestratorMode();
        await activeThread.session.orchestrator.recordSpawn(
          name: 'live-worker',
          sessionId: 'sid-live-worker',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'live task',
        );
        expect(activeThread.session.orchestrator.snapshot.runningCount, 1);

        workspace.select(initial);
        await _pumpWorkbench(tester, workspace, size: const Size(1400, 900));
        final panel = _panelOf(tester);
        expect(panel.isShown, isFalse);

        // Switching to the actively running orchestrator auto-opens once.
        workspace.select(activeThread);
        await _settleFrames(tester);

        expect(panel.isShown, isTrue);
        expect(
          panel.tabsOf(activeThread.session).section,
          SidePanelSection.orchestrator,
        );
        expect(find.byType(OrchestratorSidePanel), findsOneWidget);

        // Closing and revisiting while still running must NOT re-open.
        panel.hideFor(activeThread.session);
        await _settleFrames(tester);
        workspace.select(initial);
        await _settleFrames(tester);
        workspace.select(activeThread);
        await _settleFrames(tester);

        expect(panel.isShown, isFalse);
        expect(find.byType(OrchestratorSidePanel), findsNothing);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );

    testWidgets(
      'does not auto-open behind IDE mode and opens cleanly when returning to active chat',
      (tester) async {
        final workspace = Workspace.mock();
        final thread = workspace.current!;
        final session = thread.session;

        await _pumpWorkbench(tester, workspace, size: const Size(1400, 900));
        final panel = _panelOf(tester);

        session.enterOrchestratorMode();
        workspace.openIdeFolder(thread.project.path);
        workspace.layout = WorkspaceLayout.ide;
        await _settleFrames(tester);

        await session.orchestrator.recordSpawn(
          name: 'ide-bg-worker',
          sessionId: 'sid-ide-bg-worker',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'spawned while in IDE',
        );
        await _settleFrames(tester);

        // Must stay closed while IDE covers the chat view.
        expect(panel.isShown, isFalse);

        // Returning to normal chat view while still active opens it once.
        workspace.layout = WorkspaceLayout.chat;
        await _settleFrames(tester);

        expect(panel.isShown, isTrue);
        expect(panel.tabsOf(session).section, SidePanelSection.orchestrator);
        expect(find.byType(OrchestratorSidePanel), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _teardownWorkbench(tester, workspace);
      },
    );
  });
}
