import 'dart:async';
import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/orchestrator/ui/orchestrator_run_dock.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/session_links_host.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingSessionLinkHost extends ChangeNotifier
    implements SessionLinkHost {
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

class _StubWorkerKernel implements AgentKernel {
  _StubWorkerKernel(this.descriptor, this.sid);

  @override
  final KernelDescriptor descriptor;
  final String sid;

  final _events = StreamController<KernelEvent>.broadcast();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => sid;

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
  Future<void> get stopped => Future.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

class _ColdStartBridge extends OrchestratorSessionBridge {
  _ColdStartBridge({required this.projectPath});

  final String projectPath;

  @override
  ({
    String sessionId,
    String title,
    String? projectPath,
    String? agentId,
    String? cwd,
    String? parentSessionId,
  })?
  workerDescriptor(String sessionIdOrName) {
    if (sessionIdOrName == 'cold-worker-sid' || sessionIdOrName == '前端') {
      return (
        sessionId: 'cold-worker-sid',
        title: '前端',
        projectPath: projectPath,
        agentId: 'codex',
        cwd: projectPath,
        parentSessionId: 'coord-parent-sid',
      );
    }
    return null;
  }

  @override
  String? parentSessionIdOf(String? sessionId) =>
      sessionId == 'cold-worker-sid' ? 'coord-parent-sid' : null;

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) =>
      query == '前端' ? 'cold-worker-sid' : null;

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => targetSessionId == 'cold-worker-sid' ? '前端' : null;

  @override
  bool isOrchestratorMember(String? sessionId) =>
      sessionId == 'cold-worker-sid' || sessionId == 'coord-parent-sid';

  @override
  bool isOrchestratorCoordinator(String? sessionId) =>
      sessionId == 'coord-parent-sid';

  @override
  bool isSameOrchestration(String? sessionA, String? sessionB) => true;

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
    'displays concise header summary + board entry count, remembers expand/collapse per conversation, and opens child node via SessionLinks',
    (tester) async {
      final storage = MemorySchedulerFileStorage();
      final schedulerFile = SchedulerFile(storage: storage);
      final runtime = OrchestratorRuntime(
        schedulerFile: schedulerFile,
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(runtime.dispose);

      final pair = runtime.enterOrchestratorMode();
      const frame = SchedulerFrame(
        title: '双端联调',
        roles: [
          OrchestratorRole(
            id: 'be',
            stage: OrchestratorRoleStage.build,
            name: '后端',
            duty: 'API 开发',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
          OrchestratorRole(
            id: 'qa',
            stage: OrchestratorRoleStage.verify,
            name: '审查',
            duty: '单测验证',
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-opus-4-6',
          ),
        ],
      );
      await schedulerFile.writeScheduler(pair.schedulerPath, frame);
      await runtime.reloadSchedulerFromDisk();
      runtime.confirmScheduler();
      runtime.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          sessionId: 'worker-be-42',
          status: OrchestratorMemberStatus.working,
          lastActivity: '修改路由控制器',
          editedFilesCount: 3,
        ),
      );
      await runtime.writeBoardEntry(
        authorShortName: '后端',
        content: '接口 schema 已定稿',
      );
      await runtime.writeBoardEntry(
        authorShortName: '指挥官',
        content: '审查节点待后端完成后启动',
      );

      final links = _RecordingSessionLinkHost();
      addTearDown(links.dispose);
      final keyA = Object();
      final keyB = Object();
      var activeKey = keyA;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          home: Scaffold(
            body: SessionLinks(
              host: links,
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: OrchestratorRunDock(
                      runtime: runtime,
                      stateKey: activeKey,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Collapsed by default: crisp factual summary + board count.
      expect(find.text('双端联调 · 1/1 运行中'), findsOneWidget);
      expect(find.text('共识 2 条'), findsOneWidget);
      expect(find.byKey(const ValueKey('orchestrator-run-node-后端')), findsNothing);

      // Expand -> shows short name, model/effort, activity + file count.
      await tester.tap(find.byKey(const ValueKey('orchestrator-run-dock-header')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('orchestrator-run-node-后端')), findsOneWidget);
      expect(find.text('后端'), findsOneWidget);
      expect(find.text('gpt-5.4-codex · High'), findsOneWidget);
      expect(find.text('修改路由控制器 · 3 文件'), findsOneWidget);

      // Clicking child row opens its native conversation via SessionLinks.
      await tester.tap(find.byKey(const ValueKey('orchestrator-run-node-后端')));
      await tester.pump();
      expect(links.opened, ['worker-be-42']);

      // Collapse memory per conversation (Expando<bool>): switching to keyB
      // collapses; switching back to keyA restores expanded state.
      setHostState(() => activeKey = keyB);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('orchestrator-run-node-后端')), findsNothing);

      setHostState(() => activeKey = keyA);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('orchestrator-run-node-后端')), findsOneWidget);
    },
  );

  testWidgets(
    'cold-start restored OrchestratorRunDock displays persisted nodes immediately and opens hidden worker via WorkspaceSessionLinks',
    (tester) async {
      final tmpDir = Directory.systemTemp
          .createTempSync('orch-dock-cold')
          .resolveSymbolicLinksSync();
      addTearDown(() {
        if (Directory(tmpDir).existsSync()) {
          Directory(tmpDir).deleteSync(recursive: true);
        }
      });

      final sessionStorage = MemoryOrchestratorSessionStorage();
      final sessionStore = OrchestratorSessionStore(storage: sessionStorage);

      const snapshot = OrchestratorSessionSnapshot(
        schedulerPath: '/memory/schedulers/abc123.scheduler',
        boardPath: '/memory/schedulers/abc123.board.md',
        phase: 'running',
        frame: SchedulerFrame(
          title: '冷启动项目',
          roles: [
            OrchestratorRole(
              id: 'fe',
              stage: OrchestratorRoleStage.build,
              name: '前端',
              duty: '组件开发',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
        nodes: [
          OrchestratorNodeState(
            name: '前端',
            roleName: '前端',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
            sessionId: 'cold-worker-sid',
            status: OrchestratorMemberStatus.done,
            lastActivity: '已完成页面改造',
            editedFilesCount: 4,
          ),
        ],
        boardEntryCount: 3,
      );
      await sessionStore.saveSnapshot('coord-parent-sid', snapshot);

      // Restore into a fresh runtime (simulating app restart).
      final restored = OrchestratorRuntime(
        schedulerFile: SchedulerFile(storage: MemorySchedulerFileStorage()),
        host: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(restored.dispose);
      final loaded = await sessionStore.loadSnapshot('coord-parent-sid');
      expect(loaded, isNotNull);
      restored.restoreV2Snapshot(loaded!);

      late KernelDescriptor codexDescriptor;
      codexDescriptor = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.code,
        description: '',
        create: (ctx) =>
            _StubWorkerKernel(codexDescriptor, ctx.resume?.id ?? 'new-sid'),
      );
      final workspace = Workspace(
        kernels: [codexDescriptor],
        projects: [Project('app', tmpDir)],
      );
      addTearDown(workspace.dispose);

      final prevBridge = SessionTools.orchestratorBridge;
      SessionTools.orchestratorBridge = _ColdStartBridge(projectPath: tmpDir);
      addTearDown(() => SessionTools.orchestratorBridge = prevBridge);

      AgentThread? openedThread;
      final links = WorkspaceSessionLinks(
        workspace,
        onOpen: (thread) => openedThread = thread,
      );
      addTearDown(links.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          home: Scaffold(
            body: SessionLinks(
              host: links,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: OrchestratorRunDock(
                  runtime: restored,
                  stateKey: restored,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Persisted node appears immediately without starting any live process.
      expect(find.text('冷启动项目 · 1/1 完成'), findsOneWidget);
      expect(find.text('共识 3 条'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('orchestrator-run-dock-header')));
      await tester.pumpAndSettle();
      expect(find.text('前端'), findsOneWidget);
      expect(find.text('已完成页面改造 · 4 文件'), findsOneWidget);

      // Clicking the cold-restored child triggers WorkspaceSessionLinks.open ->
      // ensureOrchestratorWorkerThread and opens its native 1-on-1 conversation!
      await tester.tap(find.byKey(const ValueKey('orchestrator-run-node-前端')));
      await tester.pumpAndSettle();
      expect(openedThread, isNotNull);
      expect(openedThread!.id, 'cold-worker-sid');
      expect(openedThread!.title, '前端');
      expect(workspace.listsInSidebar(openedThread!), isFalse);
    },
  );
}
