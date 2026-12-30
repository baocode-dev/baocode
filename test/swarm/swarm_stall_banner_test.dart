import 'dart:async';

import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/panels/swarm_stall_banner.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubKernel implements AgentKernel {
  _StubKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final _events = StreamController<KernelEvent>.broadcast();
  final List<KernelTurn> sentTurns = [];
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  Future<void> get stopped => Future.value();

  @override
  String? get sessionId => 'stub-swarm-session';

  void startTurn(String id) {
    _events.add(TurnStarted(++_seq, id));
  }

  void finishTurn(String id) {
    _events.add(TurnEnded(++_seq, id));
  }

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

SwarmSnapshot _stalledSnapshot({int headSeq = 12}) => SwarmSnapshot(
  swarmId: 'swarm-1',
  title: 'Debate',
  members: [
    const SwarmMember(
      name: 'coordinator',
      conversationId: 'c0',
      role: SwarmMemberRole.coordinator,
      status: SwarmMemberStatus.waiting,
      lastReadSeq: 4,
    ),
    const SwarmMember(
      name: 'red-referee',
      conversationId: 'c1',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.waiting,
      lastReadSeq: 12,
      lastPostSeq: 5,
    ),
    SwarmMember(
      name: 'bankroll',
      conversationId: 'c2',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.waiting,
      lastReadSeq: headSeq,
      lastPostSeq: headSeq,
    ),
  ],
  messages: [
    const SwarmMessage(
      seq: 4,
      agent: 'coordinator',
      kind: 'brief',
      text: '@red-referee Judge.',
      mentions: ['red-referee'],
    ),
    SwarmMessage(
      seq: headSeq,
      agent: 'bankroll',
      text: 'Please @red-referee issue final verdict.',
      mentions: const ['red-referee'],
    ),
  ],
);

Widget _wrap(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildAppTheme(),
  home: Scaffold(
    body: Center(child: SizedBox(width: 680, child: child)),
  ),
);

void main() {
  testWidgets(
    'SwarmStallBanner displays diagnosis, wakes coordinator, and remembers dismissal per headSeq',
    (tester) async {
      final sent = <String>[];
      final key = Object();
      var snapshot = _stalledSnapshot(headSeq: 12);

      await tester.pumpWidget(
        _wrap(
          SwarmStallBanner(
            stateKey: key,
            swarm: snapshot,
            canSend: true,
            onResume: sent.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);
      expect(find.textContaining('@red-referee'), findsOneWidget);
      expect(find.textContaining('#12'), findsOneWidget);

      await tester.tap(find.text('唤醒继续'));
      await tester.pump();
      // Rapid second tap is ignored while resume is already dispatched.
      await tester.tap(find.text('唤醒继续'));
      await tester.pump();
      expect(sent, hasLength(1));
      expect(sent.single, contains('@red-referee'));
      expect(sent.single, contains('#12'));

      // Dismiss hides banner for the current (swarmId, headSeq).
      await tester.tap(find.text('忽略'));
      await tester.pump();
      expect(find.byKey(const ValueKey('swarm-stall-banner')), findsNothing);

      // New board activity followed by another stall resurfaces the banner.
      snapshot = _stalledSnapshot(headSeq: 14);
      await tester.pumpWidget(
        _wrap(
          SwarmStallBanner(
            stateKey: key,
            swarm: snapshot,
            canSend: true,
            onResume: sent.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);
      expect(find.textContaining('#14'), findsOneWidget);
    },
  );

  testWidgets('ChatScreen shows SwarmStallBanner only when idle and stalled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late final _StubKernel kernel;
    late final KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'stub-swarm',
      label: 'Stub',
      icon: Icons.smart_toy,
      description: '',
      create: (_) => kernel = _StubKernel(descriptor),
    );
    final session = ChatSession(
      kernel: descriptor,
      kernels: [descriptor],
      kernelContext: const KernelContext(cwd: '/workspace/swarm'),
      historyCount: 0,
    );
    addTearDown(() {
      if (!session.isDisposed) session.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ChatScreen(session: session, titleBar: false),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsNothing);

    // Attach stalled swarm while idle -> banner appears.
    session.setSwarmForTest(_stalledSnapshot());
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);

    // While a turn is actively streaming, banner stays hidden.
    kernel.startTurn('t1');
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsNothing);

    // Once streaming settles back to idle, banner reappears and Resume sends prompt.
    kernel.finishTurn('t1');
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);

    await tester.tap(find.text('唤醒继续'));
    await tester.pump();
    // Double-tap before TurnStarted arrives must not enqueue a duplicate turn.
    await tester.tap(find.text('唤醒继续'));
    await tester.pump();
    expect(kernel.sentTurns, hasLength(1));
    expect(kernel.sentTurns.single.text, contains('@red-referee'));
    expect(kernel.sentTurns.single.text, contains('#12'));

    // Once a resumed turn runs and settles back to idle still stalled, user
    // can click Resume again.
    kernel.startTurn('t2');
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsNothing);
    kernel.finishTurn('t2');
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);
    await tester.tap(find.text('唤醒继续'));
    await tester.pump();
    expect(kernel.sentTurns, hasLength(2));
  });

  testWidgets('SwarmStallBanner waits for grace period before appearing', (
    tester,
  ) async {
    var now = DateTime.utc(2026, 12, 25, 12, 0, 5);
    final msgTime = DateTime.utc(2026, 12, 25, 12, 0, 0);
    final snapshot = SwarmSnapshot(
      swarmId: 'swarm-grace',
      title: 'Grace',
      members: const [
        SwarmMember(
          name: 'coordinator',
          conversationId: 'c0',
          role: SwarmMemberRole.coordinator,
          status: SwarmMemberStatus.waiting,
          lastReadSeq: 1,
        ),
        SwarmMember(
          name: 'worker-a',
          conversationId: 'c1',
          role: SwarmMemberRole.worker,
          status: SwarmMemberStatus.waiting,
          lastReadSeq: 1,
          lastPostSeq: 0,
        ),
      ],
      messages: [
        SwarmMessage(
          seq: 1,
          agent: 'coordinator',
          kind: 'brief',
          text: '@worker-a Start.',
          mentions: const ['worker-a'],
          timestamp: msgTime,
        ),
      ],
    );

    expect(SwarmStallBanner.shows(snapshot, isRunning: false), isTrue);
    await tester.pumpWidget(
      _wrap(
        SwarmStallBanner(
          swarm: snapshot,
          canSend: true,
          onResume: (_) {},
          gracePeriod: const Duration(seconds: 30),
          clock: () => now,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsNothing);

    now = msgTime.add(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 25));
    expect(find.byKey(const ValueKey('swarm-stall-banner')), findsOneWidget);
  });
}
