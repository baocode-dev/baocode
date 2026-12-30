import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/scheduler/schedule_control_server.dart';
import 'package:baocode/scheduler/schedule_store_io.dart';
import 'package:baocode/scheduler/scheduled_task.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/scheduler/workspace_schedule_dispatcher.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel_test.dart' show FakeCli;

void main() {
  group('TaskSchedulerService persistence & execution', () {
    late Directory tempDir;
    late File schedulesFile;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('baocode-scheduler-test-');
      schedulesFile = File(p.join(tempDir.path, 'schedules.json'));
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('persists atomically and recovers across restarts', () async {
      var now = DateTime(2026, 6, 15, 10, 0, 0);
      final store = FileScheduleStore(schedulesFile);
      final first = TaskSchedulerService(store: store, clock: () => now);
      await first.load();

      final cronTask = await first.createTask(
        cron: '*/15 * * * *',
        name: 'Periodic check',
        prompt: 'Inspect CI status',
        cwd: '/tmp/proj',
        sessionId: 'sess-1',
      );
      final onceTask = await first.createTask(
        delay: '5m',
        name: 'Reminder',
        prompt: 'Follow up',
        cwd: '/tmp/proj',
        newChat: true,
      );
      final pausedTask = await first.createTask(
        cron: '0 9 * * *',
        prompt: 'Paused daily',
        cwd: '/tmp/proj',
        sessionId: 'sess-1',
      );
      await first.pauseTask(pausedTask.id);
      await first.flush();
      first.dispose();

      // Verify schedules.json structure on disk.
      final raw = jsonDecode(schedulesFile.readAsStringSync()) as Map;
      expect(raw['version'], 1);
      expect((raw['tasks'] as List).length, 3);

      // Simulate app restart 20 minutes later:
      // - cronTask nextRunAt recomputes to 10:30 (no stampede for 10:15)
      // - onceTask (missed 10:05) schedules immediately (10:20)
      // - pausedTask stays disabled with null nextRunAt
      now = DateTime(2026, 6, 15, 10, 20, 0);
      final restarted = TaskSchedulerService(store: store, clock: () => now);
      await restarted.load();

      final recoveredCron = restarted.getTask(cronTask.id)!;
      expect(recoveredCron.enabled, isTrue);
      expect(recoveredCron.nextRunAt, DateTime(2026, 6, 15, 10, 30));
      expect(recoveredCron.sessionId, 'sess-1');

      final recoveredOnce = restarted.getTask(onceTask.id)!;
      expect(recoveredOnce.enabled, isTrue);
      expect(recoveredOnce.newChat, isTrue);
      expect(recoveredOnce.nextRunAt, now);

      final recoveredPaused = restarted.getTask(pausedTask.id)!;
      expect(recoveredPaused.enabled, isFalse);
      expect(recoveredPaused.nextRunAt, isNull);

      restarted.dispose();
    });

    test('backs up corrupt schedules.json before returning empty so save never destroys history', () async {
      final fixedNow = DateTime.utc(2026, 6, 15, 10, 0, 0);
      const corruptJson = '{"version": 1, "tasks": [BROKEN';
      schedulesFile.writeAsStringSync(corruptJson);

      final store = FileScheduleStore(schedulesFile, clock: () => fixedNow);
      final service = TaskSchedulerService(store: store, clock: () => fixedNow);
      await service.load();
      expect(service.tasks, isEmpty);

      final expectedBackup = File(
        '${schedulesFile.path}.corrupt-${fixedNow.millisecondsSinceEpoch}',
      );
      expect(expectedBackup.existsSync(), isTrue);
      expect(expectedBackup.readAsStringSync(), corruptJson);

      // Subsequent save writes a clean schedules.json while keeping the backup intact.
      await service.createTask(
        delay: '5m',
        prompt: 'Fresh task after corruption',
        newChat: true,
      );
      await service.flush();
      expect(expectedBackup.readAsStringSync(), corruptJson);
      final recovered = jsonDecode(schedulesFile.readAsStringSync()) as Map;
      expect((recovered['tasks'] as List).length, 1);

      // Also backs up syntactically valid JSON with invalid schema.
      final secondStamp = fixedNow.add(const Duration(seconds: 5));
      final store2 = FileScheduleStore(schedulesFile, clock: () => secondStamp);
      schedulesFile.writeAsStringSync('["not-an-object"]');
      expect(await store2.load(), isEmpty);
      final schemaBackup = File(
        '${schedulesFile.path}.corrupt-${secondStamp.millisecondsSinceEpoch}',
      );
      expect(schemaBackup.existsSync(), isTrue);
      expect(schemaBackup.readAsStringSync(), '["not-an-object"]');

      service.dispose();
    });

    test('one-shot completes after firing and formats header prompt', () async {
      var now = DateTime(2026, 6, 15, 10, 0, 0);
      final dispatched = <(String, String)>[];
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (task, prompt) async {
          dispatched.add((task.id, prompt));
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      await service.load();

      final task = await service.createTask(
        delay: '30s',
        name: 'Ping deploy',
        prompt: 'Check deployment logs',
        cwd: '/tmp/proj',
        sessionId: 'sess-1',
      );
      expect(task.nextRunAt, DateTime(2026, 6, 15, 10, 0, 30));

      now = DateTime(2026, 6, 15, 10, 0, 31);
      await service.processDueTasks();

      expect(dispatched, [
        (
          task.id,
          '[Scheduled Task ${task.id}: Ping deploy]\n\nCheck deployment logs',
        ),
      ]);
      final after = service.getTask(task.id)!;
      expect(after.enabled, isFalse);
      expect(after.runCount, 1);
      expect(after.lastRunAt, now);
      expect(after.nextRunAt, isNull);
      expect(after.lastError, isNull);

      // Cannot resume an exhausted one-shot task.
      await expectLater(
        service.resumeTask(task.id),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.message,
            'message',
            contains('already completed'),
          ),
        ),
      );
      service.dispose();
    });

    test('stops recurring cron task once maxRuns is reached', () async {
      var now = DateTime(2026, 6, 15, 10, 0, 0);
      var deliveries = 0;
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (_, _) async {
          deliveries++;
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      await service.load();

      final task = await service.createTask(
        cron: '*/10 * * * *',
        prompt: 'Poll build',
        maxRuns: 2,
        sessionId: 'sess-1',
      );
      expect(task.nextRunAt, DateTime(2026, 6, 15, 10, 10));

      now = DateTime(2026, 6, 15, 10, 10, 0);
      await service.processDueTasks();
      expect(deliveries, 1);
      expect(service.getTask(task.id)!.enabled, isTrue);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(
        service.getTask(task.id)!.nextRunAt,
        DateTime(2026, 6, 15, 10, 20),
      );

      now = DateTime(2026, 6, 15, 10, 20, 0);
      await service.processDueTasks();
      expect(deliveries, 2);
      final done = service.getTask(task.id)!;
      expect(done.enabled, isFalse);
      expect(done.runCount, 2);
      expect(done.nextRunAt, isNull);

      // Further ticks do not re-fire.
      now = DateTime(2026, 6, 15, 10, 30, 0);
      await service.processDueTasks();
      expect(deliveries, 2);
      service.dispose();
    });

    test('defers busy session without incrementing runCount, then delivers on idle', () async {
      var now = DateTime(2026, 6, 15, 10, 0, 0);
      var busy = true;
      var attempts = 0;
      var delivered = 0;

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        busyRetryDelay: const Duration(seconds: 5),
        dispatcher: (_, _) async {
          attempts++;
          if (busy) {
            return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
          }
          delivered++;
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      await service.load();

      final task = await service.createTask(
        delay: '10s',
        prompt: 'Run after busy turn',
        sessionId: 'sess-busy',
      );

      now = DateTime(2026, 6, 15, 10, 0, 10);
      await service.processDueTasks();
      expect(attempts, 1);
      expect(delivered, 0);
      expect(service.getTask(task.id)!.runCount, 0);
      expect(service.getTask(task.id)!.enabled, isTrue);

      // Before busyRetryDelay elapses, another due check does not hammer.
      now = DateTime(2026, 6, 15, 10, 0, 12);
      await service.processDueTasks();
      expect(attempts, 1);

      // Session becomes idle and wakes scheduler immediately.
      busy = false;
      service.wakeSoon();
      await pumpEventQueue();
      expect(attempts, 2);
      expect(delivered, 1);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(service.getTask(task.id)!.enabled, isFalse);

      service.dispose();
    });

    test('pause, resume, delete, and safety validations', () async {
      var now = DateTime(2026, 6, 15, 10, 0, 0);
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
      );
      await service.load();

      final task = await service.createTask(
        cron: '*/5 * * * *',
        prompt: 'Watch metrics',
        sessionId: 'sess-a',
      );
      final paused = await service.pauseTask(task.id);
      expect(paused.enabled, isFalse);
      expect(paused.nextRunAt, isNull);

      now = DateTime(2026, 6, 15, 10, 12, 0);
      final resumed = await service.resumeTask(task.id);
      expect(resumed.enabled, isTrue);
      expect(resumed.nextRunAt, DateTime(2026, 6, 15, 10, 15));

      await service.deleteTask(task.id);
      expect(service.getTask(task.id), isNull);
      await expectLater(
        service.deleteTask(task.id),
        throwsA(
          isA<ScheduleException>().having((e) => e.statusCode, 'code', 404),
        ),
      );

      // Validation errors (including missing sessionId when !newChat).
      await expectLater(
        service.createTask(delay: '10s', prompt: 'no session or new-chat'),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.message,
            'message',
            allOf(contains('--session'), contains('--new-chat')),
          ),
        ),
      );
      await expectLater(
        service.createTask(
          cron: '* * * * *',
          delay: '10s',
          prompt: 'both',
          newChat: true,
        ),
        throwsA(isA<ScheduleException>()),
      );
      await expectLater(
        service.createTask(prompt: 'missing trigger', newChat: true),
        throwsA(isA<ScheduleException>()),
      );
      await expectLater(
        service.createTask(delay: '10s', prompt: '   ', newChat: true),
        throwsA(isA<ScheduleException>()),
      );
      await expectLater(
        service.createTask(
          delay: '10s',
          prompt: 'x' * (ScheduledTask.maxPromptLength + 1),
          newChat: true,
        ),
        throwsA(isA<ScheduleException>()),
      );
      await expectLater(
        service.createTask(
          cron: '0 0 30 2 *',
          prompt: 'never matches',
          newChat: true,
        ),
        throwsA(isA<ScheduleException>()),
      );

      service.dispose();
    });
  });

  group('WorkspaceScheduleDispatcher', () {
    KernelDescriptor makeDescriptor(List<FakeCli> clis) {
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) {
          final cli = FakeCli();
          clis.add(cli);
          return ClaudeCodeKernel(descriptor, context, start: (_) async => cli);
        },
      );
      return descriptor;
    }

    test('delivers to existing session, defers while streaming, and supports --new-chat', () async {
      final clis = <FakeCli>[];
      final descriptor = makeDescriptor(clis);

      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-a');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-existing',
          title: 'Existing Chat',
          updatedAt: DateTime(2026, 6, 15, 10, 0),
          cwd: '/tmp/project-a',
        ),
      );
      final session = thread.session;
      await pumpEventQueue();

      var wakeCount = 0;
      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: () => wakeCount++,
      );
      addTearDown(dispatcher.dispose);

      // 1. Deliver to existing idle session.
      final task = ScheduledTask(
        id: 'sch_11111111',
        name: 'Check tests',
        prompt: 'Run unit tests',
        cwd: '/tmp/project-a',
        sessionId: 'sess-existing',
        spec: ScheduleSpec.once(DateTime(2026, 6, 15, 10, 1)),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final firstResult = await dispatcher.dispatch(
        task,
        TaskSchedulerService.formatDispatchPrompt(task),
      );
      expect(firstResult.outcome, ScheduleDispatchOutcome.delivered);
      await pumpEventQueue();
      expect(clis.first.users, hasLength(1));
      expect(
        jsonEncode(clis.first.users.last),
        contains('[Scheduled Task sch_11111111: Check tests]'),
      );

      // 2. While streaming: matches root and subdirectory, defers second dispatch.
      expect(session.isStreaming, isTrue);
      expect(
        dispatcher.resolveSessionIdForCwd('/tmp/project-a/packages/sub'),
        'sess-existing',
      );
      final secondResult = await dispatcher.dispatch(
        task,
        '[Scheduled Task sch_11111111: Check tests]\n\nSecond run',
      );
      expect(secondResult.outcome, ScheduleDispatchOutcome.deferredBusy);
      expect(dispatcher.idleWatcherCount, 1);
      expect(wakeCount, 0);

      // Finishing the streaming turn wakes the scheduler automatically.
      clis.first.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);
      expect(dispatcher.idleWatcherCount, 0);
      expect(wakeCount, 1);

      // 3. --new-chat creates a fresh thread and delivers to it.
      final newChatTask = ScheduledTask(
        id: 'sch_22222222',
        name: 'Fresh chat',
        prompt: 'Daily summary',
        cwd: '/tmp/project-a',
        newChat: true,
        spec: ScheduleSpec.once(DateTime(2026, 6, 15, 10, 2)),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final beforeCount = workspace.threads.length;
      final newChatResult = await dispatcher.dispatch(
        newChatTask,
        TaskSchedulerService.formatDispatchPrompt(newChatTask),
      );
      expect(newChatResult.outcome, ScheduleDispatchOutcome.delivered);
      expect(workspace.threads.length, beforeCount + 1);
      await pumpEventQueue();
      expect(clis.length, 2);
      expect(
        jsonEncode(clis.last.users.single),
        contains('[Scheduled Task sch_22222222: Fresh chat]'),
      );

      // 4. Missing target session returns actionable failure.
      final missingTask = task.copyWith(sessionId: 'sess-gone');
      final missingResult = await dispatcher.dispatch(missingTask, 'hi');
      expect(missingResult.outcome, ScheduleDispatchOutcome.failed);
      expect(missingResult.error, contains('sess-gone'));
    });

    test('resolveSessionForCwd never misbinds across projects and returns ambiguous on concurrent same-cwd sessions', () async {
      final clis = <FakeCli>[];
      final descriptor = makeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final projA = workspace.projectAt('/tmp/project-a');
      final t1 = workspace.startAgent(
        projA,
        resume: SessionRecord(
          id: 'sess-a1',
          title: 'A1',
          updatedAt: DateTime(2026, 6, 15, 10, 0),
          cwd: '/tmp/project-a',
        ),
      );
      final t2 = workspace.startAgent(
        projA,
        resume: SessionRecord(
          id: 'sess-a2',
          title: 'A2',
          updatedAt: DateTime(2026, 6, 15, 10, 1),
          cwd: '/tmp/project-a',
        ),
      );

      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: () {},
      );
      addTearDown(dispatcher.dispose);

      // Start only t1 streaming in /tmp/project-a.
      t1.session.send(const ComposerMessage(text: 'work in A1'));
      await pumpEventQueue();
      expect(t1.session.isStreaming, isTrue);

      // Exact match in /tmp/project-a resolves cleanly.
      expect(dispatcher.resolveSessionForCwd('/tmp/project-a'), (
        status: ScheduleSessionResolutionStatus.resolved,
        sessionId: 'sess-a1',
      ));

      // Cross-project cwd MUST NOT fall back to Project A's single streaming session.
      expect(dispatcher.resolveSessionForCwd('/tmp/project-b'), (
        status: ScheduleSessionResolutionStatus.notFound,
        sessionId: null,
      ));

      // Empty cwd allows single-streaming fallback.
      expect(dispatcher.resolveSessionForCwd(''), (
        status: ScheduleSessionResolutionStatus.resolved,
        sessionId: 'sess-a1',
      ));

      // Start a second concurrent streaming session in /tmp/project-a and
      // focus t1 as workspace.current: MUST return ambiguous (never guess).
      t2.session.send(const ComposerMessage(text: 'work in A2'));
      await pumpEventQueue();
      expect(t2.session.isStreaming, isTrue);
      workspace.select(t1);

      expect(dispatcher.resolveSessionForCwd('/tmp/project-a'), (
        status: ScheduleSessionResolutionStatus.ambiguous,
        sessionId: null,
      ));
      expect(dispatcher.resolveSessionForCwd(''), (
        status: ScheduleSessionResolutionStatus.ambiguous,
        sessionId: null,
      ));
    });

    test('prunes _idleWatchers when a busy session is deleted and disposes without ChangeNotifier errors', () async {
      final clis = <FakeCli>[];
      final descriptor = makeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-del');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-delete-me',
          title: 'To Delete',
          updatedAt: DateTime(2026, 6, 15, 10, 0),
          cwd: '/tmp/project-del',
        ),
      );
      final session = thread.session;
      session.send(const ComposerMessage(text: 'busy turn'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);

      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: () {},
      );

      final task = ScheduledTask(
        id: 'sch_del12345',
        name: 'Deferred task',
        prompt: 'Check after busy',
        cwd: '/tmp/project-del',
        sessionId: 'sess-delete-me',
        spec: ScheduleSpec.once(DateTime(2026, 6, 15, 10, 5)),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final res = await dispatcher.dispatch(
        task,
        TaskSchedulerService.formatDispatchPrompt(task),
      );
      expect(res.outcome, ScheduleDispatchOutcome.deferredBusy);
      expect(dispatcher.idleWatcherCount, 1);

      // User deletes the thread while deferredBusy watcher is attached:
      // Workspace.delete immediately disposes thread.session.
      workspace.delete(thread);
      expect(session.isDisposed, isTrue);
      expect(dispatcher.idleWatcherCount, 0);

      // Disposing the dispatcher must not throw debugAssertNotDisposed.
      expect(() => dispatcher.dispose(), returnsNormally);
    });

    test('waking on idle does not re-enter sync kernel stream or brick subsequent sends', () async {
      final clis = <FakeCli>[];
      final descriptor = makeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-reentry');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-reentry',
          title: 'Reentry Chat',
          updatedAt: DateTime(2026, 6, 15, 10, 0),
          cwd: '/tmp/project-reentry',
        ),
      );
      final session = thread.session;
      await pumpEventQueue();

      var now = DateTime(2026, 6, 15, 10, 0, 0);
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
      );
      await service.load();
      addTearDown(service.dispose);

      // Wire dispatcher exactly as IoBuiltinScheduler.attachWorkspace does.
      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: workspace,
        onSessionIdle: service.wakeSoon,
      );
      addTearDown(dispatcher.dispose);
      service.dispatcher = dispatcher.dispatch;

      // Start an active turn on the session.
      session.send(const ComposerMessage(text: 'initial busy turn'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(clis.single.users, hasLength(1));

      // Schedule a due cron task on the busy session -> defers and attaches idle watcher.
      final task = await service.createTask(
        cron: '*/20 * * * *',
        name: 'v5-train-monitor',
        prompt: 'Check training status',
        cwd: '/tmp/project-reentry',
        sessionId: 'sess-reentry',
      );
      now = DateTime(2026, 6, 15, 10, 20, 0);
      await service.processDueTasks();
      expect(service.getTask(task.id)!.runCount, 0);
      expect(service.getTask(task.id)!.lastError, isNull);
      expect(dispatcher.idleWatcherCount, 1);

      // Complete turn 1: previously this synchronously re-entered KernelEventSource.emit
      // inside TurnEnded, throwing "Cannot fire new event. Controller is already firing
      // an event" and leaving ClaudeCodeKernel._turn permanently non-null while UI was idle.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();

      final afterWake = service.getTask(task.id)!;
      expect(afterWake.lastError, isNull);
      expect(afterWake.runCount, 1);
      expect(dispatcher.idleWatcherCount, 0);
      expect(session.isStreaming, isTrue);
      expect(clis.single.users, hasLength(2));
      expect(
        jsonEncode(clis.single.users.last),
        contains('[Scheduled Task ${task.id}: v5-train-monitor]'),
      );

      // Complete the scheduled turn and ensure follow-up user messages start immediately
      // rather than getting stuck queued behind a phantom turn.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isFalse);

      session.send(const ComposerMessage(text: 'follow-up user prompt'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(3));
      expect(
        jsonEncode(clis.single.users.last),
        contains('follow-up user prompt'),
      );
    });

    test('deferred scheduled wake lets user-queued prompt run before scheduled task', () async {
      final clis = <FakeCli>[];
      final descriptor = makeDescriptor(clis);
      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);

      final project = workspace.projectAt('/tmp/project-priority');
      final thread = workspace.startAgent(
        project,
        resume: SessionRecord(
          id: 'sess-priority',
          title: 'Priority Chat',
          updatedAt: DateTime(2026, 6, 15, 10, 0),
          cwd: '/tmp/project-priority',
        ),
      );
      final session = thread.session;
      await pumpEventQueue();

      var now = DateTime(2026, 6, 15, 10, 0, 0);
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

      // Turn 1 is active, and the user queues a follow-up message behind it.
      session.send(const ComposerMessage(text: 'turn 1'));
      await pumpEventQueue();
      session.send(const ComposerMessage(text: 'user queued turn 2'));
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, hasLength(1));

      // A scheduled task also becomes due while turn 1 is active.
      final task = await service.createTask(
        delay: '10s',
        name: 'Periodic check',
        prompt: 'Scheduled turn 3',
        cwd: '/tmp/project-priority',
        sessionId: 'sess-priority',
      );
      now = DateTime(2026, 6, 15, 10, 0, 10);
      await service.processDueTasks();
      expect(service.getTask(task.id)!.runCount, 0);

      // Turn 1 finishes: the user's queued message must take over first,
      // keeping the scheduled task deferred until turn 2 finishes.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(session.queued, isEmpty);
      expect(clis.single.users, hasLength(2));
      expect(
        jsonEncode(clis.single.users.last),
        contains('user queued turn 2'),
      );
      expect(service.getTask(task.id)!.runCount, 0);
      expect(service.getTask(task.id)!.lastError, isNull);

      // Turn 2 finishes: now the session is truly idle and the scheduled task runs.
      clis.single.push({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
      });
      await pumpEventQueue();
      expect(session.isStreaming, isTrue);
      expect(service.getTask(task.id)!.runCount, 1);
      expect(service.getTask(task.id)!.lastError, isNull);
      expect(clis.single.users, hasLength(3));
      expect(jsonEncode(clis.single.users.last), contains('Scheduled turn 3'));
    });
  });
}
