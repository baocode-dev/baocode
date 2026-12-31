import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/svg_icons.dart';
import 'package:baocode/workbench.dart' show resolveOrchestratorParentThread;
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

class _ModeChoiceSource implements KernelChoiceSource {
  _ModeChoiceSource(this._kernel);

  final _FakeModeKernel _kernel;

  @override
  List<KernelOption> get options =>
      _kernel._customModeOptions ?? _FakeModeKernel._modeOptions;

  @override
  String? get selected => _kernel._selectedMode;

  @override
  void select(String id) {
    _kernel._selectedMode = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }
}

class _ModelChoiceSource implements KernelChoiceSource {
  _ModelChoiceSource(this._kernel);

  final _FakeModeKernel _kernel;

  @override
  List<KernelOption> get options => _FakeModeKernel._modelOptions;

  @override
  String? get selected => _kernel._selectedModel;

  @override
  void select(String id) {
    _kernel._selectedModel = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }
}

class _FakeModeKernel implements AgentKernel, SelectsMode, SelectsModel {
  _FakeModeKernel(
    this.descriptor, {
    this.sid = 'fake-orch-v3-session',
    String initialMode = 'agent',
    String initialModel = 'neon-high',
    List<KernelOption>? modeOptions,
    bool syncEvents = false,
  }) : _selectedMode = initialMode,
       _selectedModel = initialModel,
       _customModeOptions = modeOptions,
       _events = StreamController<KernelEvent>.broadcast(sync: syncEvents);

  @override
  final KernelDescriptor descriptor;
  String? sid;

  final StreamController<KernelEvent> _events;
  final List<KernelTurn> sentTurns = [];
  int _seq = 0;
  String _selectedMode;
  String _selectedModel;
  List<KernelOption>? _customModeOptions;
  bool autoEndTurn = true;

  void setModeOptions(List<KernelOption> options) {
    _customModeOptions = options;
    _events.add(KernelInfoChanged(++_seq));
  }

  static const _modeOptions = [
    KernelOption(
      'agent',
      'Agent',
      Icons.all_inclusive_rounded,
      'Plan, edit and run code',
    ),
    KernelOption(
      'ask',
      'Ask',
      Icons.chat_bubble_outline_rounded,
      'Talk it through, suggest changes',
    ),
    KernelOption(
      'plan',
      'Plan',
      Icons.checklist_rounded,
      'Research and plan, then build',
    ),
  ];

  static const _modelOptions = [
    KernelOption('neon-high', 'Neon High', Icons.auto_awesome_rounded, ''),
    KernelOption('neon-xhigh', 'Neon XHigh', Icons.auto_awesome_rounded, ''),
  ];

  @override
  late final KernelChoiceSource mode = _ModeChoiceSource(this);

  @override
  late final KernelChoiceSource model = _ModelChoiceSource(this);

  String get currentModeId => _selectedMode;
  String get currentModelId => _selectedModel;

  void assignSessionId(String nextSid) {
    sid = nextSid;
    _events.add(KernelInfoChanged(++_seq));
  }

  void emit(KernelEvent event) => _events.add(event);

  void emitItem(String id, ChatItem item) =>
      _events.add(ItemUpserted(++_seq, id, item));

  void finishTurn(String turnId) => _events.add(TurnEnded(++_seq, turnId));

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => sid;

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
    _events.add(
      ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)),
    );
    if (autoEndTurn) {
      _events.add(TurnEnded(++_seq, turn.id));
    }
  }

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
  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => Future.value();
}

class _LiveProbeHost extends NoopOrchestratorHostDelegate {
  final Set<String> streamingMembers = {};

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: streamingMembers.contains(name),
      );
}

({
  ChatSession session,
  _FakeModeKernel kernel,
  MemoryOrchestratorBoardStorage boardStorage,
  OrchestratorBoardStore boardStore,
  _LiveProbeHost host,
})
_createEnv({
  String sid = 'fake-orch-v3-session',
  MemoryOrchestratorBoardStorage? boardStorage,
  SessionRecord? resume,
  Map<String, String> settings = const {},
}) {
  final storage = boardStorage ?? MemoryOrchestratorBoardStorage();
  final store = OrchestratorBoardStore(storage: storage);
  final host = _LiveProbeHost();

  late _FakeModeKernel kernel;
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (ctx) => kernel = _FakeModeKernel(
      descriptor,
      sid: sid,
      initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
    ),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: KernelContext(
      cwd: '/workspace/orch-v3',
      resume: resume,
      settings: settings,
    ),
    historyCount: 0,
    orchestratorBoardStore: store,
    orchestratorHost: host,
  );
  return (
    session: session,
    kernel: kernel,
    boardStorage: storage,
    boardStore: store,
    host: host,
  );
}

class _ParentLookupBridge extends OrchestratorSessionBridge {
  _ParentLookupBridge(this._parents);

  final Map<String, String> _parents;

  @override
  String? parentSessionIdOf(String? sessionId) =>
      sessionId == null ? null : _parents[sessionId];

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) => null;

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  @override
  bool isOrchestratorMember(String? sessionId) =>
      sessionId != null &&
      (_parents.containsKey(sessionId) || _parents.containsValue(sessionId));

  @override
  bool isOrchestratorCoordinator(String? sessionId) =>
      sessionId != null && _parents.containsValue(sessionId);

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) => false;

  @override
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? requestedName,
    String? brief,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
    bool fork = false,
    bool activateImplicit = false,
  }) async => null;

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {}

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {}
}

void main() {
  testWidgets(
    'mode picker exposes single direct Orchestrator option alongside Agent/Ask/Plan and switches cleanly with one-shot exit note',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final env = _createEnv();
      addTearDown(env.session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(
            session: env.session,
            title: '模式选择器',
            island: const Color(0xFF1E2025),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isFalse);

      // Open the mode picker menu.
      await tester.tap(find.byType(ComposerPicker).first);
      await tester.pumpAndSettle();

      expect(find.text('Agent'), findsWidgets);
      expect(find.text('Ask'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      expect(find.text('Swarm'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is AppIcon && w.icon == SvgIcons.swarm),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is AppIcon && w.icon == SvgIcons.swarm,
          ),
          matching: find.byType(SvgPicture),
        ),
        findsOneWidget,
      );

      // Select Swarm directly.
      await tester.tap(find.text('Swarm'));
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isTrue);
      expect(env.kernel.currentModeId, 'agent');
      expect(find.text('Swarm'), findsOneWidget);
      final modePill = find.byType(ComposerPicker).first;
      expect(tester.widget<ComposerPicker>(modePill).pillAccent, isNull);
      final pillSwarmIcon = find.descendant(
        of: modePill,
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.icon == SvgIcons.swarm,
        ),
      );
      expect(pillSwarmIcon, findsOneWidget);
      expect(
        find.descendant(of: pillSwarmIcon, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );

      // Switch back to Plan -> exits Orchestrator mode.
      await tester.tap(find.byType(ComposerPicker).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isFalse);
      expect(env.kernel.currentModeId, 'plan');

      // Next normal turn carries one-shot exit note.
      env.session.send(const ComposerMessage(text: '回到普通模式'));
      await tester.pump();
      expect(
        env.kernel.sentTurns.last.notes.any(
          (n) => n.contains('exited BaoCode Orchestrator Mode'),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'ChatSession v3 lifecycle injects coordinator reminder, persists board JSONL, restores on cold start, collapses idle bar, and renders OrchestratorSidePanel',
    (tester) async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final env = _createEnv(sid: 'coord-cold-1', boardStorage: boardStorage);
      addTearDown(env.session.dispose);

      // 1) Enter Orchestrator mode -> sends slim coordinator reminder (no confirm gate).
      env.session.enterOrchestratorMode();
      env.session.send(const ComposerMessage(text: '并行实现后端和前端模块'));
      await tester.pump();
      expect(env.kernel.sentTurns, hasLength(1));
      expect(
        env.kernel.sentTurns.last.notes.any(
          (n) =>
              n.contains('BaoCode Orchestrator Mode active') &&
              n.contains('board_post'),
        ),
        isTrue,
      );

      // 2) Record title, spawn, and board post -> persisted directly to JSONL.
      await env.session.orchestrator.setTitle('全栈并行研发');
      await env.session.orchestrator.recordSpawn(
        name: '后端',
        sessionId: '550e8400-e29b-41d4-a716-446655440000',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        effort: 'high',
        brief: '实现 REST API',
      );
      await env.session.orchestrator.postMessage(
        from: '后端',
        text: '@指挥官 REST 路由约定已落盘',
      );
      // Pausing coordinator and then sending a direct user message clears
      // coordinatorPaused cleanly without destroying session state.
      await env.session.orchestrator.pauseMember('指挥官', reason: 'user pause');
      expect(env.session.orchestrator.snapshot.coordinatorPaused, isTrue);

      env.session.send(const ComposerMessage(text: '继续推进'));
      await tester.pump();
      await tester.pump();
      expect(env.session.orchestrator.snapshot.coordinatorPaused, isFalse);

      final progressNote = env.kernel.sentTurns.last.notes.firstWhere(
        (n) => n.contains('BaoCode Orchestrator Mode active'),
      );
      expect(progressNote, contains('全栈并行研发'));
      expect(progressNote, contains('后端'));
      expect(
        progressNote,
        isNot(contains('550e8400-e29b-41d4-a716-446655440000')),
      );

      // 3) Cold-start resume automatically replays `<sessionId>.board.jsonl`.
      final restoredEnv = _createEnv(
        sid: 'coord-cold-1',
        boardStorage: boardStorage,
        resume: SessionRecord(
          id: 'coord-cold-1',
          title: '冷启动恢复',
          updatedAt: DateTime(2026, 12, 25),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(restoredEnv.session.dispose);
      await tester.pump();
      await tester.pump();

      expect(restoredEnv.session.isOrchestratorMode, isTrue);
      expect(restoredEnv.session.isOrchestratorSwarmActive, isTrue);
      expect(restoredEnv.session.orchestrator.snapshot.title, '全栈并行研发');
      expect(restoredEnv.session.orchestrator.snapshot.members, hasLength(1));
      expect(
        restoredEnv.session.orchestrator.snapshot.members.single.name,
        '后端',
      );
      expect(restoredEnv.session.orchestrator.snapshot.messages, hasLength(2));

      // Mount ChatScreen + OrchestratorSidePanel on cold-restored idle session:
      // the composer running bar collapses to 0 px while idle, and the right
      // side panel shows the full restored board immediately.
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Row(
            children: [
              Expanded(
                child: ChatScreen(session: restoredEnv.session, title: '冷启动恢复'),
              ),
              SizedBox(
                width: 420,
                child: OrchestratorSidePanel(
                  runtime: restoredEnv.session.orchestratorOrNull,
                  stateKey: restoredEnv.session,
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(OrchestratorRunningBar), findsOneWidget);
      expect(
        find.byKey(const ValueKey('orchestrator-running-bar-none')),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorSidePanel), findsOneWidget);
      expect(find.textContaining('全栈并行研发'), findsOneWidget);
    },
  );

  testWidgets(
    'ChatHistoryView suppresses trailing TurnFooter while orchestrator members are streaming',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final env = _createEnv();
      addTearDown(env.session.dispose);

      env.session.enterOrchestratorMode();
      await env.session.orchestrator.recordSpawn(
        name: '后端',
        sessionId: 'worker-be-1',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'Build backend',
      );
      env.host.streamingMembers.add('后端');
      env.session.orchestrator.notifyLiveChanged();

      env.kernel.emitItem('u1', const UserMessageItem(text: '并行实现接口'));
      env.kernel.emitItem('a1', const AssistantTextItem('已派出后端，等待进展。'));
      env.kernel.emitItem(
        'peer-1',
        const UserMessageItem(
          text: '后端 API 已完成',
          fromAgent: '后端',
          fromSession: 'worker-be-1',
        ),
      );
      env.kernel.emitItem('a2', const AssistantTextItem('收到，继续协调审查。'));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: env.session, title: '并行流'),
        ),
      );
      await tester.pumpAndSettle();

      // While worker is still running, trailing TurnFooter is suppressed.
      expect(
        find.descendant(
          of: find.byType(ChatHistoryView),
          matching: find.byType(TurnFooter),
        ),
        findsNothing,
      );

      // Once all members finish streaming, trailing TurnFooter appears.
      env.host.streamingMembers.clear();
      env.session.orchestrator.notifyLiveChanged();
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ChatHistoryView),
          matching: find.byType(TurnFooter),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'resolveOrchestratorParentThread lights up native ChatScreen.back SubagentHeader, Esc, and mouse-back for sidebar-hidden worker threads',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final tmpDir = Directory.systemTemp
          .createTempSync('orch-back-nav')
          .resolveSymbolicLinksSync();
      addTearDown(() {
        if (Directory(tmpDir).existsSync()) {
          Directory(tmpDir).deleteSync(recursive: true);
        }
      });

      late KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) => _FakeModeKernel(
          descriptor,
          sid: ctx.resume?.id ?? 'coord-main-sid',
        ),
      );
      final project = Project('app', tmpDir);
      final workspace = Workspace(kernels: [descriptor], projects: [project]);
      addTearDown(workspace.dispose);

      final coordinator = workspace.startAgent(project);
      workspace.rename(coordinator, '主编排对话');
      final worker = workspace.ensureOrchestratorWorkerThread(
        project,
        sessionId: 'worker-hidden-sid',
        title: '后端',
        parentSessionId: SessionTools.idOf(coordinator),
      )!;
      expect(workspace.parentOf(worker), isNull);
      expect(workspace.listsInSidebar(worker), isFalse);

      final prevBridge = SessionTools.orchestratorBridge;
      SessionTools.orchestratorBridge = _ParentLookupBridge({
        'worker-hidden-sid': SessionTools.idOf(coordinator),
      });
      addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

      final resolvedParent = resolveOrchestratorParentThread(workspace, worker);
      expect(identical(resolvedParent, coordinator), isTrue);

      var backPressed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(
            session: worker.session,
            title: worker.title,
            back: (label: resolvedParent!.title, onBack: () => backPressed++),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('主编排对话'), findsOneWidget);
      await tester.tap(find.text('主编排对话'));
      await tester.pump();
      expect(backPressed, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(backPressed, 2);
    },
  );

  test('resolveOrchestratorParentThread never eagerly opens closed sidebar threads and falls back to Workspace persisted parent mapping when bridge is null', () async {
    final tmpDir = Directory.systemTemp
        .createTempSync('orch-back-lazy')
        .resolveSymbolicLinksSync();
    addTearDown(() {
      if (Directory(tmpDir).existsSync()) {
        Directory(tmpDir).deleteSync(recursive: true);
      }
    });

    final openedSids = <String>[];
    final catalog = _FakeSessionCatalog([
      SessionRecord(
        id: 'closed-sibling-sid',
        title: '普通未打开会话',
        updatedAt: DateTime(2026, 12, 25, 10, 0),
        cwd: tmpDir,
      ),
      SessionRecord(
        id: 'closed-coord-sid',
        title: '冷启动指挥官',
        updatedAt: DateTime(2026, 12, 25, 10, 5),
        cwd: tmpDir,
      ),
    ]);

    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      catalog: catalog,
      create: (ctx) {
        final sid = ctx.resume?.id ?? 'new-sid';
        openedSids.add(sid);
        return _FakeModeKernel(descriptor, sid: sid);
      },
    );

    final project = Project('app', tmpDir);
    final workspace = Workspace(kernels: [descriptor], projects: [project]);
    addTearDown(workspace.dispose);

    await workspace.refresh();
    final closedSibling = workspace.threads.firstWhere(
      (t) => t.id == 'closed-sibling-sid',
    );
    final closedCoordinator = workspace.threads.firstWhere(
      (t) => t.id == 'closed-coord-sid',
    );
    expect(closedSibling.isOpen, isFalse);
    expect(closedCoordinator.isOpen, isFalse);

    final worker = workspace.ensureOrchestratorWorkerThread(
      project,
      sessionId: 'cold-worker-no-bridge',
      title: '后端',
      parentSessionId: 'closed-coord-sid',
    )!;
    expect(workspace.parentOf(worker), isNull);

    final prevBridge = SessionTools.orchestratorBridge;
    SessionTools.orchestratorBridge = null;
    addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

    final resolved = resolveOrchestratorParentThread(workspace, worker);
    expect(identical(resolved, closedCoordinator), isTrue);
    expect(closedSibling.isOpen, isFalse);
    expect(closedCoordinator.isOpen, isFalse);
    expect(openedSids, isNot(contains('closed-sibling-sid')));
    expect(openedSids, isNot(contains('closed-coord-sid')));
  });

  group('orchestrator mode persistence', () {
    test('persists enabled mode for empty board and restores agent mode on restart', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final env = _createEnv(sid: 'empty-orch-1', boardStorage: boardStorage);
      env.session.enterOrchestratorMode();
      await env.session.orchestrator.flushPendingWrites();
      expect(env.session.isOrchestratorMode, isTrue);
      env.session.dispose();

      // Simulate cold restart with kernel starting in `ask` mode.
      final store = OrchestratorBoardStore(storage: boardStorage);
      final host = _LiveProbeHost();
      late _FakeModeKernel restoredKernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => restoredKernel = _FakeModeKernel(
          descriptor,
          sid: 'empty-orch-1',
          initialMode: 'ask',
        ),
      );
      final restored = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: '/workspace/orch-v3',
          resume: SessionRecord(
            id: 'empty-orch-1',
            title: '空看板',
            updatedAt: DateTime(2026, 12, 29),
            cwd: '/workspace/orch-v3',
          ),
        ),
        historyCount: 0,
        orchestratorBoardStore: store,
        orchestratorHost: host,
      );
      addTearDown(restored.dispose);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(restored.isOrchestratorMode, isTrue);
      expect(restoredKernel.currentModeId, 'agent');
    });

    test('keeps orchestrator mode enabled after [done] closes board and across restarts', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final env = _createEnv(
        sid: 'closed-but-enabled',
        boardStorage: boardStorage,
      );
      env.session.enterOrchestratorMode();
      await env.session.orchestrator.recordSpawn(
        name: 'worker-a',
        sessionId: 'w-a',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'do work',
      );
      await env.session.orchestrator.postMessage(
        from: orchestratorCoordinatorName,
        text: '[done] round finished',
      );
      await env.session.orchestrator.flushPendingWrites();
      expect(env.session.orchestrator.isClosed, isTrue);
      expect(env.session.isOrchestratorMode, isTrue);
      env.session.dispose();

      final restored = _createEnv(
        sid: 'closed-but-enabled',
        boardStorage: boardStorage,
        resume: SessionRecord(
          id: 'closed-but-enabled',
          title: '已完成一轮',
          updatedAt: DateTime(2026, 12, 29),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(restored.session.dispose);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(restored.session.orchestrator.isClosed, isTrue);
      expect(restored.session.isOrchestratorMode, isTrue);
    });

    test('explicit exit on active board persists false and does not resurrect on restart', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final env = _createEnv(sid: 'active-exited', boardStorage: boardStorage);
      env.session.enterOrchestratorMode();
      await env.session.orchestrator.recordSpawn(
        name: 'worker-b',
        sessionId: 'w-b',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'in progress',
      );
      expect(env.session.orchestrator.isClosed, isFalse);

      // User explicitly selects Plan mode -> exits Orchestrator mode and persists `plan`.
      final planOpt = env.session.modes!.options.firstWhere(
        (o) => o.id == 'plan',
      );
      env.session.modes!.onSelected(planOpt);
      await env.session.orchestrator.flushPendingWrites();
      expect(env.session.isOrchestratorMode, isFalse);
      expect(env.session.activeModeId, 'plan');
      expect(await env.boardStore.readSessionMode('active-exited'), 'plan');
      env.session.dispose();

      final restored = _createEnv(
        sid: 'active-exited',
        boardStorage: boardStorage,
        resume: SessionRecord(
          id: 'active-exited',
          title: '主动退出',
          updatedAt: DateTime(2026, 12, 29),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(restored.session.dispose);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(restored.session.orchestrator.isClosed, isFalse);
      expect(restored.session.isOrchestratorMode, isFalse);
      expect(restored.session.activeModeId, 'plan');
    });

    test('legacy boards without mode file keep open=true only for agent/null and preserve explicit ask/plan', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final seedStore = OrchestratorBoardStore(storage: boardStorage);

      // Legacy open boards (no `.board.mode.json`).
      for (final sid in ['legacy-open', 'legacy-plan', 'legacy-ask']) {
        await seedStore.appendEvent(
          sid,
          (seq) => OrchestratorEvent(
            seq: seq,
            ts: DateTime(2026, 12, 20),
            type: OrchestratorEventType.title,
            title: 'Legacy $sid',
          ),
        );
      }
      // Legacy closed board (no `.board.mode.json`).
      await seedStore.appendEvent(
        'legacy-closed',
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: DateTime(2026, 12, 20),
          type: OrchestratorEventType.close,
          from: orchestratorCoordinatorName,
          summary: '[done] finished',
        ),
      );

      Future<void> waitForBoardLoaded(ChatSession session) async {
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (DateTime.now().isBefore(deadline)) {
          final rt = session.orchestratorOrNull;
          if (rt != null && rt.events.isNotEmpty) return;
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        fail(
          'Timed out waiting for legacy board restore on ${session.sessionId}',
        );
      }

      // Simulate real v2.0.18 upgrade states without `.board.mode.json`.
      final openEnv = _createEnv(
        sid: 'legacy-open',
        boardStorage: boardStorage,
        settings: const {'mode': 'agent'},
        resume: SessionRecord(
          id: 'legacy-open',
          title: 'Legacy Open',
          updatedAt: DateTime(2026, 12, 20),
          cwd: '/workspace/orch-v3',
        ),
      );
      final closedEnv = _createEnv(
        sid: 'legacy-closed',
        boardStorage: boardStorage,
        settings: const {'mode': 'agent'},
        resume: SessionRecord(
          id: 'legacy-closed',
          title: 'Legacy Closed',
          updatedAt: DateTime(2026, 12, 20),
          cwd: '/workspace/orch-v3',
        ),
      );
      final planEnv = _createEnv(
        sid: 'legacy-plan',
        boardStorage: boardStorage,
        settings: const {'mode': 'plan'},
        resume: SessionRecord(
          id: 'legacy-plan',
          title: 'Legacy Plan',
          updatedAt: DateTime(2026, 12, 20),
          cwd: '/workspace/orch-v3',
        ),
      );
      final askEnv = _createEnv(
        sid: 'legacy-ask',
        boardStorage: boardStorage,
        settings: const {'mode': 'ask'},
        resume: SessionRecord(
          id: 'legacy-ask',
          title: 'Legacy Ask',
          updatedAt: DateTime(2026, 12, 20),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(openEnv.session.dispose);
      addTearDown(closedEnv.session.dispose);
      addTearDown(planEnv.session.dispose);
      addTearDown(askEnv.session.dispose);

      await Future.wait([
        waitForBoardLoaded(openEnv.session),
        waitForBoardLoaded(closedEnv.session),
        waitForBoardLoaded(planEnv.session),
        waitForBoardLoaded(askEnv.session),
      ]);

      expect(openEnv.session.isOrchestratorMode, isTrue);
      expect(openEnv.kernel.currentModeId, 'agent');
      expect(closedEnv.session.isOrchestratorMode, isFalse);
      expect(closedEnv.kernel.currentModeId, 'agent');
      expect(planEnv.session.isOrchestratorMode, isFalse);
      expect(planEnv.session.activeModeId, 'plan');
      expect(planEnv.kernel.currentModeId, 'plan');
      expect(askEnv.session.isOrchestratorMode, isFalse);
      expect(askEnv.session.activeModeId, 'ask');
      expect(askEnv.kernel.currentModeId, 'ask');
    });

    test('keeps orchestrator mode across model switches and unlocked kernel switches', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final store = OrchestratorBoardStore(storage: boardStorage);
      final host = _LiveProbeHost();
      late _FakeModeKernel k1;
      late _FakeModeKernel k2;
      late final KernelDescriptor d1;
      late final KernelDescriptor d2;
      d1 = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => k1 = _FakeModeKernel(d1, sid: 'switch-sid'),
      );
      d2 = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.code_rounded,
        description: '',
        create: (_) =>
            k2 = _FakeModeKernel(d2, sid: 'switch-sid', initialMode: 'ask'),
      );
      final session = ChatSession(
        kernel: d1,
        kernels: [d1, d2],
        kernelContext: const KernelContext(cwd: '/workspace/orch-v3'),
        historyCount: 0,
        orchestratorBoardStore: store,
        orchestratorHost: host,
      );
      addTearDown(session.dispose);

      session.enterOrchestratorMode();
      expect(session.isOrchestratorMode, isTrue);
      expect(k1.currentModeId, 'agent');

      // Switch model (e.g. Neon High -> Neon XHigh).
      final xhigh = session.models!.options.firstWhere(
        (o) => o.id == 'neon-xhigh',
      );
      session.models!.onSelected(xhigh);
      expect(k1.currentModelId, 'neon-xhigh');
      expect(session.isOrchestratorMode, isTrue);

      // Switch kernel while unlocked -> stays in Orchestrator mode & forces agent mode.
      session.setKernel(d2);
      expect(session.kernel.id, 'codex');
      expect(session.isOrchestratorMode, isTrue);
      expect(k2.currentModeId, 'agent');
    });

    test('persists mode once a brand-new session later receives its real sessionId', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final store = OrchestratorBoardStore(storage: boardStorage);
      final host = _LiveProbeHost();
      late _FakeModeKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => kernel = _FakeModeKernel(descriptor, sid: ''),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/orch-v3'),
        historyCount: 0,
        orchestratorBoardStore: store,
        orchestratorHost: host,
      );

      session.enterOrchestratorMode();
      await session.orchestrator.flushPendingWrites();
      kernel.assignSessionId('assigned-real-sid');
      await session.orchestrator.flushPendingWrites();
      expect(
        await store.readSessionMode('assigned-real-sid'),
        orchestratorModeId,
      );
      session.dispose();

      final restored = _createEnv(
        sid: 'assigned-real-sid',
        boardStorage: boardStorage,
        resume: SessionRecord(
          id: 'assigned-real-sid',
          title: '延迟分配 ID',
          updatedAt: DateTime(2026, 12, 29),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(restored.session.dispose);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(restored.session.isOrchestratorMode, isTrue);
    });

    test('keeps Agent/Ask/Plan across kernel switches and gracefully falls back when target kernel lacks mode', () async {
      late _FakeModeKernel kFull;
      late _FakeModeKernel kAgentOnly;
      late _FakeModeKernel kAsync;
      late final KernelDescriptor dFull;
      late final KernelDescriptor dAgentOnly;
      late final KernelDescriptor dAsync;
      dFull = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) => kFull = _FakeModeKernel(
          dFull,
          sid: 'switch-modes-1',
          initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
        ),
      );
      dAgentOnly = KernelDescriptor(
        id: 'minimal-plugin',
        label: 'Minimal',
        icon: Icons.code_rounded,
        description: '',
        create: (ctx) => kAgentOnly = _FakeModeKernel(
          dAgentOnly,
          sid: 'switch-modes-1',
          initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
          modeOptions: const [
            KernelOption('agent', 'Agent', Icons.all_inclusive_rounded, ''),
          ],
        ),
      );
      dAsync = KernelDescriptor(
        id: 'async-plugin',
        label: 'Async Plugin',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => kAsync = _FakeModeKernel(
          dAsync,
          sid: 'switch-modes-1',
          initialMode: 'agent',
          modeOptions: const [],
        ),
      );

      final session = ChatSession(
        kernel: dFull,
        kernels: [dFull, dAgentOnly, dAsync],
        kernelContext: const KernelContext(cwd: '/workspace/orch-v3'),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      // Select Plan on full kernel -> switch to kernel without Plan -> graceful fallback to agent.
      session.modes!.onSelected(
        session.modes!.options.firstWhere((o) => o.id == 'plan'),
      );
      expect(kFull.currentModeId, 'plan');
      expect(session.activeModeId, 'plan');

      session.setKernel(dAgentOnly);
      expect(session.kernel.id, 'minimal-plugin');
      expect(kAgentOnly.currentModeId, 'agent');
      expect(session.activeModeId, 'agent');

      // Remembered Ask on async plugin kernel -> applied once options arrive.
      final resumeSession = ChatSession(
        kernel: dAsync,
        kernels: [dAsync],
        kernelContext: const KernelContext(
          cwd: '/workspace/orch-v3',
          settings: {'mode': 'ask'},
        ),
        historyCount: 0,
      );
      addTearDown(resumeSession.dispose);

      expect(resumeSession.modes, isNull);
      kAsync.setModeOptions(const [
        KernelOption('agent', 'Agent', Icons.all_inclusive_rounded, ''),
        KernelOption('ask', 'Ask', Icons.chat_bubble_outline_rounded, ''),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(resumeSession.modes!.selected.id, 'ask');
      expect(resumeSession.activeModeId, 'ask');
    });

    test('Workspace persists unified mode (Agent/Ask/Plan/Orchestrator) per-session and remembers Orchestrator for new user chats while isolating worker/bot/sub-session/fork', () async {
      final tmpDir = Directory.systemTemp
          .createTempSync('orch-mode-ws')
          .resolveSymbolicLinksSync();
      final botDir = '$tmpDir/bots/helper';
      Directory(botDir).createSync(recursive: true);
      addTearDown(() {
        if (Directory(tmpDir).existsSync()) {
          Directory(tmpDir).deleteSync(recursive: true);
        }
      });

      final prefs = MemoryPreferenceStore({
        'settings': {
          KernelChoiceKind.mode.name: 'agent',
          'permission': 'bypassPermissions',
        },
        'agents': {
          'worker-dirty-sid': {KernelChoiceKind.mode.name: orchestratorModeId},
          'bot-dirty-sid': {KernelChoiceKind.mode.name: orchestratorModeId},
          'ask-ws-sid': {KernelChoiceKind.mode.name: 'ask'},
          'plan-ws-sid': {KernelChoiceKind.mode.name: 'plan'},
        },
      });
      final catalog = _FakeSessionCatalog([
        SessionRecord(
          id: 'coord-ws-sid',
          title: '主编排会话',
          updatedAt: DateTime(2026, 12, 29, 10, 0),
          cwd: tmpDir,
        ),
        SessionRecord(
          id: 'ask-ws-sid',
          title: 'Ask 会话',
          updatedAt: DateTime(2026, 12, 29, 10, 1),
          cwd: tmpDir,
        ),
        SessionRecord(
          id: 'plan-ws-sid',
          title: 'Plan 会话',
          updatedAt: DateTime(2026, 12, 29, 10, 2),
          cwd: tmpDir,
        ),
        SessionRecord(
          id: 'worker-dirty-sid',
          title: '脏 Worker',
          updatedAt: DateTime(2026, 12, 29, 10, 3),
          cwd: tmpDir,
        ),
        SessionRecord(
          id: 'bot-dirty-sid',
          title: '脏 Bot',
          updatedAt: DateTime(2026, 12, 29, 10, 4),
          cwd: botDir,
        ),
      ]);
      var nextNewSid = 0;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: catalog,
        create: (ctx) => _FakeModeKernel(
          descriptor,
          sid: ctx.resume?.id ?? 'new-ws-sid-${++nextNewSid}',
          initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
        ),
      );
      final project = Project('app', tmpDir);

      final ws1 = Workspace(
        kernels: [descriptor],
        projects: [project],
        preferences: prefs,
      )..appFolderRoot = '$tmpDir/bots';
      await ws1.load();
      await ws1.refresh();

      // Remembered Ask & Plan sessions restore synchronously.
      expect(
        ws1.threads
            .firstWhere((t) => t.id == 'ask-ws-sid')
            .session
            .activeModeId,
        'ask',
      );
      expect(
        ws1.threads
            .firstWhere((t) => t.id == 'plan-ws-sid')
            .session
            .activeModeId,
        'plan',
      );

      // Turn on Orchestrator mode in the coordinator session -> remembered per-session AND globally for new user chats.
      final coordThread = ws1.threads.firstWhere((t) => t.id == 'coord-ws-sid');
      coordThread.session.enterOrchestratorMode();
      await Future<void>.delayed(Duration.zero);

      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        orchestratorModeId,
      );
      expect(
        ((prefs.preferences['agents'] as Map)['coord-ws-sid']
            as Map)[KernelChoiceKind.mode.name],
        orchestratorModeId,
      );

      // New user main chat inherits Orchestrator mode with executable `agent` on kernel.
      final freshUserChat = ws1.create(project: project);
      expect(freshUserChat.session.isOrchestratorMode, isTrue);
      expect(freshUserChat.session.activeModeId, orchestratorModeId);
      expect(freshUserChat.session.selected(KernelChoiceKind.mode), 'agent');

      // Sub-session (`startAgent`), worker, and bot NEVER inherit Orchestrator mode.
      final subSession = ws1.startAgent(project, cwd: '$tmpDir/sub');
      expect(subSession.session.isOrchestratorMode, isFalse);
      expect(subSession.session.activeModeId, 'agent');
      expect(
        subSession.session.kernelContext.settings[KernelChoiceKind.mode.name],
        isNot(orchestratorModeId),
      );

      final worker = ws1.ensureOrchestratorWorkerThread(
        project,
        sessionId: 'worker-dirty-sid',
        title: 'w',
        parentSessionId: 'coord-ws-sid',
      )!;
      expect(worker.session.isOrchestratorMode, isFalse);

      final bgWorker = ws1.openOrchestratorWorkerSession(project);
      addTearDown(bgWorker.dispose);
      expect(bgWorker.isOrchestratorMode, isFalse);

      final bot = ws1.startAgent(ws1.projectAt(botDir));
      expect(bot.session.isOrchestratorMode, isFalse);
      ws1.dispose();

      // Restart Workspace -> all 4 modes (Agent/Ask/Plan/Orchestrator) restored synchronously,
      // and new user chat continues to inherit Orchestrator.
      final ws2 = Workspace(
        kernels: [descriptor],
        projects: [project],
        preferences: prefs,
      )..appFolderRoot = '$tmpDir/bots';
      await ws2.load();
      await ws2.refresh();

      final restoredCoord = ws2.threads.firstWhere(
        (t) => t.id == 'coord-ws-sid',
      );
      expect(restoredCoord.session.isOrchestratorMode, isTrue);
      expect(restoredCoord.session.activeModeId, orchestratorModeId);
      expect(restoredCoord.session.selected(KernelChoiceKind.mode), 'agent');
      expect(
        ws2.threads
            .firstWhere((t) => t.id == 'ask-ws-sid')
            .session
            .activeModeId,
        'ask',
      );
      expect(
        ws2.threads
            .firstWhere((t) => t.id == 'plan-ws-sid')
            .session
            .activeModeId,
        'plan',
      );

      final ws2NewChat = ws2.create(project: project);
      expect(ws2NewChat.session.isOrchestratorMode, isTrue);
      expect(ws2NewChat.session.activeModeId, orchestratorModeId);

      // Persisted worker stays excluded from sidebar threads and never inherits Orchestrator.
      expect(ws2.threads.where((t) => t.id == 'worker-dirty-sid'), isEmpty);
      final reopenedWorker = ws2.ensureOrchestratorWorkerThread(
        project,
        sessionId: 'worker-dirty-sid',
        title: 'w',
        parentSessionId: 'coord-ws-sid',
      )!;
      expect(reopenedWorker.session.isOrchestratorMode, isFalse);

      // Dirty bot entry is sanitized back to `agent` on reopen.
      final reopenedBot = ws2.threads.firstWhere(
        (t) => t.id == 'bot-dirty-sid',
      );
      expect(reopenedBot.session.isOrchestratorMode, isFalse);
      expect(reopenedBot.session.activeModeId, 'agent');

      // Switch coordinator from Orchestrator -> Plan: session keeps `plan`,
      // global default clears Orchestrator so new chats do not stay stuck in Orchestrator.
      restoredCoord.session.modes!.onSelected(
        restoredCoord.session.modes!.options.firstWhere((o) => o.id == 'plan'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        ((prefs.preferences['agents'] as Map)['coord-ws-sid']
            as Map)[KernelChoiceKind.mode.name],
        'plan',
      );
      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        isNull,
      );

      // Switch another session to Ask -> global default updates to `ask`.
      ws2NewChat.session.modes!.onSelected(
        ws2NewChat.session.modes!.options.firstWhere((o) => o.id == 'ask'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        'ask',
      );
      ws2.dispose();

      final ws3 = Workspace(
        kernels: [descriptor],
        projects: [project],
        preferences: prefs,
      )..appFolderRoot = '$tmpDir/bots';
      addTearDown(ws3.dispose);
      await ws3.load();
      await ws3.refresh();
      final afterSwitch = ws3.threads.firstWhere((t) => t.id == 'coord-ws-sid');
      expect(afterSwitch.session.isOrchestratorMode, isFalse);
      expect(afterSwitch.session.activeModeId, 'plan');
      final afterAskNewChat = ws3.create(project: project);
      expect(afterAskNewChat.session.isOrchestratorMode, isFalse);
      expect(afterAskNewChat.session.activeModeId, 'ask');
    });

    test('switching to Plan before async board restore completes prevents resurrection', () async {
      final boardStorage = MemoryOrchestratorBoardStorage();
      final seedStore = OrchestratorBoardStore(storage: boardStorage);
      await seedStore.writeSessionMode('race-restore-sid', orchestratorModeId);
      await seedStore.appendEvent(
        'race-restore-sid',
        (seq) => OrchestratorEvent(
          seq: seq,
          ts: DateTime(2026, 12, 29),
          type: OrchestratorEventType.title,
          title: 'Active Before Restart',
        ),
      );

      final env = _createEnv(
        sid: 'race-restore-sid',
        boardStorage: boardStorage,
        resume: SessionRecord(
          id: 'race-restore-sid',
          title: '竞态恢复',
          updatedAt: DateTime(2026, 12, 29),
          cwd: '/workspace/orch-v3',
        ),
      );
      addTearDown(env.session.dispose);

      // User immediately switches to Plan before async disk restore finishes.
      final planOpt = env.session.modes!.options.firstWhere(
        (o) => o.id == 'plan',
      );
      env.session.modes!.onSelected(planOpt);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(env.session.isOrchestratorMode, isFalse);
      expect(env.kernel.currentModeId, 'plan');
    });

    test(
      'async KernelInfoChanged converges Orchestrator kernel mode to agent',
      () async {
        late _FakeModeKernel kAsync;
        late final KernelDescriptor dAsync;
        dAsync = KernelDescriptor(
          id: 'async-orch-plugin',
          label: 'Async Orch Plugin',
          icon: Icons.bolt_rounded,
          description: '',
          create: (_) => kAsync = _FakeModeKernel(
            dAsync,
            sid: 'async-orch-sid',
            initialMode: 'ask',
            modeOptions: const [],
          ),
        );
        final session = ChatSession(
          kernel: dAsync,
          kernels: [dAsync],
          kernelContext: const KernelContext(
            cwd: '/workspace/orch-v3',
            settings: {'mode': orchestratorModeId},
          ),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        expect(session.isOrchestratorMode, isTrue);
        // Kernel options arrive asynchronously starting in `ask`.
        kAsync.setModeOptions(const [
          KernelOption('agent', 'Agent', Icons.all_inclusive_rounded, ''),
          KernelOption('ask', 'Ask', Icons.chat_bubble_outline_rounded, ''),
          KernelOption('plan', 'Plan', Icons.checklist_rounded, ''),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(session.isOrchestratorMode, isTrue);
        expect(session.activeModeId, orchestratorModeId);
        expect(kAsync.currentModeId, 'agent');
      },
    );

    test(
      'board.mode.json wins over stale prefs when resuming after crash',
      () async {
        final boardStorage = MemoryOrchestratorBoardStorage();
        final seedStore = OrchestratorBoardStore(storage: boardStorage);
        await seedStore.writeSessionMode('crash-mode-sid', 'plan');
        await seedStore.appendEvent(
          'crash-mode-sid',
          (seq) => OrchestratorEvent(
            seq: seq,
            ts: DateTime(2026, 12, 29),
            type: OrchestratorEventType.title,
            title: 'Exited to Plan before prefs flushed',
          ),
        );

        final env = _createEnv(
          sid: 'crash-mode-sid',
          boardStorage: boardStorage,
          settings: const {'mode': 'agent'},
          resume: SessionRecord(
            id: 'crash-mode-sid',
            title: '崩溃恢复',
            updatedAt: DateTime(2026, 12, 29),
            cwd: '/workspace/orch-v3',
          ),
        );
        addTearDown(env.session.dispose);

        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(env.session.isOrchestratorMode, isFalse);
        expect(env.session.activeModeId, 'plan');
        expect(env.kernel.currentModeId, 'plan');
      },
    );

    test('reopening old session never inherits global Orchestrator and untouched reuse aligns mode across create/startAgent/newIdeChat', () async {
      final tmpDir = Directory.systemTemp
          .createTempSync('orch-mode-guard')
          .resolveSymbolicLinksSync();
      addTearDown(() {
        if (Directory(tmpDir).existsSync()) {
          Directory(tmpDir).deleteSync(recursive: true);
        }
      });

      final prefs = MemoryPreferenceStore({
        'settings': {
          KernelChoiceKind.mode.name: orchestratorModeId,
          'permission': 'bypassPermissions',
        },
        'agents': const <String, Object?>{},
      });
      final catalog = _FakeSessionCatalog([
        SessionRecord(
          id: 'old-normal-sid',
          title: '老普通会话',
          updatedAt: DateTime(2026, 12, 28, 10, 0),
          cwd: tmpDir,
        ),
      ]);
      var nextSid = 0;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: catalog,
        create: (ctx) => _FakeModeKernel(
          descriptor,
          sid: ctx.resume?.id ?? 'guard-new-${++nextSid}',
          initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
        ),
      );
      final project = Project('app', tmpDir);

      final ws = Workspace(
        kernels: [descriptor],
        projects: [project],
        preferences: prefs,
      );
      addTearDown(ws.dispose);
      await ws.load();
      await ws.refresh();

      // 1) Old session without saved mode MUST NOT inherit global Orchestrator.
      final oldSession = ws.threads.firstWhere((t) => t.id == 'old-normal-sid');
      expect(oldSession.session.isOrchestratorMode, isFalse);
      expect(oldSession.session.activeModeId, 'agent');
      expect(
        oldSession.session.kernelContext.settings[KernelChoiceKind.mode.name],
        'agent',
      );

      // 2) Create an untouched Orchestrator thread not in a pane (by creating a
      //    second main chat and leaving the first untouched, then selecting
      //    something else).
      final orchMain = ws.create(project: project);
      expect(orchMain.session.isOrchestratorMode, isTrue);

      // Switch to oldSession so orchMain has no pane conflict when checking
      // startAgent reuse (default no-arg call).
      ws.select(oldSession);
      ws.closePane(orchMain);
      final sub = ws.startAgent(project);
      expect(identical(sub, orchMain), isFalse);
      expect(sub.session.isOrchestratorMode, isFalse);

      // 3) Switching from Orchestrator -> Plan clears global default (`null`);
      //    subsequent create() must NOT reuse the untouched Orchestrator thread.
      final orchUntouched = ws.create(project: project);
      orchUntouched.session.enterOrchestratorMode();
      await Future<void>.delayed(Duration.zero);
      oldSession.session.enterOrchestratorMode();
      await Future<void>.delayed(Duration.zero);
      oldSession.session.modes!.onSelected(
        oldSession.session.modes!.options.firstWhere((o) => o.id == 'plan'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        isNull,
      );

      final afterCleared = ws.create(project: project);
      expect(identical(afterCleared, orchUntouched), isFalse);
      expect(afterCleared.session.isOrchestratorMode, isFalse);
      expect(afterCleared.session.activeModeId, 'agent');

      // Non-Orchestrator startAgent also skips untouched plan/ask threads when sanitized expectation is `agent`.
      orchMain.session.modes!.onSelected(
        orchMain.session.modes!.options.firstWhere((o) => o.id == 'plan'),
      );
      await Future<void>.delayed(Duration.zero);
      final subAfterPlan = ws.startAgent(project);
      expect(identical(subAfterPlan, orchMain), isFalse);
      expect(subAfterPlan.session.activeModeId, 'agent');

      // 4) newIdeChat skips untouched draft-empty tab whose mode differs from global default.
      final ideTab1 = ws.newIdeChat(tmpDir);
      expect(ideTab1.session.isOrchestratorMode, isFalse);
      oldSession.session.enterOrchestratorMode();
      await Future<void>.delayed(Duration.zero);
      final ideTab2 = ws.newIdeChat(tmpDir);
      expect(identical(ideTab2, ideTab1), isFalse);
      expect(ideTab2.session.isOrchestratorMode, isTrue);
    });

    test('sync broadcast KernelInfoChanged does not bounce Orchestrator -> Plan/Ask back to agent', () async {
      final tmpDir = Directory.systemTemp
          .createTempSync('orch-sync-exit')
          .resolveSymbolicLinksSync();
      addTearDown(() {
        if (Directory(tmpDir).existsSync()) {
          Directory(tmpDir).deleteSync(recursive: true);
        }
      });

      final prefs = MemoryPreferenceStore();
      final kernelsBySid = <String, _FakeModeKernel>{};
      final catalog = _FakeSessionCatalog([
        SessionRecord(
          id: 'sync-plan-sid',
          title: '同步切 Plan',
          updatedAt: DateTime(2026, 12, 29, 12, 0),
          cwd: tmpDir,
        ),
        SessionRecord(
          id: 'sync-ask-sid',
          title: '同步切 Ask',
          updatedAt: DateTime(2026, 12, 29, 12, 1),
          cwd: tmpDir,
        ),
      ]);
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: catalog,
        create: (ctx) {
          final sid = ctx.resume?.id ?? 'sync-new-sid';
          final kernel = _FakeModeKernel(
            descriptor,
            sid: sid,
            initialMode: ctx.settings[KernelChoiceKind.mode.name] ?? 'agent',
            syncEvents: true, // Matches production AgentKernel.
          );
          kernelsBySid[sid] = kernel;
          return kernel;
        },
      );
      final project = Project('app', tmpDir);
      final ws = Workspace(
        kernels: [descriptor],
        projects: [project],
        preferences: prefs,
      );
      addTearDown(ws.dispose);
      await ws.load();
      await ws.refresh();

      // Orchestrator -> Plan: kernel, activeModeId, prefs, and .board.mode.json must all agree on `plan`.
      final planThread = ws.threads.firstWhere((t) => t.id == 'sync-plan-sid');
      planThread.session.enterOrchestratorMode();
      await planThread.session.orchestrator.flushPendingWrites();
      planThread.session.modes!.onSelected(
        planThread.session.modes!.options.firstWhere((o) => o.id == 'plan'),
      );
      await planThread.session.orchestrator.flushPendingWrites();
      await Future<void>.delayed(Duration.zero);

      expect(planThread.session.isOrchestratorMode, isFalse);
      expect(kernelsBySid['sync-plan-sid']!.currentModeId, 'plan');
      expect(planThread.session.activeModeId, 'plan');
      expect(
        ((prefs.preferences['agents'] as Map)['sync-plan-sid']
            as Map)[KernelChoiceKind.mode.name],
        'plan',
      );
      expect(
        await planThread.session.orchestrator.boardStore.readSessionMode(
          'sync-plan-sid',
        ),
        'plan',
      );
      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        isNull,
      );

      // Orchestrator -> Ask: kernel, activeModeId, prefs, global default, and .board.mode.json must all agree on `ask`.
      final askThread = ws.threads.firstWhere((t) => t.id == 'sync-ask-sid');
      askThread.session.enterOrchestratorMode();
      await askThread.session.orchestrator.flushPendingWrites();
      askThread.session.modes!.onSelected(
        askThread.session.modes!.options.firstWhere((o) => o.id == 'ask'),
      );
      await askThread.session.orchestrator.flushPendingWrites();
      await Future<void>.delayed(Duration.zero);

      expect(askThread.session.isOrchestratorMode, isFalse);
      expect(kernelsBySid['sync-ask-sid']!.currentModeId, 'ask');
      expect(askThread.session.activeModeId, 'ask');
      expect(
        ((prefs.preferences['agents'] as Map)['sync-ask-sid']
            as Map)[KernelChoiceKind.mode.name],
        'ask',
      );
      expect(
        (prefs.preferences['settings'] as Map?)?[KernelChoiceKind.mode.name],
        'ask',
      );
      expect(
        await askThread.session.orchestrator.boardStore.readSessionMode(
          'sync-ask-sid',
        ),
        'ask',
      );
    });
  });
  testWidgets(
    'mode picker keeps Agent/Ask/Plan/Swarm names and localizes all four descriptions in en/zh/vi',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final cases = [
        (
          const Locale('en'),
          [
            'Plan, edit and run code',
            'Talk it through, suggest changes',
            'Research and plan, then build',
            'Coordinate multiple agents in parallel',
          ],
        ),
        (
          const Locale('zh'),
          ['规划、编辑并运行代码', '讨论思路并给出修改建议', '先调研规划，再动手实现', '多智能体并行协作完成任务'],
        ),
        (
          const Locale('vi'),
          [
            'Lập kế hoạch, sửa và chạy mã',
            'Trao đổi và đề xuất thay đổi',
            'Nghiên cứu, lập kế hoạch rồi triển khai',
            'Điều phối nhiều tác nhân làm việc song song',
          ],
        ),
      ];

      for (final (locale, descriptions) in cases) {
        final env = _createEnv(sid: 'mode-l10n-${locale.languageCode}');
        addTearDown(env.session.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ChatScreen(
              session: env.session,
              title: 'Mode L10n',
              island: const Color(0xFF1E2025),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(ComposerPicker).first);
        await tester.pumpAndSettle();

        expect(find.text('Agent'), findsWidgets);
        expect(find.text('Ask'), findsOneWidget);
        expect(find.text('Plan'), findsOneWidget);
        expect(find.text('Swarm'), findsOneWidget);
        for (final description in descriptions) {
          expect(find.text(description), findsOneWidget);
        }
      }
    },
  );
}

class _FakeSessionCatalog implements SessionCatalog {
  _FakeSessionCatalog(this._records);

  final List<SessionRecord> _records;

  @override
  Future<List<ProjectRecord>> projects() async {
    if (_records.isEmpty) return const [];
    return [ProjectRecord(path: _records.first.cwd, sessions: _records)];
  }

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => [
    for (final r in _records)
      if (r.cwd == cwd) r,
  ];

  @override
  Future<void> delete(String id) async {}
}
