import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/phone_push.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Icons;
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

  void ask(InteractionRequest request) {
    _events.add(InteractionRequested(++_seq, request));
  }

  void finishLastTurn() {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    _events.add(TurnEnded(++_seq, receivedTurns.last.id));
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

void main() {
  test('PushWatcher suppresses done push for delegated child while keeping '
      'needsInput push and standalone done push', () async {
    final spawned = <_FakeKernel>[];
    var nextId = 1;
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'fake-push',
      label: 'Fake Push',
      icon: Icons.smart_toy_rounded,
      description: '',
      create: (_, {sessionId, resume = false, cwd, project}) {
        final kernel = _FakeKernel(
          descriptor,
          sessionId: sessionId ?? 'push-${nextId++}',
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

    final project = workspace.projectAt('/repo');
    final parent = workspace.startAgent(project);
    parent.session;
    final parentKernel = spawned.last;
    workspace.rename(parent, 'Parent');

    final child = workspace.startAgent(project);
    child.session;
    final childKernel = spawned.last;
    workspace.rename(child, 'Child');
    workspace.attachChild(child, parent);

    final pushed = <PushMessage>[];
    const phone = PhonePush(
      token: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      needsInput: '{device} needs input',
      done: '{device} done',
    );
    final watcher = PushWatcher(
      workspace: workspace,
      bots: null,
      desktopId: () => 'desk',
      desktopName: () => 'Mac',
      away: () => const [phone],
      every: const Duration(milliseconds: 10),
      send: (_, message) async {
        pushed.add(message);
        return true;
      },
    )..start();
    addTearDown(watcher.dispose);

    Future<void> settle() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }

    // Delegated child completes: NO done push.
    child.session.send(const ComposerMessage(text: 'child work'));
    await settle();
    childKernel.finishLastTurn();
    await settle();
    expect(pushed, isEmpty);

    // Delegated child asks for approval: YES needsInput push.
    child.session.send(const ComposerMessage(text: 'child ask'));
    await settle();
    childKernel.ask(
      const ApprovalRequest(
        id: 'req-1',
        toolName: 'Bash',
        title: 'Run command',
      ),
    );
    await settle();
    expect(pushed, hasLength(1));
    expect(pushed.single.title, 'Child');
    expect(pushed.single.body, 'Mac needs input');

    // Resolving and finishing delegated child: still NO done push.
    child.session.answer(const ApprovalAnswer(ApprovalDecision.allowOnce));
    childKernel.finishLastTurn();
    await settle();
    expect(pushed, hasLength(1));

    // Standalone parent completes: YES done push.
    parent.session.send(const ComposerMessage(text: 'parent work'));
    await settle();
    parentKernel.finishLastTurn();
    await settle();
    expect(pushed, hasLength(2));
    expect(pushed.last.title, 'Parent');
    expect(pushed.last.body, 'Mac done');
  });

  test(
    'PushWatcher pushes nothing for a delegated child done with its turn',
    () async {
      final fixture = _Fixture();
      final (child, childKernel) = fixture.start('Child');
      final (parent, parentKernel) = fixture.start('Parent');
      fixture.workspace.attachChild(child, parent);
      fixture.watch();

      child.session.send(const ComposerMessage(text: 'child work'));
      await fixture.settle();
      childKernel.finishLastTurn();
      await fixture.settle();
      expect(fixture.pushed, isEmpty);

      // The watcher is telling: of the parent's turn.
      parent.session.send(const ComposerMessage(text: 'parent work'));
      await fixture.settle();
      parentKernel.finishLastTurn();
      await fixture.settle();
      expect(fixture.pushed.map((m) => m.title), ['Parent']);
    },
  );

  test('PushWatcher pushes a delegated child\'s wait once', () async {
    final fixture = _Fixture();
    final (child, childKernel) = fixture.start('Child');
    final (parent, _) = fixture.start('Parent');
    fixture.workspace.attachChild(child, parent);
    fixture.watch();

    child.session.send(const ComposerMessage(text: 'child ask'));
    await fixture.settle();
    childKernel.ask(_approval);
    await fixture.settle();
    expect(fixture.pushed, hasLength(1));

    // Looked at again, still waiting on the same.
    for (var i = 0; i < 3; i++) {
      fixture.workspace.rename(parent, 'Parent $i');
      fixture.workspace.rename(child, 'Child $i');
      await fixture.settle();
    }
    expect(fixture.pushed, hasLength(1));
  });

  test('PushWatcher pushes nothing for a hidden orchestrator worker', () async {
    final fixture = _Fixture();
    final (worker, workerKernel) = fixture.start('Worker');
    final (child, childKernel) = fixture.start('Child');
    final (parent, _) = fixture.start('Parent');
    fixture.workspace.attachChild(child, parent);
    fixture.workspace.markOrchestratorWorkerSession(workerKernel.sessionId!);
    expect(fixture.workspace.isOrchestratorWorkerThread(worker), isTrue);
    fixture.watch();

    worker.session.send(const ComposerMessage(text: 'worker ask'));
    await fixture.settle();
    workerKernel.ask(_approval);
    await fixture.settle();
    expect(worker.shownStatus, ThreadStatus.needsInput);
    expect(fixture.pushed, isEmpty);

    // The watcher is telling: of the delegated child's wait.
    child.session.send(const ComposerMessage(text: 'child ask'));
    await fixture.settle();
    childKernel.ask(_approval);
    await fixture.settle();
    expect(fixture.pushed.map((m) => m.title), ['Child']);
  });
}

const _approval = ApprovalRequest(
  id: 'req-1',
  toolName: 'Bash',
  title: 'Run command',
);

/// A workspace of fake agents, and a phone away watching it.
class _Fixture {
  _Fixture() {
    addTearDown(workspace.dispose);
  }

  final _spawned = <_FakeKernel>[];
  final pushed = <PushMessage>[];
  late final KernelDescriptor _descriptor = KernelDescriptor(
    id: 'fake-push',
    label: 'Fake Push',
    icon: Icons.smart_toy_rounded,
    description: '',
    create: (_, {sessionId, resume = false, cwd, project}) {
      final kernel = _FakeKernel(
        _descriptor,
        sessionId: sessionId ?? 'push-${_spawned.length + 1}',
      );
      _spawned.add(kernel);
      return kernel;
    },
  );
  late final workspace = Workspace(
    kernels: [_descriptor],
    projects: [const Project('repo', '/repo')],
  );

  (AgentThread, _FakeKernel) start(String title) {
    final thread = workspace.startAgent(workspace.projectAt('/repo'));
    thread.session;
    final kernel = _spawned.last;
    workspace.rename(thread, title);
    return (thread, kernel);
  }

  void watch() {
    final watcher = PushWatcher(
      workspace: workspace,
      bots: null,
      desktopId: () => 'desk',
      desktopName: () => 'Mac',
      away: () => const [
        PhonePush(
          token: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          needsInput: '{device} needs input',
          done: '{device} done',
        ),
      ],
      every: const Duration(milliseconds: 10),
      send: (_, message) async {
        pushed.add(message);
        return true;
      },
    )..start();
    addTearDown(watcher.dispose);
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 30));
}
