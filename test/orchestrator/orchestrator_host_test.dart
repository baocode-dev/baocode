import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Non-queuing fake kernel: while streaming (`TurnStarted` without `TurnEnded`),
/// `ChatSession.canSend` is `false`, exercising [WorkspaceOrchestratorHost]'s
/// pending dispatch queue and automatic flush on turn end.
class _NonQueuingFakeKernel implements AgentKernel {
  _NonQueuingFakeKernel(this.descriptor, {required this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();
  final List<KernelTurn> receivedTurns = [];
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  void send(KernelTurn turn) {
    receivedTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
  }

  void finishLastTurn() {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    _events.add(TurnEnded(++_seq, receivedTurns.last.id));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    finishLastTurn();
  }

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

class _CatalogFakeKernel implements AgentKernel, SelectsModel, SelectsEffort {
  @override
  late KernelDescriptor descriptor;

  @override
  String? get sessionId => 'catalog-session';

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  late final KernelChoiceSource model = _StaticChoiceSource(
    options: const [
      KernelOption(
        'claude-opus-4-6',
        'Claude Opus 4.6',
        Icons.bolt_rounded,
        '',
        group: KernelOptionGroup('claude-code', 'Claude Code'),
      ),
      KernelOption(
        '@relay/deepseek-v4',
        'DeepSeek V4',
        Icons.hub_outlined,
        '',
        group: KernelOptionGroup('relay', 'Company Relay'),
      ),
      KernelOption(
        '@plugin:antigravity/gemini-neon',
        'Gemini Neon',
        Icons.auto_awesome_rounded,
        '',
        group: KernelOptionGroup('plugin:antigravity', 'Antigravity'),
      ),
      KernelOption(
        '@plugin:codex/default',
        'Codex',
        Icons.hub_outlined,
        '',
        group: KernelOptionGroup('plugin:codex', 'Codex'),
      ),
    ],
    selected: 'claude-opus-4-6',
  );

  @override
  late final ModelSetting effort = _StaticEffortSetting();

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

class _StaticChoiceSource implements KernelChoiceSource {
  const _StaticChoiceSource({required this.options, required this.selected});

  @override
  final List<KernelOption> options;
  @override
  final String? selected;
  @override
  void select(String id) {}
}

class _StaticEffortSetting implements ModelSetting {
  @override
  String? get selected => 'high';

  @override
  bool get toggle => false;

  @override
  List<KernelOption> optionsFor(String model) =>
      model == '@plugin:antigravity/gemini-neon'
      ? const [
          KernelOption('low', 'Low', Icons.bolt_rounded, ''),
          KernelOption('high', 'High', Icons.bolt_rounded, ''),
        ]
      : const [
          KernelOption('medium', 'Medium', Icons.bolt_rounded, ''),
          KernelOption('high', 'High', Icons.bolt_rounded, ''),
        ];

  @override
  String? selectedFor(String model) => 'high';

  @override
  void select(String model, String option) {}
}

void main() {
  group('OrchestratorAgentCatalog', () {
    test('discovers real models from enabled ModelProviders', () {
      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'codex-oauth',
            name: 'Codex',
            protocol: ProviderProtocol.codex,
            enabled: true,
            models: [
              ProviderModel(id: 'gpt-5.4-codex', label: 'GPT-5.4 Codex'),
              ProviderModel(id: 'gpt-5.4-mini', label: 'GPT-5.4 Mini'),
              ProviderModel(id: 'disabled-model', enabled: false),
            ],
          ),
          ModelProvider(
            id: 'anthropic-custom',
            name: 'Anthropic',
            protocol: ProviderProtocol.anthropic,
            enabled: true,
            models: [
              ProviderModel(id: 'claude-opus-4-6', label: 'Claude Opus 4.6'),
              ProviderModel(id: 'gpt-image-2'), // image model filtered out
            ],
          ),
        ],
      );

      final agents = OrchestratorAgentCatalog.discover(
        modelProviders: providers,
      );

      final codex = agents.where((a) => a.id == 'codex').firstOrNull;
      expect(codex, isNotNull);
      expect(codex!.models.map((m) => m.id), ['gpt-5.4-codex', 'gpt-5.4-mini']);

      final claude = agents.where((a) => a.id == 'claude-code').firstOrNull;
      expect(claude, isNotNull);
      expect(claude!.models.map((m) => m.id), contains('claude-opus-4-6'));
      expect(claude.models.map((m) => m.id), isNot(contains('gpt-image-2')));
      final claudeOpus = claude.models.firstWhere(
        (m) => m.id == 'claude-opus-4-6',
      );
      expect(claudeOpus.groupId, 'anthropic-custom');
      expect(claudeOpus.groupLabel, 'Anthropic');
    });

    test('separates plugin-routed session models out of claude-code and preserves group metadata', () {
      final fakeKernel = _CatalogFakeKernel();
      late final KernelDescriptor desc;
      desc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => fakeKernel,
      );
      fakeKernel.descriptor = desc;
      const project = Project('catalog', '/tmp/catalog-test');
      final workspace = Workspace(projects: const [project], kernels: [desc]);
      addTearDown(workspace.dispose);
      workspace.create(project: project);

      final providers = ModelProviders.memory(
        providers: const [
          ModelProvider(
            id: 'relay',
            name: 'Company Relay',
            protocol: ProviderProtocol.anthropic,
            enabled: true,
            models: [ProviderModel(id: 'deepseek-v4', label: 'DeepSeek V4')],
          ),
        ],
      );

      final agents = OrchestratorAgentCatalog.discover(
        workspace: workspace,
        modelProviders: providers,
      );

      final claude = agents.where((a) => a.id == 'claude-code').firstOrNull;
      expect(claude, isNotNull);
      // Built-in + custom provider stay in claude-code without duplicating
      // `@relay/deepseek-v4` with raw `deepseek-v4`, and plugin models are
      // split out into their own bucket.
      expect(
        claude!.models.map((m) => m.id),
        containsAll(['claude-opus-4-6', '@relay/deepseek-v4']),
      );
      expect(claude.models.map((m) => m.id), isNot(contains('deepseek-v4')));
      expect(
        claude.models.map((m) => m.id),
        isNot(contains('@plugin:antigravity/gemini-neon')),
      );
      final relayModel = claude.models.firstWhere(
        (m) => m.id == '@relay/deepseek-v4',
      );
      expect(relayModel.groupId, 'relay');
      expect(relayModel.groupLabel, 'Company Relay');

      final agy = agents.where((a) => a.id == 'antigravity').firstOrNull;
      expect(agy, isNotNull);
      expect(agy!.models.map((m) => m.id), ['gemini-neon']);
      expect(agy.models.first.efforts, ['low', 'high']);
    });
  });

  group('WorkspaceOrchestratorHost.rateLimitPattern', () {
    test('matches quota/rate-limit/429/overloaded errors and ignores ordinary errors', () {
      expect(
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(
          'HTTP 429 Too Many Requests',
        ),
        isTrue,
      );
      expect(
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(
          'Rate limit reached for gpt-5.4-codex',
        ),
        isTrue,
      );
      expect(
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(
          'API error: overloaded_error',
        ),
        isTrue,
      );
      expect(
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch('触发限流，请稍后再试'),
        isTrue,
      );
      expect(
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(
          'SyntaxError: unexpected token',
        ),
        isFalse,
      );
    });
  });

  group('WorkspaceOrchestratorHost dispatch queueing', () {
    test('queues member and coordinator dispatches while busy and flushes on turn end', () async {
      final createdKernels = <_NonQueuingFakeKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-non-queuing',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: 'Fake non-queuing kernel',
        create: (_) {
          final kernel = _NonQueuingFakeKernel(
            fakeDescriptor,
            sessionId: 'sess-${createdKernels.length + 1}',
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      final workspace = Workspace(
        projects: const [Project('demo', '/tmp/demo-orch-queue')],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      // Coordinator thread (sess-1), put into busy streaming state.
      final coordThread = workspace.create(
        project: const Project('demo', '/tmp/demo-orch-queue'),
      );
      final coordKernel = createdKernels.first;
      coordThread.session.send(const ComposerMessage(text: 'Start kickoff'));
      await Future<void>.delayed(Duration.zero);
      expect(coordThread.session.canSend, isFalse);

      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordThread.id,
        cwd: '/tmp/demo-orch-queue',
      );
      final runtime = OrchestratorRuntime(
        host: host,
        sessionId: coordThread.id,
        cwd: '/tmp/demo-orch-queue',
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      // Spawn a worker (sess-2); spawnWorker sends its initial brief so it is now streaming (!canSend).
      final member = await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '开发',
        agentId: 'fake-non-queuing',
        model: 'fake-model',
        brief: 'Implement sms',
        filesOwned: ['lib/sms.dart'],
        isolateBranch: false,
      );
      final workerKernel = createdKernels[1];
      await Future<void>.delayed(Duration.zero);
      expect(workerKernel.receivedTurns.length, 1);

      // Dispatch to busy worker -> must queue rather than drop!
      await host.dispatchToMember(
        targetMember: member,
        from: '前端开发',
        message: 'Queued align message',
      );
      expect(workerKernel.receivedTurns.length, 1);

      // Dispatch to busy coordinator -> must queue rather than drop!
      await host.dispatchToCoordinator(
        from: '后端开发',
        message: 'Queued board update',
      );
      expect(coordKernel.receivedTurns.length, 1);

      // Worker finishes turn -> queued member dispatch flushes automatically!
      workerKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(workerKernel.receivedTurns.length, 2);
      expect(
        workerKernel.receivedTurns.last.text,
        contains('Queued align message'),
      );

      // Coordinator finishes turn -> queued coordinator dispatch flushes automatically!
      coordKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(coordKernel.receivedTurns.length, 2);
      expect(
        coordKernel.receivedTurns.last.text,
        contains('Queued board update'),
      );

      // Queue another message while worker is busy on turn 2, then stopMember -> pending queue cleared.
      await host.dispatchToMember(
        targetMember: member,
        from: 'user',
        message: 'Should be discarded on stop',
        isUserDirect: true,
      );
      await host.stopMember(member, force: true);
      workerKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(workerKernel.receivedTurns.length, 2);
    });

    test('keeps spawned and handed-over worker sessions completely out of formal workspace threads and sidebar', () async {
      final createdKernels = <_NonQueuingFakeKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-isolated',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: 'Fake isolated kernel',
        create: (_) {
          final kernel = _NonQueuingFakeKernel(
            fakeDescriptor,
            sessionId: 'iso-sess-${createdKernels.length + 1}',
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      const project = Project('demo', '/tmp/demo-orch-isolated');
      final workspace = Workspace(
        projects: const [project],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      // One formal user conversation + one untouched blank user conversation.
      final coordThread = workspace.create(project: project);
      final blankUserThread = workspace.startAgent(project);
      expect(workspace.threads, hasLength(2));

      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordThread.id,
        cwd: project.path,
      );
      final runtime = OrchestratorRuntime(
        host: host,
        sessionId: coordThread.id,
        cwd: project.path,
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      final member = await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '开发',
        agentId: 'fake-isolated',
        model: 'fake-model',
        brief: 'Implement API',
        filesOwned: ['lib/api.dart'],
        isolateBranch: false,
      );

      // Worker threads stay hidden from sidebar & asides while remaining
      // reachable in workspace.threads for native 1-on-1 chat, and the blank
      // user thread is NOT hijacked.
      expect(
        workspace.threads.where((t) => workspace.listsInSidebar(t)).toList(),
        [coordThread],
      );
      expect(workspace.asidesByParent, isEmpty);
      expect(blankUserThread.session.itemCount, 0);
      expect(member.threadId, isNotNull);
      expect(workspace.isOrchestratorWorkerSessionId(member.threadId!), isTrue);

      // Handover to fallback also stays completely hidden from the sidebar.
      final replacementId = await host.handoverMember(
        member: member,
        newAgentId: 'fake-isolated',
        newAgentLabel: 'Fake',
        newModel: 'fallback-model',
        handoverBrief: 'Continue API work',
      );
      expect(
        workspace.threads.where((t) => workspace.listsInSidebar(t)).toList(),
        [coordThread],
      );
      expect(workspace.asidesByParent, isEmpty);
      expect(replacementId, isNotNull);
      expect(workspace.isOrchestratorWorkerSessionId(replacementId!), isTrue);
    });

    test('stopping coordinator immediately stops all worker sub-conversations without disposing them and preserves continuability', () async {
      final createdKernels = <_CancelTrackingKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-stop-cascade',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: 'Fake cancel-tracking kernel',
        create: (ctx) {
          final kernel = _CancelTrackingKernel(
            fakeDescriptor,
            initialSessionId:
                ctx.resume?.id ?? 'stop-sess-${createdKernels.length + 1}',
            resumedRecord: ctx.resume,
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      const project = Project('demo', '/tmp/demo-orch-stop');
      final workspace = Workspace(
        projects: const [project],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      final coordThread = workspace.create(project: project);
      final coordKernel = createdKernels.first;

      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordThread.id,
        cwd: project.path,
      );
      final coordSession = ChatSession(
        kernel: fakeDescriptor,
        kernels: [fakeDescriptor],
        kernelContext: KernelContext(cwd: project.path),
        orchestratorHost: host,
      );
      addTearDown(() {
        coordSession.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      final runtime = coordSession.orchestrator;

      final left = await runtime.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '出招',
        agentId: 'fake-stop-cascade',
        model: 'deepseek',
        brief: '出第一招',
        isolateBranch: false,
      );
      final right = await runtime.spawnMember(
        id: 'right',
        name: '右搏·拆招',
        role: '拆招',
        agentId: 'fake-stop-cascade',
        model: 'deepseek',
        brief: '拆第一招',
        isolateBranch: false,
      );
      final leftKernel = createdKernels[createdKernels.length - 2];
      final rightKernel = createdKernels[createdKernels.length - 1];
      await Future<void>.delayed(Duration.zero);

      expect(leftKernel.cancelCount, 0);
      expect(rightKernel.cancelCount, 0);
      expect(
        runtime.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.working,
      );
      expect(
        runtime.memberByIdOrName('right')!.status,
        OrchestratorMemberStatus.working,
      );

      // User clicks stop on coordinator -> all workers stop immediately too!
      coordSession.stop();
      await Future<void>.delayed(Duration.zero);

      expect(leftKernel.cancelCount, 1);
      expect(rightKernel.cancelCount, 1);
      expect(
        runtime.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.waiting,
      );
      expect(
        runtime.memberByIdOrName('right')!.status,
        OrchestratorMemberStatus.waiting,
      );
      // Worker sessions remain alive (not disposed) so user can inspect & continue.
      expect(runtime.memberSession(left.id), isNotNull);
      expect(runtime.memberSession(right.id), isNotNull);
      expect(leftKernel.disposed, isFalse);
      expect(rightKernel.disposed, isFalse);

      // Continuing via orchestrator_post reuses the exact same worker sessions!
      runtime.postMessage(
        from: '指挥官',
        to: 'all',
        kind: OrchestratorBoardPostKind.align,
        body: '继续第二轮',
      );
      await Future<void>.delayed(Duration.zero);

      expect(leftKernel.receivedTurns, hasLength(2));
      expect(rightKernel.receivedTurns, hasLength(2));
      expect(leftKernel.receivedTurns.last.now, isTrue);
      expect(rightKernel.receivedTurns.last.now, isTrue);
      expect(
        runtime.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.working,
      );
      expect(coordKernel.disposed, isFalse);
    });

    test('delivers inter-agent messages immediately with now=true without waiting in queue on queuing kernels', () async {
      final createdKernels = <_QueuingFakeKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-queuing',
        label: 'Fake Queuing',
        icon: Icons.smart_toy,
        description: 'Fake queuing kernel like Claude Code',
        create: (ctx) {
          final kernel = _QueuingFakeKernel(
            fakeDescriptor,
            initialSessionId:
                ctx.resume?.id ?? 'q-sess-${createdKernels.length + 1}',
            resumedRecord: ctx.resume,
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      const project = Project('demo', '/tmp/demo-orch-now');
      final workspace = Workspace(
        projects: const [project],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      final coordThread = workspace.create(project: project);
      final coordKernel = createdKernels.first;
      // Put coordinator mid-turn (streaming).
      coordThread.session.send(const ComposerMessage(text: 'Start'));
      await Future<void>.delayed(Duration.zero);
      expect(coordThread.session.isStreaming, isTrue);
      expect(coordThread.session.canSend, isTrue);

      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordThread.id,
        cwd: project.path,
      );
      final runtime = OrchestratorRuntime(
        host: host,
        sessionId: coordThread.id,
        cwd: project.path,
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      final member = await runtime.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '出招',
        agentId: 'fake-queuing',
        model: 'deepseek',
        brief: 'Initial brief',
        isolateBranch: false,
      );
      final workerKernel = createdKernels[1];
      await Future<void>.delayed(Duration.zero);
      expect(workerKernel.receivedTurns, hasLength(1));
      expect(
        workerKernel.receivedTurns.first.notes.join('\n'),
        contains(orchestratorInternalSessionMarker),
      );

      // Both coordinator and worker are STILL mid-turn; inter-agent messages
      // must send IMMEDIATELY with now=true without waiting for turns to end.
      await host.dispatchToMember(
        targetMember: member,
        from: '指挥官',
        message: 'Immediate directive',
      );
      await host.dispatchToCoordinator(
        from: '左搏·出招',
        message: 'Immediate reply',
      );

      expect(workerKernel.receivedTurns, hasLength(2));
      expect(workerKernel.receivedTurns.last.now, isTrue);
      expect(
        workerKernel.receivedTurns.last.text,
        contains('Immediate directive'),
      );

      expect(coordKernel.receivedTurns, hasLength(2));
      expect(coordKernel.receivedTurns.last.now, isTrue);
      expect(coordKernel.receivedTurns.last.text, contains('Immediate reply'));
    });

    test('persists async worker sessionId and seamlessly resumes exact worker conversation after restart', () async {
      final createdKernels = <_QueuingFakeKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-async-resume',
        label: 'Fake Async',
        icon: Icons.smart_toy,
        description: 'Fake kernel assigning sessionId asynchronously',
        create: (ctx) {
          final kernel = _QueuingFakeKernel(
            fakeDescriptor,
            initialSessionId: ctx.resume?.id,
            resumedRecord: ctx.resume,
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      const project = Project('demo', '/tmp/demo-orch-resume');
      final workspace = Workspace(
        projects: const [project],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      workspace.create(project: project);
      final coordKernel = createdKernels.first;
      coordKernel.assignSessionId('coord-uuid-1');
      await Future<void>.delayed(Duration.zero);

      final host1 = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: 'coord-uuid-1',
        cwd: project.path,
      );
      final runtime1 = OrchestratorRuntime(
        host: host1,
        sessionId: 'coord-uuid-1',
        cwd: project.path,
      );

      // Spawn worker before its real CLI sessionId arrives -> placeholder initially.
      final spawned = await runtime1.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '出招',
        agentId: 'fake-async-resume',
        model: 'deepseek',
        brief: 'Debate chicken vs egg',
        isolateBranch: false,
      );
      expect(spawned.threadId, 'orch-worker-left');

      // Real CLI sessionId arrives asynchronously via KernelInfoChanged.
      final worker1Kernel = createdKernels[1];
      worker1Kernel.assignSessionId('real-worker-uuid-left');
      await Future<void>.delayed(Duration.zero);

      expect(
        runtime1.memberByIdOrName('left')!.threadId,
        'real-worker-uuid-left',
      );
      expect(
        workspace.isOrchestratorWorkerSessionId('real-worker-uuid-left'),
        isTrue,
      );

      // Member posts done in round 1.
      runtime1.postMessage(
        from: '左搏·出招',
        to: '指挥官',
        kind: OrchestratorBoardPostKind.done,
        body: '第一轮结束',
      );
      expect(
        runtime1.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.done,
      );

      // Simulate app restart: snapshot -> dispose runtime1 -> restore runtime2.
      final snapshot = runtime1.toSnapshotJson();
      runtime1.dispose();

      final host2 = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: 'coord-uuid-1',
        cwd: project.path,
      );
      final runtime2 = OrchestratorRuntime(
        host: host2,
        sessionId: 'coord-uuid-1',
        cwd: project.path,
      );
      addTearDown(() {
        runtime2.dispose();
        OrchestratorRuntimeRegistry.clear();
      });
      expect(runtime2.restoreSnapshotJson(snapshot), isTrue);
      expect(runtime2.memberSession('left'), isNull);

      // Coordinator sends follow-up to the restored `done` member ->
      // must wake it, auto-resume `real-worker-uuid-left`, and deliver now!
      runtime2.postMessage(
        from: '指挥官',
        to: '左搏·出招',
        kind: OrchestratorBoardPostKind.handoff,
        body: '第二轮继续打',
      );
      await Future<void>.delayed(Duration.zero);

      expect(createdKernels, hasLength(3));
      final resumedKernel = createdKernels[2];
      expect(resumedKernel.resumedRecord?.id, 'real-worker-uuid-left');
      expect(resumedKernel.receivedTurns, hasLength(1));
      expect(resumedKernel.receivedTurns.single.now, isTrue);
      expect(resumedKernel.receivedTurns.single.text, contains('第二轮继续打'));
      expect(
        runtime2.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.working,
      );
      expect(
        workspace.threads.where((t) => workspace.listsInSidebar(t)),
        hasLength(1),
      );
    });

    test('revives legacy pre-fix placeholder member in-place instead of dropping messages', () async {
      final createdKernels = <_QueuingFakeKernel>[];
      late final KernelDescriptor fakeDescriptor;
      fakeDescriptor = KernelDescriptor(
        id: 'fake-legacy-revive',
        label: 'Fake Legacy',
        icon: Icons.smart_toy,
        description: 'Fake kernel for legacy placeholder revival',
        create: (ctx) {
          final kernel = _QueuingFakeKernel(
            fakeDescriptor,
            initialSessionId:
                ctx.resume?.id ?? 'revived-${createdKernels.length + 1}',
            resumedRecord: ctx.resume,
          );
          createdKernels.add(kernel);
          return kernel;
        },
      );

      const project = Project('demo', '/tmp/demo-orch-legacy');
      final workspace = Workspace(
        projects: const [project],
        kernels: [fakeDescriptor],
      );
      addTearDown(workspace.dispose);

      final coordThread = workspace.create(project: project);
      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordThread.id,
        cwd: project.path,
      );
      final runtime = OrchestratorRuntime(
        host: host,
        sessionId: coordThread.id,
        cwd: project.path,
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      // Legacy snapshot where threadId was stuck as `orch-worker-left`.
      runtime.restoreSnapshotJson({
        'version': 1,
        'phase': 'running',
        'members': [
          {
            'id': 'left',
            'name': '左搏·出招',
            'role': '出招',
            'agentId': 'fake-legacy-revive',
            'agent': 'Fake Legacy',
            'model': 'deepseek',
            'status': 'idle',
            'threadId': 'orch-worker-left',
            'brief': '就先有鸡还是先有蛋出招',
          },
        ],
      });

      runtime.postMessage(
        from: '指挥官',
        to: '左搏·出招',
        kind: OrchestratorBoardPostKind.handoff,
        body: '第二轮不要重复第一轮',
      );
      await Future<void>.delayed(Duration.zero);

      expect(createdKernels, hasLength(2));
      final revivedKernel = createdKernels[1];
      expect(revivedKernel.resumedRecord, isNull);
      expect(revivedKernel.receivedTurns, hasLength(1));
      expect(
        revivedKernel.receivedTurns.single.notes.join('\n'),
        contains(orchestratorInternalSessionMarker),
      );
      expect(
        revivedKernel.receivedTurns.single.notes.join('\n'),
        contains('就先有鸡还是先有蛋出招'),
      );
      expect(runtime.memberByIdOrName('left')!.threadId, 'revived-2');
    });

    test(
      'createDesignSession runs strictly unattended with noQuestions, '
      'disallowedTools, bypassPermissions, and auto-resolves stray prompts',
      () async {
        final createdContexts = <KernelContext>[];
        final createdKernels = <_InteractionTrackingKernel>[];
        late final KernelDescriptor fakeDescriptor;
        fakeDescriptor = KernelDescriptor(
          id: 'fake-design',
          label: 'Fake Design',
          icon: Icons.hub_outlined,
          description: 'Fake kernel for Design Studio',
          create: (context) {
            createdContexts.add(context);
            final k = _InteractionTrackingKernel(
              fakeDescriptor,
              sessionId: 'design-${createdKernels.length + 1}',
            );
            createdKernels.add(k);
            return k;
          },
        );
        const project = Project('Repo', '/tmp/repo-design');
        final workspace = Workspace(
          projects: const [project],
          kernels: [fakeDescriptor],
        );
        addTearDown(workspace.dispose);

        final coordThread = workspace.create(project: project);
        final host = WorkspaceOrchestratorHost(
          workspace: workspace,
          coordinatorSessionId: coordThread.id,
          cwd: project.path,
        );
        final runtime = OrchestratorRuntime(
          host: host,
          sessionId: coordThread.id,
          cwd: project.path,
        );
        addTearDown(() {
          runtime.dispose();
          OrchestratorRuntimeRegistry.clear();
        });

        final designSession = host.createDesignSession(cwd: project.path)!;
        expect(createdContexts, hasLength(2));
        final designContext = createdContexts.last;
        final designWs = designContext.workspace?.call();
        expect(designWs, isNotNull);
        expect(designWs!.approvesAll, isTrue);
        expect(designWs.noQuestions, isTrue);
        expect(
          designWs.disallowedTools,
          containsAll(['AskUserQuestion', 'EnterPlanMode', 'ExitPlanMode']),
        );
        expect(
          designContext.settings[KernelChoiceKind.permission.name],
          'bypassPermissions',
        );
        expect(designContext.settings[KernelChoiceKind.mode.name], 'agent');

        // Defense-in-depth: even if an external/unknown kernel still emits a
        // QuestionRequest or ApprovalRequest, Design Studio auto-resolves it
        // immediately so the turn never hangs.
        final designKernel = createdKernels.last;
        designKernel.emitInteraction(
          const QuestionRequest(
            id: 'q-1',
            title: 'Questions',
            questions: [
              Question(
                prompt: 'Which model?',
                header: 'Model',
                options: [QuestionOption('Sonnet')],
              ),
            ],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(designSession.pendingInteraction, isNull);
        expect(designKernel.answered, hasLength(1));
        expect(designKernel.answered.single.requestId, 'q-1');
        expect(
          designKernel.answered.single.answer,
          isA<QuestionAnswer>().having((a) => a.skipped, 'skipped', isTrue),
        );

        designKernel.emitInteraction(
          const ApprovalRequest(
            id: 'a-1',
            title: 'Approve tool',
            toolName: 'Read',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(designSession.pendingInteraction, isNull);
        expect(designKernel.answered, hasLength(2));
        expect(designKernel.answered.last.requestId, 'a-1');
        expect(
          designKernel.answered.last.answer,
          isA<ApprovalAnswer>().having(
            (a) => a.decision,
            'decision',
            ApprovalDecision.allowOnce,
          ),
        );
      },
    );
  });

  group('Orchestrator v2 fallback: "auto" rate-limit handover', () {
    test('selectAutoFallbackTarget prefers coordinator kernel/model on distinct upstream, and skips coordinator when sharing rate-limited upstream', () {
      const catalog = [
        OrchestratorAgentOption(
          id: 'claude-code',
          label: 'Claude Code',
          models: [
            OrchestratorModelOption(
              id: 'claude-opus-4-6',
              label: 'Claude Opus 4.6',
              groupId: 'anthropic',
            ),
            OrchestratorModelOption(
              id: '@relay/deepseek-v4',
              label: 'DeepSeek V4',
              groupId: 'relay',
            ),
          ],
        ),
        OrchestratorAgentOption(
          id: 'codex',
          label: 'Codex',
          models: [
            OrchestratorModelOption(
              id: 'gpt-5.4-codex',
              label: 'GPT-5.4 Codex',
            ),
          ],
        ),
        OrchestratorAgentOption(
          id: 'antigravity',
          label: 'Antigravity',
          models: [
            OrchestratorModelOption(
              id: 'gemini-4-neon-high',
              label: 'Gemini 4 Neon',
            ),
          ],
        ),
      ];

      // 1. Codex hits rate limit; coordinator is on Claude Code / claude-opus-4-6 (distinct upstream) -> picks coordinator!
      final pick1 = WorkspaceOrchestratorHost.selectAutoFallbackTarget(
        failedAgentId: 'codex',
        failedModel: 'gpt-5.4-codex',
        catalog: catalog,
        coordinatorAgentId: 'claude-code',
        coordinatorAgentLabel: 'Claude Code',
        coordinatorModel: 'claude-opus-4-6',
      );
      expect(pick1, isNotNull);
      expect(pick1!.agentId, 'claude-code');
      expect(pick1.model, 'claude-opus-4-6');

      // 2. Worker on @relay/deepseek-v4 hits rate limit while coordinator is ALSO on @relay/other-model (same provider upstream!) -> skips coordinator and picks next distinct upstream!
      final pick2 = WorkspaceOrchestratorHost.selectAutoFallbackTarget(
        failedAgentId: 'claude-code',
        failedModel: '@relay/deepseek-v4',
        catalog: catalog,
        coordinatorAgentId: 'claude-code',
        coordinatorAgentLabel: 'Claude Code',
        coordinatorModel: '@relay/deepseek-v4-mini',
      );
      expect(pick2, isNotNull);
      expect(pick2!.model, isNot(startsWith('@relay/')));
      expect(pick2.model, 'claude-opus-4-6');

      // 3. Coordinator's own upstream (anthropic) hit rate limit -> skips coordinator and picks another upstream!
      final pick3 = WorkspaceOrchestratorHost.selectAutoFallbackTarget(
        failedAgentId: 'claude-code',
        failedModel: 'claude-opus-4-6',
        catalog: catalog,
        coordinatorAgentId: 'claude-code',
        coordinatorAgentLabel: 'Claude Code',
        coordinatorModel: 'claude-opus-4-6',
      );
      expect(pick3, isNotNull);
      expect(pick3!.model, '@relay/deepseek-v4');
    });

    test('automatically hands over rate-limited v2 worker in same worktree via Workspace.startAgent, keeping short name and recording [限流接力]', () async {
      final createdKernels = <_RateLimitFakeKernel>[];
      final createdCwds = <String>[];

      late final KernelDescriptor claudeDesc;
      claudeDesc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt_rounded,
        description: 'Fake Claude',
        create: (ctx) {
          createdCwds.add(ctx.cwd ?? '');
          final k = _RateLimitFakeKernel(
            claudeDesc,
            sessionId: 'claude-sid-${createdKernels.length + 1}',
            selectedModel: 'claude-opus-4-6',
            modelOptions: const [
              KernelOption('claude-opus-4-6', 'Claude Opus 4.6', Icons.bolt_rounded, ''),
            ],
          );
          createdKernels.add(k);
          return k;
        },
      );

      late final KernelDescriptor codexDesc;
      codexDesc = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.smart_toy,
        description: 'Fake Codex',
        create: (ctx) {
          createdCwds.add(ctx.cwd ?? '');
          final k = _RateLimitFakeKernel(
            codexDesc,
            sessionId: 'codex-sid-${createdKernels.length + 1}',
            selectedModel: 'gpt-5.4-codex',
            modelOptions: const [
              KernelOption('gpt-5.4-codex', 'GPT-5.4 Codex', Icons.smart_toy, ''),
            ],
          );
          createdKernels.add(k);
          return k;
        },
      );

      const project = Project('demo', '/tmp/demo-auto-fallback');
      final workspace = Workspace(
        projects: const [project],
        kernels: [claudeDesc, codexDesc],
      );
      addTearDown(workspace.dispose);

      // Coordinator runs on Claude Code / claude-opus-4-6.
      final coordThread = workspace.create(project: project);
      final coordSid = coordThread.session.sessionId!;
      final coordKernel = createdKernels.first;

      final host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: coordSid,
        cwd: project.path,
      );
      final runtime = OrchestratorRuntime(
        schedulerFile: SchedulerFile(storage: MemorySchedulerFileStorage()),
        host: host,
        sessionId: coordSid,
        cwd: project.path,
      );
      addTearDown(() {
        runtime.dispose();
        OrchestratorRuntimeRegistry.clear();
      });

      runtime.enterOrchestratorMode();
      await runtime.updateFrameFromCanvas(
        const SchedulerFrame(
          title: '自动限流接力',
          roles: [
            OrchestratorRole(
              id: 'be',
              stage: OrchestratorRoleStage.build,
              name: '后端',
              duty: '实现认证服务',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );
      runtime.confirmScheduler();
      // Consume one-shot started reminder (simulating coordinator's kickoff turn).
      expect(runtime.buildCoordinatorReminder(), contains('session_new'));

      // Spawn initial Codex worker thread inside a worktree and send its
      // initial task via session.send (without pre-setting node.brief, matching
      // real SessionTools -> onWorkerSpawned flow!).
      const worktreeDir = '/tmp/demo-auto-fallback-wt-be';
      final workerThread = workspace.startAgent(
        project,
        kernel: codexDesc,
        cwd: worktreeDir,
        approvesAll: true,
        noQuestions: true,
        hideFromSidebar: true,
        parentSessionId: coordSid,
      );
      workspace.rename(workerThread, '后端');
      final workerSid = workerThread.session.sessionId!;
      final workerKernel = createdKernels.last;

      runtime.registerSpawnedNode(
        OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          roleId: 'be',
          stage: OrchestratorRoleStage.build,
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          sessionId: workerSid,
          status: OrchestratorMemberStatus.working,
          worktreeBranch: 'orch/be',
          worktreePath: worktreeDir,
        ),
      );
      host.attachWorkerThread('后端', workerThread, worktreePath: worktreeDir);
      workerThread.session.send(
        const ComposerMessage(
          text:
              '<agent-message from="指挥官" session="coord">实现短信认证与限频</agent-message>',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Simulate rate limit error notice emitted by the Codex worker!
      workerKernel.emitError('HTTP 429 Too Many Requests: quota exhausted');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Handover created replacement via Workspace.startAgent in the EXACT same worktree,
      // carrying the captured original brief and coordinator session tag!
      expect(createdKernels, hasLength(3));
      final replacementKernel = createdKernels.last;
      expect(replacementKernel.descriptor.id, 'claude-code');
      expect(createdCwds.last, worktreeDir);
      expect(replacementKernel.receivedTurns, hasLength(1));
      expect(
        replacementKernel.receivedTurns.single.text,
        contains('session="$coordSid"'),
      );
      expect(replacementKernel.receivedTurns.single.text, contains('限流自动接力'));
      expect(replacementKernel.receivedTurns.single.text, contains('实现短信认证与限频'));

      // Node retains the exact same short name, updated agent/model/sessionId, incremented fallbackCount!
      final healedNode = runtime.nodeByNameOrSession('后端')!;
      expect(healedNode.name, '后端');
      expect(healedNode.brief, contains('实现短信认证与限频'));
      expect(healedNode.agentId, 'claude-code');
      expect(healedNode.model, 'claude-opus-4-6');
      expect(healedNode.fallbackCount, 1);
      expect(healedNode.failedOverFrom, 'gpt-5.4-codex');
      expect(healedNode.sessionId, replacementKernel.sessionId);
      expect(healedNode.worktreePath, worktreeDir);

      // Replacement thread stays hidden from sidebar and titled "后端".
      final replacementThread = host.threadForNode('后端')!;
      expect(replacementThread.title, '后端');
      expect(workspace.listsInSidebar(replacementThread), isFalse);

      // [限流接力] recorded in runtime.pendingEvents!
      expect(
        runtime.pendingEvents,
        contains(
          allOf(
            contains('[限流接力]'),
            contains('后端'),
            contains('claude-opus-4-6'),
          ),
        ),
      );

      // When replacement finishes its turn, its final reply MUST be delivered
      // back to the coordinator automatically with <agent-message from="后端" session="...">
      // AND refreshed coordinator reminder!
      replacementKernel.emitAssistantReply('已完成短信认证与限频接力实现');
      replacementKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(coordKernel.receivedTurns, hasLength(1));
      final reportTurn = coordKernel.receivedTurns.single;
      expect(
        reportTurn.text,
        contains(
          '<agent-message from="后端" session="${replacementKernel.sessionId}">',
        ),
      );
      expect(reportTurn.text, contains('已完成短信认证与限频接力实现'));
      expect(reportTurn.notes.join('\n'), contains('[限流接力]'));
      expect(
        runtime.nodeByNameOrSession('后端')!.status,
        OrchestratorMemberStatus.waiting,
      );

      // If replacement ALSO hits rate limit while another untried model exists
      // in the catalog, auto-handover chains cleanly onto the next distinct model.
      replacementKernel.emitError('HTTP 429 Too Many Requests: exhausted too');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runtime.nodeByNameOrSession('后端')!.fallbackCount, 2);

      // Once all catalog targets are exhausted (target == null), handover marks
      // rateLimited, records the notice, and clears in-flight lock cleanly.
      for (var i = 0; i < 6; i++) {
        if (runtime.nodeByNameOrSession('后端')!.status ==
            OrchestratorMemberStatus.rateLimited) {
          break;
        }
        createdKernels.last.emitError('HTTP 429 Too Many Requests: pass $i');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        runtime.nodeByNameOrSession('后端')!.status,
        OrchestratorMemberStatus.rateLimited,
      );
      expect(
        runtime.pendingEvents.any((e) => e.contains('没有可用的替补')),
        isTrue,
      );
    });
  });
}

class _RateLimitFakeKernel extends _NonQueuingFakeKernel
    implements SelectsModel {
  _RateLimitFakeKernel(
    super.descriptor, {
    required super.sessionId,
    required String selectedModel,
    required List<KernelOption> modelOptions,
  }) : _model = _MutableChoiceSource(
         options: modelOptions,
         selected: selectedModel,
       );

  final _MutableChoiceSource _model;

  @override
  KernelChoiceSource get model => _model;

  @override
  void send(KernelTurn turn) {
    receivedTurns.add(turn);
    _events.add(
      ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)),
    );
    _events.add(TurnStarted(++_seq, turn.id));
  }

  void emitError(String message) {
    final n = ++_seq;
    _events.add(
      ItemUpserted(
        n,
        'err-$n',
        NoticeItem(NoticeKind.error, message),
      ),
    );
  }

  void emitAssistantReply(String text) {
    final n = ++_seq;
    _events.add(
      ItemUpserted(
        n,
        'reply-$n',
        AssistantTextItem(text, finalReply: true),
      ),
    );
  }
}

class _MutableChoiceSource implements KernelChoiceSource {
  _MutableChoiceSource({required this.options, required this.selected});

  @override
  final List<KernelOption> options;

  @override
  String? selected;

  @override
  void select(String id) {
    selected = id;
  }
}

class _InteractionTrackingKernel extends _NonQueuingFakeKernel {
  _InteractionTrackingKernel(super.descriptor, {required super.sessionId});

  final List<({String requestId, InteractionAnswer answer})> answered = [];

  void emitInteraction(InteractionRequest request) {
    _events.add(InteractionRequested(++_seq, request));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    answered.add((requestId: requestId, answer: answer));
    _events.add(InteractionResolved(++_seq, requestId));
  }
}

class _CancelTrackingKernel extends _NonQueuingFakeKernel {
  _CancelTrackingKernel(
    super.descriptor, {
    required String? initialSessionId,
    this.resumedRecord,
  }) : super(sessionId: initialSessionId);

  final SessionRecord? resumedRecord;
  int cancelCount = 0;
  bool disposed = false;

  @override
  void cancel() {
    cancelCount++;
    super.cancel();
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _QueuingFakeKernel implements AgentKernel, QueuesMessages {
  _QueuingFakeKernel(
    this.descriptor, {
    String? initialSessionId,
    this.resumedRecord,
  }) : _sessionId = initialSessionId;

  @override
  final KernelDescriptor descriptor;

  final SessionRecord? resumedRecord;

  String? _sessionId;

  @override
  String? get sessionId => _sessionId;

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();
  final List<KernelTurn> receivedTurns = [];
  final List<String> cancelledQueuedIds = [];
  int _seq = 0;

  void assignSessionId(String id) {
    _sessionId = id;
    if (!_events.isClosed) _events.add(KernelInfoChanged(++_seq));
  }

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  void send(KernelTurn turn) {
    receivedTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
  }

  @override
  Future<bool> cancelQueued(String turnId) async {
    cancelledQueuedIds.add(turnId);
    return true;
  }

  @override
  void sendQueuedNow(String turnId) {}

  @override
  void moveQueued(String turnId, int index) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    _events.add(TurnEnded(++_seq, receivedTurns.last.id, interrupted: true));
  }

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
