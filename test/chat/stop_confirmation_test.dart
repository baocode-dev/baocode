import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/stop_confirmation.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBackgroundKernel implements AgentKernel, RunsBackgroundTasks {
  _FakeBackgroundKernel({required this.interruptStopsBackgroundTasks});

  final StreamController<KernelEvent> _events = StreamController.broadcast();
  int _seq = 0;
  int cancelCalls = 0;

  @override
  final bool interruptStopsBackgroundTasks;

  void emit(KernelEvent event) => _events.add(event);

  void startRunningTask() {
    emit(
      TasksReported(++_seq, [
        KernelTask(
          id: 'bg-1',
          description: 'Start server as daemon',
          kind: KernelTaskKind.command,
          status: CommandStatus.running,
          startedAt: DateTime(2026),
          background: true,
        ),
      ]),
    );
  }

  @override
  late final KernelDescriptor descriptor = KernelDescriptor(
    id: 'test',
    label: 'Test',
    icon: Icons.terminal,
    description: 'Test kernel',
    create: (_) => this,
  );

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 's1';

  @override
  void send(KernelTurn turn) => emit(TurnStarted(++_seq, turn.id));

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    cancelCalls++;
  }

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void stopTask(String taskId) {}

  @override
  void moveToBackground(String toolUseId) {}

  @override
  Future<void> get stopped => Future.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

class _StopTestOrchestratorHost extends NoopOrchestratorHostDelegate {
  final Set<String> streamingMembers = {};
  int stopAllCalls = 0;

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: streamingMembers.contains(name),
      );

  @override
  void stopAllMembers() {
    stopAllCalls++;
    streamingMembers.clear();
  }
}

Widget _app() => const MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: Locale('en'),
  home: SizedBox(),
);

void main() {
  testWidgets(
    'built-in core stops immediately without confirmation when background '
    'tasks are running',
    (tester) async {
      final kernel = _FakeBackgroundKernel(
        interruptStopsBackgroundTasks: false,
      );
      final session = ChatSession(
        kernel: kernel.descriptor,
        kernels: [kernel.descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      kernel.startRunningTask();
      await tester.pump();
      expect(session.tasks, hasLength(1));
      expect(session.stopEndsBackgroundTasks, isFalse);

      await tester.pumpWidget(_app());
      final context = tester.element(find.byType(SizedBox));

      await stopTurn(context, session);
      await tester.pumpAndSettle();

      expect(find.text('Stop the agent?'), findsNothing);
      expect(kernel.cancelCalls, 1);
    },
  );

  testWidgets(
    'asks before stopping when interrupting also ends background tasks',
    (tester) async {
      final kernel = _FakeBackgroundKernel(interruptStopsBackgroundTasks: true);
      final session = ChatSession(
        kernel: kernel.descriptor,
        kernels: [kernel.descriptor],
        historyCount: 0,
      );
      addTearDown(session.dispose);
      kernel.startRunningTask();
      await tester.pump();
      expect(session.tasks, hasLength(1));
      expect(session.stopEndsBackgroundTasks, isTrue);

      await tester.pumpWidget(_app());
      final context = tester.element(find.byType(SizedBox));

      final first = stopTurn(context, session);
      await tester.pumpAndSettle();
      expect(find.text('Stop the agent?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await first;
      expect(kernel.cancelCalls, 0);

      final second = stopTurn(context, session);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();
      await second;
      expect(kernel.cancelCalls, 1);
    },
  );

  testWidgets(
    'asks before stopping running orchestrator members when coordinator is idle '
    'and stops workers cleanly without killing them',
    (tester) async {
      final kernel = _FakeBackgroundKernel(
        interruptStopsBackgroundTasks: false,
      );
      final host = _StopTestOrchestratorHost();
      final session = ChatSession(
        kernel: kernel.descriptor,
        kernels: [kernel.descriptor],
        orchestratorHost: host,
        orchestratorBoardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      session.enterOrchestratorMode();
      await session.orchestrator.recordSpawn(
        name: '后端',
        sessionId: 'worker-1',
        agent: 'test',
        model: 'test-model',
        brief: 'Implement API',
      );
      host.streamingMembers.add('后端');
      session.orchestrator.notifyLiveChanged();

      expect(session.isStreaming, isFalse);
      expect(session.runningOrchestratorMemberCount, 1);

      await tester.pumpWidget(_app());
      final context = tester.element(find.byType(SizedBox));

      final first = stopTurn(context, session);
      await tester.pumpAndSettle();
      expect(find.text('Stop all running orchestrator members?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await first, isFalse);
      expect(session.hasRunningOrchestratorMembers, isTrue);

      final second = stopTurn(context, session);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop All'));
      await tester.pumpAndSettle();
      expect(await second, isTrue);
      expect(host.stopAllCalls, 1);
      expect(session.hasRunningOrchestratorMembers, isFalse);
      // Stopped worker transitions to waiting (resumable, NOT killed).
      expect(
        session.orchestrator.snapshot.memberByNameOrSession('后端')!.status,
        OrchestratorLiveStatus.waiting,
      );
      // Idle coordinator kernel was not unnecessarily cancelled.
      expect(kernel.cancelCalls, 0);
    },
  );
}
