import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/widgets/notice_row.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/orchestrator/ui/orchestrator_run_dock.dart';
import 'package:baocode/orchestrator/ui/scheduler_canvas_card.dart';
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
  _FakeModeKernel(this.descriptor, {this.sid = 'fake-orch-v2-session'});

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

SchedulerFrame _sampleFrame({String title = '全栈研发编排'}) => SchedulerFrame(
  title: title,
  roles: const [
    OrchestratorRole(
      id: 'backend',
      stage: OrchestratorRoleStage.build,
      name: '后端',
      duty: '实现 API 与数据层',
      agentId: 'codex',
      agentLabel: 'Codex',
      model: 'gpt-5.4-codex',
      effort: 'high',
    ),
    OrchestratorRole(
      id: 'reviewer',
      stage: OrchestratorRoleStage.verify,
      name: '审查',
      duty: '只读走查与测试验证',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'claude-opus-4-6',
    ),
  ],
);

({
  ChatSession session,
  _FakeModeKernel kernel,
  MemorySchedulerFileStorage fileStorage,
  SchedulerFile schedulerFile,
  MemoryOrchestratorSessionStorage sessionStorage,
  OrchestratorSessionStore sessionStore,
})
_createEnv({
  String sid = 'fake-orch-v2-session',
  MemorySchedulerFileStorage? fileStorage,
  MemoryOrchestratorSessionStorage? sessionStorage,
  SessionRecord? resume,
}) {
  final fs = fileStorage ?? MemorySchedulerFileStorage();
  final sf = SchedulerFile(storage: fs);
  final ss = sessionStorage ?? MemoryOrchestratorSessionStorage();
  final store = OrchestratorSessionStore(storage: ss);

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
    kernelContext: KernelContext(cwd: '/workspace/orch-v2', resume: resume),
    historyCount: 0,
    schedulerFile: sf,
    orchestratorSessionStore: store,
    orchestratorHost: const NoopOrchestratorHostDelegate(),
  );
  return (
    session: session,
    kernel: kernel,
    fileStorage: fs,
    schedulerFile: sf,
    sessionStorage: ss,
    sessionStore: store,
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
    String? roleName,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
  }) async => null;

  @override
  void onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) {}

  @override
  void validateSend({
    required String callerSessionId,
    required String targetSessionId,
  }) {}

  @override
  String? followUpNote({
    required String callerSessionId,
    required String targetSessionId,
  }) => null;

  @override
  void validateMerge({
    required String callerSessionId,
    required String targetSessionId,
    required bool force,
  }) {}

  @override
  void onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
  }) {}
}

void main() {
  testWidgets(
    'mode picker exposes single direct Orchestrator option alongside Agent/Ask/Plan with zero saved-modes or Design Studio UI',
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

      // Initially in Agent mode with no dot-grid backdrop.
      expect(env.session.isOrchestratorMode, isFalse);
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

      // Open the mode picker menu.
      await tester.tap(find.byType(ComposerPicker).first);
      await tester.pumpAndSettle();

      // Built-in options + single Orchestrator option; zero saved-modes / design studio.
      expect(find.text('Agent'), findsWidgets);
      expect(find.text('Ask'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      expect(find.text('Orchestrator'), findsOneWidget);
      expect(find.text('已保存的编排模式'), findsNothing);
      expect(find.text('新建编排模式…'), findsNothing);
      expect(find.text('编辑'), findsNothing);

      // Select Orchestrator directly.
      await tester.tap(find.text('Orchestrator'));
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isTrue);
      expect(env.kernel.currentModeId, 'agent');
      expect(env.session.orchestratorPhase, OrchestratorPhase.idle);
      expect(find.byType(OrchestratorDotGridBackdrop), findsOneWidget);
      // Composer pill repaints to Orchestrator (Trap 6 _buildInputs cache).
      expect(find.text('Orchestrator'), findsOneWidget);

      // Switch back to Plan -> exits Orchestrator mode and fades out backdrop.
      await tester.tap(find.byType(ComposerPicker).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();

      expect(env.session.isOrchestratorMode, isFalse);
      expect(env.kernel.currentModeId, 'plan');
      expect(find.byType(OrchestratorDotGridBackdrop), findsNothing);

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
    'ChatSession v2 lifecycle injects phase reminders, syncs SchedulerItem, locks on confirmScheduler, and restores on cold start',
    (tester) async {
      final fileStorage = MemorySchedulerFileStorage();
      final sessionStorage = MemoryOrchestratorSessionStorage();
      final env = _createEnv(
        sid: 'coord-cold-1',
        fileStorage: fileStorage,
        sessionStorage: sessionStorage,
      );
      addTearDown(env.session.dispose);

      // 1) Enter Orchestrator mode -> idle phase reminder.
      final pair = env.session.enterOrchestratorMode();
      env.session.send(const ComposerMessage(text: '帮我搭个多人协作方案'));
      await tester.pump();
      expect(env.kernel.sentTurns.length, 1);
      expect(
        env.kernel.sentTurns.last.notes.any(
          (n) =>
              n.contains('phase: idle') && n.contains(pair.schedulerPath),
        ),
        isTrue,
      );

      // 2) Agent writes `.scheduler` and emits SchedulerItem -> syncs to drafting.
      final frame = _sampleFrame();
      await env.schedulerFile.writeScheduler(pair.schedulerPath, frame);
      env.kernel.emitItem(
        'sched-1',
        SchedulerItem(
          path: pair.schedulerPath,
          writes: 1,
          text: frame.toPrettyJson(),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(env.session.orchestratorPhase, OrchestratorPhase.drafting);
      expect(env.session.orchestrator.frame?.title, '全栈研发编排');

      // 3) Canvas edit records diff in drafting reminder.
      await env.session.orchestrator.updateFrameFromCanvas(
        frame.copyWith(title: '全栈研发编排 v2'),
      );
      env.session.send(const ComposerMessage(text: '再细化一下职责'));
      await tester.pump();
      expect(
        env.kernel.sentTurns.last.notes.any(
          (n) =>
              n.contains('phase: drafting') &&
              n.contains('[画布修改]'),
        ),
        isTrue,
      );

      // 4) confirmScheduler locks plan & sends one-shot started reminder.
      env.session.confirmScheduler();
      await tester.pump();
      expect(env.session.orchestratorPhase, OrchestratorPhase.running);
      expect(
        env.kernel.sentTurns.last.notes.any(
          (n) =>
              n.contains('session_new is now unlocked') &&
              n.contains(pair.boardPath),
        ),
        isTrue,
      );

      // 5) Spawn a node & write consensus board -> running reminder has zero UUIDs.
      env.session.orchestrator.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          sessionId: '550e8400-e29b-41d4-a716-446655440000',
          status: OrchestratorMemberStatus.working,
          lastActivity: '编写 REST 接口',
          editedFilesCount: 2,
        ),
      );
      await env.session.orchestrator.writeBoardEntry(
        authorShortName: '后端',
        content: 'REST 路由约定已落盘',
      );
      final sentProgressId = env.session.send(
        const ComposerMessage(text: '汇报当前进度'),
      );
      expect(sentProgressId, isNotNull);
      await tester.pump();
      final runningNote = env.kernel.sentTurns.last.notes.firstWhere(
        (n) => n.contains('BaoCode Orchestrator Progress'),
      );
      expect(runningNote, contains('后端'));
      expect(runningNote, isNot(contains('550e8400-e29b-41d4-a716-446655440000')));

      // Wait for debounced snapshot persist, then dispose and cold-restore.
      await tester.pump(const Duration(milliseconds: 200));

      final restoredEnv = _createEnv(
        sid: 'coord-cold-1',
        fileStorage: fileStorage,
        sessionStorage: sessionStorage,
        resume: SessionRecord(
          id: 'coord-cold-1',
          title: '冷启动恢复',
          updatedAt: DateTime(2026, 12, 25),
          cwd: '/workspace/orch-v2',
        ),
      );
      addTearDown(restoredEnv.session.dispose);
      await tester.pump();
      await tester.pump();

      expect(restoredEnv.session.isOrchestratorMode, isTrue);
      expect(restoredEnv.session.orchestrator.frame?.title, '全栈研发编排 v2');
      expect(restoredEnv.session.orchestrator.nodes, hasLength(1));
      expect(restoredEnv.session.orchestrator.nodes.single.name, '后端');
      expect(restoredEnv.session.orchestrator.boardEntryCount, 1);

      // Mount ChatScreen on cold-restored session -> shows dot-grid & RunDock immediately.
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

      expect(find.byType(OrchestratorDotGridBackdrop), findsOneWidget);
      expect(find.byType(OrchestratorRunDock), findsOneWidget);
      expect(find.textContaining('全栈研发编排 v2'), findsOneWidget);
      expect(find.text('共识 1 条'), findsOneWidget);
    },
  );

  testWidgets(
    'ChatHistoryView renders SchedulerItem as full-width SchedulerCanvasCard (never NoticeRow) and suppresses intermediate TurnFooters while running',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final env = _createEnv();
      addTearDown(env.session.dispose);

      final pair = env.session.enterOrchestratorMode();
      final frame = _sampleFrame();
      await env.schedulerFile.writeScheduler(pair.schedulerPath, frame);

      env.kernel.emitItem(
        'u1',
        const UserMessageItem(text: '设计并行开发团队'),
      );
      env.kernel.emitItem(
        'sched-1',
        SchedulerItem(
          path: pair.schedulerPath,
          writes: 1,
          text: frame.toPrettyJson(),
        ),
      );
      env.kernel.emitItem('a1', const AssistantTextItem('方案已起草，请确认。'));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: env.session, title: '内联画布流'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SchedulerCanvasCard), findsOneWidget);
      expect(find.byType(NoticeRow), findsNothing);
      expect(find.byKey(const ValueKey('scheduler-confirm-btn')), findsOneWidget);

      // Confirm and register a running worker + peer message -> no duplicate TurnFooter while live.
      env.session.confirmScheduler();
      env.session.orchestrator.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          sessionId: 'worker-be-1',
          status: OrchestratorMemberStatus.working,
        ),
      );
      env.kernel.emitItem(
        'peer-1',
        const UserMessageItem(
          text: '后端 API 已完成',
          fromAgent: '后端',
          fromSession: 'worker-be-1',
        ),
      );
      env.kernel.emitItem('a2', const AssistantTextItem('收到，继续协调审查。'));
      await tester.pumpAndSettle();

      // Trailing orchestration turn is still active -> TurnFooter suppressed on trailing turn.
      expect(
        find.descendant(
          of: find.byType(ChatHistoryView),
          matching: find.byType(TurnFooter),
        ),
        findsOneWidget,
      );
      // Wait for debounced persist timer before teardown.
      await tester.pump(const Duration(milliseconds: 200));
    },
  );

  testWidgets(
    'resolveOrchestratorParentThread lights up native ChatScreen.back SubagentHeader, Esc, and mouse-back for sidebar-hidden worker threads (Trap 9)',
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
      // Orchestrator workers are NOT attachChild-ed, so workspace.parentOf is null!
      expect(workspace.parentOf(worker), isNull);
      expect(workspace.listsInSidebar(worker), isFalse);

      final prevBridge = SessionTools.orchestratorBridge;
      SessionTools.orchestratorBridge = _ParentLookupBridge({
        'worker-hidden-sid': SessionTools.idOf(coordinator),
      });
      addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

      // Trap 9 fallback resolves the coordinator thread cleanly.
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

      // Native SubagentHeader displays the coordinator title as back button.
      expect(find.text('主编排对话'), findsOneWidget);
      await tester.tap(find.text('主编排对话'));
      await tester.pump();
      expect(backPressed, 1);

      // Esc triggers ChatCommandIds.closeSubagent -> back.onBack().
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
      // Neither the unrelated closed sibling nor the closed coordinator was eagerly opened.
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
