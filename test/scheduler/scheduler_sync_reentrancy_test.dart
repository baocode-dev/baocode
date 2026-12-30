import 'dart:async';
import 'dart:convert';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/codex/codex_kernel.dart';
import 'package:baocode/kernel/codex/codex_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/scheduler/scheduled_task.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/scheduler/workspace_schedule_dispatcher.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli;

/// Subclass of [ClaudeCodeKernel] that can enforce strict non-reentrant
/// synchronous emission (matching a raw `StreamController.broadcast(sync: true)`)
/// and inject failures during `_beginTurn` / `_startTurn`.
class _StrictSyncClaudeKernel extends ClaudeCodeKernel {
  _StrictSyncClaudeKernel(
    super.descriptor,
    super.context, {
    required super.start,
  });

  bool _firing = false;
  bool failOnReentrantEmit = false;
  bool failNextTurnStarted = false;
  bool failNextPostStartEmit = false;

  @override
  void emit(KernelEvent event) {
    if (failOnReentrantEmit && _firing) {
      throw StateError(
        'Bad state: Cannot fire new event. Controller is already firing an event',
      );
    }
    if (failNextTurnStarted && event is TurnStarted) {
      failNextTurnStarted = false;
      throw StateError(
        'Bad state: Cannot fire new event. Controller is already firing an event',
      );
    }
    if (failNextPostStartEmit &&
        (event is ActivityReported || event is ItemUpserted)) {
      failNextPostStartEmit = false;
      throw StateError('Simulated post-TurnStarted emit failure');
    }
    _firing = true;
    try {
      super.emit(event);
    } finally {
      _firing = false;
    }
  }
}

class _ThrowingCodexKernel extends CodexKernel {
  _ThrowingCodexKernel(super.descriptor, super.transport);

  bool failNextTurnStarted = false;

  @override
  void emit(KernelEvent event) {
    if (failNextTurnStarted && event is TurnStarted) {
      failNextTurnStarted = false;
      throw StateError(
        'Bad state: Cannot fire new event. Controller is already firing an event',
      );
    }
    super.emit(event);
  }
}

class _FakeCodexTransport implements CodexTransport {
  final StreamController<Map<String, Object?>> _incoming =
      StreamController<Map<String, Object?>>.broadcast();
  final List<Map<String, Object?>> written = [];

  @override
  Stream<Map<String, Object?>> get messages => _incoming.stream;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    final id = message['id'];
    final method = message['method'] as String?;
    if (id == null || method == null) return;
    switch (method) {
      case 'initialize':
        _incoming.add({'id': id, 'result': const <String, Object?>{}});
      case 'thread/start':
        _incoming.add({
          'id': id,
          'result': {
            'thread': {'id': 'thread-1'},
          },
        });
      case 'turn/start':
        final turnNumber = written
            .where((m) => m['method'] == 'turn/start')
            .length;
        _incoming.add({
          'id': id,
          'result': {
            'turn': {'id': 'srv-turn-$turnNumber'},
          },
        });
    }
  }

  void completeTurn(String serverTurnId, {String status = 'completed'}) {
    _incoming.add({
      'method': 'turn/completed',
      'params': {
        'turn': {'id': serverTurnId, 'status': status},
      },
    });
  }

  @override
  void close() {
    if (!_incoming.isClosed) unawaited(_incoming.close());
  }
}

void main() {
  KernelDescriptor makeClaudeDescriptor(
    List<FakeCli> clis, {
    List<_StrictSyncClaudeKernel>? kernels,
    bool failOnReentrantEmit = true,
  }) {
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome_rounded,
      description: '',
      create: (context) {
        final cli = FakeCli();
        clis.add(cli);
        final kernel = _StrictSyncClaudeKernel(
          descriptor,
          context,
          start: (_) async => cli,
        )..failOnReentrantEmit = failOnReentrantEmit;
        kernels?.add(kernel);
        return kernel;
      },
    );
    return descriptor;
  }

  group('Scheduler synchronous reentrancy regression', () {
    test('deferred scheduled task wakes after TurnEnded without StateError and never wedges subsequent user messages', () async {
      final clis = <FakeCli>[];
      final descriptor = makeClaudeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-reentrancy');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-live',
          title: 'Live Chat',
          updatedAt: DateTime(2026, 12, 30, 10, 59),
          cwd: '/tmp/project-reentrancy',
        ),
      );
      final session = thread.session;

      var now = DateTime(2026, 12, 30, 10, 59, 0);
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
      );
      await service.load();
      addTearDown(service.dispose);

      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: service.wakeSoon,
      );
      addTearDown(dispatcher.dispose);
      service.dispatcher = dispatcher.dispatch;

      final task = await service.createTask(
        cron: '*/20 * * * *',
        name: 'v5-train-monitor',
        prompt: 'Check v5 training progress',
        cwd: '/tmp/project-reentrancy',
        sessionId: 'sess-live',
      );
      expect(task.nextRunAt, DateTime(2026, 12, 30, 11, 0, 0));

      // 1. User sends a turn; session becomes streaming.
      session.send(const ComposerMessage(text: 'First user prompt'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(clis.single.users, hasLength(1));

      // 2. Scheduled task becomes due while the session is busy -> deferredBusy
      //    and _watchUntilIdle attaches a ChangeNotifier listener to session.
      now = DateTime(2026, 12, 30, 11, 0, 0);
      await service.processDueTasks();
      expect(dispatcher.idleWatcherCount, 1);
      expect(service.getTask(task.id)!.runCount, 0);
      expect(service.getTask(task.id)!.lastError, isNull);

      // 3. Running turn finishes synchronously via sync:true TurnEnded stream.
      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          now = DateTime(2026, 12, 30, 11, 0, 19);
          clis.single.push({
            'type': 'result',
            'subtype': 'success',
            'is_error': false,
          });
          await pumpEventQueue();
        },
        (error, _) {
          uncaught.add(error);
        },
      );

      // Zero StateError / uncaught errors; scheduled task delivered cleanly.
      expect(uncaught, isEmpty);
      final updatedTask = service.getTask(task.id)!;
      expect(updatedTask.lastError, isNull);
      expect(updatedTask.runCount, 1);
      expect(dispatcher.idleWatcherCount, 0);
      expect(session.isStreaming, isTrue);
      expect(clis.single.users, hasLength(2));
      expect(
        jsonEncode(clis.single.users.last),
        contains('[Scheduled Task ${task.id}: v5-train-monitor]'),
      );

      // 4. Scheduled turn finishes.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
      expect(session.queued, isEmpty);

      // 5. Subsequent user message executes immediately instead of getting
      //    trapped in a ghost queue behind a stuck kernel._turn.
      final followUpId = session.send(
        const ComposerMessage(text: 'Pick option 2 and summarize recent fixes'),
      );
      expect(followUpId, isNotNull);
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(3));
      expect(
        jsonEncode(clis.single.users.last),
        contains('Pick option 2 and summarize recent fixes'),
      );

      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
    });

    test('TaskSchedulerService.wakeSoon always defers asynchronously and cancels pending timer on dispose', () async {
      final clis = <FakeCli>[];
      final descriptor = makeClaudeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-wake');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-wake',
          title: 'Wake Chat',
          updatedAt: DateTime(2026, 12, 30, 10, 0),
          cwd: '/tmp/project-wake',
        ),
      );
      final session = thread.session;

      var now = DateTime(2026, 12, 30, 10, 0, 0);
      var dispatchCalls = 0;
      var insideListener = false;
      var reenteredSynchronously = false;

      late final TaskSchedulerService service;
      service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (task, prompt) async {
          dispatchCalls++;
          if (insideListener) reenteredSynchronously = true;
          if (session.isStreaming) {
            return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
          }
          session.send(ComposerMessage(text: prompt));
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      await service.load();
      addTearDown(service.dispose);

      final task = await service.createTask(
        delay: '10s',
        prompt: 'Deferred prompt',
        sessionId: 'sess-wake',
      );

      session.send(const ComposerMessage(text: 'Busy turn'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);

      now = DateTime(2026, 12, 30, 10, 0, 10);
      await service.processDueTasks();
      expect(dispatchCalls, 1);

      // Wire wakeSoon directly into ChatSession's synchronous listener
      // (bypassing WorkspaceScheduleDispatcher) to verify TaskSchedulerService
      // itself never re-enters processDueTasks() inline.
      late final VoidCallback directListener;
      directListener = () {
        if (!session.isStreaming) {
          session.removeListener(directListener);
          insideListener = true;
          try {
            service.wakeSoon();
          } finally {
            insideListener = false;
          }
        }
      };
      session.addListener(directListener);

      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      expect(reenteredSynchronously, isFalse);
      expect(dispatchCalls, 1);

      await pumpEventQueue();
      expect(reenteredSynchronously, isFalse);
      expect(dispatchCalls, 2);
      expect(service.getTask(task.id)!.lastError, isNull);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(session.isStreaming, isTrue);

      // Also verify dispose() cancels a pending immediate wakeSoon() timer.
      var disposedCalls = 0;
      final disposable = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (_, _) async {
          disposedCalls++;
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      await disposable.load();
      await disposable.createTask(
        delay: '10s',
        prompt: 'Cancelled before fire',
        newChat: true,
      );
      now = now.add(const Duration(seconds: 15));
      disposable.wakeSoon();
      disposable.dispose();
      await pumpEventQueue();
      expect(disposedCalls, 0);
    });

    test('WorkspaceScheduleDispatcher._watchUntilIdle decouples synchronous onSessionIdle and respects queued user messages', () async {
      final clis = <FakeCli>[];
      final descriptor = makeClaudeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-disp');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-disp',
          title: 'Dispatcher Chat',
          updatedAt: DateTime(2026, 12, 30, 10, 0),
          cwd: '/tmp/project-disp',
        ),
      );
      final session = thread.session;

      final task = ScheduledTask(
        id: 'sch_syncidle',
        name: 'After queued user turn',
        prompt: 'Scheduled follow-up',
        cwd: '/tmp/project-disp',
        sessionId: 'sess-disp',
        spec: ScheduleSpec.once(DateTime(2026, 12, 30, 10, 1)),
        createdAt: DateTime(2026, 12, 30, 10, 0),
      );

      final outcomes = <ScheduleDispatchOutcome>[];
      late final WorkspaceScheduleDispatcher dispatcher;
      // Pass a callback that calls dispatch() synchronously without going
      // through TaskSchedulerService, proving WorkspaceScheduleDispatcher
      // itself exits the TurnEnded synchronous stack before invoking it.
      dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: () {
          unawaited(
            dispatcher
                .dispatch(task, TaskSchedulerService.formatDispatchPrompt(task))
                .then((res) => outcomes.add(res.outcome)),
          );
        },
      );
      addTearDown(dispatcher.dispose);

      // Turn 1 running + user queues Turn 2 while busy.
      session.send(const ComposerMessage(text: 'User turn 1'));
      await pumpEventQueue();
      session.send(const ComposerMessage(text: 'User queued turn 2'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, hasLength(1));

      final firstTry = await dispatcher.dispatch(
        task,
        TaskSchedulerService.formatDispatchPrompt(task),
      );
      expect(firstTry.outcome, ScheduleDispatchOutcome.deferredBusy);
      expect(dispatcher.idleWatcherCount, 1);

      // Turn 1 ends -> ClaudeCodeKernel synchronously starts queued Turn 2.
      // Because the idle wakeup is asynchronous, the dispatcher sees Turn 2
      // already streaming and defers again instead of preempting the user.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(outcomes, [ScheduleDispatchOutcome.deferredBusy]);
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(2));
      expect(
        jsonEncode(clis.single.users.last),
        contains('User queued turn 2'),
      );

      // Turn 2 ends -> now truly idle, scheduled task delivers cleanly.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(outcomes, [
        ScheduleDispatchOutcome.deferredBusy,
        ScheduleDispatchOutcome.delivered,
      ]);
      expect(session.isStreaming, isTrue);
      expect(clis.single.users, hasLength(3));
      expect(
        jsonEncode(clis.single.users.last),
        contains('[Scheduled Task sch_syncidle: After queued user turn]'),
      );

      // Verify disposing right after TurnEnded cancels pending idle wake.
      var wakeAfterDispose = 0;
      final ephemeral = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: () => wakeAfterDispose++,
      );
      final deferred = await ephemeral.dispatch(task, 'will dispose');
      expect(deferred.outcome, ScheduleDispatchOutcome.deferredBusy);
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      ephemeral.dispose();
      await pumpEventQueue();
      expect(wakeAfterDispose, 0);
    });
  });

  group('Kernel turn-start exception rollback prevents ghost turns', () {
    test('ClaudeCodeKernel._beginTurn rolls back _turn when emit(TurnStarted) throws StateError so next message starts normally', () async {
      final clis = <FakeCli>[];
      final kernels = <_StrictSyncClaudeKernel>[];
      final descriptor = makeClaudeDescriptor(
        clis,
        kernels: kernels,
        failOnReentrantEmit: false,
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      final kernel = kernels.single;
      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      // 1. Run and finish turn-1 normally.
      kernel.send(const KernelTurn(id: 'turn-1', text: 'first'));
      await pumpEventQueue();
      expect(clis.single.users, hasLength(1));

      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);

      // 2. Force emit(TurnStarted) to throw StateError inside _beginTurn.
      kernel.failNextTurnStarted = true;
      expect(
        () => kernel.send(const KernelTurn(id: 'turn-failed', text: 'boom')),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Cannot fire new event'),
          ),
        ),
      );
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
      expect(clis.single.users, hasLength(1));

      // 3. Sending the next turn MUST start immediately (never queued behind
      //    a ghost 'turn-failed' stuck in ClaudeCodeKernel._turn).
      events.clear();
      kernel.send(const KernelTurn(id: 'turn-2', text: 'after rollback'));
      await pumpEventQueue();

      expect(
        events.whereType<TurnStarted>().map((e) => e.turnId),
        contains('turn-2'),
      );
      final userItems = events
          .whereType<ItemUpserted>()
          .where((e) => e.id == 'turn-2')
          .map((e) => e.item)
          .whereType<UserMessageItem>()
          .toList();
      expect(userItems, hasLength(1));
      expect(userItems.single.queued, isFalse);
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(2));
      expect(jsonEncode(clis.single.users.last), contains('after rollback'));

      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);

      // 4. Also verify rollback if an error is thrown AFTER TurnStarted was
      //    emitted (e.g. during _translator.begin()).
      kernel.failNextPostStartEmit = true;
      expect(
        () => kernel.send(
          const KernelTurn(id: 'turn-post-fail', text: 'post boom'),
        ),
        throwsA(isA<StateError>()),
      );
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
      expect(clis.single.users, hasLength(2));

      kernel.send(const KernelTurn(id: 'turn-3', text: 'recovered again'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(3));
      expect(jsonEncode(clis.single.users.last), contains('recovered again'));
    });

    test('ChatSession.send cleans up pending queue metadata when kernel.send throws synchronously', () async {
      final clis = <FakeCli>[];
      final kernels = <_StrictSyncClaudeKernel>[];
      final descriptor = makeClaudeDescriptor(clis, kernels: kernels);
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);

      session.send(const ComposerMessage(text: 'turn 1'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);

      Object? syncError;
      var fired = false;
      void badListener() {
        if (!fired && !session.isStreaming) {
          fired = true;
          session.removeListener(badListener);
          try {
            session.send(const ComposerMessage(text: 'reentrant via session'));
          } on Object catch (error) {
            syncError = error;
          }
        }
      }

      session.addListener(badListener);
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();

      expect(syncError, isA<StateError>());
      expect(session.isStreaming, isFalse);
      expect(session.queued, isEmpty);

      // Next user send works cleanly with zero ghost queue items.
      final nextTurnId = session.send(
        const ComposerMessage(text: 'healthy follow-up'),
      );
      expect(nextTurnId, isNotNull);
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(2));
      expect(jsonEncode(clis.single.users.last), contains('healthy follow-up'));
    });

    test('CodexKernel.send rolls back _turn when emit(TurnStarted) throws StateError so next message starts normally', () async {
      final transport = _FakeCodexTransport();
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.bolt_rounded,
        description: '',
        create: (_) => _ThrowingCodexKernel(descriptor, transport),
      );
      final kernel = _ThrowingCodexKernel(descriptor, transport);
      addTearDown(kernel.dispose);

      final events = <KernelEvent>[];
      final sub = kernel.events.listen(events.add);
      addTearDown(sub.cancel);

      kernel.send(const KernelTurn(id: 'cx-1', text: 'first'));
      await pumpEventQueue();
      transport.completeTurn('srv-turn-1');
      await pumpEventQueue();

      kernel.failNextTurnStarted = true;
      expect(
        () => kernel.send(const KernelTurn(id: 'cx-failed', text: 'boom')),
        throwsA(isA<StateError>()),
      );

      // Same turn id can be retried cleanly because both _turn and _sentTurns
      // were rolled back on TurnStarted failure.
      events.clear();
      kernel.send(const KernelTurn(id: 'cx-failed', text: 'retry same id'));
      await pumpEventQueue();
      expect(events.whereType<TurnStarted>().map((e) => e.turnId), [
        'cx-failed',
      ]);
      transport.completeTurn('srv-turn-2');
      await pumpEventQueue();
      expect(events.whereType<TurnEnded>().map((e) => e.turnId), ['cx-failed']);
    });
  });
}
