import 'dart:async';

import 'package:baocode/chat/agent_view.dart' show SubagentHeader;
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/session_model_picker.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_back_button.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/ide/tab_strip_scroll.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/svg_icons.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/window/app_windows.dart';
import 'package:baocode/window/window_settings.dart';
import 'package:baocode/workbench.dart';
import 'package:baocode/workspace/chat_grid.dart' show PaneSide;
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/session_tools.dart' show SessionTools;
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../ide/git/fake_git.dart';
import '../../window/fake_window_host.dart';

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

class _SelectableModelKernel
    implements AgentKernel, SelectsModel, SelectsEffort {
  _SelectableModelKernel({
    required this.descriptor,
    required this.sessionId,
    required List<KernelOption> initialModels,
    String? initialModel,
    String? initialEffort,
  }) : _selectedEffort = initialEffort {
    _model = LocalChoice(
      initialModels,
      selected: initialModel,
      onChanged: (_) => _emitInfoChanged(),
    );
    _effort = _SimpleEffortSetting(
      optionsForModel: (_) => _defaultEfforts,
      getSelected: () => _selectedEffort,
      onSelect: (_, id) {
        _selectedEffort = id;
        _emitInfoChanged();
      },
    );
  }

  static const _defaultEfforts = [
    KernelOption('low', 'Low', Icons.bolt, ''),
    KernelOption('medium', 'Medium', Icons.bolt, ''),
    KernelOption('high', 'High', Icons.bolt, ''),
    KernelOption('xhigh', 'XHigh', Icons.bolt, ''),
  ];

  final StreamController<KernelEvent> _events = StreamController.broadcast();
  String? _selectedEffort;
  int _seq = 0;

  late final LocalChoice _model;
  late final _SimpleEffortSetting _effort;

  void populateModels(List<KernelOption> options, {String? selected}) {
    _model
      ..options = options
      ..reported = selected;
    _emitInfoChanged();
  }

  void _emitInfoChanged() {
    if (!_events.isClosed) {
      _events.add(KernelInfoChanged(++_seq));
    }
  }

  @override
  final String? sessionId;

  @override
  final KernelDescriptor descriptor;

  @override
  KernelChoiceSource get model => _model;

  @override
  ModelSetting get effort => _effort;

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

class _SimpleEffortSetting implements ModelSetting {
  _SimpleEffortSetting({
    required this.optionsForModel,
    required this.getSelected,
    required this.onSelect,
  });

  final List<KernelOption> Function(String model) optionsForModel;
  final String? Function() getSelected;
  final void Function(String model, String id) onSelect;

  @override
  bool get toggle => false;

  @override
  String? get selected => getSelected();

  @override
  String? selectedFor(String model) => getSelected();

  @override
  List<KernelOption> optionsFor(String model) => optionsForModel(model);

  @override
  void select(String model, String id) => onSelect(model, id);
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
    OrchestratorRuntime.defaultHostBuilder = null;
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
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.icon == SvgIcons.swarm,
        ),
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
      expect(
        find.descendant(of: orchIcon, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );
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
      final orchTab = find.byKey(const ValueKey(SidePanelSection.orchestrator));
      expect(orchTab, findsOneWidget);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(SidePanelSection.orchestrator.icon, SvgIcons.swarm);
      final tabSwarmIcon = find.descendant(
        of: orchTab,
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.icon == SvgIcons.swarm,
        ),
      );
      expect(tabSwarmIcon, findsOneWidget);
      expect(
        find.descendant(of: tabSwarmIcon, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );
      final panelSwarmIcon = find.descendant(
        of: find.byType(OrchestratorSidePanel),
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.icon == SvgIcons.swarm,
        ),
      );
      expect(panelSwarmIcon, findsOneWidget);
      expect(
        find.descendant(of: panelSwarmIcon, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );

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
      expect(panel.tabsOf(orchSession).section, SidePanelSection.changes);
    },
  );

  test('effectiveSection & closeCurrent normalize unavailable orchestrator section to changes and close active diff without hiding panel', () {
    final panel = AgentSidePanel();
    addTearDown(panel.dispose);
    final chat = Object();

    // Open a diff tab on Changes, then move to orchestrator section.
    panel.open(
      chat,
      const FileOpenRequest('/workspace/orch-test/a.dart', diff: true),
    );
    panel.showSection(chat, SidePanelSection.orchestrator);
    expect(panel.isShown, isTrue);
    expect(panel.tabsOf(chat).section, SidePanelSection.orchestrator);
    expect(panel.tabsOf(chat).activeDiff?.path, '/workspace/orch-test/a.dart');

    // Orchestrator becomes unavailable -> closeCurrent acts on Changes and
    // closes only the diff tab while keeping the side panel open.
    panel.closeCurrent(chat, orchestratorAvailable: false);
    expect(panel.tabsOf(chat).section, SidePanelSection.changes);
    expect(panel.tabsOf(chat).activeDiff, isNull);
    expect(panel.isShown, isTrue);

    // A second closeCurrent with no remaining tab hides the panel.
    panel.closeCurrent(chat, orchestratorAvailable: false);
    expect(panel.isShown, isFalse);
  });

  test('AgentSidePanel.toggleSection handles hidden, already-shown, gaveWay, and multi-pane isolation', () {
    final panel = AgentSidePanel();
    addTearDown(panel.dispose);
    final sessionA = Object();
    final sessionB = Object();

    // Single-pane hidden -> opens orchestrator section.
    panel.toggleSection(
      sessionA,
      SidePanelSection.orchestrator,
      currentlyShown: false,
    );
    expect(panel.isShown, isTrue);
    expect(panel.tabsOf(sessionA).section, SidePanelSection.orchestrator);

    // Narrow-window gaveWay (panel.isShown is true, currentlyShown is false)
    // -> asks again (bumps asks) instead of hiding!
    final asksBefore = panel.asks;
    panel.setGaveWay(null, true);
    panel.toggleSection(
      sessionA,
      SidePanelSection.orchestrator,
      currentlyShown: false,
    );
    expect(panel.isShown, isTrue);
    expect(panel.asks, greaterThan(asksBefore));

    // Visible on orchestrator -> hides.
    panel.toggleSection(
      sessionA,
      SidePanelSection.orchestrator,
      currentlyShown: true,
    );
    expect(panel.isShown, isFalse);

    // Multi-pane isolation: toggling sessionA leaves sessionB untouched.
    Object? activePane = sessionA;
    panel.pane = () => activePane;
    panel.singlePane = () => false;

    panel.toggleSection(
      sessionA,
      SidePanelSection.orchestrator,
      currentlyShown: false,
    );
    expect(panel.shownIn(sessionA), isTrue);
    expect(panel.shownIn(sessionB), isFalse);

    panel.toggleSection(
      sessionA,
      SidePanelSection.orchestrator,
      currentlyShown: true,
    );
    expect(panel.shownIn(sessionA), isFalse);
    expect(panel.shownIn(sessionB), isFalse);
  });

  testWidgets(
    '_SectionBar at 280px minWidth with files/changes/terminal/usage/orchestrator/plan and multiple badges has zero RenderFlex overflow',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final beforeLedger = UsageLedger.current;
      final ledger = UsageLedger.current = UsageLedger(MemoryUsageStorage());
      addTearDown(() {
        ledger.dispose();
        UsageLedger.current = beforeLedger;
      });

      final host = _MutableProbeHost();
      final session = _makeSession(id: 'narrow-bar-1', host: host);
      final panel = AgentSidePanel();
      final notifications = IdeNotifications();
      final fakeGit = FakeGit('/workspace/orch-test')
        ..status =
            '## main...origin/main\x00'
            '${[for (var i = 0; i < 20; i++) ' M lib/f$i.dart\x00'].join()}';
      final git = fakeGit.repository();
      await git.refresh(force: true);
      addTearDown(() {
        session.dispose();
        panel.dispose();
        notifications.dispose();
        git.dispose();
      });

      // Enable usage tab, orchestrator tab with 5 running workers, and plan tab.
      ledger.record(
        UsageCall(
          at: DateTime.now(),
          duration: const Duration(seconds: 1),
          status: 200,
          provider: 'gw',
          providerName: 'GW',
          model: 'gpt-5',
          session: session.sessionId,
          requestClass: UsageClass.main,
        ),
      );
      ledger.flush();

      session.enterOrchestratorMode();
      for (var i = 1; i <= 5; i++) {
        host.setProbe(
          'w$i',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        );
        await session.orchestrator.recordSpawn(
          name: 'w$i',
          sessionId: 'sid-w$i',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'task $i',
        );
      }
      panel.open(
        session,
        const FileOpenRequest('/workspace/orch-test/plan.md', plan: true),
      );
      panel.showSection(session, SidePanelSection.orchestrator);

      for (final withChrome in const [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: AgentSidePanel.minWidth,
                height: 600,
                child: AgentSidePanelView(
                  panel: panel,
                  session: session,
                  files: _NoopFiles(),
                  git: git,
                  notifications: notifications,
                  titleBarInset: withChrome ? 68 : 0,
                  leading: withChrome
                      ? const SizedBox(width: 22, height: 22)
                      : null,
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(
          tester.takeException(),
          isNull,
          reason: 'overflow at 280px (withChrome=$withChrome)',
        );
        expect(find.byType(TabStripScroll), findsOneWidget);
        expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Workbench _openOrchestratorPanel handles normal toggle, narrow gaveWay overlay, multi-pane split, and IDE embedded handoff back to chat',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      final thread = workspace.current!;
      final project = thread.project;
      final session = thread.session;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Workbench(workspace: workspace),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Enable orchestrator mode and raise an immediate stall alert so the
      // minimalist running bar is visible in the live Workbench tree.
      session.enterOrchestratorMode();
      session.orchestrator.recordStallAlert(
        OrchestratorStallAlert(
          seq: 1,
          reason: '等待确认',
          createdAt: DateTime.utc(2026, 12, 30, 12, 0),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // 1. Normal chat view: tap running bar opens OrchestratorSidePanel; tap again hides it.
      expect(find.byType(OrchestratorSidePanel), findsNothing);
      final bar = find.byKey(const ValueKey('orchestrator-running-bar'));
      expect(bar, findsOneWidget);
      await tester.tap(bar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      await tester.tap(bar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsNothing);

      // 2. Narrow window where side panel gaveWay: tapping bar opens overlay!
      await tester.tap(bar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      // Shrink window below minChat + minWidth so side panel gives way.
      tester.view.physicalSize = const Size(520, 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pump();
      expect(find.byType(OrchestratorSidePanel), findsNothing);

      // Tapping running bar while gaveWay asks again -> opens overlay!
      await tester.tap(bar);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      // Restore wide window and close panel.
      tester.view.physicalSize = const Size(1600, 900);
      await tester.pump();
      await tester.tap(bar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsNothing);

      // 3. Multi-pane split: tapping the orchestrator pane's running bar
      //    focuses that pane and opens its own OrchestratorSidePanel.
      final secondThread = workspace.threads.firstWhere(
        (t) => !identical(t, thread),
      );
      workspace.openBeside(secondThread, thread, PaneSide.right);
      workspace.select(secondThread);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(workspace.grid.length, 2);
      expect(identical(workspace.current, secondThread), isTrue);

      await tester.tap(bar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(identical(workspace.current, thread), isTrue);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      // Close split pane so we return to single-pane before IDE handoff check.
      workspace.closePane(secondThread);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // 4. Embedded IDE mode: running bar stays interactive, exits IDE back
      //    to chat layout, and opens OrchestratorSidePanel!
      workspace.openIdeFolder(project.path);
      workspace.openIdeChat(project.path, thread);
      workspace.layout = WorkspaceLayout.ide;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(workspace.layout, WorkspaceLayout.ide);
      final ideBar = find.byKey(const ValueKey('orchestrator-running-bar'));
      expect(ideBar, findsOneWidget);
      expect(find.byIcon(Codicons.chevronRight), findsWidgets);

      await tester.tap(ideBar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(workspace.layout, WorkspaceLayout.chat);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
    },
  );

  testWidgets(
    'detached IDE window (_ideWindow == true) dispatches OrchestratorRunningBar tap to main chat window and opens its OrchestratorSidePanel',
    (tester) async {
      tester.view.physicalSize = const Size(2400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      final orchThread = workspace.current!;
      final otherThread = workspace.threads.firstWhere(
        (t) => !identical(t, orchThread),
      );
      final host = FakeWindowHost(tester.view);
      final windows = AppWindows(
        host: host,
        workspace: workspace,
        l10n: () => englishLocalizations,
        store: MemoryPreferenceStore(),
        settings: () => const WindowSettings(ideWindows: IdeWindows.separate),
        isDirectory: (_) async => true,
        nextFrame: () async {},
      );
      addTearDown(windows.dispose);
      await windows.start();
      final ideWindow = (await windows.showFolder(orchThread.project.path))!;

      // Main chat window currently shows a different conversation with side panel closed.
      workspace.select(otherThread);
      workspace.openIdeChat(orchThread.project.path, orchThread);

      const mainKey = ValueKey('main-chat-window');
      const ideKey = ValueKey('detached-ide-window');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Row(
            children: [
              Expanded(
                child: KeyedSubtree(
                  key: mainKey,
                  child: Workbench(
                    workspace: workspace,
                    windows: windows,
                    window: windows.chat,
                  ),
                ),
              ),
              Expanded(
                child: KeyedSubtree(
                  key: ideKey,
                  child: Workbench(
                    workspace: workspace,
                    windows: windows,
                    window: ideWindow,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Trigger orchestrator bar inside the detached IDE window's embedded chat.
      orchThread.session.enterOrchestratorMode();
      orchThread.session.orchestrator.recordStallAlert(
        OrchestratorStallAlert(
          seq: 1,
          reason: '等待确认',
          createdAt: DateTime.utc(2026, 12, 30, 12, 0),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      final ideBar = find.descendant(
        of: find.byKey(ideKey),
        matching: find.byKey(const ValueKey('orchestrator-running-bar')),
      );
      expect(ideBar, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(mainKey),
          matching: find.byType(OrchestratorSidePanel),
        ),
        findsNothing,
      );

      host.log.clear();
      await tester.tap(ideBar);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Detached IDE window focused main chat window, switched it to orchThread,
      // and opened the main chat window's real OrchestratorSidePanel.
      expect(host.log, contains('focus ${windows.chat.viewId}'));
      expect(identical(workspace.current, orchThread), isTrue);
      expect(
        find.descendant(
          of: find.byKey(mainKey),
          matching: find.byType(OrchestratorSidePanel),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ideKey),
          matching: find.byType(OrchestratorSidePanel),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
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
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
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

  test('Workspace orchestrator panel request ignores deleted threads and clears on delete or dispose', () {
    final workspace = Workspace.mock();
    final target = workspace.current!;
    final other = workspace.threads.firstWhere((t) => !identical(t, target));

    // Pending request is cleared when the thread is deleted before consumption.
    workspace.requestOrchestratorPanel(target);
    workspace.delete(target);
    expect(workspace.threads.contains(target), isFalse);
    expect(workspace.takeOrchestratorPanelRequest(), isNull);

    // Requesting on an already-deleted thread is ignored without reviving or throwing.
    workspace.requestOrchestratorPanel(target);
    expect(workspace.threads.contains(target), isFalse);
    expect(identical(workspace.current, target), isFalse);
    expect(workspace.takeOrchestratorPanelRequest(), isNull);

    // Pending request on a live thread is cleared on Workspace.dispose(), and
    // post-dispose requests are ignored.
    workspace.requestOrchestratorPanel(other);
    workspace.dispose();
    expect(workspace.takeOrchestratorPanelRequest(), isNull);
    workspace.requestOrchestratorPanel(other);
    expect(workspace.takeOrchestratorPanelRequest(), isNull);
  });

  testWidgets(
    'pre-mount orchestrator panel request preserves persisted side panel width/layout and opens OrchestratorSidePanel after first frame',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      final orchThread = workspace.current!;
      final plainThread = workspace.threads.firstWhere(
        (t) => !identical(t, orchThread),
      );

      // Persist custom width & left-docked layout before mounting main Workbench.
      workspace.keepSidePanelView({
        'shown': false,
        'width': 780.0,
        'layout': ChatLayout.sidebarPanelChat.name,
      });

      // Queue an orchestrator panel request BEFORE the main Workbench mounts.
      orchThread.session.enterOrchestratorMode();
      workspace.select(plainThread);
      workspace.requestOrchestratorPanel(orchThread);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Workbench(workspace: workspace),
        ),
      );
      // Let post-frame callback consume the queued request cleanly.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(tester.takeException(), isNull);
      expect(identical(workspace.current, orchThread), isTrue);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);

      // Verify persisted width and layout were NOT clobbered by early consumption.
      final area = tester.widget<AgentSidePanelArea>(
        find.byType(AgentSidePanelArea),
      );
      expect(area.panel.width, 780.0);
      expect(area.panel.layout, ChatLayout.sidebarPanelChat);
      expect(area.panel.atLeft, isTrue);

      // Requesting on a non-orchestrator thread is ignored by main window (does
      // not open an empty orchestrator page).
      area.panel.hideFor(orchThread.session);
      await tester.pump();
      expect(find.byType(OrchestratorSidePanel), findsNothing);

      workspace.requestOrchestratorPanel(plainThread);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(OrchestratorSidePanel), findsNothing);
      expect(area.panel.isShown, isFalse);
    },
  );

  testWidgets(
    'Workbench opens orchestrator workers as a second-level layer inside the coordinator card without refreshing the right Orchestrator side panel',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final workspace = Workspace.mock();
      addTearDown(workspace.dispose);
      final coordinator = workspace.current!;
      final project = coordinator.project;
      final coordSession = coordinator.session;
      final coordId = SessionTools.idOf(coordinator);

      // Register two real sidebar-hidden worker threads owned by coordinator.
      final worker1 = workspace.ensureOrchestratorWorkerThread(
        project,
        sessionId: 'sid-rev-neon-b3',
        title: 'rev-neon-b3',
        parentSessionId: coordId,
        hideFromSidebar: true,
      )!;
      final worker2 = workspace.ensureOrchestratorWorkerThread(
        project,
        sessionId: 'sid-rev-ds-b3',
        title: 'rev-ds-b3',
        parentSessionId: coordId,
        hideFromSidebar: true,
      )!;

      coordSession.enterOrchestratorMode();
      await coordSession.orchestrator.setTitle('二级切换联调');
      await coordSession.orchestrator.recordSpawn(
        name: 'rev-neon-b3',
        sessionId: 'sid-rev-neon-b3',
        agent: 'gemini',
        model: 'gemini-4-neon',
        brief: 'review batch 3',
      );
      await coordSession.orchestrator.recordSpawn(
        name: 'rev-ds-b3',
        sessionId: 'sid-rev-ds-b3',
        agent: 'deepseek',
        model: 'deepseek-v4.1-flash',
        brief: 'blind review batch 3',
      );
      await coordSession.orchestrator.postMessage(
        from: orchestratorCoordinatorName,
        text: '请两位盲审成员核对改动',
      );
      // Raise an alert so OrchestratorRunningBar is shown immediately.
      coordSession.orchestrator.recordStallAlert(
        OrchestratorStallAlert(
          seq: 1,
          reason: '等待确认',
          createdAt: DateTime.utc(2026, 12, 30, 12, 0),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Workbench(workspace: workspace),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Ensure the right Orchestrator side panel is open and switch to Agents.
      if (find.byType(OrchestratorSidePanel).evaluate().isEmpty) {
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-running-bar')),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      final coordChatFinder = find.byWidgetPredicate(
        (w) => w is ChatScreen && identical(w.session, coordSession),
      );
      expect(coordChatFinder, findsOneWidget);

      final panelStateBefore = tester.state(find.byType(OrchestratorSidePanel));
      final coordChatStateBefore = tester.state(coordChatFinder);

      // 1. Tap worker1 in the right Orchestrator panel -> mounts inside
      //    coordinator's card as a second-level layer without switching
      //    workspace.current or refreshing OrchestratorSidePanel.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-neon-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(identical(workspace.current, coordinator), isTrue);
      expect(workspace.grid.length, 1);
      expect(workspace.grid.contains(coordinator), isTrue);
      expect(
        identical(
          tester.state(find.byType(OrchestratorSidePanel)),
          panelStateBefore,
        ),
        isTrue,
      );
      expect(
        identical(tester.state(coordChatFinder), coordChatStateBefore),
        isTrue,
      );

      final worker1ChatFinder = find.byWidgetPredicate(
        (w) => w is ChatScreen && identical(w.session, worker1.session),
      );
      expect(
        find.descendant(of: coordChatFinder, matching: worker1ChatFinder),
        findsOneWidget,
      );
      expect(find.byType(SubagentHeader), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SubagentHeader),
          matching: find.text('rev-neon-b3'),
        ),
        findsOneWidget,
      );

      // 2. Tap worker2 directly while worker1 is open -> swaps inner layer
      //    cleanly in-place while side panel & coordinator state stay identical.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-ds-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(identical(workspace.current, coordinator), isTrue);
      expect(
        identical(
          tester.state(find.byType(OrchestratorSidePanel)),
          panelStateBefore,
        ),
        isTrue,
      );
      expect(
        identical(tester.state(coordChatFinder), coordChatStateBefore),
        isTrue,
      );
      expect(worker1ChatFinder, findsNothing);
      final worker2ChatFinder = find.byWidgetPredicate(
        (w) => w is ChatScreen && identical(w.session, worker2.session),
      );
      expect(
        find.descendant(of: coordChatFinder, matching: worker2ChatFinder),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(SubagentHeader),
          matching: find.text('rev-ds-b3'),
        ),
        findsOneWidget,
      );

      // 3. Tap SubagentHeader back button -> slides back to coordinator,
      //    preserving both OrchestratorSidePanel and coordinator ChatScreen.
      await tester.tap(
        find.descendant(
          of: find.byType(SubagentHeader),
          matching: find.byType(IdeBackButton),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(worker2ChatFinder, findsNothing);
      expect(find.byType(SubagentHeader), findsNothing);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(
        identical(
          tester.state(find.byType(OrchestratorSidePanel)),
          panelStateBefore,
        ),
        isTrue,
      );
      expect(
        identical(tester.state(coordChatFinder), coordChatStateBefore),
        isTrue,
      );

      // 4. Opening a worker via SessionLinks (e.g. ActivityStrip handed row)
      //    also opens inline without refreshing OrchestratorSidePanel.
      final links = SessionLinks.of(tester.element(coordChatFinder))!;
      links.open('sid-rev-neon-b3');
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(identical(workspace.current, coordinator), isTrue);
      expect(
        find.descendant(of: coordChatFinder, matching: worker1ChatFinder),
        findsOneWidget,
      );
      expect(
        identical(
          tester.state(find.byType(OrchestratorSidePanel)),
          panelStateBefore,
        ),
        isTrue,
      );

      // 5. Pressing Esc inside the secondary worker closes it and returns to
      //    coordinator while leaving the Orchestrator side panel untouched.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(worker1ChatFinder, findsNothing);
      expect(find.byType(SubagentHeader), findsNothing);
      expect(
        identical(
          tester.state(find.byType(OrchestratorSidePanel)),
          panelStateBefore,
        ),
        isTrue,
      );

      // 6. Reopen worker1, then deleting the currently inspected worker clears
      //    the secondary layer cleanly with zero exceptions.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-neon-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        find.descendant(of: coordChatFinder, matching: worker1ChatFinder),
        findsOneWidget,
      );
      workspace.delete(worker1);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(worker1ChatFinder, findsNothing);
      expect(find.byType(SubagentHeader), findsNothing);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 7. Reopen worker2, begin slide-out via Esc, then delete worker2
      //    mid-animation -> leaving layer drops immediately without touching a
      //    disposed ChatSession.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-ds-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        find.descendant(of: coordChatFinder, matching: worker2ChatFinder),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 60));
      workspace.delete(worker2);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(worker2ChatFinder, findsNothing);
      expect(find.byType(SubagentHeader), findsNothing);
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching into orchestrator worker secondary layer updates composer model & effort to match worker (sync plugin/provider + async delayed models + preserves manual override)',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const allModels = [
        KernelOption('claude-opus-4-6', 'Claude Opus 4.6', Icons.bolt, ''),
        KernelOption(
          '@plugin:antigravity/gemini-4-neon',
          'Gemini 4 Neon',
          Icons.bolt,
          '',
          group: KernelOptionGroup('plugin:antigravity', 'Antigravity'),
        ),
        KernelOption(
          '@deepseek/deepseek-v4.1-flash',
          'DeepSeek V4.1 Flash',
          Icons.bolt,
          '',
          group: KernelOptionGroup('deepseek', 'DeepSeek'),
        ),
      ];

      final createdKernels = <String, _SelectableModelKernel>{};
      late final KernelDescriptor claudeDescriptor;
      claudeDescriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.terminal,
        description: 'Unified selectable kernel',
        create: (ctx) {
          final sid = ctx.resume?.id ?? 'coord-main';
          final kernel = _SelectableModelKernel(
            descriptor: claudeDescriptor,
            sessionId: sid,
            // Deliberately start every thread on the coordinator default model
            // so the test proves switching into a worker explicitly syncs its
            // composer model/effort from the orchestrator board member.
            initialModels: allModels,
            initialModel: 'claude-opus-4-6',
            initialEffort: 'medium',
          );
          createdKernels[sid] = kernel;
          return kernel;
        },
      );
      late final KernelDescriptor asyncPluginDescriptor;
      asyncPluginDescriptor = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.terminal,
        description: 'Async plugin kernel',
        create: (ctx) {
          final sid = ctx.resume?.id ?? 'codex-async';
          final kernel = _SelectableModelKernel(
            descriptor: asyncPluginDescriptor,
            sessionId: sid,
            // Start with empty model options like a real cold PluginKernel
            // before session/create returns.
            initialModels: const [],
            initialModel: null,
            initialEffort: null,
          );
          createdKernels[sid] = kernel;
          return kernel;
        },
      );

      final workspace = Workspace(
        projects: const [Project('baocode', '/workspace/baocode')],
        kernels: [claudeDescriptor, asyncPluginDescriptor],
      );
      addTearDown(workspace.dispose);
      final coordinator = workspace.create(project: workspace.projects.first);
      final coordSession = coordinator.session;
      final coordId = SessionTools.idOf(coordinator);

      final workerNeon = workspace.ensureOrchestratorWorkerThread(
        coordinator.project,
        sessionId: 'sid-worker-neon',
        title: 'rev-neon-b3',
        kernel: claudeDescriptor,
        model: 'gemini-4-neon',
        effort: 'high',
        parentSessionId: coordId,
        hideFromSidebar: true,
      )!;
      final workerDeepSeek = workspace.ensureOrchestratorWorkerThread(
        coordinator.project,
        sessionId: 'sid-worker-ds',
        title: 'rev-ds-b3',
        kernel: claudeDescriptor,
        model: 'deepseek-v4.1-flash',
        parentSessionId: coordId,
        hideFromSidebar: true,
      )!;
      final workerCodexAsync = workspace.ensureOrchestratorWorkerThread(
        coordinator.project,
        sessionId: 'sid-worker-codex',
        title: 'rev-codex-async',
        kernel: asyncPluginDescriptor,
        model: 'gpt-5.4-codex',
        effort: 'xhigh',
        parentSessionId: coordId,
        hideFromSidebar: true,
      )!;

      coordSession.enterOrchestratorMode();
      await coordSession.orchestrator.setTitle('模型同步验证');
      await coordSession.orchestrator.recordSpawn(
        name: 'rev-neon-b3',
        sessionId: 'sid-worker-neon',
        agent: 'antigravity',
        model: 'gemini-4-neon',
        effort: 'high',
        brief: 'neon review',
      );
      await coordSession.orchestrator.recordSpawn(
        name: 'rev-ds-b3',
        sessionId: 'sid-worker-ds',
        agent: 'deepseek',
        model: 'deepseek-v4.1-flash',
        brief: 'deepseek review',
      );
      await coordSession.orchestrator.recordSpawn(
        name: 'rev-codex-async',
        sessionId: 'sid-worker-codex',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        effort: 'xhigh',
        brief: 'async codex review',
      );
      coordSession.orchestrator.recordStallAlert(
        OrchestratorStallAlert(
          seq: 1,
          reason: '等待确认',
          createdAt: DateTime.utc(2026, 12, 30, 12, 0),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Workbench(workspace: workspace),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      // Ensure the Orchestrator side panel is open and switch to Agents.
      if (find.byType(OrchestratorSidePanel).evaluate().isEmpty) {
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-running-bar')),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(coordSession.selected(KernelChoiceKind.model), 'claude-opus-4-6');

      // 1. Switch to rev-neon-b3 (plugin model on claude-code) -> composer
      //    model & effort become Gemini 4 Neon / high while coordinator stays
      //    untouched on Claude Opus 4.6.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-neon-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        workerNeon.session.selected(KernelChoiceKind.model),
        '@plugin:antigravity/gemini-4-neon',
      );
      expect(workerNeon.session.selected(KernelChoiceKind.effort), 'high');
      expect(coordSession.selected(KernelChoiceKind.model), 'claude-opus-4-6');
      final neonChatFinder = find.byWidgetPredicate(
        (w) => w is ChatScreen && identical(w.session, workerNeon.session),
      );
      expect(
        find.descendant(
          of: find.descendant(
            of: neonChatFinder,
            matching: find.byType(SessionModelPicker),
          ),
          matching: find.textContaining('Gemini 4 Neon'),
        ),
        findsOneWidget,
      );

      // 2. Switch to rev-ds-b3 (custom provider `deepseek` on claude-code
      //    alongside installed `@plugin:` options) -> resolves provider model!
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-ds-b3')),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        workerDeepSeek.session.selected(KernelChoiceKind.model),
        '@deepseek/deepseek-v4.1-flash',
      );
      final dsChatFinder = find.byWidgetPredicate(
        (w) => w is ChatScreen && identical(w.session, workerDeepSeek.session),
      );
      expect(
        find.descendant(
          of: find.descendant(
            of: dsChatFinder,
            matching: find.byType(SessionModelPicker),
          ),
          matching: find.textContaining('DeepSeek V4.1 Flash'),
        ),
        findsOneWidget,
      );

      // 3. Switch to rev-codex-async (async PluginKernel whose model options
      //    start empty and populate later) -> syncs automatically once ready!
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-codex-async')),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(workerCodexAsync.session.models, isNull);
      expect(
        workerCodexAsync.session.kernelContext.settings[KernelChoiceKind
            .model
            .name],
        'gpt-5.4-codex',
      );
      expect(
        workerCodexAsync.session.kernelContext.settings[KernelChoiceKind
            .effort
            .name],
        'xhigh',
      );

      // Simulate PluginKernel session/create finishing with a different default.
      createdKernels['sid-worker-codex']!.populateModels(const [
        KernelOption('gpt-5-mini', 'GPT-5 Mini', Icons.bolt, ''),
        KernelOption('gpt-5.4-codex', 'GPT-5.4 Codex', Icons.bolt, ''),
      ], selected: 'gpt-5-mini');
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        workerCodexAsync.session.selected(KernelChoiceKind.model),
        'gpt-5.4-codex',
      );
      expect(
        workerCodexAsync.session.selected(KernelChoiceKind.effort),
        'xhigh',
      );

      // 4. User manually switches workerNeon's model in composer -> closing and
      //    reopening workerNeon preserves the user's manual pick!
      workerNeon.session.models!.onSelected(allModels.first);
      expect(
        workerNeon.session.selected(KernelChoiceKind.model),
        'claude-opus-4-6',
      );
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-member-rev-neon-b3')),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        workerNeon.session.selected(KernelChoiceKind.model),
        'claude-opus-4-6',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
