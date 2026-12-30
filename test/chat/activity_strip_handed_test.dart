import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/ide/ide_menu.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/theme/theme_surface_style.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpStrip(
    WidgetTester tester,
    List<HandedConversation> handed, {
    Object? stateKey,
    double width = 600,
    Locale? locale,
    List<KernelTask> tasks = const [],
    List<FileChange> changes = const [],
    ValueChanged<HandedConversation>? onOpenHanded,
    ValueChanged<HandedConversation>? onStopHanded,
    ValueChanged<HandedConversation>? onArchiveHanded,
    ValueChanged<List<HandedConversation>>? onArchiveManyHanded,
    ValueChanged<HandedConversation>? onDeleteHanded,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: width,
            child: ActivityStrip(
              stateKey: stateKey,
              tasks: tasks,
              changes: changes,
              handed: handed,
              onOpenHanded: onOpenHanded,
              onStopHanded: onStopHanded,
              onArchiveHanded: onArchiveHanded,
              onArchiveManyHanded: onArchiveManyHanded,
              onDeleteHanded: onDeleteHanded,
              onKeep: () {},
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> rightClick(WidgetTester tester, Finder target) async {
    final center = tester.getCenter(target);
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
  }

  Future<void> pickMenu(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  Finder menuSeparators() => find.byWidgetPredicate(
    (widget) =>
        widget is Container &&
        widget.constraints?.minHeight == 1 &&
        widget.constraints?.maxHeight == 1 &&
        widget.color == IdeMenuColors.separator,
  );

  test('prioritizeHanded returns already-ordered lists without allocating', () {
    const empty = <HandedConversation>[];
    expect(prioritizeHanded(empty), same(empty));

    const single = [
      HandedConversation(
        id: 'f1',
        title: 'Failed',
        status: HandedStatus.failed,
      ),
    ];
    expect(prioritizeHanded(single), same(single));

    const ordered = [
      HandedConversation(id: 'w1', title: 'Wait', status: HandedStatus.waiting),
      HandedConversation(id: 'r1', title: 'Run', status: HandedStatus.running),
      HandedConversation(id: 'f1', title: 'Fail', status: HandedStatus.failed),
      HandedConversation(id: 'd1', title: 'Done', status: HandedStatus.done),
    ];
    expect(prioritizeHanded(ordered), same(ordered));

    const unordered = [
      HandedConversation(id: 'd1', title: 'Done', status: HandedStatus.done),
      HandedConversation(
        id: 'r1',
        title: 'Run 1',
        status: HandedStatus.running,
      ),
      HandedConversation(id: 'w1', title: 'Wait', status: HandedStatus.waiting),
      HandedConversation(id: 'f1', title: 'Fail', status: HandedStatus.failed),
      HandedConversation(
        id: 'r2',
        title: 'Run 2',
        status: HandedStatus.running,
      ),
    ];
    final sorted = prioritizeHanded(unordered);
    expect(sorted, isNot(same(unordered)));
    expect(sorted.map((c) => c.id).toList(), ['w1', 'r1', 'r2', 'd1', 'f1']);
    expect(prioritizeHanded(sorted), same(sorted));
  });

  testWidgets('orders waiting and running sub-conversations ahead of finished '
      'and failed ones while keeping relative order', (tester) async {
    const handed = [
      HandedConversation(
        id: 'f1',
        title: 'Failed first',
        status: HandedStatus.failed,
      ),
      HandedConversation(
        id: 'd1',
        title: 'Done first',
        status: HandedStatus.done,
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running first',
        status: HandedStatus.running,
      ),
      HandedConversation(
        id: 'w1',
        title: 'Waiting first',
        status: HandedStatus.waiting,
      ),
      HandedConversation(
        id: 'r2',
        title: 'Running second',
        status: HandedStatus.running,
      ),
    ];
    await pumpStrip(tester, handed, onOpenHanded: (_) {});

    final waitingY = tester.getTopLeft(find.text('Waiting first')).dy;
    final running1Y = tester.getTopLeft(find.text('Running first')).dy;
    final running2Y = tester.getTopLeft(find.text('Running second')).dy;
    final failedY = tester.getTopLeft(find.text('Failed first')).dy;
    expect(waitingY, lessThan(running1Y));
    expect(running1Y, lessThan(running2Y));
    expect(running2Y, lessThan(failedY));
    // 5th prioritized row sits below the 4-row viewport until scrolled.
    expect(find.text('Done first').hitTestable(), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact header folds multiple sub-conversations and remembers '
      'collapse state per conversation', (tester) async {
    final chatA = Object();
    final chatB = Object();
    const handed = [
      HandedConversation(
        id: 'f1',
        title: 'Failed worker',
        status: HandedStatus.failed,
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
      ),
      HandedConversation(
        id: 'w1',
        title: 'Waiting worker',
        status: HandedStatus.waiting,
      ),
    ];

    await pumpStrip(tester, handed, stateKey: chatA, onOpenHanded: (_) {});
    expect(find.text('3 sub-conversations'), findsOneWidget);
    expect(find.text('1 waiting · 1 working'), findsOneWidget);
    expect(find.text('Waiting worker'), findsOneWidget);

    // Click header to fold rows down to one compact row.
    await tester.tap(find.text('3 sub-conversations'));
    await tester.pump();
    expect(find.text('3 sub-conversations'), findsOneWidget);
    expect(find.text('Waiting worker'), findsNothing);
    expect(find.text('Failed worker'), findsNothing);

    // Switching to another conversation starts expanded; switching back
    // restores chatA's folded state.
    await pumpStrip(tester, handed, stateKey: chatB, onOpenHanded: (_) {});
    expect(find.text('Waiting worker'), findsOneWidget);

    await pumpStrip(tester, handed, stateKey: chatA, onOpenHanded: (_) {});
    expect(find.text('Waiting worker'), findsNothing);

    // Clicking again expands.
    await tester.tap(find.text('3 sub-conversations'));
    await tester.pump();
    expect(find.text('Waiting worker'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('single sub-conversation omits header and supports row context '
      'menu actions', (tester) async {
    final opened = <String>[];
    final archived = <String>[];
    final deleted = <String>[];
    const solo = [
      HandedConversation(
        id: 'r1',
        title: 'Solo worker',
        status: HandedStatus.running,
      ),
    ];

    await pumpStrip(
      tester,
      solo,
      onOpenHanded: (c) => opened.add(c.id),
      onArchiveHanded: (c) => archived.add(c.id),
      onArchiveManyHanded: (_) {},
      onDeleteHanded: (c) => deleted.add(c.id),
    );
    expect(find.textContaining('sub-conversation'), findsNothing);
    expect(find.text('Solo worker'), findsOneWidget);

    await rightClick(tester, find.text('Solo worker'));
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    // Single row menu omits batch "Archive Finished" and isolates Delete.
    expect(find.text('Archive Finished'), findsNothing);
    expect(menuSeparators(), findsOneWidget);
    final openY = tester.getTopLeft(find.text('Open')).dy;
    final archiveY = tester.getTopLeft(find.text('Archive')).dy;
    final separatorY = tester.getTopLeft(menuSeparators()).dy;
    final deleteY = tester.getTopLeft(find.text('Delete')).dy;
    expect(openY, lessThan(archiveY));
    expect(archiveY, lessThan(separatorY));
    expect(separatorY, lessThan(deleteY));

    await pickMenu(tester, 'Archive');
    expect(archived, ['r1']);

    await rightClick(tester, find.text('Solo worker'));
    await pickMenu(tester, 'Delete');
    expect(deleted, ['r1']);

    await rightClick(tester, find.text('Solo worker'));
    await pickMenu(tester, 'Open');
    expect(opened, ['r1']);

    // Delete-only row menu omits leading separator.
    await pumpStrip(tester, solo, onDeleteHanded: (c) => deleted.add(c.id));
    await rightClick(tester, find.text('Solo worker'));
    expect(find.text('Open'), findsNothing);
    expect(find.text('Archive'), findsNothing);
    expect(find.text('Delete'), findsOneWidget);
    expect(menuSeparators(), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('header menu archives finished or all sub-conversations while '
      'row menu omits batch archive', (tester) async {
    final archivedMany = <List<String>>[];
    const handed = [
      HandedConversation(
        id: 'f1',
        title: 'Failed worker',
        status: HandedStatus.failed,
      ),
      HandedConversation(
        id: 'd1',
        title: 'Done worker',
        status: HandedStatus.done,
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
      ),
    ];

    await pumpStrip(
      tester,
      handed,
      onOpenHanded: (_) {},
      onArchiveHanded: (_) {},
      onArchiveManyHanded: (list) =>
          archivedMany.add([for (final c in list) c.id]),
      onDeleteHanded: (_) {},
    );

    // Row menu keeps single-item actions with Delete isolated at bottom.
    await rightClick(tester, find.text('Failed worker'));
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Archive Finished'), findsNothing);
    expect(menuSeparators(), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Archive')).dy,
      lessThan(tester.getTopLeft(menuSeparators()).dy),
    );
    expect(
      tester.getTopLeft(menuSeparators()).dy,
      lessThan(tester.getTopLeft(find.text('Delete')).dy),
    );
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 250));

    // Header menu offers both Archive Finished and Archive All.
    await rightClick(tester, find.text('3 sub-conversations'));
    expect(find.text('Archive Finished'), findsOneWidget);
    expect(find.text('Archive All'), findsOneWidget);
    await pickMenu(tester, 'Archive Finished');
    expect(archivedMany, [
      ['f1', 'd1'],
    ]);

    await rightClick(tester, find.text('3 sub-conversations'));
    await pickMenu(tester, 'Archive All');
    expect(archivedMany.last, ['r1', 'f1', 'd1']);

    // Without settled items, header menu omits Archive Finished.
    await pumpStrip(tester, const [
      HandedConversation(
        id: 'w1',
        title: 'Waiting worker',
        status: HandedStatus.waiting,
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
      ),
    ], onArchiveManyHanded: (_) {});
    await rightClick(tester, find.text('2 sub-conversations'));
    expect(find.text('Archive Finished'), findsNothing);
    expect(find.text('Archive All'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 250));

    // Read-only strip (null callbacks) shows no empty context menus.
    await pumpStrip(tester, handed);
    await rightClick(tester, find.text('3 sub-conversations'));
    expect(find.text('Archive All'), findsNothing);
    await rightClick(tester, find.text('Running worker'));
    expect(find.text('Open'), findsNothing);
    expect(find.text('Archive'), findsNothing);
    expect(find.text('Delete'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact header never overflows in narrow panes across locales', (
    tester,
  ) async {
    const handed = [
      HandedConversation(
        id: 'w1',
        title: 'Waiting worker',
        status: HandedStatus.waiting,
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
      ),
      HandedConversation(
        id: 'f1',
        title: 'Failed worker',
        status: HandedStatus.failed,
      ),
    ];

    for (final locale in const [Locale('en'), Locale('vi'), Locale('zh')]) {
      final key = Object();
      await pumpStrip(
        tester,
        handed,
        stateKey: key,
        width: 240,
        locale: locale,
        onOpenHanded: (_) {},
      );
      expect(tester.takeException(), isNull, reason: 'expanded locale=$locale');

      // Folded single-row pill in narrow pane must also never overflow.
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'folded locale=$locale');
    }

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shrinking a folded list from 2 to 1 reveals the remaining row '
      'and coexists cleanly with tasks and changes', (tester) async {
    final chat = Object();
    const two = [
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
      ),
      HandedConversation(
        id: 'f1',
        title: 'Failed worker',
        status: HandedStatus.failed,
      ),
    ];
    final task = KernelTask(
      id: 't1',
      description: 'Background build',
      kind: KernelTaskKind.command,
      status: CommandStatus.running,
      startedAt: DateTime.now(),
    );
    const change = FileChange(path: '/p/a.dart', added: 4, removed: 1);

    await pumpStrip(tester, two, stateKey: chat, onOpenHanded: (_) {});
    final expandedHeight = tester.getSize(find.byType(ActivityStrip)).height;

    await tester.tap(find.text('2 sub-conversations'));
    await tester.pump();
    final collapsedHeight = tester.getSize(find.byType(ActivityStrip)).height;
    expect(collapsedHeight, lessThan(expandedHeight));
    expect(find.text('Running worker'), findsNothing);

    // Shrinking to 1 hides the header and automatically shows the remaining row.
    await pumpStrip(tester, [two.first], stateKey: chat, onOpenHanded: (_) {});
    expect(find.textContaining('sub-conversation'), findsNothing);
    expect(find.text('Running worker'), findsOneWidget);

    // Returning to 2 keeps the remembered folded state while coexisting with
    // tasks and changes; expanding shows all sections together without error.
    await pumpStrip(
      tester,
      two,
      stateKey: chat,
      tasks: [task],
      changes: const [change],
      onOpenHanded: (_) {},
    );
    expect(tester.takeException(), isNull);
    expect(find.text('2 sub-conversations'), findsOneWidget);
    expect(find.text('Running worker'), findsNothing);
    expect(find.text('Background build'), findsOneWidget);
    expect(find.text('1 file changed'), findsOneWidget);

    await tester.tap(find.text('2 sub-conversations'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Running worker'), findsOneWidget);
    expect(find.text('Failed worker'), findsOneWidget);
    expect(find.text('Background build'), findsOneWidget);
    expect(find.text('1 file changed'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('running handed row shows flipping detail, inline stop button, '
      'and context menu stop while non-running rows omit them', (tester) async {
    final opened = <String>[];
    final stopped = <String>[];
    const initial = [
      HandedConversation(
        id: 'w1',
        title: 'Waiting worker',
        status: HandedStatus.waiting,
        detail: 'Should stay hidden',
      ),
      HandedConversation(
        id: 'r1',
        title: 'Running worker',
        status: HandedStatus.running,
        model: 'Sonnet 5',
        detail: 'Reading auth.dart',
      ),
      HandedConversation(
        id: 'd1',
        title: 'Done worker',
        status: HandedStatus.done,
        detail: 'Also hidden',
      ),
    ];

    await pumpStrip(
      tester,
      initial,
      onOpenHanded: (c) => opened.add(c.id),
      onStopHanded: (c) => stopped.add(c.id),
      onArchiveHanded: (_) {},
    );

    // Only running row shows detail and inline stop icon.
    expect(find.text('· Reading auth.dart'), findsOneWidget);
    expect(find.text('· Should stay hidden'), findsNothing);
    expect(find.text('· Also hidden'), findsNothing);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);

    // Clicking stop invokes onStopHanded without opening the row.
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await tester.pump();
    expect(stopped, ['r1']);
    expect(opened, isEmpty);

    // Running row context menu includes Stop; waiting/done rows omit Stop.
    await rightClick(tester, find.text('Running worker'));
    expect(find.text('Stop'), findsOneWidget);
    await pickMenu(tester, 'Stop');
    expect(stopped, ['r1', 'r1']);

    await rightClick(tester, find.text('Waiting worker'));
    expect(find.text('Stop'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 250));

    await rightClick(tester, find.text('Done worker'));
    expect(find.text('Stop'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 250));

    // Updating detail refreshes text via FlipSwitcher.
    await pumpStrip(
      tester,
      [
        initial[0],
        const HandedConversation(
          id: 'r1',
          title: 'Running worker',
          status: HandedStatus.running,
          model: 'Sonnet 5',
          detail: 'Editing login.dart',
        ),
        initial[2],
      ],
      onOpenHanded: (c) => opened.add(c.id),
      onStopHanded: (c) => stopped.add(c.id),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('· Editing login.dart'), findsOneWidget);

    // Without onStopHanded, running row hides stop icon and menu entry.
    await pumpStrip(tester, [initial[1]], onOpenHanded: (_) {});
    expect(find.byIcon(Icons.stop_rounded), findsNothing);
    await rightClick(tester, find.text('Running worker'));
    expect(find.text('Stop'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('running handed row with long model, detail, and stop never '
      'overflows in narrow panes across locales', (tester) async {
    const solo = [
      HandedConversation(
        id: 'r1',
        title: 'Very long sub-conversation title about refactoring auth flow',
        status: HandedStatus.running,
        model: 'Claude Sonnet 4.5 Extended',
        detail: 'Editing lib/chat/panels/very_long_activity_strip_file.dart',
      ),
    ];

    for (final locale in const [Locale('en'), Locale('vi'), Locale('zh')]) {
      await pumpStrip(
        tester,
        solo,
        width: 240,
        locale: locale,
        onOpenHanded: (_) {},
        onStopHanded: (_) {},
      );
      expect(tester.takeException(), isNull, reason: 'locale=$locale');
    }

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('running handed row with ThemeSurfaceStyle never overflows in '
      'narrow and ultra-narrow panes across locales', (tester) async {
    final previous = WorkbenchThemeService.instance;
    final themes = WorkbenchThemeService()
      ..restore(setting: ThemeSettingDefaults.colorThemeObsidianIndigo);
    WorkbenchThemeService.instance = themes;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      WorkbenchThemeService.instance = previous;
      themes.dispose();
    });
    await tester.runAsync(themes.initialize);
    expect(ThemeSurfaceStyle.current, isNotNull);

    const solo = [
      HandedConversation(
        id: 'r1',
        title: 'Very long sub-conversation title about refactoring auth flow',
        status: HandedStatus.running,
        model: 'Claude Sonnet 4.5 Extended',
        detail: 'Editing lib/chat/panels/very_long_activity_strip_file.dart',
      ),
    ];

    for (final width in const [240.0, 140.0]) {
      for (final locale in const [Locale('en'), Locale('vi'), Locale('zh')]) {
        await pumpStrip(
          tester,
          solo,
          width: width,
          locale: locale,
          onOpenHanded: (_) {},
          onStopHanded: (_) {},
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'optical width=$width locale=$locale',
        );
      }
    }

    await tester.pumpWidget(const SizedBox());
  });
}
