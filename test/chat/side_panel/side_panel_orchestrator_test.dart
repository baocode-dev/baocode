import 'dart:async';

import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopFiles implements IdeFileService {
  @override
  Future<String> read(String path, {bool force = false}) async => '';

  @override
  Future<void> write(String path, String text, {String? expectedText}) async {}

  @override
  Future<List<IdeFile>> list(String directory) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _StubKernel implements AgentKernel {
  _StubKernel(this.sessionId);

  final StreamController<KernelEvent> _events = StreamController.broadcast();

  @override
  final String? sessionId;

  @override
  late final KernelDescriptor descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.terminal,
    description: 'Stub kernel',
    create: (_) => this,
  );

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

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
  void release({bool force = false}) {}

  @override
  Future<void> get stopped => Future.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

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

class _RecordingLinks extends ChangeNotifier implements SessionLinkHost {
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

ChatSession _makeSession({required String id, _MutableProbeHost? host}) {
  final kernel = _StubKernel(id);
  final store = OrchestratorBoardStore(
    storage: MemoryOrchestratorBoardStorage(),
  );
  final runtime = OrchestratorRuntime(
    runtimeId: 'rt-$id',
    sessionId: id,
    host: host ?? _MutableProbeHost(),
    boardStore: store,
    clock: () => DateTime.utc(2026, 12, 30, 10, 0),
  );
  return ChatSession(
    kernel: kernel.descriptor,
    kernels: [kernel.descriptor],
    kernelContext: const KernelContext(cwd: '/workspace/orch-test'),
    historyCount: 0,
    orchestratorRuntime: runtime,
    orchestratorBoardStore: store,
  );
}

void main() {
  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  testWidgets(
    'SidePanelRail shows orchestrator entry dynamically with running count badge only while workers run',
    (tester) async {
      final host = _MutableProbeHost();
      final session = _makeSession(id: 'rail-orch-1', host: host);
      addTearDown(session.dispose);

      final selected = <SidePanelSection>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: SidePanelRail(onSelect: selected.add, session: session),
            ),
          ),
        ),
      );
      await tester.pump();

      final rail = find.byKey(const ValueKey('side-panel-rail'));
      final orchIcon = find.descendant(
        of: rail,
        matching: find.byIcon(Codicons.typeHierarchySub),
      );
      final orchBadge = find.byKey(
        const ValueKey(('rail', SidePanelSection.orchestrator)),
      );

      // Ordinary conversation: orchestrator rail entry is absent.
      expect(orchIcon, findsNothing);
      expect(orchBadge, findsNothing);

      // Enter Orchestrator mode: rail entry appears without redundant 0 badge.
      session.enterOrchestratorMode();
      await tester.pump();
      expect(orchIcon, findsOneWidget);
      expect(orchBadge, findsNothing);

      // Spawn 2 running workers: compact badge shows '2'.
      host.setProbe(
        'w-1',
        const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      );
      host.setProbe(
        'w-2',
        const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      );
      await session.orchestrator.recordSpawn(
        name: 'w-1',
        sessionId: 'sid-w1',
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'slice 1',
      );
      await session.orchestrator.recordSpawn(
        name: 'w-2',
        sessionId: 'sid-w2',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'slice 2',
      );
      await tester.pump();
      expect(orchBadge, findsOneWidget);
      expect(
        find.descendant(of: orchBadge, matching: find.text('2')),
        findsOneWidget,
      );

      // Clicking the rail icon selects SidePanelSection.orchestrator.
      await tester.tap(orchIcon);
      expect(selected, [SidePanelSection.orchestrator]);

      // Workers finish: badge disappears while rail entry remains (board has history).
      host.setProbe(
        'w-1',
        const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      );
      host.setProbe(
        'w-2',
        const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      );
      session.orchestrator.notifyLiveChanged();
      await tester.pump();
      expect(orchIcon, findsOneWidget);
      expect(orchBadge, findsNothing);
    },
  );

  testWidgets(
    'SidePanelSection.orchestrator falls back to Changes on plain conversation or after exiting empty orchestrator mode',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final panel = AgentSidePanel();
      final notifications = IdeNotifications();
      final orchSession = _makeSession(id: 'orch-fallback-1');
      final plainSession = _makeSession(id: 'plain-fallback-2');
      addTearDown(() {
        panel.dispose();
        notifications.dispose();
        orchSession.dispose();
        plainSession.dispose();
      });

      Widget buildView(ChatSession session) => MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 520,
            height: 700,
            child: AgentSidePanelView(
              panel: panel,
              session: session,
              files: _NoopFiles(),
              notifications: notifications,
            ),
          ),
        ),
      );

      // Plain conversation forced to orchestrator section -> falls back to Changes (never blank).
      panel.showSection(plainSession, SidePanelSection.orchestrator);
      await tester.pumpWidget(buildView(plainSession));
      await tester.pump();
      expect(find.byType(OrchestratorSidePanel), findsNothing);
      expect(
        find.byKey(const ValueKey(SidePanelSection.orchestrator)),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey(('page', SidePanelSection.changes))),
        findsOneWidget,
      );

      // Active orchestrator session -> shows Orchestrator tab & OrchestratorSidePanel.
      orchSession.enterOrchestratorMode();
      panel.showSection(orchSession, SidePanelSection.orchestrator);
      await tester.pumpWidget(buildView(orchSession));
      await tester.pump();
      expect(
        find.byKey(const ValueKey(SidePanelSection.orchestrator)),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      // Exiting orchestrator mode with zero board events -> automatically falls back to Changes.
      orchSession.exitOrchestratorMode();
      await tester.pump();
      expect(find.byType(OrchestratorSidePanel), findsNothing);
      expect(
        find.byKey(const ValueKey(SidePanelSection.orchestrator)),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey(('page', SidePanelSection.changes))),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'tapping OrchestratorRunningBar opens SidePanelSection.orchestrator, toggles cleanly, and opens worker via SessionLinks',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final host = _MutableProbeHost();
      final session = _makeSession(id: 'e2e-orch-1', host: host);
      final panel = AgentSidePanel();
      final notifications = IdeNotifications();
      final links = _RecordingLinks();
      addTearDown(() {
        session.dispose();
        panel.dispose();
        notifications.dispose();
        links.dispose();
      });

      session.enterOrchestratorMode();
      host.setProbe(
        'backend',
        const OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: true,
          currentActivity: '实现后端接口',
        ),
      );
      await session.orchestrator.setTitle('侧栏联调测试');
      await session.orchestrator.recordSpawn(
        name: 'backend',
        sessionId: 'sid-backend-1',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: '实现 API',
      );

      void openOrToggleOrchestrator() {
        final tabs = panel.tabsOf(session);
        if (panel.isShown && tabs.shown == SidePanelSection.orchestrator) {
          panel.hideFor(session);
        } else {
          panel.showSection(session, SidePanelSection.orchestrator);
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SessionLinks(
            host: links,
            child: Scaffold(
              body: AgentSidePanelArea(
                panel: panel,
                rail: SidePanelRail(
                  onSelect: (section) => panel.showSection(session, section),
                  session: session,
                ),
                builder: (context) => AgentSidePanelView(
                  panel: panel,
                  session: session,
                  files: _NoopFiles(),
                  notifications: notifications,
                ),
                child: ChatScreen(
                  session: session,
                  title: '主控对话',
                  onOpenOrchestrator: openOrToggleOrchestrator,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Side panel starts closed; running bar & rail badge are both visible.
      expect(panel.isShown, isFalse);
      expect(find.byType(OrchestratorRunningBar), findsOneWidget);
      expect(
        find.byKey(const ValueKey('orchestrator-running-bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey(('rail', SidePanelSection.orchestrator))),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorSidePanel), findsNothing);

      // Tap running bar -> right side panel opens straight onto Orchestrator tab!
      await tester.tap(find.byKey(const ValueKey('orchestrator-running-bar')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(panel.isShown, isTrue);
      expect(panel.tabsOf(session).section, SidePanelSection.orchestrator);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(
        find.byKey(const ValueKey('orchestrator-member-backend')),
        findsOneWidget,
      );

      // Tapping a worker row inside the right side panel opens its native conversation.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-backend')),
      );
      expect(links.opened, ['sid-backend-1']);

      // Switch side panel to Files, then tap running bar -> switches back to Orchestrator!
      panel.showSection(session, SidePanelSection.files);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(panel.tabsOf(session).section, SidePanelSection.files);

      await tester.tap(find.byKey(const ValueKey('orchestrator-running-bar')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(panel.isShown, isTrue);
      expect(panel.tabsOf(session).section, SidePanelSection.orchestrator);

      // Tapping running bar again while Orchestrator is already open hides panel cleanly.
      await tester.tap(find.byKey(const ValueKey('orchestrator-running-bar')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(panel.isShown, isFalse);
    },
  );
}
