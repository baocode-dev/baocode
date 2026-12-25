import 'dart:convert';
import 'dart:io';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_skill.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'dart:async';

Future<({Map<String, Object?> json, bool isError, String rawText})> _callTool(
  String name,
  Map<String, Object?> arguments, {
  String sessionId = 'coord-1',
  String cwd = '/tmp/project',
}) async {
  final response = await ClaudeSdkTools.handle({
    'jsonrpc': '2.0',
    'id': 1,
    'method': 'tools/call',
    'params': {'name': name, 'arguments': arguments},
  }, ClaudeSdkCall(cwd: cwd, sessionId: sessionId));
  final result = (response['result'] as Map).cast<String, Object?>();
  final isError = result['isError'] == true;
  final content = (result['content'] as List).first as Map;
  final text = content['text'] as String;
  Map<String, Object?> decoded = const {};
  if (!isError) {
    decoded = (jsonDecode(text) as Map).cast<String, Object?>();
  }
  return (json: decoded, isError: isError, rawText: text);
}

class _BridgeFakeKernel implements AgentKernel {
  _BridgeFakeKernel(this.descriptor, {required this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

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
    if (!_stopped.isCompleted) _stopped.complete();
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => _stopped.future;
}

void main() {
  late MemorySchedulerFileStorage memStorage;
  late SchedulerFile schedulerFile;
  late OrchestratorRuntime runtime;

  setUp(() {
    OrchestratorRuntimeRegistry.clear();
    memStorage = MemorySchedulerFileStorage();
    schedulerFile = SchedulerFile(
      storage: memStorage,
      clock: () => DateTime(2026, 12, 25, 10, 30, 0),
    );
    runtime = OrchestratorRuntime(
      schedulerFile: schedulerFile,
      sessionId: 'coord-1',
      cwd: '/tmp/project',
    );
    OrchestratorTools.register(runtimeResolver: (_) => runtime);
  });

  tearDown(() {
    OrchestratorTools.unregister();
    runtime.dispose();
    OrchestratorRuntimeRegistry.clear();
  });

  test('exposes ONLY 2 slim tools (board_write, orchestrator_mark) and retires all 9 legacy tools', () async {
    final init = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {},
    }, const ClaudeSdkCall(cwd: '/tmp/project', sessionId: 'coord-1'));
    final instructions =
        ((init['result'] as Map)['instructions'] as String?) ?? '';
    expect(instructions, contains('board_write'));
    expect(instructions, contains('orchestrator_mark'));
    expect(instructions, contains('session_new'));
    expect(instructions, isNot(contains('orchestrator_spawn')));

    final listed = await ClaudeSdkTools.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
      'params': {},
    }, const ClaudeSdkCall(cwd: '/tmp/project', sessionId: 'coord-1'));
    final tools = ((listed['result'] as Map)['tools'] as List)
        .map((e) => (e as Map)['name'])
        .toSet();

    expect(tools, containsAll([OrchestratorTools.boardWrite, OrchestratorTools.orchestratorMark]));
    expect(OrchestratorTools.names, [
      OrchestratorTools.boardWrite,
      OrchestratorTools.orchestratorMark,
    ]);
    for (final legacy in const [
      'orchestrator_list_agents',
      'orchestrator_draft',
      'orchestrator_save_mode',
      'orchestrator_spawn',
      'orchestrator_post',
      'orchestrator_read',
      'orchestrator_status',
      'orchestrator_control',
      'orchestrator_decide',
    ]) {
      expect(tools, isNot(contains(legacy)));
    }
    expect(SessionTools.orchestratorBridge, isNotNull);
  });

  test('board_write writes mutex-locked entries with resolved author short name and marks hasWroteBoard', () async {
    final paths = runtime.enterOrchestratorMode();
    await runtime.updateFrameFromCanvas(
      const SchedulerFrame(
        title: '支付模块',
        roles: [
          OrchestratorRole(
            id: 'be',
            stage: OrchestratorRoleStage.build,
            name: '后端',
            duty: '写支付服务',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
        ],
      ),
    );
    runtime.confirmScheduler();
    runtime.registerSpawnedNode(
      const OrchestratorNodeState(
        name: '后端',
        roleName: '后端',
        roleId: 'be',
        stage: OrchestratorRoleStage.build,
        agentId: 'codex',
        agentLabel: 'Codex',
        model: 'gpt-5.4-codex',
        sessionId: 'worker-be-sid',
        status: OrchestratorMemberStatus.working,
      ),
    );

    // Coordinator writes first entry.
    final coordWrite = await _callTool(
      OrchestratorTools.boardWrite,
      {'content': '统一使用 ISO-8601 时间戳', 'section': '接口约定'},
      sessionId: 'coord-1',
    );
    expect(coordWrite.isError, isFalse);
    expect(coordWrite.json['seq'], 1);
    expect(coordWrite.json['boardPath'], paths.boardPath);
    expect(coordWrite.json['author'], '指挥官');

    // Worker writes second entry -> author auto-resolved to "后端" and hasWroteBoard=true.
    final workerWrite = await _callTool(
      OrchestratorTools.boardWrite,
      {'content': '已完成 webhook 验签逻辑', 'section': '进度'},
      sessionId: 'worker-be-sid',
    );
    expect(workerWrite.isError, isFalse);
    expect(workerWrite.json['seq'], 2);
    expect(workerWrite.json['author'], '后端');
    expect(runtime.nodeByNameOrSession('后端')!.hasWroteBoard, isTrue);
    expect(runtime.boardEntryCount, 2);

    final rawBoard = await memStorage.readString(paths.boardPath);
    expect(rawBoard, contains('### #1 | 10:30:00 | 指挥官 | 接口约定'));
    expect(rawBoard, contains('### #2 | 10:30:00 | 后端 | 进度'));
  });

  test('orchestrator_mark is coordinator-only, updates review statuses, enforces open gates, and archives completion', () async {
    runtime.enterOrchestratorMode();
    await runtime.updateFrameFromCanvas(
      const SchedulerFrame(
        title: '认证重构',
        roles: [
          OrchestratorRole(
            id: 'be',
            stage: OrchestratorRoleStage.build,
            name: '后端',
            duty: '实现认证',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
          OrchestratorRole(
            id: 'rev',
            stage: OrchestratorRoleStage.verify,
            name: '审查',
            duty: '只读审查',
            agentId: 'antigravity',
            agentLabel: 'Antigravity',
            model: 'gemini-4-neon-high',
          ),
        ],
        rules: OrchestratorRules(
          reviewGate: true,
          isolateBranch: true,
          maxRejects: 2,
        ),
      ),
    );
    runtime.confirmScheduler();
    runtime.registerSpawnedNode(
      const OrchestratorNodeState(
        name: '后端',
        roleName: '后端',
        roleId: 'be',
        stage: OrchestratorRoleStage.build,
        agentId: 'codex',
        agentLabel: 'Codex',
        model: 'gpt-5.4-codex',
        sessionId: 'worker-be-sid',
        status: OrchestratorMemberStatus.working,
        worktreeBranch: 'orch/be',
      ),
    );

    // Worker calling orchestrator_mark must be blocked!
    final workerBlocked = await _callTool(
      OrchestratorTools.orchestratorMark,
      {'complete': true},
      sessionId: 'worker-be-sid',
    );
    expect(workerBlocked.isError, isTrue);
    expect(workerBlocked.rawText, contains('coordinator-only'));

    // Coordinator attempting premature complete is blocked with all open gates listed.
    final earlyComplete = await _callTool(
      OrchestratorTools.orchestratorMark,
      {'complete': true},
      sessionId: 'coord-1',
    );
    expect(earlyComplete.isError, isTrue);
    expect(earlyComplete.rawText, contains('运行中节点'));
    expect(earlyComplete.rawText, contains('未通过审查'));
    expect(earlyComplete.rawText, contains('未合并的 worktree 分支'));

    // Reject once -> rejectCount increments to 1.
    final rej1 = await _callTool(OrchestratorTools.orchestratorMark, {
      'review_updates': [
        {'target': '后端', 'status': 'rejected', 'note': '缺少 token 过期校验'},
      ],
    });
    expect(rej1.isError, isFalse);
    expect(runtime.nodeByNameOrSession('后端')!.reviewStatus, OrchestratorReviewStatus.rejected);
    expect(runtime.nodeByNameOrSession('后端')!.rejectCount, 1);

    // Mark review passed, stop running, and merge branch -> complete succeeds!
    final pass = await _callTool(OrchestratorTools.orchestratorMark, {
      'review_updates': [
        {'target': '后端', 'status': 'passed', 'note': '全部单测通过'},
      ],
    });
    expect(pass.isError, isFalse);
    expect(runtime.nodeByNameOrSession('后端')!.reviewStatus, OrchestratorReviewStatus.passed);

    runtime.markNodeMerged('后端');
    final completed = await _callTool(OrchestratorTools.orchestratorMark, {
      'complete': true,
      'delivery': {
        'headline': '认证模块重构完成并合并',
        'highlights': ['补齐 JWT 过期校验', '单测全绿'],
        'tests_passed': 42,
        'tests_total': 42,
      },
    });
    expect(completed.isError, isFalse);
    expect(completed.json['phase'], 'completed');
    expect(runtime.phase, OrchestratorPhase.completed);
    expect(runtime.delivery?.testsPassed, 42);
    expect(runtime.archivedRuns, isNotEmpty);
  });

  test('RuntimeOrchestratorSessionBridge enforces gates, resolves short names, builds notes, and exposes workerDescriptor', () async {
    var kernelCount = 0;
    late final KernelDescriptor fakeDesc;
    fakeDesc = KernelDescriptor(
      id: 'codex',
      label: 'Codex',
      icon: Icons.smart_toy,
      description: 'Fake codex',
      create: (_) => _BridgeFakeKernel(
        fakeDesc,
        sessionId: 'real-worker-${++kernelCount}',
      ),
    );
    const project = Project('demo', '/tmp/project');
    final workspace = Workspace(
      projects: const [project],
      kernels: [fakeDesc],
    );
    addTearDown(workspace.dispose);

    final bridge = SessionTools.orchestratorBridge!;
    runtime.enterOrchestratorMode();
    await runtime.updateFrameFromCanvas(
      const SchedulerFrame(
        title: 'Bridge 测试',
        roles: [
          OrchestratorRole(
            id: 'fe',
            stage: OrchestratorRoleStage.build,
            name: '前端',
            duty: 'UI 页面',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
            effort: 'high',
            countPolicy: OrchestratorCountPolicy.upToTwo,
          ),
          OrchestratorRole(
            id: 'rev',
            stage: OrchestratorRoleStage.verify,
            name: '审查',
            duty: '代码审查',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
            countPolicy: OrchestratorCountPolicy.fixedOne,
          ),
        ],
        rules: OrchestratorRules(
          reviewGate: true,
          isolateBranch: true,
          maxRejects: 2,
        ),
      ),
    );

    // Phase drafting blocks prepareSpawn!
    await expectLater(
      bridge.prepareSpawn(
        callerSessionId: 'coord-1',
        callerCwd: '/tmp/project',
        roleName: '前端',
      ),
      throwsA(isA<OrchestratorGateException>()),
    );

    runtime.confirmScheduler();
    // Consume one-shot started note before checking running followUpNote.
    expect(runtime.buildCoordinatorReminder(), contains('session_new'));

    final plan1 = await bridge.prepareSpawn(
      callerSessionId: 'coord-1',
      callerCwd: '/tmp/project',
      roleName: '前端',
      filesOwned: const ['lib/ui/login.dart'],
    );
    expect(plan1, isNotNull);
    expect(plan1!.assignedName, '前端');
    expect(plan1.agentId, 'codex');
    expect(plan1.model, 'gpt-5.4-codex');
    expect(plan1.effort, 'high');
    expect(plan1.worktreeBranch, 'orch/fe');
    expect(plan1.workerSystemNote, contains('无人关注、静默完全权限'));
    expect(plan1.workerSystemNote, contains('board_write'));

    final workerThread1 = workspace.startAgent(
      project,
      kernel: fakeDesc,
      hideFromSidebar: true,
      parentSessionId: 'coord-1',
    );
    // Touch session to instantiate fake kernel with sessionId.
    final workerSid1 = workerThread1.session.sessionId!;
    bridge.onWorkerSpawned(
      callerSessionId: 'coord-1',
      plan: plan1,
      thread: workerThread1,
      worktreePath: '/tmp/wt-fe',
    );

    // Short-name resolution & display names & scope predicates.
    expect(bridge.resolveMemberSessionId('coord-1', '前端'), workerSid1);
    expect(bridge.resolveMemberSessionId(workerSid1, '指挥官'), 'coord-1');
    expect(bridge.displayNameForSession('coord-1', workerSid1), '前端');
    expect(bridge.displayNameForSession(workerSid1, 'coord-1'), '指挥官');
    expect(bridge.isOrchestratorMember('coord-1'), isTrue);
    expect(bridge.isOrchestratorMember(workerSid1), isTrue);
    expect(bridge.isOrchestratorCoordinator('coord-1'), isTrue);
    expect(bridge.isOrchestratorCoordinator(workerSid1), isFalse);
    expect(bridge.isSameOrchestration('coord-1', workerSid1), isTrue);
    expect(bridge.isSameOrchestration('coord-1', 'unrelated-sid'), isFalse);
    expect(bridge.parentSessionIdOf(workerSid1), 'coord-1');
    expect(bridge.worktreeForSession('coord-1', workerSid1)?.branch, 'orch/fe');

    final desc = bridge.workerDescriptor(workerSid1);
    expect(desc, isNotNull);
    expect(desc!.title, '前端');
    expect(desc.cwd, '/tmp/wt-fe');
    expect(desc.parentSessionId, 'coord-1');

    // Worker calling session_new via prepareSpawn must be blocked (coordinator-only).
    await expectLater(
      bridge.prepareSpawn(
        callerSessionId: workerSid1,
        callerCwd: '/tmp/project',
        roleName: '前端',
        filesOwned: const ['lib/ui/other.dart'],
      ),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'coordinator_only',
        ),
      ),
    );

    // Second instance gets "前端-2" and a distinct worktree branch "orch/fe-2" when filesOwned is disjoint.
    final plan2 = await bridge.prepareSpawn(
      callerSessionId: 'coord-1',
      callerCwd: '/tmp/project',
      roleName: '前端',
      filesOwned: const ['lib/ui/register.dart'],
    );
    expect(plan2!.assignedName, '前端-2');
    expect(plan2.worktreeBranch, 'orch/fe-2');

    // Overlapping filesOwned is blocked.
    await expectLater(
      bridge.prepareSpawn(
        callerSessionId: 'coord-1',
        callerCwd: '/tmp/project',
        roleName: '前端',
        filesOwned: const ['lib/ui/'],
      ),
      throwsA(isA<OrchestratorOwnershipConflictException>()),
    );

    // validateMerge blocked before review passed; allowed after passed.
    expect(
      () => bridge.validateMerge(
        callerSessionId: 'coord-1',
        targetSessionId: workerSid1,
        force: false,
      ),
      throwsA(isA<OrchestratorGateException>()),
    );
    runtime.applyReviewUpdates([
      (target: '前端', status: OrchestratorReviewStatus.passed, note: 'LGTM'),
    ]);
    bridge.validateMerge(
      callerSessionId: 'coord-1',
      targetSessionId: workerSid1,
      force: false,
    );
    bridge.onWorkerMerged(
      callerSessionId: 'coord-1',
      targetSessionId: workerSid1,
    );
    expect(runtime.nodeByNameOrSession('前端')!.merged, isTrue);

    // Direct user message in worker records [人工介入] and surfaces in coordinator followUpNote!
    bridge.onUserDirectMessageInWorker(
      workerSessionId: workerSid1,
      text: '按钮改用蓝色主题',
    );
    final coordFollowUp = bridge.followUpNote(
      callerSessionId: workerSid1,
      targetSessionId: 'coord-1',
    );
    expect(coordFollowUp, isNotNull);
    expect(coordFollowUp, contains('[人工介入]'));
    expect(coordFollowUp, contains('按钮改用蓝色主题'));
    expect(coordFollowUp, isNot(contains(workerSid1)));

    // Worker followUpNote reminds about board_write.
    final workerFollowUp = bridge.followUpNote(
      callerSessionId: 'coord-1',
      targetSessionId: workerSid1,
    );
    expect(workerFollowUp, contains('board_write'));
  });

  test('plain sibling conversation in same cwd does not eagerly allocate OrchestratorRuntime or get hijacked by active orchestrator chat', () async {
    var count = 0;
    late final KernelDescriptor desc;
    desc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.bolt_rounded,
      description: 'Fake Claude',
      create: (_) => _BridgeFakeKernel(desc, sessionId: 'sib-sid-${++count}'),
    );
    const project = Project('shared', '/tmp/shared-repo');
    final workspace = Workspace(projects: const [project], kernels: [desc]);
    addTearDown(workspace.dispose);

    // Chat 1 enters Orchestrator v2 mode in `/tmp/shared-repo`.
    final orchThread = workspace.create(project: project);
    final orchSid = orchThread.session.sessionId!;
    final orchRt = orchThread.session.orchestrator;
    orchRt.bindSession(sessionId: orchSid, cwd: project.path);
    orchRt.enterOrchestratorMode();

    // Chat 2 is a separate plain conversation in the EXACT SAME `/tmp/shared-repo`.
    final plainThread = workspace.startAgent(project);
    final plainSid = plainThread.session.sessionId!;
    expect(plainSid, isNot(orchSid));
    expect(plainThread.session.orchestratorOrNull, isNull);

    // Use a real workspace-backed bridge with NO custom runtimeResolver.
    final realBridge = RuntimeOrchestratorSessionBridge(workspace: workspace);

    // Plain conversation must NOT be treated as an orchestrator member, must
    // return null from prepareSpawn, and must NOT eagerly allocate a runtime!
    expect(realBridge.isOrchestratorMember(plainSid), isFalse);
    expect(realBridge.isOrchestratorCoordinator(plainSid), isFalse);
    expect(realBridge.isSameOrchestration(orchSid, plainSid), isFalse);
    final plan = await realBridge.prepareSpawn(
      callerSessionId: plainSid,
      callerCwd: project.path,
    );
    expect(plan, isNull);
    expect(plainThread.session.orchestratorOrNull, isNull);

    // Meanwhile the orchestrator conversation resolves cleanly and enforces gates.
    expect(realBridge.isOrchestratorMember(orchSid), isTrue);
    expect(realBridge.isOrchestratorCoordinator(orchSid), isTrue);
    await expectLater(
      realBridge.prepareSpawn(
        callerSessionId: orchSid,
        callerCwd: project.path,
      ),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'phase_not_running',
        ),
      ),
    );
  });

  test('installSkill writes, updates managed v2 SKILL.md, and respects user edits', () async {
    final tempDir = await Directory.systemTemp.createTemp('orch-skill-test-');
    addTearDown(() => tempDir.delete(recursive: true));

    await OrchestratorTools.installSkill(configDir: tempDir.path);
    final skillFile = File(
      p.join(tempDir.path, 'skills', OrchestratorSkill.name, 'SKILL.md'),
    );
    expect(skillFile.existsSync(), isTrue);
    final initial = await skillFile.readAsString();
    expect(initial, contains(OrchestratorSkill.marker));
    expect(initial, contains('board_write'));
    expect(initial, contains('orchestrator_mark'));
    expect(initial, contains('`count`'));
    expect(initial, isNot(contains('count_policy')));

    // Stale managed file gets refreshed.
    await skillFile.writeAsString('${OrchestratorSkill.marker}\nold content');
    await OrchestratorTools.installSkill(configDir: tempDir.path);
    expect(await skillFile.readAsString(), initial);

    // File with marker removed is preserved untouched.
    const custom = '# My Custom Orchestrator Skill\nDo not overwrite.';
    await skillFile.writeAsString(custom);
    await OrchestratorTools.installSkill(configDir: tempDir.path);
    expect(await skillFile.readAsString(), custom);
  });
}
