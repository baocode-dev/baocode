import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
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
        WorkspaceOrchestratorHost.rateLimitPattern.hasMatch(
          '触发限流，请稍后再试',
        ),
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
        store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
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
      expect(workerKernel.receivedTurns.last.text, contains('Queued align message'));

      // Coordinator finishes turn -> queued coordinator dispatch flushes automatically!
      coordKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(coordKernel.receivedTurns.length, 2);
      expect(coordKernel.receivedTurns.last.text, contains('Queued board update'));

      // Queue another message while worker is busy on turn 2, then stopMember -> pending queue cleared.
      await host.dispatchToMember(
        targetMember: member,
        from: 'user',
        message: 'Should be discarded on stop',
        isUserDirect: true,
      );
      await host.stopMember(member, force: true);
      await workerKernel.stopped;
      workerKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(workerKernel.receivedTurns.length, 2);
    });

    test(
      'keeps spawned and handed-over worker sessions completely out of formal workspace threads and sidebar',
      () async {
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
          store: OrchestratorStore(storage: MemoryOrchestratorModeStorage()),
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

        // Formal workspace list must be completely untouched: no new thread,
        // no sidebar aside attachment, and the blank user thread is NOT hijacked.
        expect(workspace.threads, hasLength(2));
        expect(workspace.asidesByParent, isEmpty);
        expect(blankUserThread.session.itemCount, 0);
        expect(member.threadId, isNotNull);
        expect(
          workspace.isOrchestratorWorkerSessionId(member.threadId!),
          isTrue,
        );

        // Handover to fallback also stays completely out of formal threads.
        final replacementId = await host.handoverMember(
          member: member,
          newAgentId: 'fake-isolated',
          newAgentLabel: 'Fake',
          newModel: 'fallback-model',
          handoverBrief: 'Continue API work',
        );
        expect(workspace.threads, hasLength(2));
        expect(workspace.asidesByParent, isEmpty);
        expect(replacementId, isNotNull);
        expect(
          workspace.isOrchestratorWorkerSessionId(replacementId!),
          isTrue,
        );
      },
    );
  });
}
