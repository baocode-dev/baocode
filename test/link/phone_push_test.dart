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
}
