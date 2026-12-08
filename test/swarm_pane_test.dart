import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/panels/swarm_pane.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/swarm/swarm_model.dart';

import 'fixtures/swarm_fixture.dart';
import 'fixtures/swarm_reference_fixture.dart';

Future<void> _pump(
  WidgetTester tester,
  SwarmSnapshot snapshot, {
  ValueChanged<SwarmMember>? onOpenMember,
  Locale locale = const Locale('en'),
  Size size = const Size(1200, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: SizedBox.expand(
          child: SwarmPane(snapshot: snapshot, onOpenMember: onOpenMember),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _goTo(WidgetTester tester, String label) async {
  const labels = ['Overview', 'Board', 'Members', 'Graph'];
  final index = labels.indexOf(label);
  assert(index >= 0, 'unknown pane tab: $label');
  final tab = find.byType(Tab).at(index);
  await tester.ensureVisible(tab);
  await tester.tap(tab, warnIfMissed: false);
  await tester.pumpAndSettle();
}

Finder _search(String placeholder) =>
    find.byKey(ValueKey('swarm-search-$placeholder'));

const _boardSearch = 'Search posts, sender, channel, @mentions…';

void main() {
  testWidgets('compact tabs show real board and live member counts', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());

    // Text-only tabs, no icon-action tabs.
    for (final label in ['Overview', 'Board', 'Members', 'Graph']) {
      expect(find.widgetWithText(Tab, label), findsOneWidget);
    }
    expect(
      find.descendant(of: find.byType(TabBar), matching: find.byType(Icon)),
      findsNothing,
    );
    expect(find.text('31'), findsOneWidget);
    expect(find.text('6 active'), findsOneWidget);
    expect(find.text('Live'), findsOneWidget);
  });

  testWidgets('goal card uses an eyebrow and expandable real progress', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());

    expect(find.byKey(const ValueKey('swarm-goal-title')), findsOneWidget);
    expect(find.text('GOAL'), findsOneWidget);
    expect(find.text('6 of 9 done'), findsOneWidget);

    // Fake success never appears: a killed worker's stall is not done.
    expect(find.text('7 of 9 done'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swarm-progress-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('6 of 9 tasks completed'), findsOneWidget);
    expect(find.textContaining('接口兼容层'), findsWidgets);
  });

  testWidgets('overview shows one card per thread with expandable workers', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());

    expect(
      find.byKey(const ValueKey('swarm-thread-group-api')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swarm-thread-group-portal')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swarm-thread-group-canvas')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swarm-thread-group-verify')),
      findsOneWidget,
    );

    // Workers are hidden behind each thread card's chevron, not shown as
    // one row per worker grouped by outcome.
    expect(find.byKey(const ValueKey('swarm-thread-api-worker')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swarm-thread-toggle-api')));
    await tester.pumpAndSettle();
    expect(find.textContaining('@api-worker'), findsWidgets);
    expect(find.textContaining('实现接口兼容层并完成跨编译验证'), findsWidgets);
    expect(
      find.byKey(const ValueKey('swarm-thread-seq-api-worker')),
      findsOneWidget,
    );
  });

  testWidgets('thread #seq jumps to board filtered to that post', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await tester.tap(find.byKey(const ValueKey('swarm-thread-toggle-api')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swarm-thread-seq-api-worker')));
    await tester.pumpAndSettle();

    expect(_search(_boardSearch), findsOneWidget);
    expect(
      tester.widget<TextField>(_search(_boardSearch)).controller!.text,
      '#6',
    );
    expect(find.byKey(const ValueKey('swarm-message-6')), findsOneWidget);
    expect(find.byKey(const ValueKey('swarm-message-31')), findsNothing);
  });

  testWidgets('board is chronological with sender, recipients and markdown', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await _goTo(tester, 'Board');

    final first = find.byKey(const ValueKey('swarm-message-1'));
    expect(first, findsOneWidget);
    expect(find.textContaining('@coordinator'), findsWidgets);

    final mid = find.byKey(const ValueKey('swarm-board-member-13'));
    for (var i = 0; i < 12 && mid.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(mid, findsOneWidget);
    expect(find.textContaining('@api-worker'), findsWidgets);
    expect(find.byKey(const ValueKey('swarm-seq-ref-13')), findsNothing);

    final end = find.byKey(const ValueKey('swarm-message-31'));
    for (var i = 0; i < 20 && end.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(end, findsOneWidget);
  });

  testWidgets('board search and channel/member filters narrow the feed', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await _goTo(tester, 'Board');

    await tester.enterText(_search(_boardSearch), '#17');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swarm-message-17')), findsOneWidget);
    expect(find.byKey(const ValueKey('swarm-message-31')), findsNothing);

    await tester.enterText(_search(_boardSearch), '');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swarm-channel-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('canvas').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swarm-message-10')), findsOneWidget);
    expect(find.byKey(const ValueKey('swarm-message-17')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swarm-member-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@track-algo').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swarm-message-16')), findsOneWidget);
    expect(find.byKey(const ValueKey('swarm-message-10')), findsNothing);
  });

  testWidgets('long board rows expand; #seq references navigate', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await _goTo(tester, 'Board');

    // Post 14 refers to #6; the reference is tappable and navigates.
    await tester.enterText(_search(_boardSearch), '聚合字段');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swarm-seq-ref-6')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('swarm-seq-ref-6')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_search(_boardSearch)).controller!.text,
      '#6',
    );
    expect(find.byKey(const ValueKey('swarm-message-6')), findsOneWidget);
  });

  testWidgets('board and member searches show real empty states', (
    tester,
  ) async {
    await _pump(tester, demoSwarmSnapshot());
    await _goTo(tester, 'Board');
    await tester.enterText(_search(_boardSearch), 'no-such-post');
    await tester.pumpAndSettle();
    expect(find.text('No board messages match this search'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);

    await _pump(tester, SwarmSnapshot(swarmId: '', title: 'Empty swarm'));
    await _goTo(tester, 'Board');
    expect(find.text('No board messages'), findsOneWidget);
    await _goTo(tester, 'Members');
    expect(find.text('No members'), findsOneWidget);
  });

  testWidgets('members show current roles/tasks and collapsed exited section', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await _goTo(tester, 'Members');

    expect(find.text('Coordinator'), findsWidgets);
    expect(find.text('Worker'), findsWidgets);
    expect(find.textContaining('@portal-ui'), findsOneWidget);
    expect(find.textContaining('gemini-4-neon-high'), findsWidgets);
    expect(find.text('Exited 4'), findsOneWidget);
    expect(find.textContaining('@e2e-check'), findsNothing);

    final exited = find.byKey(const ValueKey('swarm-exited-toggle'));
    await tester.ensureVisible(exited);
    await tester.tap(exited);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(find.textContaining('@e2e-check'), findsOneWidget);
    expect(find.textContaining('@admin-ui'), findsWidgets);
  });

  testWidgets('member details expose provenance and loaded steps on expand', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot());
    await _goTo(tester, 'Members');

    // Metrics are not part of the default summary.
    expect(find.textContaining('Cached tokens in loaded steps'), findsNothing);
    expect(find.textContaining('Forked context'), findsNothing);

    final portal = find.byKey(const ValueKey('swarm-member-toggle-portal-ui'));
    await tester.ensureVisible(portal);
    await tester.tap(portal);
    await tester.pumpAndSettle();
    expect(find.textContaining('Parent'), findsWidgets);
    expect(find.textContaining('@coordinator'), findsWidgets);
    expect(find.textContaining('Forked context'), findsWidgets);
    expect(find.textContaining('api-worker'), findsWidgets);
    expect(find.textContaining('1 loaded steps'), findsWidgets);
  });

  testWidgets('member open action still uses stable key', (tester) async {
    SwarmMember? opened;
    await _pump(
      tester,
      demoSwarmSnapshot(),
      onOpenMember: (member) => opened = member,
    );
    await _goTo(tester, 'Members');
    await tester.tap(
      find.byKey(const ValueKey('swarm-member-toggle-ui-worker')),
    );
    await tester.pumpAndSettle();
    final open = find.byKey(const ValueKey('swarm-open-ui-worker'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    expect(opened?.name, 'ui-worker');
  });

  testWidgets('snapshot updates preserve tab and search selections', (
    tester,
  ) async {
    await _pump(tester, demoSwarmSnapshot());
    await _goTo(tester, 'Board');
    await tester.enterText(_search(_boardSearch), 'ui');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swarm-message-4')), findsOneWidget);

    await _pump(
      tester,
      SwarmSnapshot(
        swarmId: 'demo-swarm',
        title: 'Updated demo',
        messages: const [
          SwarmMessage(seq: 1, agent: 'a', text: 'ui data', channel: 'ui'),
        ],
      ),
    );
    expect(find.text('Ship the Swarm pane'), findsNothing);
    expect(
      tester.widget<TextField>(_search(_boardSearch)).controller!.text,
      'ui',
    );
    expect(find.byKey(const ValueKey('swarm-message-1')), findsOneWidget);
  });

  for (final size in [
    const Size(360, 720),
    const Size(720, 800),
    const Size(1080, 800),
  ]) {
    testWidgets('layout fits ${size.width.toInt()}px without overflow', (
      tester,
    ) async {
      await _pump(tester, referenceSwarmSnapshot(), size: size);
      await _goTo(tester, 'Board');
      expect(tester.takeException(), isNull);

      await _goTo(tester, 'Members');
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.byKey(const ValueKey('swarm-member-toggle-portal-ui')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Chinese locale shows translated tabs and labels', (
    tester,
  ) async {
    await _pump(tester, referenceSwarmSnapshot(), locale: const Locale('zh'));
    expect(find.widgetWithText(Tab, '概览'), findsOneWidget);
    expect(find.widgetWithText(Tab, '消息板'), findsOneWidget);
    expect(find.text('已完成 6/9'), findsOneWidget);
    await _goTo(tester, 'Members');
    expect(find.text('协调者'), findsWidgets);
    expect(find.text('已退出 4'), findsOneWidget);
  });
}
