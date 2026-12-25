import 'dart:convert';

import 'package:baocode/chat/chat_models.dart' show ToolKind;
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_skill.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart'
    show OrchestratorAgentModels, OrchestratorModelEntry;
import 'package:flutter_test/flutter_test.dart';

class _StubHost extends NoopOrchestratorHostDelegate {
  _StubHost({super.defaults, super.models, super.probes});

  final List<String> paused = [];
  final List<({String member, String? text})> resumed = [];
  final List<String> stopped = [];

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    paused.add(member.name);
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    resumed.add((member: member.name, text: text));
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
    expect(
      OrchestratorTools.names,
      ['board_post', 'board_read', 'orchestrator_control'],
    );
    final tools = {
      for (final t in OrchestratorTools.buildTools()) t.name: t,
    };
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
    final titleRes =
        jsonDecode(
              await tools['orchestrator_control']!.run(
                    {'action': 'title', 'title': 'Core Bus'},
                    coordCall,
                  )
                  as String,
            )
            as Map;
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
      () => tools['orchestrator_control']!.run(
        {'action': 'kill', 'session': '后端'},
        workerCall,
      ),
      throwsA(
        isA<OrchestratorGateException>().having(
          (e) => e.code,
          'code',
          'coordinator_only',
        ),
      ),
    );

    // 3. Coordinator pauses & resumes worker with steering prompt.
    final pauseRes =
        jsonDecode(
              await tools['orchestrator_control']!.run(
                    {'action': 'pause', 'session': '后端', 'reason': 'hold'},
                    coordCall,
                  )
                  as String,
            )
            as Map;
    expect(pauseRes['paused'], isTrue);
    expect(host.paused, ['后端']);
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isTrue);

    final resumeRes =
        jsonDecode(
              await tools['orchestrator_control']!.run(
                    {
                      'action': 'resume',
                      'session': '后端',
                      'text': 'add error handling too',
                    },
                    coordCall,
                  )
                  as String,
            )
            as Map;
    expect(resumeRes['paused'], isFalse);
    expect(host.resumed.single.text, 'add error handling too');
    expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isFalse);

    // 4. Coordinator switches worker model.
    final modelRes =
        jsonDecode(
              await tools['orchestrator_control']!.run(
                    {
                      'action': 'model',
                      'session': '后端',
                      'agent': 'claude-code',
                      'model': 'claude-opus-4-6',
                      'effort': 'max',
                    },
                    coordCall,
                  )
                  as String,
            )
            as Map;
    expect(modelRes['model'], 'claude-opus-4-6');
    expect(runtime.snapshot.memberByNameOrSession('后端')!.model, 'claude-opus-4-6');

    // 5. Worker posts [done] to board; coordinator reads board & status.
    final postRes =
        jsonDecode(
              await tools['board_post']!.run(
                    {'text': '@指挥官 [done] endpoint ready'},
                    workerCall,
                  )
                  as String,
            )
            as Map;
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
    final killRes =
        jsonDecode(
              await tools['orchestrator_control']!.run(
                    {'action': 'kill', 'session': '后端'},
                    coordCall,
                  )
                  as String,
            )
            as Map;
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

  test('OrchestratorSkill documents v3 board tools with zero legacy concepts', () {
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
      expect(OrchestratorSkill.serverInstructions, isNot(contains(forbidden)));
    }
  });
}
