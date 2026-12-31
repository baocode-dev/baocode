import 'dart:async';
import 'dart:convert';

import 'package:baocode/chat/chat_models.dart' show ToolKind;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_skill.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart'
    show
        OrchestratorAgentModels,
        OrchestratorModelEntry,
        OrchestratorSessionBridge;
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _StubHost extends NoopOrchestratorHostDelegate {
  _StubHost({super.defaults, super.models, super.probes});

  final List<String> paused = [];
  final List<({String member, String? text})> resumed = [];
  final List<String> stopped = [];
  int coordinatorPauses = 0;
  final List<String?> coordinatorResumes = [];

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    paused.add(member.name);
  }

  @override
  Future<void> pauseCoordinator() async {
    coordinatorPauses++;
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    resumed.add((member: member.name, text: text));
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    coordinatorResumes.add(text);
  }

  @override
  Future<void> stopMember(OrchestratorMemberView member) async {
    stopped.add(member.name);
  }
}

void main() {
  setUp(() {
    OrchestratorRuntimeRegistry.clear();
  });

  tearDown(() {
    OrchestratorTools.unregister();
    OrchestratorRuntimeRegistry.clear();
  });

  test('exposes exact 3 slim MCP tools: board_post (ToolKind.message), board_read, orchestrator_control', () {
    expect(OrchestratorTools.names, [
      'board_post',
      'board_read',
      'orchestrator_control',
    ]);
    final tools = {for (final t in OrchestratorTools.buildTools()) t.name: t};
    expect(tools.keys.toList(), OrchestratorTools.names);
    expect(tools['board_post']!.kind, ToolKind.message);
    expect(tools['board_read']!.kind, ToolKind.read);
  });

  test('board_post, board_read, and orchestrator_control end-to-end', () async {
    final host = _StubHost(
      defaults: (agentId: 'codex', modelId: 'gpt-5.4-codex', effort: 'high'),
      probes: const {
        '后端': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
      },
    );
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-1',
      cwd: '/repo',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    final tools = {
      for (final t in OrchestratorTools.buildTools(
        runtimeResolver: (_) => runtime,
      ))
        t.name: t,
    };

    const coordCall = ClaudeSdkCall(cwd: '/repo', sessionId: 'coord-1');
    const workerCall = ClaudeSdkCall(cwd: '/repo', sessionId: 'worker-be');

    // 1. Coordinator sets board title.
    final titleRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'title',
        'title': 'Core Bus',
      }, coordCall) as String,
    ) as Map;
    expect(titleRes['ok'], isTrue);
    expect(runtime.snapshot.title, 'Core Bus');

    await runtime.recordSpawn(
      name: '后端',
      sessionId: 'worker-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      effort: 'high',
      filesOwned: const ['lib/api/'],
      brief: 'Implement endpoint',
    );

    // 2. Worker cannot call orchestrator_control.
    await expectLater(
      () => tools['orchestrator_control']!.run({
        'action': 'kill',
        'session': '后端',
      }, workerCall),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'coordinator_only',
        ),
      ),
    );

    // 3. Coordinator pauses & resumes worker with steering prompt.
    final pauseRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'pause',
        'session': '后端',
        'reason': 'hold',
      }, coordCall) as String,
    ) as Map;
    expect(pauseRes['paused'], isTrue);
    expect(host.paused, ['后端']);
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isTrue);

    final resumeRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'resume',
        'session': '后端',
        'text': 'add error handling too',
      }, coordCall) as String,
    ) as Map;
    expect(resumeRes['paused'], isFalse);
    expect(host.resumed.single.text, 'add error handling too');
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isFalse);

    // 4. Coordinator switches worker model.
    final modelRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'model',
        'session': '后端',
        'agent': 'claude-code',
        'model': 'claude-opus-4-6',
        'effort': 'max',
      }, coordCall) as String,
    ) as Map;
    expect(modelRes['model'], 'claude-opus-4-6');
    expect(
      runtime.snapshot.memberByNameOrSession('后端')!.model,
      'claude-opus-4-6',
    );

    // 5. Worker posts [done] to board; coordinator reads board & status.
    final postRes = jsonDecode(
      await tools['board_post']!.run({
        'text': '@指挥官 [done] endpoint ready',
      }, workerCall) as String,
    ) as Map;
    expect(postRes['from'], '后端');
    expect(postRes['isDone'], isTrue);
    expect(postRes['mentions'], ['指挥官']);

    final readFeed =
        await tools['board_read']!.run({'since': 0}, coordCall) as String;
    expect(readFeed, contains('endpoint ready'));

    final statusOut =
        await tools['board_read']!.run({'status': true}, coordCall) as String;
    expect(statusOut, contains('Core Bus'));
    expect(statusOut, contains('后端'));

    // 6. Coordinator kills worker.
    final killRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'kill',
        'session': '后端',
      }, coordCall) as String,
    ) as Map;
    expect(killRes['status'], 'killed');
    expect(host.stopped, ['后端']);
    expect(
      runtime.snapshot.memberByNameOrSession('后端')!.status,
      OrchestratorLiveStatus.killed,
    );
  });

  test('RuntimeOrchestratorSessionBridge inherits coordinator defaults, suppresses auto-report, enforces files_owned, and clears pause on user direct msg', () async {
    final host = _StubHost(
      defaults: (agentId: 'codex', modelId: 'gpt-5.4-codex', effort: 'high'),
    );
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-1',
      cwd: '/repo',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    final bridge = RuntimeOrchestratorSessionBridge(
      runtimeResolver: (sid, cwd) =>
          (sid == 'coord-1' || sid == 'w-1' || sid == 'w-2' || cwd == '/repo')
          ? runtime
          : null,
    );

    // Inherit defaults when agent/model/effort omitted; worktree stays null by default!
    final plan = await bridge.prepareSpawn(
      callerSessionId: 'coord-1',
      callerCwd: '/repo',
      requestedName: '后端',
      brief: 'Write API',
      filesOwned: const ['lib/api/'],
      fork: true,
    );
    expect(plan, isNotNull);
    expect(plan!.assignedName, '后端');
    expect(plan.agentId, 'codex');
    expect(plan.model, 'gpt-5.4-codex');
    expect(plan.effort, 'high');
    expect(plan.worktreeBranch, isNull);
    expect(plan.fork, isTrue);
    expect(plan.workerSystemNote, contains(orchestratorInternalSessionMarker));
    expect(plan.workerSystemNote, contains('board_post'));
    expect(plan.workerSystemNote, contains('[done]'));

    // While plan holds its in-flight reservation, another overlapping spawn is blocked.
    await expectLater(
      () => bridge.prepareSpawn(
        callerSessionId: 'coord-1',
        callerCwd: '/repo',
        requestedName: '后端',
        filesOwned: const ['lib/api/routes.dart'],
      ),
      throwsA(isA<OrchestratorOwnershipConflictException>()),
    );
    // Release the test-only plan reservation before invoking recordSpawn directly.
    bridge.releaseSpawn(plan);

    await runtime.recordSpawn(
      name: '后端',
      sessionId: 'w-1',
      agent: plan.agentId,
      model: plan.model!,
      effort: plan.effort!,
      filesOwned: plan.filesOwned,
      brief: plan.brief,
    );
    await runtime.recordSpawn(
      name: '前端',
      sessionId: 'w-2',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      filesOwned: const ['lib/ui/'],
      brief: 'Write UI',
    );

    expect(bridge.shouldSuppressAutoReport('coord-1', 'w-1'), isTrue);
    expect(bridge.shouldSuppressAutoReport('w-1', 'w-2'), isTrue);
    expect(bridge.shouldSuppressAutoReport('other-a', 'other-b'), isFalse);
    expect(bridge.isOrchestratorActiveInCwd('/repo'), isTrue);
    expect(bridge.displayNameForSession('coord-1', 'w-1'), '后端');
    expect(bridge.resolveMemberSessionId('coord-1', '后端'), 'w-1');

    // Runtime edit boundary check via bridge.
    expect(
      bridge.validateFileEdit(
        workerSessionId: 'w-2',
        filePath: '/repo/lib/api/handler.dart',
      ),
      contains('后端'),
    );

    // Pause w-1 then simulate user direct message -> clears pause automatically.
    await runtime.pauseMember('后端');
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isTrue);
    bridge.onUserDirectMessageInWorker(
      workerSessionId: 'w-1',
      text: 'keep going',
    );
    await Future<void>.delayed(Duration.zero);
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isFalse);

    // Merge recording.
    await bridge.onWorkerMerged(
      callerSessionId: 'coord-1',
      targetSessionId: 'w-1',
      branch: 'orch/be',
    );
    expect(runtime.snapshot.memberByNameOrSession('后端')!.merged, isTrue);
  });

  test('prepareSpawn infers cross-adapter agentId when model is explicit without agent, while preserving explicit agent scoping on collisions', () async {
    const catalog = [
      OrchestratorAgentModels(
        agentId: 'claude-code',
        agentLabel: 'Claude Code',
        models: [
          OrchestratorModelEntry(
            id: 'claude-opus-4-6',
            label: 'Claude Opus 4.6',
          ),
          OrchestratorModelEntry(
            id: '@provider/gpt-6.3-astra',
            label: 'GPT 6.3 Astra',
          ),
        ],
      ),
      OrchestratorAgentModels(
        agentId: 'codex',
        agentLabel: 'Codex',
        source: 'plugin',
        models: [
          OrchestratorModelEntry(id: 'gpt-5.4-codex', label: 'GPT 5.4 Codex'),
          OrchestratorModelEntry(id: 'gpt-6.3-astra', label: 'GPT 6.3 Astra'),
        ],
      ),
      OrchestratorAgentModels(
        agentId: 'antigravity',
        agentLabel: 'Antigravity',
        source: 'plugin',
        models: [
          OrchestratorModelEntry(id: 'gemini-4-neon', label: 'Gemini 4 Neon'),
        ],
      ),
    ];

    // Case 1: Codex coordinator spawns a Claude model without passing `agent`.
    final codexRt = OrchestratorRuntime(
      host: _StubHost(
        defaults: (agentId: 'codex', modelId: 'gpt-5.4-codex', effort: 'high'),
        models: catalog,
      ),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-codex',
      cwd: '/repo',
    );
    addTearDown(codexRt.dispose);
    codexRt.enter();
    final codexBridge = RuntimeOrchestratorSessionBridge(
      runtimeResolver: (_, _) => codexRt,
    );
    final claudePlan = await codexBridge.prepareSpawn(
      callerSessionId: 'coord-codex',
      callerCwd: '/repo',
      requestedName: '审查',
      requestedModel: 'claude-opus-4-6',
    );
    expect(claudePlan!.agentId, 'claude-code');
    expect(claudePlan.model, 'claude-opus-4-6');
    expect(claudePlan.effort, isNull); // don't carry codex effort onto claude

    // Case 2: Claude coordinator spawns bare plugin models from session_models without `agent`.
    final claudeRt = OrchestratorRuntime(
      host: _StubHost(
        defaults: (
          agentId: 'claude-code',
          modelId: 'claude-opus-4-6',
          effort: 'max',
        ),
        models: catalog,
      ),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-claude',
      cwd: '/repo',
    );
    addTearDown(claudeRt.dispose);
    claudeRt.enter();
    final claudeBridge = RuntimeOrchestratorSessionBridge(
      runtimeResolver: (_, _) => claudeRt,
    );

    final codexPlan = await claudeBridge.prepareSpawn(
      callerSessionId: 'coord-claude',
      callerCwd: '/repo',
      requestedName: '后端',
      requestedModel: 'gpt-5.4-codex',
    );
    expect(codexPlan!.agentId, 'codex');
    expect(codexPlan.model, 'gpt-5.4-codex');

    final agyPlan = await claudeBridge.prepareSpawn(
      callerSessionId: 'coord-claude',
      callerCwd: '/repo',
      requestedName: '分析',
      requestedModel: 'gemini-4-neon',
    );
    expect(agyPlan!.agentId, 'antigravity');
    expect(agyPlan.model, 'gemini-4-neon');

    // Case 3: Same-name collision (`gpt-6.3-astra` in both @provider and codex):
    // omitting `agent` prefers coordinator's agent (`claude-code`), while
    // explicit `agent: 'codex'` strictly keeps `codex`.
    final preferredPlan = await claudeBridge.prepareSpawn(
      callerSessionId: 'coord-claude',
      callerCwd: '/repo',
      requestedName: '甲',
      requestedModel: 'gpt-6.3-astra',
    );
    expect(preferredPlan!.agentId, 'claude-code');

    final explicitPluginPlan = await claudeBridge.prepareSpawn(
      callerSessionId: 'coord-claude',
      callerCwd: '/repo',
      requestedName: '乙',
      requestedAgent: 'codex',
      requestedModel: 'gpt-6.3-astra',
    );
    expect(explicitPluginPlan!.agentId, 'codex');
    expect(explicitPluginPlan.model, 'gpt-6.3-astra');
  });

  test('orchestrator_control requires explicit session for pause/resume, supports "workers", and board_post/board_read expose delivery + filters', () async {
    final host = _StubHost(
      defaults: (
        agentId: 'claude-code',
        modelId: 'claude-opus-4-6',
        effort: 'high',
      ),
      probes: const {
        '后端': OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        '前端': OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      },
    );
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-1',
      cwd: '/repo',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    await runtime.recordSpawn(
      name: '后端',
      sessionId: 'w-be',
      agent: 'codex',
      model: 'gpt-5.4-codex',
      brief: 'API work',
    );
    await runtime.recordSpawn(
      name: '前端',
      sessionId: 'w-fe',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'UI work',
    );
    await runtime.recordSpawn(
      name: '废弃',
      sessionId: 'w-dead',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Old work',
    );
    await runtime.recordKill('废弃');

    final tools = {
      for (final t in OrchestratorTools.buildTools(
        runtimeResolver: (_) => runtime,
      ))
        t.name: t,
    };
    const coordCall = ClaudeSdkCall(cwd: '/repo', sessionId: 'coord-1');
    const feCall = ClaudeSdkCall(cwd: '/repo', sessionId: 'w-fe');

    // Missing session on pause/resume MUST throw an actionable error listing valid values.
    await expectLater(
      () => tools['orchestrator_control']!.run({'action': 'pause'}, coordCall),
      throwsA(
        isA<ArgumentError>().having(
          (e) => e.message.toString(),
          'message',
          allOf(contains('workers'), contains('指挥官'), contains('all')),
        ),
      ),
    );
    await expectLater(
      () => tools['orchestrator_control']!.run({'action': 'resume'}, coordCall),
      throwsA(
        isA<ArgumentError>().having(
          (e) => e.message.toString(),
          'message',
          allOf(contains('workers'), contains('指挥官'), contains('all')),
        ),
      ),
    );

    // Pause ONLY workers via session="workers" -> never touches coordinator!
    final pauseWorkersRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'pause',
        'session': 'workers',
        'reason': 'sync',
      }, coordCall) as String,
    ) as Map;
    expect(pauseWorkersRes['ok'], isTrue);
    expect(pauseWorkersRes['target'], 'workers');
    expect(pauseWorkersRes['paused'], ['后端', '前端']);
    expect(host.coordinatorPauses, 0);
    expect(runtime.snapshot.coordinatorPaused, isFalse);

    // Resume ONLY frontend individually, then resume "workers" -> resumes ONLY still-paused 后端.
    await tools['orchestrator_control']!.run({
      'action': 'resume',
      'session': '前端',
    }, coordCall);
    host.resumed.clear();
    final resumeWorkersRes = jsonDecode(
      await tools['orchestrator_control']!.run({
        'action': 'resume',
        'session': 'workers',
        'text': 'finish api',
      }, coordCall) as String,
    ) as Map;
    expect(resumeWorkersRes['resumed'], ['后端']);
    expect(host.coordinatorResumes, isEmpty);

    // Pause 前端 again so board_post can exercise every delivery bucket.
    await tools['orchestrator_control']!.run({
      'action': 'pause',
      'session': '前端',
    }, coordCall);

    final deliveryRes = jsonDecode(
      await tools['board_post']!.run({
        'text': 'Ignore `@all` in code; ping @后端 @前端 @废弃 @unknown_peer',
      }, coordCall) as String,
    ) as Map;
    expect(deliveryRes['isAll'], isFalse);
    expect(deliveryRes['woken'], isEmpty);
    expect(deliveryRes['deferred'], ['后端']); // working -> deferred
    expect(deliveryRes['skipped_paused'], ['前端']);
    expect(deliveryRes['skipped_killed'], ['废弃']);
    expect(deliveryRes['unknown_mentions'], ['unknown_peer']);

    // board_read tool supports mine_only, unread_only, and coordinator row in status: true.
    final statusOut =
        await tools['board_read']!.run({'status': true}, feCall) as String;
    expect(statusOut, contains('指挥官 | coordinator'));
    expect(statusOut, contains('前端 | worker'));

    final mineOut =
        await tools['board_read']!.run({'mine_only': true}, feCall) as String;
    expect(mineOut, contains('UI work'));
    expect(mineOut, isNot(contains('API work')));

    final unreadOut =
        await tools['board_read']!.run({'unread_only': true}, feCall) as String;
    expect(unreadOut, contains('No new messages'));
  });

  test(
    'OrchestratorSkill documents v3 board tools with zero legacy concepts',
    () {
      final skill = OrchestratorSkill.text();
      for (final expected in [
        'board_post',
        'board_read',
        'orchestrator_control',
        'session_new',
        'session_models',
        'session_merge',
        'pause',
        'resume',
        '"workers"',
        'mine_only',
        'unread_only',
        'END your turn',
      ]) {
        expect(skill, contains(expected));
        expect(OrchestratorSkill.serverInstructions, contains(expected));
      }
      for (final forbidden in [
        '.scheduler',
        'board_write',
        'orchestrator_mark',
        'review_gate',
        'drafting',
      ]) {
        expect(skill, isNot(contains(forbidden)));
        expect(
          OrchestratorSkill.serverInstructions,
          isNot(contains(forbidden)),
        );
      }
    },
  );

  test('RuntimeOrchestratorSessionBridge.displayNameForSession scopes non-null '
      'callers strictly to their own orchestration while keeping null fallback '
      'for UI links', () async {
    final runtimeA = OrchestratorRuntime(
      host: _StubHost(),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-a',
      cwd: '/repo-a',
    );
    final runtimeB = OrchestratorRuntime(
      host: _StubHost(),
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-b',
      cwd: '/repo-b',
    );
    addTearDown(() {
      runtimeA.dispose();
      runtimeB.dispose();
    });
    runtimeA.enter();
    runtimeB.enter();

    await runtimeA.recordSpawn(
      name: 'worker-a',
      sessionId: 'w-a',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Slice A',
    );
    await runtimeB.recordSpawn(
      name: 'worker-b',
      sessionId: 'w-b',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      brief: 'Slice B',
    );

    final bridge = RuntimeOrchestratorSessionBridge(
      runtimeResolver: (sid, cwd) => switch (sid) {
        'coord-a' || 'w-a' => runtimeA,
        'coord-b' || 'w-b' => runtimeB,
        _ => null,
      },
    );

    // External callers must never receive orchestrator role names.
    expect(bridge.displayNameForSession('external-session', 'coord-a'), isNull);
    expect(bridge.displayNameForSession('external-session', 'w-a'), isNull);
    expect(bridge.displayNameForSession('', 'coord-a'), isNull);
    expect(bridge.displayNameForSession('', 'w-a'), isNull);

    // Cross-orchestration callers must not see the other orchestration's names.
    expect(bridge.displayNameForSession('coord-a', 'coord-b'), isNull);
    expect(bridge.displayNameForSession('coord-a', 'w-b'), isNull);
    expect(bridge.displayNameForSession('w-a', 'coord-b'), isNull);

    // Same-orchestration callers keep short names in both directions.
    expect(bridge.displayNameForSession('coord-a', 'w-a'), 'worker-a');
    expect(
      bridge.displayNameForSession('w-a', 'coord-a'),
      orchestratorCoordinatorName,
    );
    expect(bridge.displayNameForSession('coord-b', 'w-b'), 'worker-b');
    expect(
      bridge.displayNameForSession('w-b', 'coord-b'),
      orchestratorCoordinatorName,
    );

    // Null caller retains target fallback for UI label lookups (WorkspaceSessionLinks.titleOf).
    expect(bridge.displayNameForSession(null, 'w-a'), 'worker-a');
    expect(
      bridge.displayNameForSession(null, 'coord-a'),
      orchestratorCoordinatorName,
    );
  });

  test(
    'closing and exiting orchestration releases coordinator and cwd scope '
    'while keeping board_read history and permanent worker boundaries',
    () async {
      var workerStreaming = false;
      final runtime = OrchestratorRuntime(
        host: _MutableProbeHost(
          probe: (name) => OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: name == 'worker-a' && workerStreaming,
          ),
        ),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: 'coord-1875',
        cwd: '/repo-1875',
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      runtime.enter();

      await runtime.recordSpawn(
        name: 'worker-a',
        sessionId: 'w-1875',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        filesOwned: const ['lib/locked/'],
        brief: 'Fix bug',
      );
      await runtime.postMessageWithDelivery(
        from: 'worker-a',
        text: '@指挥官 [done] finished slice',
      );

      final bridge = RuntimeOrchestratorSessionBridge();
      final tools = {for (final t in OrchestratorTools.buildTools()) t.name: t};
      const coordCall = ClaudeSdkCall(
        cwd: '/repo-1875',
        sessionId: 'coord-1875',
      );

      // Active while enabled.
      expect(runtime.isScopeActive, isTrue);
      expect(runtime.isClosed, isFalse);
      expect(bridge.isOrchestratorMember('coord-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('coord-1875'), isTrue);
      expect(bridge.isOrchestratorActiveInCwd('/repo-1875'), isTrue);
      expect(
        bridge.shouldSuppressAutoReport('coord-1875', 'external-1'),
        isTrue,
      );
      expect(bridge.isOrchestratorMember('w-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('w-1875'), isFalse);

      // 1. Coordinator posts [done] (closes board) and exits with no running workers.
      await runtime.postMessageWithDelivery(
        from: orchestratorCoordinatorName,
        text: '[done] all complete',
      );
      expect(runtime.isClosed, isTrue);
      expect(runtime.hasActivity, isTrue);
      runtime.exit();

      expect(runtime.isScopeActive, isFalse);
      expect(
        OrchestratorRuntimeRegistry.isCoordinatorSession('coord-1875'),
        isFalse,
      );
      expect(OrchestratorRuntimeRegistry.hasActiveInCwd('/repo-1875'), isFalse);
      expect(bridge.isOrchestratorMember('coord-1875'), isFalse);
      expect(bridge.isOrchestratorCoordinator('coord-1875'), isFalse);
      expect(bridge.isOrchestratorActiveInCwd('/repo-1875'), isFalse);
      expect(
        bridge.shouldSuppressAutoReport('coord-1875', 'external-1'),
        isFalse,
      );
      expect(
        bridge.validateFileEdit(
          workerSessionId: 'w-1875',
          filePath: '/repo-1875/lib/locked/a.dart',
        ),
        isNull,
      );

      // Worker identity & isolation remain permanent regardless of coordinator exit.
      expect(bridge.isOrchestratorMember('w-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('w-1875'), isFalse);
      expect(bridge.shouldSuppressAutoReport('coord-1875', 'w-1875'), isTrue);

      // board_read still returns historical events after exit.
      final history =
          await tools['board_read']!.run({'since': 0}, coordCall) as String;
      expect(history, contains('finished slice'));
      expect(history, contains('all complete'));

      // 2. Re-enter restores isolation immediately.
      runtime.enter();
      expect(runtime.isScopeActive, isTrue);
      expect(bridge.isOrchestratorMember('coord-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('coord-1875'), isTrue);
      expect(bridge.isOrchestratorActiveInCwd('/repo-1875'), isTrue);

      // 3. Exit while a worker is still streaming keeps isolation until idle.
      workerStreaming = true;
      runtime.notifyLiveChanged();
      runtime.exit();
      expect(runtime.runningMemberCount, 1);
      expect(runtime.isScopeActive, isTrue);
      expect(bridge.isOrchestratorMember('coord-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('coord-1875'), isTrue);
      expect(bridge.isOrchestratorActiveInCwd('/repo-1875'), isTrue);

      // Once the worker stops streaming (without needing a [done] close event),
      // isolation releases immediately.
      workerStreaming = false;
      runtime.notifyLiveChanged();
      expect(runtime.runningMemberCount, 0);
      expect(runtime.isScopeActive, isFalse);
      expect(bridge.isOrchestratorMember('coord-1875'), isFalse);
      expect(bridge.isOrchestratorCoordinator('coord-1875'), isFalse);
      expect(bridge.isOrchestratorActiveInCwd('/repo-1875'), isFalse);
      expect(bridge.isOrchestratorMember('w-1875'), isTrue);
      expect(bridge.isOrchestratorCoordinator('w-1875'), isFalse);
    },
  );

  test(
    'exit without [done] releases isolation immediately when no worker runs',
    () async {
      final runtime = OrchestratorRuntime(
        host: _StubHost(),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: 'coord-no-done',
        cwd: '/repo-no-done',
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      runtime.enter();
      await runtime.recordSpawn(
        name: 'helper',
        sessionId: 'w-no-done',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'One-shot check',
      );
      final bridge = RuntimeOrchestratorSessionBridge();

      expect(runtime.isClosed, isFalse);
      expect(bridge.isOrchestratorMember('coord-no-done'), isTrue);

      runtime.exit();
      expect(runtime.isClosed, isFalse);
      expect(runtime.hasActivity, isTrue);
      expect(runtime.isScopeActive, isFalse);
      expect(bridge.isOrchestratorMember('coord-no-done'), isFalse);
      expect(bridge.isOrchestratorCoordinator('coord-no-done'), isFalse);
      expect(bridge.isOrchestratorActiveInCwd('/repo-no-done'), isFalse);
      expect(
        bridge.shouldSuppressAutoReport('coord-no-done', 'ext-1'),
        isFalse,
      );
      expect(bridge.isOrchestratorMember('w-no-done'), isTrue);
      expect(bridge.isOrchestratorCoordinator('w-no-done'), isFalse);
    },
  );

  test(
    'after exit, adopted session cannot call orchestrator_control, board_post, '
    'or board_read, and orchestrator_control enforces positive coordinator check',
    () async {
      final runtime = OrchestratorRuntime(
        host: _StubHost(),
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: 'coord-adopt-sec',
        cwd: '/repo-sec',
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      runtime.enter();
      await runtime.recordSpawn(
        name: 'User-Chat',
        sessionId: 'new-adopted-sec',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'Adopted ordinary chat',
        adopted: true,
      );
      runtime.updateMemberSessionId('User-Chat', 'uuid-adopted-sec');
      await runtime.flushPendingWrites();

      final tools = {
        for (final t in OrchestratorTools.buildTools(
          runtimeResolver: (_) => runtime,
        ))
          t.name: t,
      };
      const coordCall = ClaudeSdkCall(
        cwd: '/repo-sec',
        sessionId: 'coord-adopt-sec',
      );
      const adoptedCall = ClaudeSdkCall(
        cwd: '/repo-sec',
        sessionId: 'uuid-adopted-sec',
      );
      const adoptedSyntheticCall = ClaudeSdkCall(
        cwd: '/repo-sec',
        sessionId: 'new-adopted-sec',
      );
      const unknownCall = ClaudeSdkCall(
        cwd: '/repo-sec',
        sessionId: 'unrelated-sid',
      );
      const emptyCall = ClaudeSdkCall(cwd: '/repo-sec');

      // While active, mismatched/missing sessionId cannot call orchestrator_control.
      for (final badCall in [adoptedCall, unknownCall, emptyCall]) {
        await expectLater(
          () => tools['orchestrator_control']!.run({
            'action': 'title',
            'title': 'Hijack',
          }, badCall),
          throwsA(
            isA<OrchestratorGateException>().having(
              (e) => e.code,
              'code',
              'coordinator_only',
            ),
          ),
        );
      }

      // Exit orchestrator mode.
      runtime.exit();
      expect(runtime.isScopeActive, isFalse);

      // Coordinator itself is also blocked from orchestrator_control once inactive.
      await expectLater(
        () => tools['orchestrator_control']!.run({
          'action': 'title',
          'title': 'After Exit',
        }, coordCall),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'coordinator_only',
          ),
        ),
      );

      // Former adopted session (both upgraded UUID and historical synthetic ID)
      // MUST be blocked from orchestrator_control, board_post, and board_read.
      for (final call in [adoptedCall, adoptedSyntheticCall]) {
        await expectLater(
          () => tools['orchestrator_control']!.run({
            'action': 'title',
            'title': 'Adopted Hijack',
          }, call),
          throwsA(
            isA<OrchestratorGateException>().having(
              (e) => e.code,
              'code',
              'coordinator_only',
            ),
          ),
        );
        await expectLater(
          () => tools['board_post']!.run({'text': 'leak post'}, call),
          throwsA(
            isA<OrchestratorGateException>().having(
              (e) => e.code,
              'code',
              'no_orchestrator_runtime',
            ),
          ),
        );
        await expectLater(
          () => tools['board_read']!.run({}, call),
          throwsA(
            isA<OrchestratorGateException>().having(
              (e) => e.code,
              'code',
              'no_orchestrator_runtime',
            ),
          ),
        );
      }

      // Coordinator may still read board history after exit.
      final coordRead = await tools['board_read']!.run({}, coordCall) as String;
      expect(coordRead, isNotEmpty);
    },
  );

  test('RuntimeOrchestratorSessionBridge exposes validateOwnershipClaim and '
      'rateLimitSuggestionFor reusing orchestrator logic', () async {
    final host = _StubHost(
      models: const [
        OrchestratorAgentModels(
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          models: [
            OrchestratorModelEntry(
              id: '@provider-a/claude-sonnet',
              label: 'Claude Sonnet',
            ),
          ],
        ),
        OrchestratorAgentModels(
          agentId: 'codex',
          agentLabel: 'Codex',
          source: 'plugin',
          models: [
            OrchestratorModelEntry(
              id: '@plugin:codex/gpt-5.4-codex',
              label: 'GPT-5.4 Codex',
            ),
          ],
        ),
      ],
    );
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-foundation',
      cwd: '/repo-foundation',
    );
    addTearDown(() {
      runtime.dispose();
      OrchestratorRuntimeRegistry.clear();
    });
    runtime.enter();
    await runtime.recordSpawn(
      name: '后端',
      sessionId: 'w-foundation-be',
      agent: 'claude-code',
      model: '@provider-a/claude-sonnet',
      filesOwned: const ['lib/server/'],
      brief: 'API slice',
    );
    final bridge = RuntimeOrchestratorSessionBridge();

    // Overlapping claim/edit in the same repo is blocked.
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/repo-foundation',
        filesOwned: const ['lib/server/routes.dart'],
      ),
      allOf(contains('后端'), contains('lib/server/')),
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/repo-foundation',
        filesOwned: const ['/repo-foundation/lib/server/routes.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('后端')),
    );
    // Cross-dir and subdir absolute path edits MUST NOT bypass orchestrator lock.
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/other-repo',
        filesOwned: const ['/repo-foundation/lib/server/routes.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('后端')),
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/repo-foundation/packages/app',
        filesOwned: const ['/repo-foundation/lib/server/routes.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('后端')),
    );
    // Relative path from inside locked subdir resolves against member root.
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/repo-foundation/lib/server',
        filesOwned: const ['routes.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('后端')),
    );
    // Disjoint path or different repo/worktree is allowed.
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/repo-foundation',
        filesOwned: const ['lib/ui/button.dart'],
      ),
      isNull,
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/other-repo',
        filesOwned: const ['lib/server/routes.dart'],
      ),
      isNull,
    );

    // Rate-limit suggestion picks a distinct upstream in directly callable format.
    expect(
      bridge.rateLimitSuggestionFor(
        'HTTP 429 rate limit exceeded',
        failedAgentId: 'claude-code',
        failedModel: '@provider-a/claude-sonnet',
        callerSessionId: 'coord-foundation',
      ),
      'agent: "codex", model: "gpt-5.4-codex" (via session_send or session_new)',
    );
    // Plugin model failure does not recommend the same failed plugin model back.
    expect(
      bridge.rateLimitSuggestionFor(
        'HTTP 429 rate limit exceeded',
        failedAgentId: 'claude-code',
        failedModel: '@plugin:codex/gpt-5.4-codex',
        callerSessionId: 'coord-foundation',
      ),
      'agent: "claude-code", model: "@provider-a/claude-sonnet" (via session_new)',
    );
    expect(
      bridge.rateLimitSuggestionFor(
        'syntax error on line 429',
        failedAgentId: 'claude-code',
        failedModel: '@provider-a/claude-sonnet',
        callerSessionId: 'coord-foundation',
      ),
      isNull,
    );

    // Out-of-root absolute files_owned is intercepted in both
    // OrchestratorRuntime.validateFileEdit and validateOwnershipClaim.
    await runtime.recordSpawn(
      name: '外域',
      sessionId: 'w-foundation-ext',
      agent: 'claude-code',
      model: '@provider-a/claude-sonnet',
      filesOwned: const ['/shared-outside/secret/**'],
      brief: 'outside slice',
    );
    expect(
      runtime.validateFileEdit(
        workerSessionId: 'w-foundation-be',
        filePath: '/shared-outside/secret/config.yaml',
      ),
      allOf(contains('Blocked edit'), contains('外域')),
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/another-repo',
        filesOwned: const ['/shared-outside/secret/config.yaml'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('外域')),
    );

    // Base OrchestratorSessionBridge.resolveModelOption honors
    // parsePluginGroupId and falls back to pluginDefaultModelId.
    final baseBridge = _BaseBridgeForTest();
    const codexGroup = KernelOptionGroup('plugin:codex', 'Codex');
    final options = [
      const KernelOption(
        '@plugin:codex/default',
        'Codex Default',
        Icons.code,
        '',
        group: codexGroup,
      ),
      const KernelOption(
        '@plugin:codex/gpt-5.4-codex',
        'GPT-5.4 Codex',
        Icons.code,
        '',
        group: codexGroup,
      ),
    ];
    expect(
      baseBridge
          .resolveModelOption(options, agentId: 'codex', modelId: null)
          ?.id,
      '@plugin:codex/default',
    );
    expect(
      baseBridge
          .resolveModelOption(
            options,
            agentId: 'codex',
            modelId: 'nonexistent-model',
          )
          ?.id,
      '@plugin:codex/default',
    );
    expect(
      baseBridge
          .resolveModelOption(
            options,
            agentId: 'codex',
            modelId: 'gpt-5.4-codex',
          )
          ?.id,
      '@plugin:codex/gpt-5.4-codex',
    );
  });

  test('Issue #1941: onWorkerSpawned persists cross-local & cross-SSH '
      'projectPath, workerDescriptor resolves cwd with legacy fallback, and '
      'files_owned locks isolate per worker root', () async {
    final storage = MemoryOrchestratorBoardStorage();
    final store = OrchestratorBoardStore(storage: storage);

    late KernelDescriptor fakeDesc;
    var seq = 0;
    fakeDesc = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.bolt_rounded,
      description: '',
      create: (context) => _NoopTestKernel(
        fakeDesc,
        sessionId: context.resume?.id ?? 'w-sess-${++seq}',
      ),
    );

    const coordProj = Project('coord', '/coord-repo');
    const localProj = Project('other-local', '/other-local-repo');
    final sshProj = Project.at('ssh://user@remote/srv/app');
    final ws = Workspace(
      kernels: [fakeDesc],
      projects: [coordProj, localProj, sshProj],
    );
    addTearDown(ws.dispose);

    final runtime = OrchestratorRuntime(
      host: _StubHost(),
      boardStore: store,
      sessionId: 'coord-1941',
      cwd: '/coord-repo',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    final bridge = RuntimeOrchestratorSessionBridge(workspace: ws);

    // 1. Spawn cross-local worker via prepareSpawn + onWorkerSpawned.
    final localPlan = await bridge.prepareSpawn(
      callerSessionId: 'coord-1941',
      callerCwd: '/coord-repo',
      requestedName: 'local-w',
      brief: 'Work in sibling repo',
      filesOwned: const ['lib/main.dart'],
    );
    final localThread = ws.startAgent(localProj);
    await bridge.onWorkerSpawned(
      callerSessionId: 'coord-1941',
      plan: localPlan!,
      thread: localThread,
    );

    // 2. Spawn cross-SSH worker (no worktree) via prepareSpawn + onWorkerSpawned.
    final sshPlan = await bridge.prepareSpawn(
      callerSessionId: 'coord-1941',
      callerCwd: '/coord-repo',
      requestedName: 'ssh-w',
      brief: 'Work on remote SSH host',
    );
    final sshThread = ws.startAgent(sshProj);
    await bridge.onWorkerSpawned(
      callerSessionId: 'coord-1941',
      plan: sshPlan!,
      thread: sshThread,
    );

    // 3. Spawn cross-SSH worker WITH a bare remote worktree path.
    final sshWtPlan = await bridge.prepareSpawn(
      callerSessionId: 'coord-1941',
      callerCwd: '/coord-repo',
      requestedName: 'ssh-wt',
      brief: 'Remote worktree slice',
      requestedWorktree: 'feat/remote',
    );
    final sshWtThread = ws.startAgent(sshProj);
    await bridge.onWorkerSpawned(
      callerSessionId: 'coord-1941',
      plan: sshWtPlan!,
      thread: sshWtThread,
      worktreePath: '/srv/app-feat-remote',
    );

    // Verify raw board.jsonl lines persisted `projectPath` on spawn events.
    final lines = await storage.readLines('coord-1941');
    final spawnEvents = [
      for (final line in lines)
        if (jsonDecode(line) case final Map<String, Object?> m
            when m['type'] == 'spawn')
          m,
    ];
    expect(
      spawnEvents.firstWhere((e) => e['name'] == 'local-w')['projectPath'],
      '/other-local-repo',
    );
    expect(
      spawnEvents.firstWhere((e) => e['name'] == 'ssh-w')['projectPath'],
      'ssh://user@remote/srv/app',
    );
    expect(
      spawnEvents.firstWhere((e) => e['name'] == 'ssh-wt')['projectPath'],
      'ssh://user@remote/srv/app',
    );

    // Seed a legacy spawn event WITHOUT `projectPath` directly into board.jsonl.
    await storage.appendLine(
      'coord-1941',
      jsonEncode({
        'seq': lines.length + 1,
        'ts': DateTime.utc(2026, 12, 30, 12, 0).toIso8601String(),
        'type': 'spawn',
        'name': 'legacy-w',
        'sessionId': 'w-legacy-1',
        'agent': 'claude-code',
        'model': 'claude-sonnet-4-6',
        'brief': 'Legacy worker without projectPath',
      }),
    );

    // Cold-reload from board.jsonl into a fresh runtime.
    runtime.dispose();
    OrchestratorRuntimeRegistry.clear();
    final reloaded = OrchestratorRuntime(
      host: _StubHost(),
      boardStore: store,
      sessionId: 'coord-1941',
      cwd: '/coord-repo',
    );
    addTearDown(reloaded.dispose);
    await reloaded.loadFromDisk('coord-1941');

    expect(
      reloaded.snapshot.memberByNameOrSession('local-w')!.projectPath,
      '/other-local-repo',
    );
    expect(
      reloaded.snapshot.memberByNameOrSession('ssh-w')!.projectPath,
      'ssh://user@remote/srv/app',
    );
    expect(
      reloaded.snapshot.memberByNameOrSession('legacy-w')!.projectPath,
      isNull,
    );

    // workerDescriptor() returns target projectPath & cwd (no fallback to rt.cwd).
    final localDesc = bridge.workerDescriptor('local-w')!;
    expect(localDesc.adopted, isFalse);
    expect(localDesc.projectPath, '/other-local-repo');
    expect(localDesc.cwd, '/other-local-repo');

    final sshDesc = bridge.workerDescriptor('ssh-w')!;
    expect(sshDesc.adopted, isFalse);
    expect(sshDesc.projectPath, 'ssh://user@remote/srv/app');
    expect(sshDesc.cwd, 'ssh://user@remote/srv/app');

    // Bare remote worktree path is qualified with the SSH host for KernelContext.cwd.
    final sshWtDesc = bridge.workerDescriptor('ssh-wt')!;
    expect(sshWtDesc.projectPath, 'ssh://user@remote/srv/app');
    expect(sshWtDesc.cwd, 'ssh://user@remote/srv/app-feat-remote');

    // Legacy worker without projectPath still falls back cleanly to rt.cwd.
    final legacyDesc = bridge.workerDescriptor('legacy-w')!;
    expect(legacyDesc.projectPath, '/coord-repo');
    expect(legacyDesc.cwd, '/coord-repo');

    // Record an SSH worker with files_owned and a local coord worker to verify
    // cross-project and cross-host files_owned isolation.
    await reloaded.recordSpawn(
      name: 'ssh-locked',
      sessionId: 'w-ssh-locked',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      projectPath: 'ssh://user@remote/srv/app',
      filesOwned: const ['lib/main.dart'],
      brief: 'Remote locked slice',
    );
    await reloaded.recordSpawn(
      name: 'coord-w',
      sessionId: 'w-coord-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      projectPath: '/coord-repo',
      filesOwned: const ['lib/main.dart'],
      brief: 'Coord repo slice',
    );

    // Cross-local lock in /other-local-repo does NOT block /coord-repo claims,
    // DOES block /other-local-repo claims and absolute edits into /other-local-repo.
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/unrelated-repo',
        filesOwned: const ['lib/main.dart'],
      ),
      isNull,
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/other-local-repo',
        filesOwned: const ['lib/main.dart'],
      ),
      contains('local-w'),
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/unrelated-repo',
        filesOwned: const ['/other-local-repo/lib/main.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('local-w')),
    );

    // Cross-SSH lock in ssh://user@remote/srv/app isolates by host + path.
    expect(
      bridge.validateOwnershipClaim(
        cwd: 'ssh://other@host2/srv/app',
        filesOwned: const ['lib/main.dart'],
      ),
      isNull,
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: 'ssh://user@remote/srv/app',
        filesOwned: const ['lib/main.dart'],
      ),
      contains('ssh-locked'),
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: '/coord-repo',
        filesOwned: const ['/srv/app/lib/main.dart'],
        isEditCheck: true,
      ),
      isNull,
    );
    expect(
      bridge.validateOwnershipClaim(
        cwd: 'ssh://user@remote/srv/app',
        filesOwned: const ['/srv/app/lib/main.dart'],
        isEditCheck: true,
      ),
      allOf(contains('Blocked edit'), contains('ssh-locked')),
    );

    // Runtime validateFileEdit isolates cross-project and cross-SSH edits.
    expect(
      reloaded.validateFileEdit(
        workerSessionId: 'w-coord-1',
        filePath: 'lib/main.dart',
      ),
      isNull,
    );
    expect(
      reloaded.validateFileEdit(
        workerSessionId: 'w-coord-1',
        filePath: '/other-local-repo/lib/main.dart',
      ),
      allOf(contains('Blocked edit'), contains('local-w')),
    );
    expect(
      reloaded.validateFileEdit(
        workerSessionId: sshDesc.sessionId,
        filePath: '/srv/app/lib/main.dart',
      ),
      allOf(contains('Blocked edit'), contains('ssh-locked')),
    );
  });

  test('normalizes remote worktreePath and trailing slashes in OrchestratorTools', () async {
    final host = _StubHost();
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-remote-norm',
      cwd: 'ssh://user@devbox/srv/repo/',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    // Legacy member with bare worktreePath (no ssh:// prefix) and adopted member.
    await runtime.recordSpawn(
      name: 'wt-legacy',
      sessionId: '',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      worktreeBranch: 'feat/wt-legacy',
      worktreePath: '/srv/repo-wt-legacy',
      projectPath: 'ssh://user@devbox/srv/repo',
      brief: 'Legacy remote worktree',
    );
    await runtime.recordSpawn(
      name: 'adopted-ssh',
      sessionId: '',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      worktreePath: '/srv/repo-wt-adopted',
      projectPath: 'ssh://user@devbox/srv/repo',
      brief: 'Adopted remote worktree',
      adopted: true,
    );

    final tools = {for (final t in OrchestratorTools.buildTools()) t.name: t};

    // Unbound call with prefixed worktree cwd resolves runtime & author from bare record.
    final posted = jsonDecode(
      await tools['board_post']!.run(
        {'text': 'hello from remote wt'},
        const ClaudeSdkCall(
          cwd: 'ssh://user@devbox/srv/repo-wt-legacy/',
          sessionId: 'unregistered-wt-sid',
        ),
      ) as String,
    ) as Map;
    expect(posted['from'], 'wt-legacy');

    // Exercise _ensureActiveForAdoptedCall directly via runtimeResolver so
    // exited scope blocks the adopted member even with bare recorded worktreePath.
    final boundTools = {
      for (final t in OrchestratorTools.buildTools(
        runtimeResolver: (_) => runtime,
      ))
        t.name: t,
    };
    runtime.exit();
    await expectLater(
      () => boundTools['board_post']!.run(
        {'text': 'should fail'},
        const ClaudeSdkCall(
          cwd: 'ssh://user@devbox/srv/repo-wt-adopted/',
          sessionId: 'unregistered-adopted-sid',
        ),
      ),
      throwsA(
        isA<OrchestratorGateException>()
            .having((e) => e.code, 'code', 'no_orchestrator_runtime')
            .having(
              (e) => e.message,
              'message',
              'This conversation is no longer part of an active orchestration.',
            ),
      ),
    );
  });

  test('exited adopted member without worktreePath does not block non-adopted worker in same projectPath', () async {
    final host = _StubHost();
    final runtime = OrchestratorRuntime(
      host: host,
      boardStore: OrchestratorBoardStore(
        storage: MemoryOrchestratorBoardStorage(),
      ),
      sessionId: 'coord-adopted-null-wt',
      cwd: 'ssh://user@devbox/srv/coord',
    );
    addTearDown(runtime.dispose);
    runtime.enter();

    await runtime.recordSpawn(
      name: 'adopted-cross',
      sessionId: 'adopted-sid-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      projectPath: 'ssh://user@devbox/srv/shared',
      brief: 'Adopted without worktreePath',
      adopted: true,
    );
    await runtime.recordSpawn(
      name: 'worker-cross',
      sessionId: 'worker-sid-1',
      agent: 'claude-code',
      model: 'claude-sonnet-4-6',
      projectPath: 'ssh://user@devbox/srv/shared',
      brief: 'Non-adopted worker in same projectPath',
    );
    runtime.exit();

    final boundTools = {
      for (final t in OrchestratorTools.buildTools(
        runtimeResolver: (_) => runtime,
      ))
        t.name: t,
    };

    // Unbound/other sessionId at shared projectPath must NOT be misclassified
    // as the adopted member whose worktreePath is null.
    final ok = jsonDecode(
      await boundTools['board_post']!.run(
        {'text': 'still allowed'},
        const ClaudeSdkCall(
          cwd: 'ssh://user@devbox/srv/shared',
          sessionId: 'other-worker-sid',
        ),
      ) as String,
    ) as Map;
    expect(ok['seq'], greaterThan(0));
  });
}

class _NoopTestKernel implements AgentKernel {
  _NoopTestKernel(this.descriptor, {required this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast();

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
  void release({bool force = false}) {}

  @override
  Future<void> get stopped => Future<void>.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

class _BaseBridgeForTest extends OrchestratorSessionBridge {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MutableProbeHost extends NoopOrchestratorHostDelegate {
  _MutableProbeHost({required this.probe});

  final OrchestratorLiveProbe Function(String name) probe;

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      probe(name);
}
