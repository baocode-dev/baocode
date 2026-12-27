import 'dart:io';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_pages.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/ide/file_service.dart';
import 'package:baocode/ide/ide_notifications.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pages the panel never saw: a feature's, each with its own.
void main() {
  late ChatSession session;
  late AgentSidePanel panel;
  setUp(() {
    session = ChatSession(
      historyCount: 0,
      kernelContext: const KernelContext(cwd: '/p'),
    );
    panel = AgentSidePanel();
  });
  tearDown(() {
    SidePanelPages.unregister('a');
    SidePanelPages.unregister('b');
    panel.dispose();
    session.dispose();
  });

  Future<void> pump(WidgetTester tester, {double width = 700}) async {
    tester.view
      ..physicalSize = const Size(1200, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Material(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SidePanelRail(
                session: session,
                onSelect: (section) => panel.showSection(session, section),
                onSelectPage: (page) => panel.showPage(session, page.id),
              ),
              const SizedBox(width: 40),
              SizedBox(
                width: width,
                child: AgentSidePanelView(
                  notifications: IdeNotifications(),
                  panel: panel,
                  session: session,
                  files: const _NoFiles(),
                  watchDirectory: (_) => const Stream.empty(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder tab(String id) => find.byKey(ValueKey(('page', id)));
  Finder badge(String id) => find.byKey(ValueKey(('rail', id)));

  testWidgets('one registered has its tab after the panel\'s own and its '
      'button on the rail, with what it counts; taken back, it is gone, and '
      'the panel is on a page there is', (tester) async {
    final counted = ValueNotifier(0);
    addTearDown(counted.dispose);
    final other = ChatSession(historyCount: 0);
    addTearDown(other.dispose);
    await pump(tester);
    expect(tab('a'), findsNothing);

    SidePanelPages.register(
      SidePanelPage(
        id: 'a',
        icon: Codicons.note,
        label: (_) => 'Page a',
        count: (_) => counted.value,
        changes: counted,
        build: (_, host) => TextButton(
          onPressed: () => host.showBeside(other),
          child: Text('Body a of ${host.session.kernelContext.cwd}'),
        ),
      ),
    );
    SidePanelPages.register(
      SidePanelPage(
        id: 'b',
        icon: Codicons.note,
        label: (_) => 'Page b',
        build: (_, _) => const Text('Body b'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(const ValueKey(SidePanelSection.terminal))),
      isA<Offset>().having(
        (at) => at.dx,
        'before the features\'',
        lessThan(tester.getTopLeft(tab('a')).dx),
      ),
    );
    expect(badge('a'), findsNothing);
    counted.value = 3;
    await tester.pumpAndSettle();
    expect(badge('a'), findsOneWidget);
    expect(find.descendant(of: tab('a'), matching: find.text('3')), findsOne);

    await tester.tap(tab('a'));
    await tester.pumpAndSettle();
    // It may go along to another conversation, opened from it.
    expect(panel.tabsOf(other).shown, SidePanelSection.changes);
    await tester.tap(find.text('Body a of /p'));
    expect(panel.tabsOf(other).shown, SidePanelSection.page);
    expect(panel.tabsOf(other).page, 'a');
    // From the rail, the other in its place.
    await tester.tap(find.byIcon(Codicons.note).at(1));
    await tester.pumpAndSettle();
    expect(find.text('Body b'), findsOneWidget);
    expect(find.text('Body a of /p'), findsNothing);
    // Closed as the terminal's is: the panel hides, and nothing breaks.
    panel.closeCurrent(session);
    expect(panel.tabsOf(session).current, isNull);

    SidePanelPages.unregister('b');
    await tester.pumpAndSettle();
    expect(tab('b'), findsNothing);
    expect(find.text('Body b'), findsNothing);
    expect(panel.tabsOf(session).shown, SidePanelSection.changes);
    expect(tab('a'), findsOneWidget);

    // And back, once and not twice, where the user had left it.
    for (var i = 0; i < 2; i++) {
      SidePanelPages.register(
        SidePanelPage(
          id: 'b',
          icon: Codicons.note,
          label: (_) => 'Page b',
          build: (_, _) => const Text('Body b again'),
        ),
      );
    }
    await tester.pumpAndSettle();
    expect(tab('b'), findsOneWidget);
    expect(find.text('Body b again'), findsOneWidget);
  });

  testWidgets('a conversation it is not for has none of it; one that throws '
      'takes only its own page with it', (tester) async {
    SidePanelPages.register(
      SidePanelPage(
        id: 'a',
        icon: Codicons.note,
        label: (_) => 'Page a',
        offeredFor: (session) => session.kernelContext.cwd != '/p',
        build: (_, _) => const Text('Body a'),
      ),
    );
    SidePanelPages.register(
      SidePanelPage(
        id: 'b',
        icon: Codicons.note,
        label: (_) => 'Page b',
        build: (_, _) => throw StateError('its own'),
      ),
    );
    await pump(tester);
    expect(tab('a'), findsNothing);
    await tester.tap(tab('b'));
    await tester.pump();
    expect(tester.takeException(), isStateError);
    expect(find.byKey(const ValueKey(SidePanelSection.files)), findsOneWidget);
  });

  test('neither the panel nor the window names one: the swarm is only '
      'registered (lib/swarm/swarm_feature.dart)', () {
    for (final path in [
      'lib/workbench.dart',
      'lib/sidebar/sidebar.dart',
      for (final file in Directory('lib/chat/side_panel').listSync()) file.path,
    ]) {
      expect(
        File(path).readAsStringSync(),
        isNot(contains(RegExp('swarm', caseSensitive: false))),
        reason: path,
      );
    }
  });
}

class _NoFiles implements IdeFileService {
  const _NoFiles();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
