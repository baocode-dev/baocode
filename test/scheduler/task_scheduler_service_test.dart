import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/l10n/app_localizations_en.dart';
import 'package:baocode/l10n/app_localizations_zh.dart';
import 'package:baocode/scheduler/cron_expression.dart';
import 'package:baocode/scheduler/schedule_control_server.dart';
import 'package:baocode/scheduler/schedule_formatter.dart';
import 'package:baocode/scheduler/schedule_store_io.dart';
import 'package:baocode/scheduler/scheduled_task.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/scheduler/workspace_schedule_dispatcher.dart';
import 'package:baocode/workspace/preference_store.dart';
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
  });

  group('TaskSchedulerService updateTask & runTaskNow', () {
    test(
      'updateTask preserves identity, updates spec/target, and persists',
      () async {
        var now = DateTime(2026, 6, 15, 10, 0);
        final store = MemoryScheduleStore();
        final service = TaskSchedulerService(store: store, clock: () => now);
        addTearDown(service.dispose);
        await service.load();

        final created = await service.createTask(
          cron: '*/15 * * * *',
          prompt: 'Initial check',
          name: 'Initial',
          sessionId: 'sess-1',
          cwd: '/tmp/a',
        );

        final updated = await service.updateTask(
          created.id,
          cron: '0 9 * * 1-5',
          prompt: 'Updated weekday report',
          name: 'Weekday Report',
          maxRuns: 10,
          newChat: true,
          cwd: '/tmp/b',
        );

        expect(updated.id, created.id);
        expect(updated.createdAt, created.createdAt);
        expect(updated.name, 'Weekday Report');
        expect(updated.prompt, 'Updated weekday report');
        expect(updated.cron, '0 9 * * 1-5');
        expect(updated.maxRuns, 10);
        expect(updated.newChat, isTrue);
        expect(updated.sessionId, isNull);
        expect(updated.cwd, '/tmp/b');
        expect(updated.nextRunAt, DateTime(2026, 6, 16, 9, 0));
        expect(store.saved.single.name, 'Weekday Report');
      },
    );

    test(
      'updateTask resets runCount when rescheduling a completed one-shot task',
      () async {
        var now = DateTime(2026, 6, 15, 10, 0);
        final store = MemoryScheduleStore();
        final service = TaskSchedulerService(
          store: store,
          clock: () => now,
          dispatcher: (_, _) async =>
              (outcome: ScheduleDispatchOutcome.delivered, error: null),
        );
        addTearDown(service.dispose);
        await service.load();

        final created = await service.createTask(
          delay: '5m',
          prompt: 'Ping once',
          newChat: true,
          cwd: '/tmp/a',
        );
        now = DateTime(2026, 6, 15, 10, 6);
        await service.processDueTasks();
        expect(service.getTask(created.id)!.isExhausted, isTrue);
        expect(service.getTask(created.id)!.enabled, isFalse);

        final rescheduled = await service.updateTask(
          created.id,
          runAt: DateTime(2026, 6, 15, 12, 0).toIso8601String(),
          prompt: 'Ping again',
          newChat: true,
          cwd: '/tmp/a',
          enabled: true,
        );
        expect(rescheduled.enabled, isTrue);
        expect(rescheduled.runCount, 0);
        expect(rescheduled.isExhausted, isFalse);
        expect(rescheduled.nextRunAt, DateTime(2026, 6, 15, 12, 0));
      },
    );

    test(
      'runTaskNow delivers immediately while preserving paused state',
      () async {
        var now = DateTime(2026, 6, 15, 10, 0);
        final delivered = <String>[];
        final store = MemoryScheduleStore();
        final service = TaskSchedulerService(
          store: store,
          clock: () => now,
          dispatcher: (task, formatted) async {
            delivered.add(formatted);
            return (outcome: ScheduleDispatchOutcome.delivered, error: null);
          },
        );
        addTearDown(service.dispose);
        await service.load();

        final task = await service.createTask(
          cron: '0 9 * * *',
          prompt: 'Run manually',
          name: 'Manual Check',
          newChat: true,
          cwd: '/tmp/a',
        );
        await service.pauseTask(task.id);
        expect(service.getTask(task.id)!.enabled, isFalse);

        now = DateTime(2026, 6, 15, 10, 30);
        final res = await service.runTaskNow(task.id);
        expect(res.outcome, ScheduleDispatchOutcome.delivered);
        expect(delivered, hasLength(1));

        final after = service.getTask(task.id)!;
        expect(after.enabled, isFalse);
        expect(after.nextRunAt, isNull);
        expect(after.runCount, 1);
        expect(after.lastRunAt, now);
        expect(after.lastError, isNull);
      },
    );

    test(
      'runTaskNow records error on failed dispatch without disabling cron',
      () async {
        var now = DateTime(2026, 6, 15, 10, 0);
        final service = TaskSchedulerService(
          store: MemoryScheduleStore(),
          clock: () => now,
          dispatcher: (_, _) async => (
            outcome: ScheduleDispatchOutcome.failed,
            error: 'Target session missing',
          ),
        );
        addTearDown(service.dispose);
        await service.load();

        final task = await service.createTask(
          cron: '*/10 * * * *',
          prompt: 'Check',
          sessionId: 'sess-missing',
        );

        final res = await service.runTaskNow(task.id);
        expect(res.outcome, ScheduleDispatchOutcome.failed);
        final after = service.getTask(task.id)!;
        expect(after.enabled, isTrue);
        expect(after.lastError, 'Target session missing');
      },
    );

    test('runTaskNow deferredBusy retries on wakeSoon for paused task while preserving paused state', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      var busy = true;
      final dispatches = <String>[];
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (task, _) async {
          dispatches.add(task.id);
          if (busy) {
            return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
          }
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      addTearDown(service.dispose);
      await service.load();

      final task = await service.createTask(
        cron: '0 9 * * *',
        prompt: 'Paused manual trigger',
        name: 'Paused Manual',
        newChat: true,
        cwd: '/tmp/a',
      );
      await service.pauseTask(task.id);

      final first = await service.runTaskNow(task.id);
      expect(first.outcome, ScheduleDispatchOutcome.deferredBusy);
      expect(dispatches, [task.id]);
      expect(service.getTask(task.id)!.runCount, 0);

      // Target session becomes idle and notifies wakeSoon(): the pending
      // manual run fires automatically and preserves paused state.
      busy = false;
      now = DateTime(2026, 6, 15, 10, 0, 2);
      service.wakeSoon();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await service.flush();

      expect(dispatches, [task.id, task.id]);
      final after = service.getTask(task.id)!;
      expect(after.enabled, isFalse);
      expect(after.nextRunAt, isNull);
      expect(after.runCount, 1);
      expect(after.lastRunAt, now);
    });

    test('runTaskNow deferredBusy retries on wakeSoon for future recurring cron without losing future nextRunAt', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      var busy = true;
      var deliveredCount = 0;
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (_, _) async {
          if (busy) {
            return (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
          }
          deliveredCount++;
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      addTearDown(service.dispose);
      await service.load();

      final task = await service.createTask(
        cron: '0 12 * * *',
        prompt: 'Noon digest',
        name: 'Noon',
        newChat: true,
        cwd: '/tmp/a',
      );
      final originalNext = task.nextRunAt;
      expect(originalNext, DateTime(2026, 6, 15, 12, 0));

      final res = await service.runTaskNow(task.id);
      expect(res.outcome, ScheduleDispatchOutcome.deferredBusy);
      expect(deliveredCount, 0);

      // Session becomes idle long before 12:00: manual retry fires right away
      // and keeps the scheduled 12:00 nextRunAt intact.
      busy = false;
      now = DateTime(2026, 6, 15, 10, 1);
      service.wakeSoon();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await service.flush();

      expect(deliveredCount, 1);
      final after = service.getTask(task.id)!;
      expect(after.enabled, isTrue);
      expect(after.runCount, 1);
      expect(after.nextRunAt, originalNext);
    });

    test('runTaskNow disables task when hitting maxRuns cap and advances overdue cron nextRunAt', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      var dispatches = 0;
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (_, _) async {
          dispatches++;
          return (outcome: ScheduleDispatchOutcome.delivered, error: null);
        },
      );
      addTearDown(service.dispose);
      await service.load();

      final capped = await service.createTask(
        cron: '0 * * * *',
        prompt: 'Capped check',
        maxRuns: 1,
        newChat: true,
        cwd: '/tmp/a',
      );
      await service.runTaskNow(capped.id);
      final cappedAfter = service.getTask(capped.id)!;
      expect(cappedAfter.runCount, 1);
      expect(cappedAfter.enabled, isFalse);
      expect(cappedAfter.nextRunAt, isNull);

      // Overdue recurring cron: runTaskNow fulfills it and advances nextRunAt
      // so an immediate processDueTasks() does not double-fire.
      final overdue = await service.createTask(
        cron: '*/15 * * * *',
        prompt: 'Overdue check',
        newChat: true,
        cwd: '/tmp/a',
      );
      expect(overdue.nextRunAt, DateTime(2026, 6, 15, 10, 15));
      now = DateTime(2026, 6, 15, 10, 20);
      dispatches = 0;

      await service.runTaskNow(overdue.id);
      expect(dispatches, 1);
      expect(
        service.getTask(overdue.id)!.nextRunAt,
        DateTime(2026, 6, 15, 10, 30),
      );

      await service.processDueTasks();
      expect(dispatches, 1);
    });

    test('processDueTasks skips a task already launched in-flight by concurrent runTaskNow', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      final gateA = Completer<ScheduleDispatchResult>();
      final gateB = Completer<ScheduleDispatchResult>();
      final callsByTask = <String, int>{};

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (task, _) {
          callsByTask[task.id] = (callsByTask[task.id] ?? 0) + 1;
          if (task.name == 'Task A') return gateA.future;
          return gateB.future;
        },
      );
      addTearDown(service.dispose);
      await service.load();

      final taskA = await service.createTask(
        delay: '1m',
        prompt: 'Run A',
        name: 'Task A',
        newChat: true,
        cwd: '/tmp/a',
      );
      final taskB = await service.createTask(
        delay: '1m',
        prompt: 'Run B',
        name: 'Task B',
        newChat: true,
        cwd: '/tmp/a',
      );

      // Both tasks are due at 10:02.
      now = DateTime(2026, 6, 15, 10, 2);
      final tickFuture = service.processDueTasks();
      await Future<void>.delayed(Duration.zero);
      expect(callsByTask[taskA.id], 1);
      expect(callsByTask[taskB.id], isNull);

      // Concurrently trigger Task B manually while Task A is in flight.
      final manualBFuture = service.runTaskNow(taskB.id);
      await Future<void>.delayed(Duration.zero);
      expect(callsByTask[taskB.id], 1);

      // Release Task A; processDueTasks must skip Task B because it is in flight.
      gateA.complete((outcome: ScheduleDispatchOutcome.delivered, error: null));
      await tickFuture;
      expect(callsByTask[taskB.id], 1);

      // Complete Task B's manual dispatch cleanly.
      gateB.complete((outcome: ScheduleDispatchOutcome.delivered, error: null));
      await manualBFuture;
      expect(callsByTask[taskB.id], 1);
      expect(service.getTask(taskB.id)!.runCount, 1);
    });

    test('in-flight dispatch completion never overwrites or disables a task rescheduled via updateTask', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      final gateDelivered = Completer<ScheduleDispatchResult>();
      final gateFailed = Completer<ScheduleDispatchResult>();
      var dispatchSeq = 0;

      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => now,
        dispatcher: (_, _) {
          dispatchSeq++;
          return dispatchSeq == 1 ? gateDelivered.future : gateFailed.future;
        },
      );
      addTearDown(service.dispose);
      await service.load();

      final task = await service.createTask(
        delay: '1m',
        prompt: 'Original once',
        name: 'Once',
        newChat: true,
        cwd: '/tmp/a',
      );

      // 1. Stale delivered outcome from processDueTasks must not disable the
      // rescheduled future one-shot task.
      now = DateTime(2026, 6, 15, 10, 2);
      final tickFuture = service.processDueTasks();
      await Future<void>.delayed(Duration.zero);

      final futureTarget = DateTime(2026, 6, 15, 14, 0);
      await service.updateTask(
        task.id,
        runAt: futureTarget.toIso8601String(),
        prompt: 'Rescheduled once',
        name: 'Once v2',
        newChat: true,
        cwd: '/tmp/a',
        enabled: true,
      );

      gateDelivered.complete((
        outcome: ScheduleDispatchOutcome.delivered,
        error: null,
      ));
      await tickFuture;

      final afterDelivered = service.getTask(task.id)!;
      expect(afterDelivered.enabled, isTrue);
      expect(afterDelivered.runCount, 0);
      expect(afterDelivered.nextRunAt, futureTarget);
      expect(afterDelivered.prompt, 'Rescheduled once');

      // 2. Stale failed outcome from runTaskNow must not write lastError onto
      // a newly updated cron schedule.
      final manualFuture = service.runTaskNow(task.id);
      await Future<void>.delayed(Duration.zero);

      await service.updateTask(
        task.id,
        cron: '0 9 * * *',
        prompt: 'Switched to daily cron',
        name: 'Daily',
        newChat: true,
        cwd: '/tmp/a',
        enabled: true,
      );

      gateFailed.complete((
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Stale error from old target',
      ));
      await manualFuture;

      final afterFailed = service.getTask(task.id)!;
      expect(afterFailed.enabled, isTrue);
      expect(afterFailed.cron, '0 9 * * *');
      expect(afterFailed.lastError, isNull);
      expect(afterFailed.nextRunAt, DateTime(2026, 6, 16, 9, 0));
    });

    test('createTask and updateTask reject remote SSH and peer working directories at service layer', () async {
      final service = TaskSchedulerService(
        store: MemoryScheduleStore(),
        clock: () => DateTime(2026, 6, 15, 10, 0),
      );
      addTearDown(service.dispose);
      await service.load();

      await expectLater(
        service.createTask(
          cron: '0 9 * * *',
          prompt: 'Remote check',
          newChat: true,
          cwd: 'ssh://prod/srv/app',
        ),
        throwsA(isA<ScheduleException>()),
      );
      await expectLater(
        service.createTask(
          cron: '0 9 * * *',
          prompt: 'Remote session check',
          sessionId: 'sess-1',
          cwd: 'peer://peer-1/srv/app',
        ),
        throwsA(isA<ScheduleException>()),
      );

      final local = await service.createTask(
        cron: '0 9 * * *',
        prompt: 'Local check',
        sessionId: 'sess-1',
        cwd: '/tmp/local-repo',
      );

      await expectLater(
        service.updateTask(
          local.id,
          cron: '0 9 * * *',
          prompt: 'Updated check',
          newChat: false,
          sessionId: 'sess-1',
          cwd: 'ssh://prod/srv/app',
        ),
        throwsA(isA<ScheduleException>()),
      );
    });

    test('_arm skips in-flight tasks so due or pending-retry tasks never spin Timer.zero while runTaskNow awaits', () async {
      var now = DateTime(2026, 6, 15, 10, 0);
      var zeroTimerCount = 0;
      final gate = Completer<ScheduleDispatchResult>();
      var dispatchCalls = 0;

      await runZoned(
        () async {
          final service = TaskSchedulerService(
            store: MemoryScheduleStore(),
            clock: () => now,
            dispatcher: (_, _) {
              dispatchCalls++;
              if (dispatchCalls == 1) {
                // Seed _pendingManualRuns so both _arm() loops are exercised.
                return Future.value((
                  outcome: ScheduleDispatchOutcome.deferredBusy,
                  error: null,
                ));
              }
              return gate.future;
            },
          );
          addTearDown(service.dispose);
          await service.load();

          final task = await service.createTask(
            cron: '*/15 * * * *',
            prompt: 'Overdue spin guard',
            name: 'Spin Guard',
            newChat: true,
            cwd: '/tmp/a',
          );
          expect(task.nextRunAt, DateTime(2026, 6, 15, 10, 15));

          // Advance past nextRunAt and seed a pending manual retry <= now.
          now = DateTime(2026, 6, 15, 10, 20);
          final busyRes = await service.runTaskNow(task.id);
          expect(busyRes.outcome, ScheduleDispatchOutcome.deferredBusy);

          // Launch runTaskNow that stays in-flight on `gate`.
          now = DateTime(2026, 6, 15, 10, 21);
          final inFlightRun = service.runTaskNow(task.id);
          await Future<void>.delayed(Duration.zero);
          expect(dispatchCalls, 2);

          // Trigger processDueTasks() while the task is in-flight: _arm()
          // must skip it rather than scheduling a Duration.zero spin loop.
          zeroTimerCount = 0;
          await service.processDueTasks();
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(zeroTimerCount, 0);
          expect(dispatchCalls, 2);

          // Release the in-flight dispatcher and verify state advances cleanly.
          gate.complete((
            outcome: ScheduleDispatchOutcome.delivered,
            error: null,
          ));
          final finalRes = await inFlightRun;
          expect(finalRes.outcome, ScheduleDispatchOutcome.delivered);

          final after = service.getTask(task.id)!;
          expect(after.runCount, 1);
          expect(after.enabled, isTrue);
          expect(after.nextRunAt, DateTime(2026, 6, 15, 10, 30));
          expect(zeroTimerCount, 0);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, f) {
            if (duration == Duration.zero) zeroTimerCount++;
            return parent.createTimer(zone, duration, f);
          },
        ),
      );
    });
  });

  group('CronExpression.nextRunsAfter & schedule_formatter', () {
    test('nextRunsAfter returns requested upcoming occurrences', () {
      final expr = CronExpression.parse('*/15 * * * *');
      final runs = expr.nextRunsAfter(DateTime(2026, 6, 15, 10, 2), count: 3);
      expect(runs, [
        DateTime(2026, 6, 15, 10, 15),
        DateTime(2026, 6, 15, 10, 30),
        DateTime(2026, 6, 15, 10, 45),
      ]);
      expect(
        expr.nextRunsAfter(DateTime(2026, 6, 15, 10, 2), count: 0),
        isEmpty,
      );
    });

    test('describeCron produces human-readable text in EN and ZH', () {
      final en = AppLocalizationsEn();
      final zh = AppLocalizationsZh();

      expect(describeCron('*/20 * * * *', en), 'Every 20 min');
      expect(describeCron('*/20 * * * *', zh), '每 20 分钟');
      expect(describeCron('0 * * * *', en), 'Hourly');
      expect(describeCron('0 9 * * *', zh), '每天 09:00');
      expect(describeCron('0 9 * * 1-5', en), 'Weekdays 09:00');
      expect(describeCron('0 9 * * 1-5', zh), '工作日 09:00');
      expect(describeCron('30 8 * * 1', zh), '每周一 08:30');
      expect(describeCron('0 10 1 * *', en), 'Monthly day 1 10:00');
      // Complex expressions fall back cleanly to the normalized cron string.
      expect(describeCron('5,35 9-17 * * 1-5', en), '5,35 9-17 * * 1-5');
    });

    test(
      'parseDateTimeInput and formatDateTimeInput preserve non-zero seconds',
      () {
        expect(
          parseDateTimeInput('2026-12-31 09:30'),
          DateTime(2026, 12, 31, 9, 30),
        );
        expect(
          parseDateTimeInput('2026-12-31 09:30:37'),
          DateTime(2026, 12, 31, 9, 30, 37),
        );
        expect(
          formatDateTimeInput(DateTime(2026, 12, 31, 9, 30)),
          '2026-12-31 09:30',
        );
        expect(
          formatDateTimeInput(DateTime(2026, 12, 31, 9, 30, 37)),
          '2026-12-31 09:30:37',
        );
        expect(parseDateTimeInput('2026-02-30 09:00'), isNull);
        expect(parseDateTimeInput('not-a-date'), isNull);
      },
    );

    test(
      'formatScheduleTime uses UTC calendar-day delta for Tomorrow label',
      () {
        final en = AppLocalizationsEn();
        expect(
          formatScheduleTime(
            DateTime(2026, 3, 9, 9, 0),
            en,
            now: DateTime(2026, 3, 8, 1, 0),
            includeRelative: false,
          ),
          'Tomorrow 09:00',
        );
      },
    );

    test('persists model and effort for new-chat tasks and clears them for bound sessions', () async {
      final tempDir = Directory.systemTemp.createTempSync(
        'baocode-sched-model-',
      );
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final file = File(p.join(tempDir.path, 'schedules.json'));
      final store = FileScheduleStore(file);
      final fixedNow = DateTime(2026, 6, 15, 10, 0, 0);
      final service = TaskSchedulerService(store: store, clock: () => fixedNow);
      addTearDown(service.dispose);
      await service.load();

      final created = await service.createTask(
        cron: '0 9 * * 1-5',
        prompt: 'Morning review',
        newChat: true,
        cwd: '/tmp/proj',
        model: 'opus',
        effort: 'high',
      );
      expect(created.model, 'opus');
      expect(created.effort, 'high');
      await service.flush();

      final reloaded = TaskSchedulerService(
        store: store,
        clock: () => fixedNow,
      );
      addTearDown(reloaded.dispose);
      await reloaded.load();
      final recovered = reloaded.getTask(created.id)!;
      expect(recovered.model, 'opus');
      expect(recovered.effort, 'high');

      // Switching to a bound session with explicit model/effort is rejected.
      await expectLater(
        reloaded.updateTask(
          created.id,
          cron: '0 9 * * 1-5',
          prompt: 'Morning review',
          newChat: false,
          sessionId: 'sess-1',
          model: 'opus',
          effort: 'high',
        ),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.statusCode,
            'statusCode',
            400,
          ),
        ),
      );

      // Explicit null clears model/effort back to Workspace default.
      final cleared = await reloaded.updateTask(
        created.id,
        cron: '0 9 * * 1-5',
        prompt: 'Morning review',
        newChat: true,
        cwd: '/tmp/proj',
        model: null,
        effort: null,
      );
      expect(cleared.model, isNull);
      expect(cleared.effort, isNull);

      // Omitting model/effort keeps existing values.
      final withModel = await reloaded.updateTask(
        created.id,
        cron: '0 9 * * 1-5',
        prompt: 'Morning review',
        newChat: true,
        cwd: '/tmp/proj',
        model: 'sonnet',
        effort: 'medium',
      );
      final preserved = await reloaded.updateTask(
        withModel.id,
        cron: '0 10 * * 1-5',
        prompt: 'Morning review updated',
        newChat: true,
        cwd: '/tmp/proj',
      );
      expect(preserved.model, 'sonnet');
      expect(preserved.effort, 'medium');

      // Switching to a bound session without passing model/effort clears them.
      final bound = await reloaded.updateTask(
        created.id,
        cron: '0 9 * * 1-5',
        prompt: 'Morning review',
        newChat: false,
        sessionId: 'sess-1',
      );
      expect(bound.newChat, isFalse);
      expect(bound.model, isNull);
      expect(bound.effort, isNull);

      // Control characters and overlong model/effort values are rejected.
      await expectLater(
        reloaded.createTask(
          cron: '0 9 * * 1-5',
          prompt: 'Bad model',
          newChat: true,
          model: 'opus\n--inject',
        ),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.statusCode,
            'statusCode',
            400,
          ),
        ),
      );
      await expectLater(
        reloaded.createTask(
          cron: '0 9 * * 1-5',
          prompt: 'Too long effort',
          newChat: true,
          effort: 'x' * 161,
        ),
        throwsA(
          isA<ScheduleException>().having(
            (e) => e.statusCode,
            'statusCode',
            400,
          ),
        ),
      );
    });

    test('WorkspaceScheduleDispatcher applies persisted model and effort on new-chat dispatch', () async {
      final ws = Workspace.mock();
      addTearDown(ws.dispose);
      final project = ws.projectAt('/tmp/proj');
      final seed = ws.startAgent(project);
      if (seed.session.models!.options.length < 2) {
        seed.session.send(const ComposerMessage(text: 'init'));
        for (
          var i = 0;
          i < 50 && seed.session.models!.options.length < 2;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      final options = seed.session.models!.options;
      expect(options.length, greaterThanOrEqualTo(2));
      final nonDefault = options.firstWhere(
        (o) => o.id != seed.session.models!.selected.id,
      );
      final effortChoice = seed.session
          .modelSettings(nonDefault.id)
          .where((s) => s.kind == KernelChoiceKind.effort)
          .firstOrNull;
      final targetEffort = effortChoice?.options.last.id;

      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: ws,
        onSessionIdle: () {},
      );
      addTearDown(dispatcher.dispose);

      final task = ScheduledTask(
        id: 'sch_model001',
        name: 'Model Check',
        prompt: 'Run check',
        cwd: '/tmp/proj',
        newChat: true,
        model: nonDefault.id,
        effort: targetEffort,
        spec: ScheduleSpec.cron('0 9 * * *'),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );

      final result = await dispatcher.dispatch(task, 'Run check');
      expect(result.outcome, ScheduleDispatchOutcome.delivered);
      final createdThread = ws.threads.last;
      expect(createdThread, isNot(same(seed)));
      expect(createdThread.session.models!.selected.id, nonDefault.id);
      if (targetEffort != null) {
        final appliedEffort = createdThread.session
            .modelSettings(nonDefault.id)
            .where((s) => s.kind == KernelChoiceKind.effort)
            .firstOrNull
            ?.selected
            ?.id;
        expect(appliedEffort, targetEffort);
      }

      // Global workspace defaults must NOT be polluted by scheduled task model/effort.
      final nextUserThread = ws.startAgent(project, cwd: '/tmp/other');
      expect(nextUserThread.session.models!.selected.id, isNot(nonDefault.id));

      // Empty cwd falls back to current project without reusing untouched seed thread.
      final untouched = ws.startAgent(ws.projectAt('/tmp/empty-cwd-proj'));
      ws.select(untouched);
      final emptyCwdTask = ScheduledTask(
        id: 'sch_model002',
        name: 'Empty CWD Check',
        prompt: 'Run empty cwd check',
        cwd: '',
        newChat: true,
        model: nonDefault.id,
        spec: ScheduleSpec.cron('0 9 * * *'),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final emptyRes = await dispatcher.dispatch(emptyCwdTask, 'Run');
      expect(emptyRes.outcome, ScheduleDispatchOutcome.delivered);
      final emptyCreated = ws.threads.last;
      expect(emptyCreated, isNot(same(untouched)));
      expect(untouched.session.models!.selected.id, isNot(nonDefault.id));
    });

    test('resolveScheduleReferenceSession skips closed/remote threads and prefers workspace.preferredKernel', () async {
      final olderClosed = SessionRecord(
        id: 'closed-1',
        title: 'Closed History',
        updatedAt: DateTime(2026, 6, 15, 8, 0),
        cwd: '/tmp/local-proj',
      );
      final newerClosed = SessionRecord(
        id: 'closed-2',
        title: 'Newer History',
        updatedAt: DateTime(2026, 6, 15, 9, 0),
        cwd: '/tmp/local-proj',
      );
      final catalog = _TestSessionCatalog([olderClosed, newerClosed]);
      late final KernelDescriptor firstKernel;
      firstKernel = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: catalog,
        create: (ctx) => ClaudeCodeKernel(
          firstKernel,
          ctx,
          start: MockClaudeCodeTransport.start,
        ),
      );
      late final KernelDescriptor secondKernel;
      secondKernel = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.data_object_rounded,
        description: '',
        create: (ctx) => ClaudeCodeKernel(
          secondKernel,
          ctx,
          start: MockClaudeCodeTransport.start,
        ),
      );

      final prefs = MemoryPreferenceStore({'kernel': 'codex'});
      final ws = Workspace(
        kernels: [firstKernel, secondKernel],
        preferences: prefs,
      );
      addTearDown(ws.dispose);
      await ws.load();

      expect(ws.preferredKernel.id, 'codex');
      final closedThread = ws.threads.firstWhere((t) => t.id == 'closed-1');
      expect(closedThread.isOpen, isFalse);

      final closedThread2 = ws.threads.firstWhere((t) => t.id == 'closed-2');
      expect(closedThread.isOpen, isFalse);
      expect(closedThread2.isOpen, isFalse);

      // Calling resolveScheduleReferenceSession must never lazy-open closed history threads.
      final initialPicked = resolveScheduleReferenceSession(ws);
      expect(initialPicked, same(ws.current!.session));
      expect(initialPicked?.kernel.id, 'codex');
      expect(closedThread.isOpen, isFalse);
      expect(closedThread2.isOpen, isFalse);

      // Open one thread on firstKernel and one on preferred secondKernel.
      // Populate firstOpen with MORE models to prove preferredKernel still wins.
      final localProject = ws.projectAt('/tmp/local-proj');
      final firstOpen = ws.startAgent(localProject, kernel: firstKernel);
      final secondOpen = ws.startAgent(localProject, kernel: secondKernel);
      expect(firstOpen.isOpen, isTrue);
      expect(secondOpen.isOpen, isTrue);
      firstOpen.session.send(const ComposerMessage(text: 'init'));
      for (
        var i = 0;
        i < 40 && (firstOpen.session.models?.options.length ?? 0) < 2;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      firstOpen.session.stop();
      expect(firstOpen.session.models!.options.length, greaterThan(1));
      final picked = resolveScheduleReferenceSession(ws);
      expect(picked, isNotNull);
      expect(picked!.kernel.id, 'codex');
      expect(picked, isNot(same(firstOpen.session)));
      expect(closedThread.isOpen, isFalse);
      expect(closedThread2.isOpen, isFalse);

      // Remote SSH open thread must be ignored.
      final remoteOnly = Workspace(kernels: [firstKernel]);
      addTearDown(remoteOnly.dispose);
      final remoteProject = remoteOnly.projectAt('ssh://prod/srv/app');
      remoteOnly.startAgent(remoteProject);
      expect(resolveScheduleReferenceSession(remoteOnly), isNull);
    });

    test('WorkspaceScheduleDispatcher logs warning when task model or effort is unavailable', () async {
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = previousDebugPrint);

      final ws = Workspace.mock();
      addTearDown(ws.dispose);
      final dispatcher = WorkspaceScheduleDispatcher(
        workspace: ws,
        onSessionIdle: () {},
      );
      addTearDown(dispatcher.dispose);

      final task = ScheduledTask(
        id: 'sch_missing01',
        name: 'Missing Model',
        prompt: 'Run check',
        cwd: '/tmp/proj',
        newChat: true,
        model: 'nonexistent-model-xyz',
        effort: 'hyper-max',
        spec: ScheduleSpec.cron('0 9 * * *'),
        createdAt: DateTime(2026, 6, 15, 10, 0),
      );
      final res = await dispatcher.dispatch(task, 'Run check');
      expect(res.outcome, ScheduleDispatchOutcome.delivered);
      expect(logs.any((m) => m.contains('nonexistent-model-xyz')), isTrue);
      expect(logs.any((m) => m.contains('hyper-max')), isTrue);
    });

    test('formatScheduleModelLabel strips raw prefixes and formats effort', () {
      expect(formatScheduleModelLabel(null, null), isNull);
      expect(
        formatScheduleModelLabel('@plugin:antigravity/gemini-4-neon', 'xhigh'),
        isNot(contains('@plugin:')),
      );
      expect(
        formatScheduleModelLabel('@plugin:antigravity/gemini-4-neon', 'xhigh'),
        endsWith(' · XHigh'),
      );
    });
  });
}

class _TestSessionCatalog implements SessionCatalog {
  _TestSessionCatalog(this.records);

  List<SessionRecord> records;

  @override
  Future<List<ProjectRecord>> projects() async => [
    for (final path in {for (final r in records) r.cwd})
      ProjectRecord(
        path: path,
        sessions: [
          for (final r in records)
            if (r.cwd == path) r,
        ],
      ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {
    records = [
      for (final r in records)
        if (r.id != id) r,
    ];
  }
}
