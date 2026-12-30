import 'dart:async';

import 'package:baocode/bots/bot.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_pacer.dart';
import 'package:baocode/bots/bot_watch.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKernel implements AgentKernel {
  _FakeKernel(this.descriptor, {required this.sessionId});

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

  void finishLastTurn({String? reply}) {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    final turnId = receivedTurns.last.id;
    if (reply != null) {
      _events.add(
        ItemUpserted(++_seq, 'reply-$_seq', AssistantTextItem(reply)),
      );
    }
    _events.add(TurnEnded(++_seq, turnId));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() => finishLastTurn();

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() {
    if (!_stopped.isCompleted) _stopped.complete();
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => _stopped.future;
}

void main() {
  setUp(() {
    OrchestratorRuntimeRegistry.clear();
  });

  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  test('Bots._watch waits for active orchestrator workers before emitting '
      'done for coordinator thread', () async {
    final prevBuilder = OrchestratorRuntime.defaultHostBuilder;
    addTearDown(() {
      OrchestratorRuntime.defaultHostBuilder = prevBuilder;
    });

    final spawned = <_FakeKernel>[];
    var nextId = 1;
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'fake-orch',
      label: 'Fake Orch',
      icon: Icons.smart_toy_rounded,
      description: '',
      create: (_, {sessionId, resume = false, cwd, project}) {
        final kernel = _FakeKernel(
          descriptor,
          sessionId: sessionId ?? 'sess-${nextId++}',
        );
        spawned.add(kernel);
        return kernel;
      },
    );

    final workspace = Workspace(
      kernels: [descriptor],
      projects: [const Project('repo', '/repo')],
    );
    addTearDown(workspace.dispose);

    late WorkspaceOrchestratorHost liveHost;
    OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) {
      liveHost = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: sessionId,
        cwd: cwd,
        stallDelay: const Duration(seconds: 60),
        liveThrottleDuration: Duration.zero,
      );
      return liveHost;
    };

    var now = DateTime(2026, 12, 28, 10, 30);
    final bots = Bots(
      workspace: workspace,
      folders: MemoryBotFolders(),
      store: MemoryPreferenceStore(),
      clock: () => now,
      computer: () async => 'Test Mac',
    );
    addTearDown(bots.dispose);
    await bots.start();

    final base = bots.bots.single;
    final assistant = bots.save(
      id: base.id,
      name: base.name,
      avatar: base.avatar,
      identity: base.identity,
      abilities: {...base.abilities, BotAbility.proactive},
      by: base,
    );
    bots.setWatchRules(assistant, const [
      BotWatchRule(kinds: {BotEventKind.done}, action: BotWatchAction.tell),
    ]);

    final assistantKernel = spawned.first;

    final project = workspace.projectAt('/repo');
    final coordThread = workspace.startAgent(project);
    coordThread.session.enterOrchestratorMode();
    final coordKernel = spawned.last;
    bots.watch(assistant, coordThread);

    // Coordinator starts turn 1 and dispatches a worker.
    coordThread.session.send(const ComposerMessage(text: 'coordinate task'));
    await Future<void>.delayed(Duration.zero);
    expect(coordThread.status, ThreadStatus.running);
    expect(coordThread.shownStatus, ThreadStatus.running);

    final workerThread = workspace.startAgent(
      project,
      hideFromSidebar: true,
      parentSessionId: coordKernel.sessionId,
    );
    workerThread.session;
    final workerKernel = spawned.last;

    await coordThread.session.orchestrator.recordSpawn(
      name: 'worker-1',
      sessionId: workerKernel.sessionId!,
      agent: 'fake-orch',
      model: 'fake-model',
      brief: 'Do background work',
    );
    liveHost.attachWorkerThread('worker-1', workerThread);
    workerThread.session.send(const ComposerMessage(text: 'work'));
    await Future<void>.delayed(Duration.zero);
    expect(coordThread.session.hasRunningOrchestratorMembers, isTrue);

    // Coordinator turn ends while worker is still running: must NOT emit done.
    coordKernel.finishLastTurn(reply: 'Waiting for worker-1');
    await Future<void>.delayed(Duration.zero);
    expect(coordThread.session.isStreaming, isFalse);
    expect(coordThread.status, ThreadStatus.unread);
    expect(coordThread.runsInBackground, isTrue);
    expect(coordThread.shownStatus, ThreadStatus.running);

    now = now.add(const Duration(minutes: 2));
    bots.deliver();
    expect(bots.recentEvents(assistant), isEmpty);
    expect(assistantKernel.receivedTurns, isEmpty);

    // Worker finishes -> coordinator settles -> emits done exactly once.
    workerKernel.finishLastTurn(reply: 'Worker complete');
    await Future<void>.delayed(Duration.zero);
    expect(coordThread.session.hasRunningOrchestratorMembers, isFalse);
    expect(coordThread.runsInBackground, isFalse);
    expect(coordThread.shownStatus, ThreadStatus.unread);

    now = now.add(const Duration(minutes: 2));
    bots.deliver();
    await Future<void>.delayed(Duration.zero);
    expect(bots.recentEvents(assistant), hasLength(1));
    expect(
      bots.recentEvents(assistant).single,
      allOf(contains('done: "${coordThread.title}"'), endsWith('-> tell')),
    );
    expect(assistantKernel.receivedTurns, hasLength(1));
    expect(
      assistantKernel.receivedTurns.single.text,
      contains('done: "${coordThread.title}"'),
    );
  });
}
