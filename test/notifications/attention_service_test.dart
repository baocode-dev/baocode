import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/notifications/attention_host.dart';
import 'package:baocode/notifications/attention_service.dart';
import 'package:baocode/notifications/attention_settings.dart';
import 'package:baocode/notifications/webhook_dispatcher.dart';
import 'package:baocode/notifications/webhook_settings.dart';
import 'package:baocode/notifications/webhook_transport.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/scheduler/task_scheduler_service.dart';
import 'package:baocode/workspace/preference_store.dart';
import 'package:baocode/workspace/workspace.dart';

import 'dart:convert';

/// Records what the service asks of the system.
class _FakeHost implements AttentionHost {
  final List<({String id, String title, String body})> notifications = [];
  final List<Object> sounds = [];
  int attentionRequests = 0;
  int? badge;
  final List<TrayState?> trays = [];
  bool trayDelivered = true;
  void Function(String? id)? openHandler;

  @override
  Future<void> notify({
    required String id,
    required String title,
    required String body,
  }) async => notifications.add((id: id, title: title, body: body));

  @override
  Future<void> playSound({String? path, Uint8List? bytes}) async =>
      sounds.add(path ?? bytes!);

  @override
  Future<void> requestAttention() async => attentionRequests++;

  @override
  Future<void> setBadge(int count) async => badge = count;

  @override
  Future<bool> setTray(TrayState? state) async {
    trays.add(state);
    return trayDelivered;
  }

  @override
  Future<bool> ensureTray() async => trayDelivered;

  @override
  Future<void> quit() async {}

  @override
  Future<String?> pickSound() async => null;

  @override
  set onOpen(void Function(String? id)? handler) => openHandler = handler;
}

AgentThread _thread(Workspace workspace, String title) =>
    workspace.threads.firstWhere((thread) => thread.title == title);

class _FakeKernel
    implements AgentKernel, RunsBackgroundTasks, ForksConversation {
  _FakeKernel(this.descriptor, {required this.sessionId});

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();
  final List<KernelTurn> receivedTurns = [];
  bool deferTurnStart = false;
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  void send(KernelTurn turn) {
    receivedTurns.add(turn);
    if (!deferTurnStart) {
      _events.add(TurnStarted(++_seq, turn.id));
    }
  }

  void startLastTurn() {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    _events.add(TurnStarted(++_seq, receivedTurns.last.id));
  }

  @override
  bool get canFork => true;

  @override
  Future<SessionRecord?> fork({String? before, required String title}) async =>
      SessionRecord(
        id: 'fork-${++_seq}',
        title: title,
        updatedAt: DateTime(2026),
        cwd: '/repo',
      );

  void ask(InteractionRequest request) {
    _events.add(InteractionRequested(++_seq, request));
  }

  void reportTasks(List<KernelTask> tasks) {
    _events.add(TasksReported(++_seq, tasks));
  }

  @override
  bool get interruptStopsBackgroundTasks => false;

  @override
  void stopTask(String taskId) {}

  @override
  void moveToBackground(String toolUseId) {}

  void failLastTurnWithoutStart(String error) {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    final turnId = receivedTurns.last.id;
    _events.add(
      ItemUpserted(++_seq, 'err-$_seq', NoticeItem(NoticeKind.error, error)),
    );
    _events.add(TurnEnded(++_seq, turnId, interrupted: true));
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
  void answer(String requestId, InteractionAnswer answer) {
    _events.add(InteractionResolved(++_seq, requestId));
  }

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

Future<void> _pumpMicrotasks([int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _runUntilQuestion(WidgetTester tester, ChatSession session) async {
  for (var i = 0; i < 400 && session.pendingInteraction == null; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(session.pendingInteraction, isNotNull);
}

Future<void> _runUntilDone(WidgetTester tester, ChatSession session) async {
  for (var i = 0; i < 200 && session.isStreaming; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(session.isStreaming, isFalse);
}

const _answer = QuestionAnswer([
  ['随内容自动增高，最多 8 行'],
]);

void main() {
  late Workspace workspace;
  late _FakeHost host;
  late AttentionService service;
  var settings = const AttentionSettings();
  var focused = true;
  final opened = <AgentThread>[];

  void start() {
    workspace = Workspace.mock();
    host = _FakeHost();
    service = AttentionService(
      workspace: workspace,
      host: host,
      settings: () => settings,
      l10n: () => englishLocalizations,
      onOpen: opened.add,
      focused: () => focused,
    )..start();
    addTearDown(service.dispose);
  }

  setUp(() {
    settings = const AttentionSettings();
    focused = true;
    opened.clear();
  });

  testWidgets('notifies of a background agent that asks, then finishes', (
    tester,
  ) async {
    start();
    // One mock agent starts unread.
    expect(host.badge, 1);
    expect(host.trays.last!.dot, isTrue);

    final background = _thread(workspace, 'Rate limit per API key');
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await tester.pump();
    expect(host.trays.last!.labels['running'], '1 running');

    await _runUntilQuestion(tester, background.session);
    expect(host.notifications, hasLength(1));
    final asked = host.notifications.single;
    expect(asked.title, 'Rate limit per API key');
    expect(asked.body, startsWith('Needs your input'));
    expect(host.attentionRequests, 1);
    expect(host.sounds, hasLength(1));
    expect(host.sounds.single, isA<Uint8List>());
    expect(host.badge, 2);
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');

    background.session.answer(_answer);
    await _runUntilDone(tester, background.session);
    expect(background.status, ThreadStatus.unread);
    expect(host.notifications, hasLength(2));
    expect(host.notifications.last.body, startsWith('Finished'));
    // A finish does not bounce the Dock icon.
    expect(host.attentionRequests, 1);
    expect(host.badge, 2);
    expect(host.trays.last!.waiting, isEmpty);

    // Clicked: the agent opens.
    host.openHandler!(asked.id);
    expect(opened, [background]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('notifies of a plan put to the user, to start or change', (
    tester,
  ) async {
    start();
    final planner = _thread(workspace, 'Rate limit per API key');
    final modes = planner.session.modes!;
    modes.onSelected(modes.options.firstWhere((mode) => mode.id == 'plan'));
    await tester.pump();
    planner.session.send(const ComposerMessage(text: '加一个限流'));
    // Still at work once the plan is put: not waiting on the user yet.
    var putWhileRunning = false;
    for (var i = 0; i < 200 && planner.session.isStreaming; i++) {
      if (planner.session.awaitingPlan != null) {
        putWhileRunning = true;
        expect(planner.status, ThreadStatus.running);
        expect(host.notifications, isEmpty);
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(planner.session.isStreaming, isFalse);
    expect(putWhileRunning, isTrue);

    // The turn ended on a plan awaiting the user's go-ahead: told of like
    // a question, not as merely finished.
    expect(planner.session.awaitingPlan, isNotNull);
    expect(planner.status, ThreadStatus.needsInput);
    expect(host.notifications, hasLength(1));
    expect(host.notifications.single.body, 'Plan ready for review');
    expect(host.sounds, hasLength(1));
    expect(host.attentionRequests, 1);
    expect(host.badge, 2);
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the agent in view notifies only while the window is not in '
      'front', (tester) async {
    start();
    final shown = workspace.selected;
    shown.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, shown.session);
    expect(host.notifications, isEmpty);
    expect(host.sounds, isEmpty);

    // Away from the window: its turn ends unseen, and is told of.
    focused = false;
    service.refresh();
    workspace.windowActive = false;
    shown.session.answer(_answer);
    await _runUntilDone(tester, shown.session);
    expect(host.notifications, hasLength(1));
    expect(shown.status, ThreadStatus.unread);

    // Back at the window, what is in view is seen.
    focused = true;
    workspace.windowActive = true;
    expect(shown.status, ThreadStatus.idle);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('follows the settings', (tester) async {
    settings = const AttentionSettings(
      events: {AttentionEvent.finished},
      sound: NotificationSoundValue.none,
      when: NotifyWhen.always,
      tray: false,
    );
    start();
    expect(host.trays, isEmpty);
    final shown = workspace.selected;
    shown.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, shown.session);
    // Not for a question; no Dock bounce.
    expect(host.notifications, isEmpty);
    expect(host.attentionRequests, 0);
    shown.session.answer(_answer);
    await _runUntilDone(tester, shown.session);
    // Always: even the agent in view; without a sound.
    expect(host.notifications, hasLength(1));
    expect(host.sounds, isEmpty);

    // Off: the count stays.
    settings = const AttentionSettings(enabled: false);
    final background = _thread(workspace, 'Rate limit per API key');
    background.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, background.session);
    expect(host.notifications, hasLength(1));
    expect(host.badge, 2);
    // The tray, now on, shows it waiting.
    expect(host.trays.last!.waiting.single.title, 'Rate limit per API key');
    background.session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a bot's conversation is neither told of nor counted", (
    tester,
  ) async {
    start();
    final bot = _thread(workspace, 'Rate limit per API key');
    final folder = bot.project.path;
    workspace.agentSetup = (path) => path == folder
        ? AgentSetup(workspace: () => const KernelWorkspace(folders: []))
        : null;
    service.refresh();
    final badge = host.badge;
    bot.session.send(const ComposerMessage(text: '加一个限流'));
    await _runUntilQuestion(tester, bot.session);
    expect(host.notifications, isEmpty);
    expect(host.badge, badge);
    expect(host.trays.last!.waiting, isEmpty);
    bot.session.stop();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('retries setTray after an undelivered update', (tester) async {
    workspace = Workspace.mock();
    host = _FakeHost()..trayDelivered = false;
    service = AttentionService(
      workspace: workspace,
      host: host,
      settings: () => settings,
      l10n: () => englishLocalizations,
      onOpen: opened.add,
      focused: () => focused,
    )..start();
    addTearDown(service.dispose);
    await tester.pump();
    expect(host.trays, hasLength(1));

    // A failed delivery does not lock in _trayShown: the next refresh retries
    // even when the TrayState itself did not change (#1107).
    host.trayDelivered = true;
    service.refresh();
    await tester.pump();
    expect(host.trays, hasLength(2));

    // Once delivered, an identical refresh is deduplicated as usual.
    service.refresh();
    await tester.pump();
    expect(host.trays, hasLength(2));
  });

  test('settings from settings.json', () {
    final defaults = AttentionSettings.parse(const {});
    expect(defaults.enabled, isTrue);
    expect(defaults.sound, NotificationSoundValue.microwave);
    expect(defaults.when, NotifyWhen.unfocused);
    expect(defaults.events, AttentionEvent.values.toSet());
    expect(defaults.tray, isTrue);

    final set = AttentionSettings.parse(const {
      'notifications.enabled': false,
      'notifications.sound': 'system:Glass',
      'notifications.when': 'always',
      'notifications.events': ['finished', 'bogus'],
      'tray.enabled': false,
    });
    expect(set.enabled, isFalse);
    expect(NotificationSoundValue.systemName(set.sound), 'Glass');
    expect(set.when, NotifyWhen.always);
    expect(set.events, {AttentionEvent.finished});
    expect(set.tray, isFalse);
    expect(set.notifies(AttentionEvent.finished), isFalse);

    expect(AttentionSettings.encodeEvents(AttentionEvent.values.toSet()), null);
    expect(AttentionSettings.encodeEvents({}), isEmpty);
    expect(NotificationSoundValue.isFile('/tmp/a.wav'), isTrue);
    expect(NotificationSoundValue.isFile('microwave'), isFalse);
    expect(
      NotificationSoundValue.isFile(NotificationSoundValue.manOhYeah),
      isFalse,
    );
    expect(
      NotificationSoundValue.isFile(NotificationSoundValue.gulpGulpGulpGulp),
      isFalse,
    );
  });

  group('subagents and orchestrator workers', () {
    late List<_FakeKernel> spawned;
    late KernelDescriptor descriptor;
    late Workspace liveWorkspace;
    late WorkspaceOrchestratorHost liveHost;
    late _FakeHost fakeHost;
    late AttentionService liveService;
    late List<AgentThread> liveOpened;
    late OrchestratorHostDelegate Function({String? sessionId, String? cwd})?
    prevBuilder;

    setUp(() {
      OrchestratorRuntimeRegistry.clear();
      prevBuilder = OrchestratorRuntime.defaultHostBuilder;
      spawned = [];
      liveOpened = [];
      var nextId = 1;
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
      liveWorkspace = Workspace(
        kernels: [descriptor],
        projects: [const Project('repo', '/repo')],
      );
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) {
        liveHost = WorkspaceOrchestratorHost(
          workspace: liveWorkspace,
          coordinatorSessionId: sessionId,
          cwd: cwd,
          stallDelay: const Duration(seconds: 60),
          liveThrottleDuration: Duration.zero,
        );
        return liveHost;
      };
      fakeHost = _FakeHost();
      liveService = AttentionService(
        workspace: liveWorkspace,
        host: fakeHost,
        settings: () => settings,
        l10n: () => englishLocalizations,
        onOpen: liveOpened.add,
        focused: () => focused,
      )..start();
      addTearDown(liveService.dispose);
      addTearDown(liveWorkspace.dispose);
      addTearDown(() {
        OrchestratorRuntime.defaultHostBuilder = prevBuilder;
        OrchestratorRuntimeRegistry.clear();
      });
    });

    test(
      'suppresses orchestrator worker completion and notifies coordinator once '
      'after all workers settle',
      () async {
        final project = liveWorkspace.projectAt('/repo');
        final coordThread = liveWorkspace.startAgent(project);
        coordThread.session.enterOrchestratorMode();
        final coordKernel = spawned.last;
        liveWorkspace.rename(coordThread, 'Coordinator');

        // Coordinator starts turn 1 and dispatches two workers.
        coordThread.session.send(const ComposerMessage(text: 'coordinate'));
        await _pumpMicrotasks();
        expect(coordThread.status, ThreadStatus.running);

        final worker1 = liveWorkspace.startAgent(
          project,
          hideFromSidebar: true,
          parentSessionId: coordKernel.sessionId,
        );
        worker1.session;
        final worker1Kernel = spawned.last;
        liveWorkspace.rename(worker1, 'worker-1');
        await coordThread.session.orchestrator.recordSpawn(
          name: 'worker-1',
          sessionId: worker1Kernel.sessionId!,
          agent: 'fake-orch',
          model: 'fake-model',
          brief: 'Task 1',
        );
        liveHost.attachWorkerThread('worker-1', worker1);

        final worker2 = liveWorkspace.startAgent(
          project,
          hideFromSidebar: true,
          parentSessionId: coordKernel.sessionId,
        );
        worker2.session;
        final worker2Kernel = spawned.last;
        liveWorkspace.rename(worker2, 'worker-2');
        await coordThread.session.orchestrator.recordSpawn(
          name: 'worker-2',
          sessionId: worker2Kernel.sessionId!,
          agent: 'fake-orch',
          model: 'fake-model',
          brief: 'Task 2',
        );
        liveHost.attachWorkerThread('worker-2', worker2);

        worker1.session.send(const ComposerMessage(text: 'work 1'));
        worker2.session.send(const ComposerMessage(text: 'work 2'));
        await _pumpMicrotasks();

        // Tray running count tracks only the coordinator, not hidden workers.
        expect(fakeHost.trays.last!.labels['running'], '1 running');

        // Coordinator finishes intermediate turn while workers still run:
        // NO premature notification.
        coordKernel.finishLastTurn(reply: 'Waiting for workers');
        await _pumpMicrotasks();
        expect(coordThread.status, ThreadStatus.unread);
        expect(coordThread.runsInBackground, isTrue);
        expect(coordThread.shownStatus, ThreadStatus.running);
        expect(fakeHost.notifications, isEmpty);
        expect(fakeHost.sounds, isEmpty);

        // Worker 1 finishes: suppressed (no notification, no sound, no badge).
        worker1Kernel.finishLastTurn(reply: 'Worker 1 done');
        await _pumpMicrotasks();
        expect(fakeHost.notifications, isEmpty);
        expect(fakeHost.sounds, isEmpty);
        expect(fakeHost.badge, 0);
        expect(coordThread.shownStatus, ThreadStatus.running);

        // Worker 2 wakes coordinator and finishes: worker 2 suppressed,
        // coordinator runs its review turn and notifies once on completion.
        await liveHost.wakeCoordinator(
          from: 'worker-2',
          message: '[done] Worker 2 complete',
          seq: 10,
        );
        worker2Kernel.finishLastTurn(reply: 'Worker 2 done');
        await _pumpMicrotasks();
        expect(fakeHost.notifications, isEmpty);
        expect(fakeHost.badge, 0);

        coordKernel.finishLastTurn(reply: 'All work complete');
        await _pumpMicrotasks();
        expect(coordThread.shownStatus, ThreadStatus.unread);
        expect(fakeHost.notifications, hasLength(1));
        expect(fakeHost.notifications.single.title, 'Coordinator');
        expect(
          fakeHost.notifications.single.body,
          'Finished · All work complete',
        );
        expect(fakeHost.sounds, hasLength(1));
        expect(fakeHost.badge, 1);
      },
    );

    test('suppresses premature coordinator notification when a wake is queued '
        'across the turn boundary', () async {
      final project = liveWorkspace.projectAt('/repo');
      final coordThread = liveWorkspace.startAgent(project);
      coordThread.session.enterOrchestratorMode();
      final coordKernel = spawned.last;
      liveWorkspace.rename(coordThread, 'Coordinator');

      coordThread.session.send(const ComposerMessage(text: 'start'));
      await _pumpMicrotasks();

      // Worker posts @coordinator while coordinator turn 1 is still streaming,
      // queueing the wake in _pendingCoordinatorWakes.
      await liveHost.wakeCoordinator(
        from: 'worker-1',
        message: '[done] Ready for review',
        seq: 1,
      );
      expect(liveHost.hasPendingCoordinatorWakes, isTrue);

      // Coordinator turn 1 finishes; queued wake keeps shownStatus running
      // across the microtask flush so no premature notification fires.
      coordKernel.finishLastTurn(reply: 'Intermediate');
      expect(coordThread.shownStatus, ThreadStatus.running);
      expect(fakeHost.notifications, isEmpty);

      // Flush runs turn 2; final completion notifies exactly once.
      await _pumpMicrotasks();
      expect(coordKernel.receivedTurns, hasLength(2));
      expect(fakeHost.notifications, isEmpty);

      coordKernel.finishLastTurn(reply: 'Final');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(1));
      expect(fakeHost.notifications.single.body, 'Finished · Final');
    });

    test(
      'still notifies for needsInput on orchestrator worker and opens it',
      () async {
        final project = liveWorkspace.projectAt('/repo');
        final coordThread = liveWorkspace.startAgent(project);
        coordThread.session.enterOrchestratorMode();
        final coordKernel = spawned.last;

        final worker = liveWorkspace.startAgent(
          project,
          hideFromSidebar: true,
          parentSessionId: coordKernel.sessionId,
        );
        worker.session;
        final workerKernel = spawned.last;
        liveWorkspace.rename(worker, 'worker-auth');

        worker.session.send(const ComposerMessage(text: 'deploy'));
        await _pumpMicrotasks();
        workerKernel.ask(
          const ApprovalRequest(
            id: 'req-1',
            toolName: 'Bash',
            title: 'Run deploy script',
          ),
        );
        await _pumpMicrotasks();

        expect(fakeHost.notifications, hasLength(1));
        final notif = fakeHost.notifications.single;
        expect(notif.title, 'worker-auth');
        expect(notif.body, startsWith('Needs your input'));
        expect(fakeHost.attentionRequests, 1);
        expect(fakeHost.badge, 1);
        expect(fakeHost.trays.last!.waiting.single.title, 'worker-auth');

        fakeHost.openHandler!(notif.id);
        expect(liveOpened, [worker]);

        // Once resolved and finished, completion is still suppressed.
        worker.session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
        workerKernel.finishLastTurn(reply: 'Deployed');
        await _pumpMicrotasks();
        expect(fakeHost.notifications, hasLength(1));
        expect(fakeHost.badge, 0);
      },
    );

    test('suppresses completion for non-orchestrator session_new child, keeps '
        'needsInput, and restores completion after detach', () async {
      final project = liveWorkspace.projectAt('/repo');
      final parent = liveWorkspace.startAgent(project);
      parent.session;
      liveWorkspace.rename(parent, 'Parent');

      final child = liveWorkspace.startAgent(project);
      child.session;
      final childKernel = spawned.last;
      liveWorkspace.rename(child, 'Child');
      liveWorkspace.attachChild(child, parent);
      expect(liveWorkspace.isDelegatedChildThread(child), isTrue);

      // Completion of delegated child is suppressed.
      child.session.send(const ComposerMessage(text: 'subtask'));
      await _pumpMicrotasks();
      childKernel.finishLastTurn(reply: 'Subtask done');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, isEmpty);
      expect(fakeHost.sounds, isEmpty);

      // User-input request on delegated child still notifies.
      child.session.send(const ComposerMessage(text: 'subtask 2'));
      await _pumpMicrotasks();
      childKernel.ask(
        const ApprovalRequest(
          id: 'req-child',
          toolName: 'Bash',
          title: 'Confirm cleanup',
        ),
      );
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(1));
      expect(fakeHost.notifications.single.title, 'Child');
      expect(
        fakeHost.notifications.single.body,
        startsWith('Needs your input'),
      );

      // Finishing after approval is still suppressed while attached.
      child.session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
      childKernel.finishLastTurn(reply: 'Cleaned up');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(1));

      // Detached child becomes a standalone thread and notifies on finish.
      liveWorkspace.detach(child);
      expect(liveWorkspace.isDelegatedChildThread(child), isFalse);
      child.session.send(const ComposerMessage(text: 'standalone'));
      await _pumpMicrotasks();
      childKernel.finishLastTurn(reply: 'Standalone done');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(2));
      expect(fakeHost.notifications.last.body, 'Finished · Standalone done');
    });

    test(
      'holds completion notification while a native background subagent task '
      'is running, then notifies once when settled',
      () async {
        final project = liveWorkspace.projectAt('/repo');
        final main = liveWorkspace.startAgent(project);
        main.session;
        final kernel = spawned.last;
        liveWorkspace.rename(main, 'Main');

        main.session.send(const ComposerMessage(text: 'delegate'));
        await _pumpMicrotasks();
        kernel.reportTasks([
          KernelTask(
            id: 'sub-1',
            description: 'Explore codebase',
            kind: KernelTaskKind.agent,
            status: CommandStatus.running,
            startedAt: DateTime(2026),
          ),
        ]);
        await _pumpMicrotasks();

        // Main turn finishes while background subagent is still running.
        kernel.finishLastTurn(reply: 'Waiting for subagent');
        await _pumpMicrotasks();
        expect(main.hasRunningSubagents, isTrue);
        expect(fakeHost.notifications, isEmpty);

        // Background subagent finishes: notifies once.
        kernel.reportTasks(const []);
        await _pumpMicrotasks();
        expect(main.hasRunningSubagents, isFalse);
        expect(fakeHost.notifications, hasLength(1));
        expect(fakeHost.notifications.single.title, 'Main');
        expect(
          fakeHost.notifications.single.body,
          'Finished · Waiting for subagent',
        );
      },
    );

    test('notifies coordinator once when last worker finishes without waking '
        'coordinator', () async {
      final project = liveWorkspace.projectAt('/repo');
      final coordThread = liveWorkspace.startAgent(project);
      coordThread.session.enterOrchestratorMode();
      final coordKernel = spawned.last;
      liveWorkspace.rename(coordThread, 'Coordinator');

      coordThread.session.send(const ComposerMessage(text: 'coordinate'));
      await _pumpMicrotasks();

      final worker = liveWorkspace.startAgent(
        project,
        hideFromSidebar: true,
        parentSessionId: coordKernel.sessionId,
      );
      worker.session;
      final workerKernel = spawned.last;
      liveWorkspace.rename(worker, 'worker-silent');
      await coordThread.session.orchestrator.recordSpawn(
        name: 'worker-silent',
        sessionId: workerKernel.sessionId!,
        agent: 'fake-orch',
        model: 'fake-model',
        brief: 'Silent task',
      );
      liveHost.attachWorkerThread('worker-silent', worker);
      worker.session.send(const ComposerMessage(text: 'work'));
      await _pumpMicrotasks();

      // Coordinator turn ends while worker still runs: no notification.
      coordKernel.finishLastTurn(reply: 'Waiting for silent worker');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, isEmpty);

      // Worker finishes without posting @coordinator: coordinator settles
      // and emits exactly one completion notification.
      workerKernel.finishLastTurn(reply: 'Worker finished silently');
      await _pumpMicrotasks();
      expect(coordThread.hasRunningSubagents, isFalse);
      expect(fakeHost.notifications, hasLength(1));
      expect(fakeHost.notifications.single.title, 'Coordinator');
      expect(
        fakeHost.notifications.single.body,
        'Finished · Waiting for silent worker',
      );
    });

    test(
      'command task alone does not block completion, and finishing agent task '
      'while command task keeps running still notifies immediately',
      () async {
        final project = liveWorkspace.projectAt('/repo');
        final main = liveWorkspace.startAgent(project);
        main.session;
        final kernel = spawned.last;
        liveWorkspace.rename(main, 'DevMain');

        final commandTask = KernelTask(
          id: 'cmd-1',
          description: 'flutter run',
          kind: KernelTaskKind.command,
          status: CommandStatus.running,
          startedAt: DateTime(2026),
        );
        final agentTask = KernelTask(
          id: 'sub-1',
          description: 'Analyze module',
          kind: KernelTaskKind.agent,
          status: CommandStatus.running,
          startedAt: DateTime(2026),
        );

        // Command task alone does not block turn completion.
        main.session.send(const ComposerMessage(text: 'start server'));
        await _pumpMicrotasks();
        kernel.reportTasks([commandTask]);
        await _pumpMicrotasks();
        kernel.finishLastTurn(reply: 'Server running');
        await _pumpMicrotasks();
        expect(main.runsInBackground, isTrue);
        expect(main.hasRunningSubagents, isFalse);
        expect(fakeHost.notifications, hasLength(1));
        expect(fakeHost.notifications.single.body, 'Finished · Server running');

        // Command + agent coexisting: finishing agent while command stays
        // running must still bypass _snapshot short-circuit and notify.
        main.session.send(const ComposerMessage(text: 'run subagent'));
        await _pumpMicrotasks();
        kernel.reportTasks([commandTask, agentTask]);
        await _pumpMicrotasks();
        kernel.finishLastTurn(reply: 'Waiting for subagent');
        await _pumpMicrotasks();
        expect(main.runsInBackground, isTrue);
        expect(main.hasRunningSubagents, isTrue);
        expect(fakeHost.notifications, hasLength(1));

        kernel.reportTasks([commandTask]);
        await _pumpMicrotasks();
        expect(main.runsInBackground, isTrue);
        expect(main.hasRunningSubagents, isFalse);
        expect(fakeHost.notifications, hasLength(2));
        expect(
          fakeHost.notifications.last.body,
          'Finished · Waiting for subagent',
        );
      },
    );

    test('keeps completion notifications for /btw side questions and restores '
        'them when a delegated child parent is deleted', () async {
      final project = liveWorkspace.projectAt('/repo');
      final parent = liveWorkspace.startAgent(project);
      parent.session;
      final parentKernel = spawned.last;
      liveWorkspace.rename(parent, 'Parent');

      // Give parent a completed turn so askBeside has a fork anchor item id.
      parent.session.send(const ComposerMessage(text: 'initial context'));
      await _pumpMicrotasks();
      parentKernel.finishLastTurn(reply: 'Context ready');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(1));

      // /btw side question (at != null) is NOT a delegated child and notifies.
      final btw = await liveWorkspace.askBeside(
        parent,
        const ComposerMessage(text: 'side question'),
      );
      expect(btw, isNotNull);
      final btwKernel = spawned.last;
      liveWorkspace.rename(btw!, 'SideQuestion');
      expect(liveWorkspace.isDelegatedChildThread(btw), isFalse);
      await _pumpMicrotasks();
      btwKernel.finishLastTurn(reply: 'Side answer');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(2));
      expect(fakeHost.notifications.last.title, 'SideQuestion');
      expect(fakeHost.notifications.last.body, 'Finished · Side answer');

      // Delegated child is suppressed while parent exists.
      final child = liveWorkspace.startAgent(project);
      child.session;
      final childKernel = spawned.last;
      liveWorkspace.rename(child, 'OrphanedChild');
      liveWorkspace.attachChild(child, parent);
      expect(liveWorkspace.isDelegatedChildThread(child), isTrue);

      child.session.send(const ComposerMessage(text: 'while attached'));
      await _pumpMicrotasks();
      childKernel.finishLastTurn(reply: 'Muted');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(2));

      // Orphaned delegated child whose persisted parent session is missing from
      // the workspace must not stay permanently muted.
      final orphanStore = MemoryPreferenceStore({
        'sidebar': {
          'asides': {
            'orphan-child': {
              'parent': 'missing-parent',
              'from': 'missing-parent',
            },
          },
        },
      });
      final orphanWorkspace = Workspace(
        kernels: [descriptor],
        projects: [const Project('repo', '/repo')],
        preferences: orphanStore,
      );
      final orphanHost = _FakeHost();
      final orphanService = AttentionService(
        workspace: orphanWorkspace,
        host: orphanHost,
        settings: () => settings,
        l10n: () => englishLocalizations,
        onOpen: (_) {},
        focused: () => focused,
      )..start();
      addTearDown(orphanService.dispose);
      addTearDown(orphanWorkspace.dispose);
      await orphanWorkspace.load();
      final orphan = orphanWorkspace.startAgent(
        orphanWorkspace.projectAt('/repo'),
        resume: SessionRecord(
          id: 'orphan-child',
          title: 'OrphanedChild',
          updatedAt: DateTime(2026),
          cwd: '/repo',
        ),
      );
      orphan.session;
      final orphanKernel = spawned.last;
      expect(orphanWorkspace.isDelegatedChildThread(orphan), isFalse);
      orphan.session.send(const ComposerMessage(text: 'after parent gone'));
      await _pumpMicrotasks();
      orphanKernel.finishLastTurn(reply: 'Promoted');
      await _pumpMicrotasks();
      expect(orphanHost.notifications, hasLength(1));
      expect(orphanHost.notifications.single.title, 'OrphanedChild');
      expect(orphanHost.notifications.single.body, 'Finished · Promoted');
    });

    test('holds notification across async coordinator wake delivery gap until '
        'TurnStarted arrives', () async {
      final project = liveWorkspace.projectAt('/repo');
      final coordThread = liveWorkspace.startAgent(project);
      coordThread.session.enterOrchestratorMode();
      final coordKernel = spawned.last;
      liveWorkspace.rename(coordThread, 'AsyncCoord');

      coordThread.session.send(const ComposerMessage(text: 'turn 1'));
      await _pumpMicrotasks();

      // Worker wakes coordinator while turn 1 is still streaming.
      await liveHost.wakeCoordinator(
        from: 'worker-1',
        message: '[done] Async ready',
        seq: 1,
      );
      expect(liveHost.hasPendingCoordinatorWakes, isTrue);

      // Simulate PluginKernel where send() returns a turnId without
      // synchronously emitting TurnStarted.
      coordKernel.deferTurnStart = true;
      coordKernel.finishLastTurn(reply: 'Turn 1 done');
      await _pumpMicrotasks();

      // _flushCoordinatorWakes delivered turn 2, and in-flight wake flag
      // keeps shownStatus running until async TurnStarted arrives.
      expect(coordKernel.receivedTurns, hasLength(2));
      expect(liveHost.hasPendingCoordinatorWakes, isTrue);
      expect(coordThread.hasRunningSubagents, isTrue);
      expect(fakeHost.notifications, isEmpty);

      // Async TurnStarted arrives: clears in-flight flag, stays running.
      coordKernel.startLastTurn();
      await _pumpMicrotasks();
      expect(liveHost.hasPendingCoordinatorWakes, isFalse);
      expect(coordThread.status, ThreadStatus.running);
      expect(fakeHost.notifications, isEmpty);

      // Turn 2 completes: exactly one completion notification fires.
      coordKernel.finishLastTurn(reply: 'Turn 2 final');
      await _pumpMicrotasks();
      expect(fakeHost.notifications, hasLength(1));
      expect(fakeHost.notifications.single.body, 'Finished · Turn 2 final');
    });

    test('clears in-flight coordinator wake when async send fails before '
        'TurnStarted', () async {
      final project = liveWorkspace.projectAt('/repo');
      final coordThread = liveWorkspace.startAgent(project);
      coordThread.session.enterOrchestratorMode();
      final coordKernel = spawned.last;
      liveWorkspace.rename(coordThread, 'AsyncFailCoord');

      coordThread.session.send(const ComposerMessage(text: 'turn 1'));
      await _pumpMicrotasks();

      await liveHost.wakeCoordinator(
        from: 'worker-1',
        message: '[done] Async ready',
        seq: 1,
      );
      coordKernel.deferTurnStart = true;
      coordKernel.finishLastTurn(reply: 'Turn 1 done');
      await _pumpMicrotasks();

      expect(coordKernel.receivedTurns, hasLength(2));
      expect(liveHost.hasPendingCoordinatorWakes, isTrue);
      expect(coordThread.shownStatus, ThreadStatus.running);

      // PluginKernel._sendAsync fails before TurnStarted: emits NoticeItem
      // error + TurnEnded(interrupted: true) without TurnStarted.
      coordKernel.failLastTurnWithoutStart('API error: auth failed');
      await _pumpMicrotasks();

      expect(liveHost.hasPendingCoordinatorWakes, isFalse);
      expect(coordThread.shownStatus, isNot(ThreadStatus.running));
    });

    test('regular standalone thread still notifies on completion', () async {
      final project = liveWorkspace.projectAt('/repo');
      final standalone = liveWorkspace.startAgent(project);
      standalone.session;
      final kernel = spawned.last;
      liveWorkspace.rename(standalone, 'Solo');

      standalone.session.send(const ComposerMessage(text: 'hello'));
      await _pumpMicrotasks();
      kernel.finishLastTurn(reply: 'World');
      await _pumpMicrotasks();

      expect(fakeHost.notifications, hasLength(1));
      expect(fakeHost.notifications.single.title, 'Solo');
      expect(fakeHost.notifications.single.body, 'Finished · World');
      expect(fakeHost.sounds, hasLength(1));
      expect(fakeHost.badge, 1);
    });
  });

  group('webhook integration', () {
    late List<_FakeKernel> spawned;
    late KernelDescriptor descriptor;
    late Workspace liveWorkspace;
    late _FakeHost fakeHost;
    late _RecordingWebhookTransport webhookTransport;
    late WebhookDispatcher dispatcher;
    late TaskSchedulerService scheduler;
    late AttentionService liveService;
    var desktopSettings = const AttentionSettings(enabled: false);
    var webhookSettings = const WebhookSettings(enabled: true);
    var isFocused = false;
    late OrchestratorHostDelegate Function({String? sessionId, String? cwd})?
    prevBuilder;

    setUp(() async {
      OrchestratorRuntimeRegistry.clear();
      prevBuilder = OrchestratorRuntime.defaultHostBuilder;
      spawned = [];
      var nextId = 1;
      desktopSettings = const AttentionSettings(enabled: false);
      webhookSettings = const WebhookSettings(enabled: true);
      isFocused = false;

      descriptor = KernelDescriptor(
        id: 'fake-wh',
        label: 'Fake WH',
        icon: Icons.smart_toy_rounded,
        description: '',
        create: (_, {sessionId, resume = false, cwd, project}) {
          final kernel = _FakeKernel(
            descriptor,
            sessionId: sessionId ?? 'wh-${nextId++}',
          );
          spawned.add(kernel);
          return kernel;
        },
      );
      liveWorkspace = Workspace(
        kernels: [descriptor],
        projects: [const Project('baocode', '/Users/dev/baocode')],
      );
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) =>
          WorkspaceOrchestratorHost(
            workspace: liveWorkspace,
            coordinatorSessionId: sessionId,
            cwd: cwd,
            stallDelay: const Duration(seconds: 60),
            liveThrottleDuration: Duration.zero,
          );
      fakeHost = _FakeHost();
      webhookTransport = _RecordingWebhookTransport();
      dispatcher = WebhookDispatcher(
        settings: () => webhookSettings,
        secrets: MemorySecretStore({
          WebhookSettings.urlSecretKey: 'https://hooks.example.com/wh',
        }),
        transport: webhookTransport,
        maxPerMinute: 100,
        dedupeWindow: Duration.zero,
      );
      scheduler = TaskSchedulerService(store: MemoryScheduleStore());
      await scheduler.load();

      liveService = AttentionService(
        workspace: liveWorkspace,
        host: fakeHost,
        settings: () => desktopSettings,
        l10n: () => englishLocalizations,
        onOpen: (_) {},
        focused: () => isFocused,
        webhook: dispatcher,
        scheduler: scheduler,
      )..start();

      addTearDown(() {
        liveService.dispose();
        scheduler.dispose();
        dispatcher.dispose();
        liveWorkspace.dispose();
        OrchestratorRuntime.defaultHostBuilder = prevBuilder;
        OrchestratorRuntimeRegistry.clear();
      });
    });

    List<String> sentEvents() => [
      for (final req in webhookTransport.requests)
        (jsonDecode(req.body) as Map<String, Object?>)['event']! as String,
    ];

    test('emits interaction_required, turn_done, turn_error (skipping manual '
        'stop) independently of desktop notifications.enabled', () async {
      final project = liveWorkspace.projectAt('/Users/dev/baocode');
      final thread = liveWorkspace.startAgent(project);
      thread.session;
      final kernel = spawned.last;
      liveWorkspace.rename(thread, 'Secret sk-1234567890abcdef');

      // Needs input -> interaction_required (desktop notifications disabled!)
      thread.session.send(const ComposerMessage(text: 'secret prompt text'));
      await _pumpMicrotasks();
      kernel.ask(
        const ApprovalRequest(
          id: 'req-wh-1',
          toolName: 'Bash',
          title: 'Run secret command',
        ),
      );
      await _pumpMicrotasks();
      await dispatcher.drain();
      expect(fakeHost.notifications, isEmpty);
      expect(sentEvents(), ['interaction_required']);
      expect(
        webhookTransport.requests.last.body,
        isNot(contains('secret prompt')),
      );
      expect(
        webhookTransport.requests.last.body,
        isNot(contains('/Users/dev')),
      );
      expect(webhookTransport.requests.last.body, isNot(contains('sk-123456')));
      expect(
        (jsonDecode(webhookTransport.requests.last.body) as Map)['project'],
        'baocode',
      );
      expect(
        (jsonDecode(webhookTransport.requests.last.body)
            as Map)['sessionTitle'],
        isNull,
      );

      // Complete turn -> turn_done
      thread.session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
      kernel.finishLastTurn(reply: 'Private reply content');
      await _pumpMicrotasks();
      await dispatcher.drain();
      expect(sentEvents(), ['interaction_required', 'turn_done']);
      expect(
        webhookTransport.requests.last.body,
        isNot(contains('Private reply')),
      );

      // User manual stop -> NO turn_error
      thread.session.send(const ComposerMessage(text: 'run long task'));
      await _pumpMicrotasks();
      thread.session.stop();
      await _pumpMicrotasks();
      await dispatcher.drain();
      expect(sentEvents(), ['interaction_required', 'turn_done']);

      // Unexpected interruption -> turn_error
      thread.session.send(const ComposerMessage(text: 'flaky task'));
      await _pumpMicrotasks();
      kernel.failLastTurnWithoutStart('boom');
      await _pumpMicrotasks();
      await dispatcher.drain();
      expect(sentEvents(), ['interaction_required', 'turn_done', 'turn_error']);
    });

    test(
      'emits swarm_blocked and swarm_done for orchestrator lifecycle',
      () async {
        final project = liveWorkspace.projectAt('/Users/dev/baocode');
        final coord = liveWorkspace.startAgent(project);
        coord.session.enterOrchestratorMode();
        final coordKernel = spawned.last;

        coord.session.send(const ComposerMessage(text: 'coordinate'));
        await _pumpMicrotasks();

        // Coordinator block triggers swarm_blocked.
        coord.session.orchestrator.setCoordinatorBlock(
          OrchestratorCoordinatorBlock(
            kind: OrchestratorCoordinatorBlockKind.quota,
            reason: 'Quota reached',
            detectedAt: DateTime.utc(2026, 12, 30),
          ),
        );
        await _pumpMicrotasks();
        await dispatcher.drain();
        expect(sentEvents(), ['swarm_blocked']);

        coord.session.orchestrator.clearCoordinatorBlock();
        coordKernel.finishLastTurn(reply: 'Swarm finished');
        await _pumpMicrotasks();
        await dispatcher.drain();
        expect(sentEvents(), ['swarm_blocked', 'swarm_done']);
      },
    );

    test('does not double-emit turn_error alongside coordinatorBlock on the '
        'same transition', () async {
      final project = liveWorkspace.projectAt('/Users/dev/baocode');
      final coord = liveWorkspace.startAgent(project);
      coord.session.enterOrchestratorMode();
      final coordKernel = spawned.last;

      coord.session.send(const ComposerMessage(text: 'coordinate'));
      await _pumpMicrotasks();

      // Set coordinatorBlock while the turn fails with interrupted: true.
      coord.session.orchestrator.setCoordinatorBlock(
        OrchestratorCoordinatorBlock(
          kind: OrchestratorCoordinatorBlockKind.auth,
          reason: 'Auth expired',
          detectedAt: DateTime.utc(2026, 12, 30),
        ),
      );
      coordKernel.failLastTurnWithoutStart('Auth expired');
      await _pumpMicrotasks();
      await dispatcher.drain();
      expect(sentEvents(), ['swarm_blocked']);
    });

    test(
      'never lazily opens closed historical threads during _update()',
      () async {
        final catalog = _ClosedHistoryCatalog();
        final createdIds = <String?>[];
        late KernelDescriptor histDescriptor;
        histDescriptor = KernelDescriptor(
          id: 'fake-hist',
          label: 'Fake Hist',
          icon: Icons.smart_toy_rounded,
          description: '',
          catalog: catalog,
          create: (_, {sessionId, resume = false, cwd, project}) {
            createdIds.add(sessionId);
            return _FakeKernel(histDescriptor, sessionId: sessionId);
          },
        );
        final histWorkspace = Workspace(kernels: [histDescriptor]);
        await histWorkspace.load();
        final closed = histWorkspace.threads.firstWhere(
          (thread) => thread.record?.id == 'hist-1',
        );
        expect(closed.isOpen, isFalse);
        final createdBefore = createdIds.length;

        final histService = AttentionService(
          workspace: histWorkspace,
          host: _FakeHost(),
          settings: () => const AttentionSettings(enabled: true),
          l10n: () => englishLocalizations,
          onOpen: (_) {},
          focused: () => false,
          webhook: dispatcher,
        )..start();
        histService.refresh();
        expect(closed.isOpen, isFalse);
        expect(createdIds, hasLength(createdBefore));

        histService.dispose();
        histWorkspace.dispose();
      },
    );

    test(
      'emits schedule_done and schedule_failed without leaking task prompt',
      () async {
        var outcome = ScheduleDispatchOutcome.delivered;
        scheduler.dispatcher = (_, _) async => (
          outcome: outcome,
          error: outcome == ScheduleDispatchOutcome.failed
              ? 'internal secret error'
              : null,
        );
        final task = await scheduler.createTask(
          delay: '10m',
          name: 'Nightly build',
          prompt: 'TOP SECRET PROMPT',
          newChat: true,
          cwd: '/Users/dev/baocode',
        );
        await scheduler.runTaskNow(task.id);
        await dispatcher.drain();
        expect(sentEvents(), ['schedule_done']);
        expect(
          webhookTransport.requests.last.body,
          isNot(contains('TOP SECRET PROMPT')),
        );
        expect(
          webhookTransport.requests.last.body,
          isNot(contains('/Users/dev')),
        );

        outcome = ScheduleDispatchOutcome.failed;
        await scheduler.runTaskNow(task.id);
        await dispatcher.drain();
        expect(sentEvents(), ['schedule_done', 'schedule_failed']);
        expect(
          webhookTransport.requests.last.body,
          isNot(contains('internal secret error')),
        );
      },
    );

    test(
      'suppresses webhook when unfocused mode and thread is in view',
      () async {
        isFocused = true;
        final project = liveWorkspace.projectAt('/Users/dev/baocode');
        final thread = liveWorkspace.startAgent(project);
        thread.session;
        final kernel = spawned.last;
        liveWorkspace.select(thread);

        thread.session.send(const ComposerMessage(text: 'hi'));
        await _pumpMicrotasks();
        kernel.finishLastTurn(reply: 'done');
        await _pumpMicrotasks();
        await dispatcher.drain();
        expect(webhookTransport.requests, isEmpty);

        // With when: always it delivers even while focused.
        webhookSettings = const WebhookSettings(
          enabled: true,
          when: NotifyWhen.always,
        );
        thread.session.send(const ComposerMessage(text: 'hi again'));
        await _pumpMicrotasks();
        kernel.finishLastTurn(reply: 'done again');
        await _pumpMicrotasks();
        await dispatcher.drain();
        expect(sentEvents(), ['turn_done']);
      },
    );
  });
}

class _RecordingWebhookTransport implements WebhookTransport {
  final List<WebhookRequest> requests = [];

  @override
  Future<WebhookResponse> post(WebhookRequest request) async {
    requests.add(request);
    return const WebhookResponse(statusCode: 200);
  }
}

class _ClosedHistoryCatalog implements SessionCatalog {
  @override
  Future<List<ProjectRecord>> projects() async => [
    ProjectRecord(
      path: '/Users/dev/history',
      sessions: [
        SessionRecord(
          id: 'hist-1',
          title: 'Old conversation',
          updatedAt: DateTime(2026, 1, 1),
          cwd: '/Users/dev/history',
        ),
      ],
    ),
  ];

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async => const [];

  @override
  Future<void> delete(String id) async {}
}
