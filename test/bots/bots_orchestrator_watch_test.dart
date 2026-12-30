import 'dart:async';

import 'package:baocode/bots/bot.dart';
import 'package:baocode/bots/bot_folders.dart';
import 'package:baocode/bots/bot_pacer.dart';
import 'package:baocode/bots/bot_permissions.dart';
import 'package:baocode/bots/bot_prompt.dart';
import 'package:baocode/bots/bot_tools.dart';
import 'package:baocode/bots/bot_watch.dart';
import 'package:baocode/bots/bots.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_sdk_tools.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_tools.dart';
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

  void finishLastTurn({String? reply, String? error}) {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    final turnId = receivedTurns.last.id;
    if (reply != null) {
      _events.add(
        ItemUpserted(++_seq, 'reply-$_seq', AssistantTextItem(reply)),
      );
    }
    if (error != null) {
      _events.add(
        ItemUpserted(
          ++_seq,
          'error-$_seq',
          NoticeItem(NoticeKind.error, error),
        ),
      );
    }
    _events.add(TurnEnded(++_seq, turnId));
  }

  void requestApproval({String id = 'req-1', String title = 'Run command'}) {
    _events.add(
      InteractionRequested(
        ++_seq,
        ApprovalRequest(id: id, title: title, toolName: 'Bash'),
      ),
    );
  }

  void resolveApproval(String id) {
    _events.add(InteractionResolved(++_seq, id));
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
          sessionId: sessionId ?? 't2-sess-${nextId++}',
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

  test('hidden orchestrator workers never spam bot_watch or session_list while '
      'coordinator receives summarized progress, waiting, block, stall, and '
      'long-run events', () async {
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
          sessionId: sessionId ?? 't2-sess-${nextId++}',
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

    var now = DateTime(2026, 12, 28, 10, 0);
    final bots = Bots(
      workspace: workspace,
      folders: MemoryBotFolders(),
      store: MemoryPreferenceStore(),
      clock: () => now,
      longRun: const Duration(minutes: 30),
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
    // Quiet bot without proactive must never receive notices or wakeups.
    final quietBot = bots.save(
      name: 'Quiet',
      identity: 'Just chats',
      abilities: const {BotAbility.agents},
      by: assistant,
    );
    bots.setWatchRules(assistant, const [
      BotWatchRule(
        kinds: {BotEventKind.waiting, BotEventKind.failed},
        action: BotWatchAction.tell,
      ),
      BotWatchRule(
        kinds: {BotEventKind.done, BotEventKind.running},
        action: BotWatchAction.notify,
      ),
    ]);

    Future<Map<String, Object?>> callTool(
      Bot bot,
      String name,
      Map<String, Object?> args,
    ) async =>
        (await ClaudeSdkTools.handle({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/call',
              'params': {'name': name, 'arguments': args},
            }, ClaudeSdkCall(cwd: bot.folder)))['result']
            as Map<String, Object?>;

    String textOf(Map<String, Object?> result) =>
        ((result['content'] as List).single as Map)['text'] as String;

    final project = workspace.projectAt('/repo');
    final coordThread = workspace.startAgent(project);
    coordThread.session.enterOrchestratorMode();
    final coordKernel = spawned.last;
    await coordThread.session.orchestrator.setTitle('Release v3');

    coordThread.session.send(const ComposerMessage(text: 'coordinate 5 tasks'));
    await Future<void>.delayed(Duration.zero);

    final workerThreads = <AgentThread>[];
    final workerKernels = <_FakeKernel>[];
    for (var i = 1; i <= 5; i++) {
      final workerThread = workspace.startAgent(
        project,
        hideFromSidebar: true,
        parentSessionId: coordKernel.sessionId,
      );
      workerThread.session;
      final workerKernel = spawned.last;
      await coordThread.session.orchestrator.recordSpawn(
        name: 'worker-$i',
        sessionId: workerKernel.sessionId!,
        agent: 'fake-orch',
        model: 'fake-model',
        brief: 'Task $i',
      );
      liveHost.attachWorkerThread('worker-$i', workerThread);
      workerThread.session.send(ComposerMessage(text: 'run task $i'));
      workerThreads.add(workerThread);
      workerKernels.add(workerKernel);
    }
    await Future<void>.delayed(Duration.zero);

    // Coordinator turn ends while workers keep running.
    coordKernel.finishLastTurn(reply: 'Dispatched 5 workers');
    await Future<void>.delayed(Duration.zero);

    // session_list hides all 5 internal workers and reports coordinator running.
    final listOut = textOf(await callTool(assistant, 'session_list', {}));
    expect(listOut, contains(BotTools.idOf(coordThread)));
    expect(listOut, contains('running'));
    for (final wt in workerThreads) {
      expect(listOut, isNot(contains(BotTools.idOf(wt))));
    }

    // bot_retry_chat refuses to poke coordinator while workers are still active.
    final retryBusy = textOf(
      await callTool(assistant, 'bot_retry_chat', {
        'chat': BotTools.idOf(coordThread),
      }),
    );
    expect(retryBusy, 'It is still working.');

    // Long-running check enriches running notice with orchestrator summary.
    now = now.add(const Duration(minutes: 31));
    bots.checkRunning();
    expect(bots.notices(assistant), hasLength(1));
    expect(bots.notices(assistant).single.kind, 'running');
    expect(bots.notices(assistant).single.chat, BotTools.idOf(coordThread));
    expect(
      bots.notices(assistant).single.detail,
      allOf(contains('orchestrator "Release v3"'), contains('5 working')),
    );

    // Worker 2 requests user approval -> aggregated as ONE waiting event on
    // coordinator (never a separate hidden worker event).
    workerKernels[1].requestApproval(id: 'perm-2', title: 'Run deploy');
    await Future<void>.delayed(Duration.zero);
    expect(BotTools.statusOf(coordThread), 'waiting');
    expect(
      bots.recentEvents(assistant).last,
      allOf(
        contains('waiting: "${coordThread.title}"'),
        contains('worker worker-2 waiting on user'),
      ),
    );
    for (final wt in workerThreads) {
      expect(
        bots.recentEvents(assistant).join('\n'),
        isNot(contains(BotTools.idOf(wt))),
      );
    }

    // Resolve approval -> back to running, then all 5 workers finish (worker-3
    // fails, others post [done]).
    workerKernels[1].resolveApproval('perm-2');
    await Future<void>.delayed(Duration.zero);
    expect(BotTools.statusOf(coordThread), 'running');

    for (var i = 0; i < 5; i++) {
      if (i == 2) {
        workerKernels[i].finishLastTurn(error: 'Compile error in foo.dart');
      } else {
        await coordThread.session.orchestrator.postMessage(
          from: 'worker-${i + 1}',
          text: '[done] Completed slice ${i + 1}',
        );
        workerKernels[i].finishLastTurn(reply: 'Done ${i + 1}');
      }
    }
    await Future<void>.delayed(Duration.zero);

    // Worker-3's failure automatically wakes the coordinator; finish that
    // coordinator turn so the orchestration settles completely.
    await Future<void>.delayed(Duration.zero);
    if (coordThread.session.isStreaming) {
      coordKernel.finishLastTurn(reply: 'Handled worker-3 failure');
    }
    await Future<void>.delayed(Duration.zero);
    // Zero events for hidden workers; ONE done notice on coordinator with
    // orchestrator summary and latest board post.
    final eventsAfterDone = bots.recentEvents(assistant);
    for (final wt in workerThreads) {
      expect(eventsAfterDone.join('\n'), isNot(contains(BotTools.idOf(wt))));
    }
    final doneNotice = bots.notices(assistant).last;
    expect(doneNotice.kind, 'done');
    expect(doneNotice.chat, BotTools.idOf(coordThread));
    expect(
      doneNotice.detail,
      allOf(
        contains('orchestrator "Release v3"'),
        contains('4/5 done'),
        contains('1 failed'),
        contains('Compile error in foo.dart'),
      ),
    );

    // Stall alert emits ONE failed event on coordinator (deduplicated by seq).
    coordThread.session.orchestrator.recordStallAlert(
      OrchestratorStallAlert(
        seq: 12,
        reason: 'worker-3 failed without posting done',
        targetName: 'worker-3',
        createdAt: now,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final stallEvents = bots
        .recentEvents(assistant)
        .where((line) => line.contains('orchestrator stalled (#12)'))
        .toList();
    expect(stallEvents, hasLength(1));
    expect(stallEvents.single, contains('target: worker-3'));

    // Coordinator quota block emits ONE failed event and marks statusOf failed.
    coordThread.session.orchestrator.setCoordinatorBlock(
      OrchestratorCoordinatorBlock(
        kind: OrchestratorCoordinatorBlockKind.quota,
        reason: 'Rate limit exceeded',
        modelId: 'claude-sonnet',
        detectedAt: now,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(BotTools.statusOf(coordThread), 'failed');
    expect(
      bots.recentEvents(assistant).last,
      allOf(
        contains('failed: "${coordThread.title}"'),
        contains('orchestrator quota blocked: Rate limit exceeded'),
      ),
    );

    // Bot without BotAbility.proactive never received any notices or events.
    expect(bots.notices(quietBot), isEmpty);
    expect(bots.recentEvents(quietBot), isEmpty);
  });

  test('bot_orchestrator_board provides compact read-only overview, detail, '
      'stuck filter, cold-board support, and rejects hidden worker ids with '
      'coordinator guidance', () async {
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
          sessionId: sessionId ?? 't2-sess-${nextId++}',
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

    final bots = Bots(
      workspace: workspace,
      folders: MemoryBotFolders(),
      store: MemoryPreferenceStore(),
      clock: () => DateTime(2026, 12, 28, 11, 0),
      computer: () async => 'Test Mac',
    );
    addTearDown(bots.dispose);
    await bots.start();

    final assistant = bots.bots.single;

    Future<Map<String, Object?>> callTool(
      Bot bot,
      String name,
      Map<String, Object?> args,
    ) async =>
        (await ClaudeSdkTools.handle({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/call',
              'params': {'name': name, 'arguments': args},
            }, ClaudeSdkCall(cwd: bot.folder)))['result']
            as Map<String, Object?>;

    String textOf(Map<String, Object?> result) =>
        ((result['content'] as List).single as Map)['text'] as String;

    // Empty state before any orchestrator sessions exist.
    expect(
      textOf(await callTool(assistant, 'bot_orchestrator_board', {})),
      'No orchestrator conversations.',
    );

    final project = workspace.projectAt('/repo');
    final plainThread = workspace.startAgent(project);
    plainThread.session.send(const ComposerMessage(text: 'regular task'));
    await Future<void>.delayed(Duration.zero);

    final coordThread = workspace.startAgent(project);
    coordThread.session.enterOrchestratorMode();
    final coordKernel = spawned.last;
    await coordThread.session.orchestrator.setTitle('Mobile Orch');
    coordThread.session.send(const ComposerMessage(text: 'start mobile orch'));
    await Future<void>.delayed(Duration.zero);

    final w1 = workspace.startAgent(
      project,
      hideFromSidebar: true,
      parentSessionId: coordKernel.sessionId,
    );
    w1.session;
    final w1Kernel = spawned.last;
    await coordThread.session.orchestrator.recordSpawn(
      name: 'ui-worker',
      sessionId: w1Kernel.sessionId!,
      agent: 'fake-orch',
      model: 'claude-sonnet',
      effort: 'high',
      worktreeBranch: 'feat/mobile-ui',
      brief: 'Build UI',
    );
    liveHost.attachWorkerThread('ui-worker', w1);
    w1.session.send(const ComposerMessage(text: 'build ui'));

    final w2 = workspace.startAgent(
      project,
      hideFromSidebar: true,
      parentSessionId: coordKernel.sessionId,
    );
    w2.session;
    final w2Kernel = spawned.last;
    await coordThread.session.orchestrator.recordSpawn(
      name: 'api-worker',
      sessionId: w2Kernel.sessionId!,
      agent: 'fake-orch',
      model: 'gpt-5',
      brief: 'Wire API',
    );
    liveHost.attachWorkerThread('api-worker', w2);
    w2.session.send(const ComposerMessage(text: 'wire api'));
    await Future<void>.delayed(Duration.zero);
    w2Kernel.finishLastTurn(error: 'API timeout');
    await coordThread.session.orchestrator.postMessage(
      from: 'ui-worker',
      text: '@指挥官 finished card layout, waiting on api-worker',
    );
    await coordThread.session.orchestrator.postMessage(
      from: '指挥官',
      text: 'Checking timeout for api-worker before retrying',
    );
    coordThread.session.orchestrator.recordStallAlert(
      OrchestratorStallAlert(
        seq: 5,
        reason: 'api-worker failed',
        targetName: 'api-worker',
        createdAt: DateTime.utc(2026, 12, 28, 11, 5),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    // 1. Overview lists coordinator (not plain thread, not hidden workers).
    final overview = textOf(
      await callTool(assistant, 'bot_orchestrator_board', {}),
    );
    expect(overview, contains(BotTools.idOf(coordThread)));
    expect(overview, contains('board: "Mobile Orch"'));
    expect(overview, contains('1 working, 2/2 active'));
    expect(overview, contains('1 failed'));
    expect(overview, contains('STALL(#5)'));
    expect(overview, isNot(contains(BotTools.idOf(plainThread))));
    expect(overview, isNot(contains(BotTools.idOf(w1))));

    // 2. Detail view with bounded recent messages.
    final detail = textOf(
      await callTool(assistant, 'bot_orchestrator_board', {
        'chat': BotTools.idOf(coordThread),
        'messages': 1,
      }),
    );
    expect(detail, contains('Orchestrator:'));
    expect(detail, contains('board: "Mobile Orch"'));
    expect(detail, contains('STALL ALERT (#5): api-worker failed'));
    expect(detail, contains('- ui-worker | working'));
    expect(detail, contains('wt:feat/mobile-ui'));
    expect(detail, contains('- api-worker |'));
    expect(detail, contains('error: API timeout'));
    expect(detail, contains('showing 1 of'));
    expect(detail, contains('Checking timeout for api-worker before retrying'));

    // 3. Stuck filter narrows directly to the failed/blocked worker.
    final stuck = textOf(
      await callTool(assistant, 'bot_orchestrator_board', {
        'chat': BotTools.idOf(coordThread),
        'status': 'stuck',
        'messages': 0,
      }),
    );
    expect(stuck, contains('- api-worker'));
    expect(stuck, isNot(contains('- ui-worker')));
    expect(stuck, isNot(contains('Recent board messages')));

    // 4. Hidden worker id fails with actionable guidance naming coordinator.
    final workerErr = await callTool(assistant, 'bot_orchestrator_board', {
      'chat': BotTools.idOf(w1),
    });
    expect(workerErr['isError'], isTrue);
    expect(
      textOf(workerErr),
      allOf(
        contains('internal orchestrator worker'),
        contains(BotTools.idOf(coordThread)),
      ),
    );

    // 5. Regular non-orchestrator chat gets actionable redirect to session_read.
    final plainResult = textOf(
      await callTool(assistant, 'bot_orchestrator_board', {
        'chat': BotTools.idOf(plainThread),
      }),
    );
    expect(
      plainResult,
      allOf(contains('not in Orchestrator Mode'), contains('session_read')),
    );

    // 6. BotTools.lineOf unwraps <agent-message> cleanly instead of raw XML.
    expect(
      BotTools.lineOf(
        const UserMessageItem(
          text:
              '<agent-message from="ui-worker" session="s1">'
              'Board #4: card done</agent-message>',
        ),
      ),
      'From "ui-worker": Board #4: card done',
    );
  });

  test('bot_orchestrator_board reads persisted board for cold closed '
      'coordinator without opening its session', () async {
    const coldSessionId = 'cold-coord-1';
    await OrchestratorBoardStore.instance.appendEvent(
      coldSessionId,
      (seq) => OrchestratorEvent(
        seq: seq,
        type: OrchestratorEventType.title,
        ts: DateTime.utc(2026, 12, 28, 9, 0),
        title: 'Persisted Board',
      ),
    );
    await OrchestratorBoardStore.instance.appendEvent(
      coldSessionId,
      (seq) => OrchestratorEvent(
        seq: seq,
        type: OrchestratorEventType.spawn,
        ts: DateTime.utc(2026, 12, 28, 9, 1),
        name: 'cold-worker',
        sessionId: 'cold-w-1',
        agent: 'claude-code',
        model: 'claude-sonnet',
        brief: 'Audit',
      ),
    );
    await OrchestratorBoardStore.instance.appendEvent(
      coldSessionId,
      (seq) => OrchestratorEvent(
        seq: seq,
        type: OrchestratorEventType.post,
        ts: DateTime.utc(2026, 12, 28, 9, 5),
        from: 'cold-worker',
        text: '[done] All green',
        isDone: true,
      ),
    );
    final coldCatalog = _StaticCatalog([
      ProjectRecord(
        path: '/repo',
        sessions: [
          SessionRecord(
            id: coldSessionId,
            cwd: '/repo',
            title: 'Cold Coordinator',
            updatedAt: DateTime(2026, 12, 28, 9, 5),
          ),
        ],
      ),
    ]);
    late KernelDescriptor coldDescriptor;
    coldDescriptor = KernelDescriptor(
      id: 'cold-orch',
      label: 'Cold Orch',
      icon: Icons.smart_toy_rounded,
      description: '',
      catalog: coldCatalog,
      create: (_, {sessionId, resume = false, cwd, project}) =>
          _FakeKernel(coldDescriptor, sessionId: sessionId ?? 'cold-unused'),
    );
    final coldWorkspace = Workspace(
      kernels: [coldDescriptor],
      projects: [const Project('repo', '/repo')],
    )..load();
    addTearDown(coldWorkspace.dispose);
    await coldWorkspace.loaded;
    final coldThread = coldWorkspace.threads.singleWhere(
      (t) => t.id == coldSessionId,
    );
    expect(coldThread.isOpen, isFalse);

    final coldBots = Bots(
      workspace: coldWorkspace,
      folders: MemoryBotFolders(),
      store: MemoryPreferenceStore(),
      clock: () => DateTime(2026, 12, 28, 12, 0),
      computer: () async => 'Test Mac',
    );
    addTearDown(coldBots.dispose);
    await coldBots.start();
    final coldAssistant = coldBots.bots.single;
    final response =
        (await ClaudeSdkTools.handle({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/call',
              'params': {
                'name': 'bot_orchestrator_board',
                'arguments': {'chat': coldSessionId},
              },
            }, ClaudeSdkCall(cwd: coldAssistant.folder)))['result']
            as Map<String, Object?>;
    final coldDetail =
        ((response['content'] as List).single as Map)['text'] as String;
    expect(coldThread.isOpen, isFalse);
    expect(
      coldDetail,
      allOf(
        contains('board: "Persisted Board"'),
        contains('orchestrator(history)'),
        contains('- cold-worker'),
        contains('[done] All green'),
      ),
    );
  });

  test(
    'orchestrator permission boundaries and bot_prompt guidance stay strict',
    () async {
      late KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-orch',
        label: 'Fake Orch',
        icon: Icons.smart_toy_rounded,
        description: '',
        create: (_, {sessionId, resume = false, cwd, project}) =>
            _FakeKernel(descriptor, sessionId: sessionId ?? 's-1'),
      );

      final workspace = Workspace(
        kernels: [descriptor],
        projects: [const Project('repo', '/repo')],
      );
      addTearDown(workspace.dispose);

      final bots = Bots(
        workspace: workspace,
        folders: MemoryBotFolders(),
        store: MemoryPreferenceStore(),
        clock: () => DateTime(2026, 12, 28, 11, 0),
        computer: () async => 'Test Mac',
      );
      addTearDown(bots.dispose);
      await bots.start();
      OrchestratorTools.register(workspace: workspace);
      addTearDown(OrchestratorTools.unregister);

      final assistant = bots.bots.single;
      final chatOnlyObserver = bots.save(
        name: 'Observer',
        identity: 'Watches agents',
        abilities: const {BotAbility.agents},
        chatOnly: true,
        by: assistant,
      );
      final noAgentsBot = bots.save(
        name: 'Friend',
        identity: 'Only chats',
        abilities: const {},
        chatOnly: false,
        by: assistant,
      );

      Future<List<Map<String, Object?>>> listedTools(String cwd) async {
        final response = await ClaudeSdkTools.handle({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        }, ClaudeSdkCall(cwd: cwd));
        return ((response['result'] as Map)['tools'] as List)
            .cast<Map<String, Object?>>();
      }

      // Assistant (agents on, chatOnly off): gets bot_orchestrator_board, NEVER
      // gets coordinator/worker board mutation tools.
      final assistantTools = await listedTools(assistant.folder);
      final assistantNames = [for (final t in assistantTools) t['name']];
      expect(assistantNames, contains('bot_orchestrator_board'));
      expect(
        assistantTools.firstWhere(
          (t) => t['name'] == 'bot_orchestrator_board',
        )['_meta'],
        {'anthropic/alwaysLoad': true},
      );
      for (final forbidden in OrchestratorTools.names) {
        expect(assistantNames, isNot(contains(forbidden)));
      }

      // Chat-only bot with BotAbility.agents: gets bot_orchestrator_board
      // (alwaysLoad), keeps chatOnly tool restrictions, never gets board write tools.
      final observerTools = await listedTools(chatOnlyObserver.folder);
      final observerNames = [for (final t in observerTools) t['name']];
      expect(observerNames, contains('bot_orchestrator_board'));
      for (final forbidden in OrchestratorTools.names) {
        expect(observerNames, isNot(contains(forbidden)));
      }
      expect(BotPermissions.tools(chatOnlyObserver), ['WebSearch', 'WebFetch']);

      // Bot without BotAbility.agents: gets neither bot_orchestrator_board nor
      // session_* nor OrchestratorTools.
      final friendTools = await listedTools(noAgentsBot.folder);
      final friendNames = [for (final t in friendTools) t['name']];
      expect(friendNames, isNot(contains('bot_orchestrator_board')));
      expect(friendNames, isNot(contains('session_list')));
      for (final forbidden in OrchestratorTools.names) {
        expect(friendNames, isNot(contains(forbidden)));
      }

      // Non-bot project agent: never gets bot_orchestrator_board, still gets
      // OrchestratorTools.
      final projectNames = [
        for (final t in await listedTools('/repo')) t['name'],
      ];
      expect(projectNames, isNot(contains('bot_orchestrator_board')));
      expect(projectNames, containsAll(OrchestratorTools.names));

      // Prompt checks: Orchestrator Mode guidance appears ONLY when agents on.
      final assistantPrompt = botAbilities(
        assistant.copyWith(
          abilities: {...assistant.abilities, BotAbility.proactive},
        ),
      );
      expect(assistantPrompt, contains('Orchestrator Mode'));
      expect(assistantPrompt, contains('bot_orchestrator_board'));
      expect(assistantPrompt, contains('<bot_show_chat>'));
      expect(assistantPrompt, contains('read-only'));
      expect(
        assistantPrompt,
        contains('hidden workers do not send separate alerts'),
      );

      final friendPrompt = botAbilities(noAgentsBot);
      expect(friendPrompt, contains("You cannot see the user's agents"));
      expect(friendPrompt, isNot(contains('bot_orchestrator_board')));
      expect(friendPrompt, isNot(contains('Orchestrator Mode')));

      final observerPrompt = botAbilities(chatOnlyObserver);
      expect(
        observerPrompt,
        contains('You do not change files nor run commands'),
      );
      expect(observerPrompt, contains('bot_orchestrator_board'));
    },
  );
}

class _StaticCatalog implements SessionCatalog {
  const _StaticCatalog(this._projects);

  final List<ProjectRecord> _projects;

  @override
  Future<List<ProjectRecord>> projects() async => _projects;

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => [
    for (final project in _projects)
      if (project.path == cwd) ...project.sessions,
  ];

  @override
  Future<void> delete(String sessionId) async {}
}
