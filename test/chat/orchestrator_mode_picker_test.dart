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
import 'package:baocode/orchestrator/ui/orchestrator_board_dock.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/workbench.dart' show resolveOrchestratorParentThread;
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _ModeChoiceSource implements KernelChoiceSource {
  _ModeChoiceSource(this._kernel);

  final _FakeModeKernel _kernel;

  @override
  List<KernelOption> get options => _FakeModeKernel._modeOptions;

  @override
  String? get selected => _kernel._selectedMode;

  @override
  void select(String id) {
    _kernel._selectedMode = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }
}

class _FakeModeKernel implements AgentKernel, SelectsMode {
  _FakeModeKernel(this.descriptor, {this.sid = 'fake-orch-v3-session'});

  @override
  final KernelDescriptor descriptor;
  final String sid;

  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();
  final List<KernelTurn> sentTurns = [];
  int _seq = 0;
  String _selectedMode = 'agent';
  bool autoEndTurn = true;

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

  @override
  late final KernelChoiceSource mode = _ModeChoiceSource(this);

  String get currentModeId => _selectedMode;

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
    _events.add(ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)));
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
  void release() {}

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
    create: (_) => kernel = _FakeModeKernel(descriptor, sid: sid),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: KernelContext(cwd: '/workspace/orch-v3', resume: resume),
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
      expect(find.text('Orchestrator'), findsOneWidget);

      // Select Orchestrator directly.
      await tester.tap(find.text('Orchestrator'));
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isTrue);
      expect(env.kernel.currentModeId, 'agent');
      expect(find.text('Orchestrator'), findsOneWidget);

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
    'ChatSession v3 lifecycle injects coordinator reminder, persists board JSONL, restores on cold start, and renders OrchestratorBoardDock',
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

      // Mount ChatScreen on cold-restored session -> shows OrchestratorBoardDock immediately.
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: restoredEnv.session, title: '冷启动恢复'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(OrchestratorBoardDock), findsOneWidget);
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

      env.kernel.emitItem(
        'u1',
        const UserMessageItem(text: '并行实现接口'),
      );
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
            back: (
              label: resolvedParent!.title,
              onBack: () => backPressed++,
            ),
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

  test(
    'resolveOrchestratorParentThread never eagerly opens closed sidebar threads and falls back to Workspace persisted parent mapping when bridge is null',
    () async {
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
