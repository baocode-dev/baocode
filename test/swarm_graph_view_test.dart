// Widget tests for the native Swarm Graph replay view.
//
// The fixture is demo data from test/fixtures/swarm_fixture.dart; no live model
// calls or real session data are involved.

import 'dart:io';

import 'package:baocode/chat/panels/swarm_graph_view.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/swarm/swarm_graph_layout.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_timeline.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import 'fixtures/swarm_fixture.dart';

void main() {
  Future<void> pumpView(
    WidgetTester tester, {
    required SwarmSnapshot snapshot,
    ValueChanged<SwarmMember>? onOpenMember,
    SwarmTimeline? timeline,
    bool settle = true,
    Size size = const Size(900, 760),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        theme: buildAppTheme(),
        home: Scaffold(
          body: SizedBox(
            height: size.height,
            child: SwarmGraphView(
              snapshot: snapshot,
              onOpenMember: onOpenMember,
              timeline: timeline,
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  SwarmGraphViewState stateOf(WidgetTester tester) =>
      tester.state(find.byType(SwarmGraphView));

  test('plan honeycomb keeps ten workers inside the canvas at every width', () {
    final snapshot = demoSwarmSnapshot();
    final timeline = SwarmTimeline(snapshot);
    final frame = timeline.frameAt(snapshot.headSeq);
    for (final width in [320.0, 420.0, 600.0, 900.0]) {
      final layout = layoutPlanHoneycomb(
        viewport: Size(width, 360),
        threads: [for (var i = 0; i < 6; i++) (id: 't$i', title: 'Thread $i')],
        doneThreads: {'t0'},
        members: [
          ...frame.members,
          for (var i = 0; i < 10; i++)
            SwarmMember(
              name: 'worker-$i',
              conversationId: 'c$i',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.working,
              parent: 'coordinator',
            ),
        ],
        selectedId: null,
        assignments: frame.completion.assignments,
      );
      expect(layout.nodes.length, greaterThanOrEqualTo(7));
      for (final node in layout.nodes) {
        expect(node.center.dx, greaterThanOrEqualTo(0));
        expect(node.center.dx, lessThanOrEqualTo(layout.size.width));
        expect(node.center.dy, greaterThanOrEqualTo(0));
        expect(node.center.dy, lessThanOrEqualTo(layout.size.height));
      }
    }
  });

  test(
    'worker bees carry stable names and assignment identity inside cells',
    () {
      final snapshot = demoSwarmSnapshot();
      final frame = SwarmTimeline(snapshot).frameAt(snapshot.headSeq);
      final layout = layoutPlanHoneycomb(
        viewport: const Size(600, 360),
        threads: [
          for (final group in frame.completion.groups)
            (id: group.id, title: group.title),
        ],
        doneThreads: const {},
        members: frame.members,
        selectedId: null,
        assignments: frame.completion.assignments,
        edges: frame.edges,
      );
      expect(layout.links, isNotEmpty);
      expect(
        layout.nodes.where((node) => node.assignment != null),
        hasLength(frame.completion.assignments.length),
      );
      final assignments = {
        for (final a in frame.completion.assignments) a.worker: a,
      };
      for (final node in layout.nodes) {
        final worker = switch (node.member) {
          SwarmMember(:final role, :final name)
              when role == SwarmMemberRole.worker =>
            name,
          _ => node.assignment?.worker,
        };
        if (worker == null) continue;
        if (assignments.containsKey(worker)) {
          // Thread cells are keyed by thread, but carry a stable worker bee;
          // standalone coordinator-children use the normalized member id.
          if (node.id.startsWith('thread:')) {
            expect(node.assignment?.worker, worker);
            expect(
              layout.nodes.any(
                (n) => n.id == 'thread:${node.assignment!.threadId}',
              ),
              isTrue,
            );
          } else {
            expect(node.id, 'member:${worker.toLowerCase()}');
          }
          expect(node.assignment?.task, isNotEmpty);
        }
      }
      expect(layout.nodes.any((n) => n.assignment != null), isTrue);
    },
  );

  test('mention links use normalized node ids and preserve counts', () {
    final snapshot = demoSwarmSnapshot();
    final frame = SwarmTimeline(snapshot).frameAt(snapshot.headSeq);
    final layout = layoutMentionGraph(
      viewport: const Size(600, 360),
      members: frame.members,
      activeNames: frame.visibleNames,
      edges: frame.edges,
      expandAll: false,
      hideInactive: false,
      selectedId: null,
    );
    final ids = {for (final node in layout.nodes) node.id};
    expect(layout.links, isNotEmpty);
    for (final link in layout.links) {
      expect(ids, contains(link.from));
      expect(ids, contains(link.to));
      expect(link.from, startsWith('member:'));
      expect(link.to, startsWith('member:'));
      expect(link.count, greaterThan(0));
    }
  });

  test('bidirectional mention pairs are marked on both links', () {
    final layout = layoutMentionGraph(
      viewport: const Size(700, 360),
      members: demoSwarmSnapshot().members,
      activeNames: const {'coordinator', 'api-worker'},
      edges: const [
        SwarmEdge(from: 'coordinator', to: 'api-worker', directCount: 1),
        SwarmEdge(from: 'api-worker', to: 'coordinator', directCount: 1),
      ],
      expandAll: false,
      hideInactive: false,
      selectedId: null,
    );
    expect(layout.links.length, 2);
    expect(layout.links.every((l) => l.isBidirectional), isTrue);
  });

  testWidgets('a shared timeline is consumed once per frame', (tester) async {
    final snapshot = demoSwarmSnapshot();
    final timeline = SwarmTimeline(snapshot);
    await pumpView(tester, snapshot: snapshot, timeline: timeline);
    final state = stateOf(tester);
    expect(state.seqForTest, snapshot.headSeq);
    expect(
      identical(state.frameForTest, timeline.frameAt(snapshot.headSeq)),
      isTrue,
    );

    state.seekTo(2);
    await tester.pumpAndSettle();
    expect(state.seqForTest, 2);
    expect(identical(state.frameForTest, timeline.frameAt(2)), isTrue);
  });

  testWidgets('replay never shows future done evidence', (tester) async {
    final snapshot = demoSwarmSnapshot();
    await pumpView(tester, snapshot: snapshot);
    final state = stateOf(tester);
    expect(state.seqForTest, snapshot.headSeq);
    expect(
      state.frameForTest.latestPosts.values.map((m) => m.text),
      contains('[done] helpers implemented with tests'),
    );

    state.seekTo(2);
    await tester.pumpAndSettle();
    expect(state.seqForTest, 2);
    expect(find.textContaining('@api-worker Implement'), findsOneWidget);
    expect(find.textContaining('[done] helpers implemented'), findsNothing);

    await tester.tap(find.text(englishLocalizations.swarmGraphMentions));
    await tester.pumpAndSettle();
    expect(state.visibleEdgesForTest, isNotEmpty);
    expect(state.visibleEdgesForTest.every((e) => e.directCount > 0), isTrue);
  });

  testWidgets('partial thread and first-seen workers respect the frame', (
    tester,
  ) async {
    final snapshot = demoSwarmSnapshot();
    final partial = SwarmSnapshot(
      swarmId: 'partial',
      title: 'Partial thread',
      members: snapshot.members,
      messages: [
        SwarmMessage(
          seq: 1,
          agent: 'coordinator',
          text: '[task] @api-worker implement',
          mentions: const ['api-worker'],
        ),
        SwarmMessage(
          seq: 2,
          agent: 'api-worker',
          text: '@coordinator [done] implemented',
        ),
        SwarmMessage(
          seq: 3,
          agent: 'coordinator',
          text: '[task] @ui-worker review',
          mentions: const ['ui-worker'],
        ),
      ],
      plan: SwarmPlan(
        tasks: const {'api-worker': 'implement', 'ui-worker': 'review'},
        threads: [
          SwarmPlanThread(
            id: 'mixed',
            title: 'Mixed',
            tasks: ['api-worker', 'ui-worker'],
          ),
        ],
      ),
    );
    await pumpView(tester, snapshot: partial);
    expect(stateOf(tester).doneThreadIdsForTest, isEmpty);

    stateOf(tester).seekTo(1);
    await tester.pumpAndSettle();
    expect(stateOf(tester).activeAtSeqForTest, contains('coordinator'));
    expect(stateOf(tester).activeAtSeqForTest, contains('api-worker'));
    expect(stateOf(tester).activeAtSeqForTest, isNot(contains('ui-worker')));
  });

  testWidgets('channel and @all edges follow expand toggle without leaks', (
    tester,
  ) async {
    final snapshot = demoSwarmSnapshot();
    final broadcast = SwarmSnapshot(
      swarmId: 'broadcast',
      title: 'Channel and all',
      members: snapshot.members,
      messages: [
        ...snapshot.messages,
        SwarmMessage(
          seq: 9,
          agent: 'coordinator',
          text: '@all please review @#ui',
          channelMentions: const ['ui'],
          isAll: true,
        ),
      ],
      plan: snapshot.plan,
    );
    await pumpView(tester, snapshot: broadcast);
    final state = stateOf(tester);
    state.seekTo(9);
    await tester.pumpAndSettle();
    await tester.tap(find.text(englishLocalizations.swarmGraphMentions));
    await tester.pumpAndSettle();

    final direct = state.visibleEdgesForTest;
    await tester.tap(find.text(englishLocalizations.swarmGraphExpandAll));
    await tester.pumpAndSettle();
    final expanded = state.visibleEdgesForTest;
    expect(expanded.length, greaterThanOrEqualTo(direct.length));
    expect(
      expanded.fold<int>(0, (sum, edge) => sum + edge.viaAllCount),
      greaterThan(direct.fold<int>(0, (sum, edge) => sum + edge.viaAllCount)),
    );

    await tester.tap(find.text(englishLocalizations.swarmGraphExpandAll));
    await tester.pumpAndSettle();
    expect(state.visibleEdgesForTest.every((e) => e.viaAllCount == 0), isTrue);
  });

  testWidgets('speed, pacing and reduced-motion controls work', (tester) async {
    final snapshot = demoSwarmSnapshot();
    await pumpView(tester, snapshot: snapshot);
    final state = stateOf(tester);
    expect(state.speedForTest, 1);
    expect(state.pacingForTest, SwarmGraphPacing.uniform);

    final speed = find.ancestor(
      of: find.text('1x'),
      matching: find.byType(DropdownButton<double>),
    );
    await tester.tap(speed.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('2x').last);
    await tester.pumpAndSettle();
    expect(state.speedForTest, 2);

    final pacing = find.byType(DropdownButton<SwarmGraphPacing>);
    await tester.tap(pacing);
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(englishLocalizations.swarmGraphPacingTimestamps).last,
    );
    await tester.pumpAndSettle();
    expect(state.pacingForTest, SwarmGraphPacing.timestamps);

    state.seekToIndex(0);
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        theme: buildAppTheme(),
        home: Scaffold(
          body: TickerMode(
            enabled: false,
            child: SizedBox(
              height: 720,
              child: SwarmGraphView(snapshot: snapshot),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reduced = stateOf(tester);
    expect(reduced.isPlayingForTest, isFalse);
    await tester.tap(find.byTooltip(englishLocalizations.swarmGraphPlay));
    await tester.pumpAndSettle();
    expect(reduced.isPlayingForTest, isFalse);
  });

  testWidgets('play advances by real post and stops at the end', (
    tester,
  ) async {
    final snapshot = demoSwarmSnapshot();
    await pumpView(tester, snapshot: snapshot);
    final state = stateOf(tester);
    state.seekTo(0);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(englishLocalizations.swarmGraphPlay));
    await tester.pump(const Duration(milliseconds: 900));
    expect(state.seqForTest, 1);
    expect(state.isPlayingForTest, isTrue);

    await tester.tap(find.byTooltip(englishLocalizations.swarmGraphPause));
    await tester.pumpAndSettle();
    final pausedSeq = state.seqForTest;
    await tester.pump(const Duration(seconds: 5));
    expect(state.seqForTest, pausedSeq);
    expect(state.isPlayingForTest, isFalse);
  });

  testWidgets('live follow, hide inactive and details work', (tester) async {
    SwarmMember? opened;
    final snapshot = demoSwarmSnapshot();
    final ghost = SwarmMember(
      name: 'ghost-worker',
      conversationId: 'ghost',
      role: SwarmMemberRole.worker,
      status: SwarmMemberStatus.waiting,
    );
    final extended = SwarmSnapshot(
      swarmId: snapshot.swarmId,
      title: snapshot.title,
      members: [...snapshot.members, ghost],
      messages: [
        ...snapshot.messages,
        SwarmMessage(seq: 9, agent: 'coordinator', text: 'New work item'),
      ],
      plan: snapshot.plan,
    );
    await pumpView(
      tester,
      snapshot: extended,
      onOpenMember: (member) => opened = member,
    );
    final state = stateOf(tester);
    expect(state.seqForTest, 9);

    state.seekTo(3);
    await tester.pumpAndSettle();
    expect(state.seqForTest, 3);

    await tester.tap(find.byTooltip(englishLocalizations.swarmGraphLatest));
    await tester.pumpAndSettle();
    expect(state.seqForTest, 9);

    await tester.tap(find.text(englishLocalizations.swarmGraphMentions));
    await tester.pumpAndSettle();
    expect(find.text('ghost-worker'), findsOneWidget);
    await tester.tap(find.text(englishLocalizations.swarmGraphHideInactive));
    await tester.pumpAndSettle();
    expect(find.text('ghost-worker'), findsNothing);
    expect(state.hideInactiveForTest, isTrue);

    final node = find.ancestor(
      of: find.text('api-worker'),
      matching: find.byType(InkWell),
    );
    expect(node, findsWidgets);
    await tester.ensureVisible(node.first);
    await tester.tap(node.first);
    await tester.pumpAndSettle();
    final open = find.text(englishLocalizations.swarmOpenMember('api-worker'));
    expect(open, findsOneWidget);
    await tester.ensureVisible(open);
    await tester.tap(open);
    expect(opened?.name, 'api-worker');
  });

  testWidgets('narrow and long labels render without overflow', (tester) async {
    final snapshot = demoSwarmSnapshot();
    await pumpView(tester, snapshot: snapshot, size: const Size(320, 720));
    expect(tester.takeException(), isNull);
    expect(find.byType(Slider), findsOneWidget);
    expect(
      find.textContaining(
        englishLocalizations.swarmGraphCurrentSeq(snapshot.headSeq),
      ),
      findsOneWidget,
    );

    final longName = 'worker-${'x' * 80}';
    final long = SwarmSnapshot(
      swarmId: 'long',
      title: 'Long labels',
      members: [
        SwarmMember(
          name: longName,
          conversationId: 'c',
          role: SwarmMemberRole.worker,
          status: SwarmMemberStatus.working,
        ),
      ],
      messages: [
        SwarmMessage(seq: 1, agent: longName, text: 'A very long board post'),
      ],
      plan: SwarmPlan(
        threads: [
          SwarmPlanThread(
            id: 't1',
            title: 'Thread with a very long title ' * 5,
            tasks: const [],
          ),
        ],
      ),
    );
    await pumpView(tester, snapshot: long, size: const Size(360, 720));
    expect(tester.takeException(), isNull);
  });

  testWidgets('gapped sequences step by real posts, not raw seq', (
    tester,
  ) async {
    final snapshot = SwarmSnapshot(
      swarmId: 'gapped',
      title: 'Gapped board',
      messages: [
        SwarmMessage(seq: 100, agent: 'coordinator', text: 'first'),
        SwarmMessage(seq: 105, agent: 'coordinator', text: 'second'),
        SwarmMessage(seq: 1000, agent: 'coordinator', text: 'third'),
      ],
    );
    await pumpView(tester, snapshot: snapshot);
    final state = stateOf(tester);
    expect(state.seqForTest, 1000);
    expect(state.frameIndexForTest, 3);

    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.max, 3);
    expect(slider.divisions, 3);

    state.seekToIndex(1);
    await tester.pumpAndSettle();
    expect(state.seqForTest, 100);
    expect(find.textContaining('first'), findsOneWidget);
    expect(find.textContaining('second'), findsNothing);

    state.seekToIndex(0);
    await tester.pumpAndSettle();
    expect(state.seqForTest, 0);
    expect(
      find.text(englishLocalizations.swarmGraphNoMessagesAtSeq),
      findsOneWidget,
    );
  });

  testWidgets('export button captures the actual graph as an animated GIF', (
    tester,
  ) async {
    final temp = Directory.systemTemp.createTempSync('swarm-graph-export-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final out = p.join(temp.path, 'replay.gif');
    final channel = tester.binding.defaultBinaryMessenger;
    channel.setMockMethodCallHandler(
      const MethodChannel('baocode/window'),
      (call) async => call.method == 'pickSaveFile' ? out : null,
    );
    addTearDown(
      () => channel.setMockMethodCallHandler(
        const MethodChannel('baocode/window'),
        null,
      ),
    );

    await pumpView(tester, snapshot: demoSwarmSnapshot());
    final state = stateOf(tester);
    expect(state.seqForTest, 8);

    await tester.tap(find.byTooltip(englishLocalizations.swarmGraphExportGif));
    // Capture waits for the save-panel channel, end-of-frame callbacks and
    // a real file write. Let those real microtasks run, then pump while the
    // capture future is pending instead of settling on a fake clock.
    Future<void>? exportFuture;
    for (var i = 0; i < 20 && exportFuture == null; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      exportFuture = state.exportFutureForTest;
    }
    expect(exportFuture, isNotNull);
    // A live board may be replaced while native image I/O is in flight.
    // Export keeps the original frames, then returns to the latest snapshot.
    final current = demoSwarmSnapshot();
    final shrunk = SwarmSnapshot(
      swarmId: current.swarmId,
      title: current.title,
      members: current.members,
      messages: current.messages.take(3).toList(),
      plan: current.plan,
    );
    await pumpView(tester, snapshot: shrunk, settle: false);
    var done = false;
    exportFuture!.whenComplete(() => done = true);
    for (var i = 0; i < 400 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
    await tester.pumpAndSettle();
    expect(
      done,
      isTrue,
      reason: 'Capture progress: ${state.exportProgressForTest}',
    );

    final file = File(out);
    expect(file.existsSync(), isTrue);
    final bytes = (await tester.runAsync(file.readAsBytes))!;
    expect(String.fromCharCodes(bytes.take(6)), 'GIF89a');
    final decoded = image.decodeGif(bytes)!;
    expect(decoded.numFrames, greaterThanOrEqualTo(2));
    expect(decoded.width, greaterThan(0));
    expect(decoded.height, greaterThan(0));

    // Export pauses live follow while it captures, then restores the frame.
    expect(state.seqForTest, 3);
    expect(state.isExportingForTest, isFalse);
    await pumpView(tester, snapshot: current);
    expect(state.seqForTest, 8, reason: 'Export restores live following');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
