import 'dart:io';

import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/chat_word_wrap.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/widgets/code_citation.dart';
import 'package:baocode/chat/widgets/markdown_view.dart';
import 'package:baocode/ide/editor_word_wrap.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:super_sliver_list/super_sliver_list.dart';

class _Feed extends ChangeNotifier implements ChatFeed {
  _Feed(this._items);

  final List<ChatItem> _items;

  @override
  int get itemCount => _items.length;

  @override
  ChatItem itemAt(int index) => _items[index];

  @override
  bool get isStreaming => false;

  @override
  bool get isUnprompted => false;

  @override
  bool get canEditMessages => false;

  @override
  ({int index, ComposerDraft draft})? editing;

  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}

  @override
  VoidCallback? moveToBackgroundAt(int index) => null;

  @override
  VoidCallback? stopAt(int index) => null;
}

void main() {
  tearDown(() {
    ChatWordWrap.reset();
    EditorWordWrap.on.value = false;
  });

  ScrollPosition sidewaysOf(WidgetTester tester, Finder of) => tester
      .stateList<ScrollableState>(
        find.descendant(of: of, matching: find.byType(Scrollable)),
      )
      .singleWhere((s) => s.position.axis == Axis.horizontal)
      .position;

  ScrollPosition historyScroll(WidgetTester tester, {Finder? within}) {
    final base = within == null
        ? find.byType(SuperListView)
        : find.descendant(of: within, matching: find.byType(SuperListView));
    return tester
        .stateList<ScrollableState>(
          find.descendant(of: base, matching: find.byType(Scrollable)),
        )
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;
  }

  Future<void> rightClickAndToggleWrap(WidgetTester tester, Offset at) async {
    await tester.tapAt(
      at,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Word Wrap'), findsOneWidget);
    await tester.tap(find.text('Word Wrap'));
    await tester.pumpAndSettle();
  }

  test('persisted in settings.json and independent of EditorWordWrap', () async {
    final temp = await Directory.systemTemp.createTemp('chat_word_wrap');
    addTearDown(() => temp.delete(recursive: true));
    final file = File(p.join(temp.path, 'settings.json'))
      ..writeAsStringSync('{"chat.wordWrap": true}');
    final settings = UserSettings(file.path);
    addTearDown(settings.dispose);
    await settings.load();

    ChatWordWrap.follow(settings);
    expect(ChatWordWrap.on.value, isTrue);
    expect(EditorWordWrap.on.value, isFalse);

    ChatWordWrap.toggle();
    expect(ChatWordWrap.on.value, isFalse);
    await settings.transform((_) => null);
    expect(settings['chat.wordWrap'], isNull, reason: 'off: not written');

    ChatWordWrap.set(true);
    await settings.transform((_) => null);
    expect(settings['chat.wordWrap'], isTrue);
    expect(EditorWordWrap.on.value, isFalse);

    file.writeAsStringSync('{"chat.wordWrap": false}');
    await settings.load();
    expect(ChatWordWrap.on.value, isFalse);

    file.writeAsStringSync('{"chat.wordWrap": true}');
    await settings.load();
    expect(ChatWordWrap.on.value, isTrue);
  });

  testWidgets(
    'global across chat messages and histories, does not affect standalone '
    'MarkdownView or EditorWordWrap',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1200, 900);
      addTearDown(tester.view.reset);

      final long = List.filled(45, 'word').join(' ');
      final feedA = _Feed([
        const UserMessageItem(text: 'One'),
        AssistantTextItem('```sh\necho $long\n```'),
        const UserMessageItem(text: 'Two'),
        AssistantTextItem('| col1 | col2 |\n| --- | --- |\n| $long | $long |'),
      ]);
      final feedB = _Feed([
        const UserMessageItem(text: 'Other'),
        AssistantTextItem('| k | v |\n| --- | --- |\n| $long | $long |'),
      ]);
      addTearDown(() {
        feedA.dispose();
        feedB.dispose();
      });

      final keyA = GlobalKey();
      final keyB = GlobalKey();
      final keyStandalone = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: ChatHistoryView(key: keyA, feed: feedA),
                ),
                Expanded(
                  child: ChatHistoryView(key: keyB, feed: feedB),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    key: keyStandalone,
                    child: MarkdownView('```sh\necho $long\n```'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final codeA = find.descendant(
        of: find.byKey(keyA),
        matching: find.byType(MarkdownCodeBlock),
      );
      final tableA = find.descendant(
        of: find.byKey(keyA),
        matching: find.byType(SingleChildScrollView),
      );
      final tableB = find.descendant(
        of: find.byKey(keyB),
        matching: find.byType(SingleChildScrollView),
      );
      final standaloneCode = find.descendant(
        of: find.byKey(keyStandalone),
        matching: find.byType(MarkdownCodeBlock),
      );

      expect(sidewaysOf(tester, codeA).maxScrollExtent, greaterThan(0));
      expect(sidewaysOf(tester, tableA.last).maxScrollExtent, greaterThan(0));
      expect(sidewaysOf(tester, tableB.last).maxScrollExtent, greaterThan(0));
      expect(
        sidewaysOf(tester, standaloneCode).maxScrollExtent,
        greaterThan(0),
      );

      // Toggle Word Wrap from feedA's table.
      final tableWidgetA = find.descendant(
        of: find.byKey(keyA),
        matching: find.byType(Table),
      );
      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(tableWidgetA) + const Offset(20, 15),
      );

      expect(ChatWordWrap.on.value, isTrue);
      expect(EditorWordWrap.on.value, isFalse);
      // Both feedA (code + table) and feedB (table) wrapped.
      expect(sidewaysOf(tester, codeA).maxScrollExtent, 0);
      expect(sidewaysOf(tester, tableA.last).maxScrollExtent, 0);
      expect(sidewaysOf(tester, tableB.last).maxScrollExtent, 0);
      // Standalone MarkdownView (outside chat history) stayed unwrapped.
      expect(
        sidewaysOf(tester, standaloneCode).maxScrollExtent,
        greaterThan(0),
      );

      // Toggle OFF from feedB's table: both histories unwrap together.
      final tableWidgetB = find.descendant(
        of: find.byKey(keyB),
        matching: find.byType(Table),
      );
      final rectB = tester.getRect(find.byKey(keyB));
      final tableRectB = tester.getRect(tableWidgetB).intersect(rectB);
      await rightClickAndToggleWrap(tester, tableRectB.center);

      expect(ChatWordWrap.on.value, isFalse);
      expect(sidewaysOf(tester, codeA).maxScrollExtent, greaterThan(0));
      expect(sidewaysOf(tester, tableA.last).maxScrollExtent, greaterThan(0));
      expect(sidewaysOf(tester, tableB.last).maxScrollExtent, greaterThan(0));
    },
  );

  testWidgets(
    'keeps clicked table steady on screen when earlier tables and code blocks '
    'expand and shrink above it',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(640, 700);
      addTearDown(tester.view.reset);

      final long = List.filled(55, 'segment').join(' ');
      String wideTable(String label) =>
          '| $label | detail |\n| --- | --- |\n'
          '| $label-1 | $long |\n'
          '| $label-2 | $long |\n'
          '| $label-3 | $long |\n';

      final feed = _Feed([
        const UserMessageItem(text: 'Turn 1'),
        AssistantTextItem('${wideTable('T1')}\n```sh\necho $long\n```'),
        const UserMessageItem(text: 'Turn 2'),
        AssistantTextItem('${wideTable('T2')}\n```sh\necho $long\n```'),
        const UserMessageItem(text: 'Turn 3'),
        // Same message has an earlier table ABOVE the target table!
        AssistantTextItem(
          '${wideTable('T3-before')}\n\nIntro before target.\n\n'
          '${wideTable('TARGET')}',
        ),
        const UserMessageItem(text: 'Turn 4'),
        AssistantTextItem(
          List.generate(18, (i) => 'Trailing paragraph line $i.').join('\n\n'),
        ),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll up so TARGET-2 is near the middle of the viewport (not anchored
      // at the bottom, and with wide blocks both in earlier messages and above
      // it in the same message).
      final scroll = historyScroll(tester);
      while (find.text('TARGET-2').evaluate().isEmpty ||
          tester.getTopLeft(find.text('TARGET-2')).dy < 220) {
        scroll.jumpTo((scroll.pixels - 120).clamp(0, scroll.maxScrollExtent));
        await tester.pumpAndSettle();
      }
      expect(scroll.pixels, lessThan(scroll.maxScrollExtent - 50));

      final targetCell = find.text('TARGET-2');
      final beforeY = tester.getTopLeft(targetCell).dy;
      final beforePixels = scroll.pixels;

      // Turn Word Wrap ON via right-click on TARGET-2.
      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(targetCell) + const Offset(10, 8),
      );

      final afterOnY = tester.getTopLeft(targetCell).dy;
      final afterOnPixels = scroll.pixels;

      expect(ChatWordWrap.on.value, isTrue);
      // Earlier blocks expanded, so scroll offset moved forward substantially.
      expect(afterOnPixels, greaterThan(beforePixels + 150));
      // Yet the clicked cell stayed put on screen.
      expect(afterOnY, moreOrLessEquals(beforeY, epsilon: 2.0));

      // Turn Word Wrap OFF via right-click on TARGET-2.
      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(targetCell) + const Offset(10, 8),
      );

      final afterOffY = tester.getTopLeft(targetCell).dy;
      final afterOffPixels = scroll.pixels;

      expect(ChatWordWrap.on.value, isFalse);
      // Scroll offset moved back as earlier blocks shrank.
      expect(afterOffPixels, lessThan(afterOnPixels - 150));
      // Target cell still right where it was.
      expect(afterOffY, moreOrLessEquals(beforeY, epsilon: 2.0));
    },
  );

  testWidgets(
    'keeps clicked row steady on a tall table scrolled past its top',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(640, 600);
      addTearDown(tester.view.reset);

      final long = List.filled(40, 'value').join(' ');
      final rows = [
        '| row | content |',
        '| --- | --- |',
        for (var i = 0; i < 30; i++) '| ROW_$i | $long |',
      ].join('\n');

      final feed = _Feed([
        const UserMessageItem(text: 'Big table'),
        AssistantTextItem(rows),
        const UserMessageItem(text: 'After'),
        AssistantTextItem(
          List.generate(12, (i) => 'After line $i.').join('\n\n'),
        ),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = historyScroll(tester);
      // Scroll so ROW_15 is in the middle of the viewport and the table top
      // (ROW_0) is scrolled well above the viewport.
      scroll.jumpTo(450);
      await tester.pumpAndSettle();

      final cell = find.text('ROW_15');
      expect(cell, findsOneWidget);
      final beforeY = tester.getTopLeft(cell).dy;
      final beforePixels = scroll.pixels;
      expect(beforeY, greaterThan(50));
      expect(beforeY, lessThan(550));

      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(cell) + const Offset(10, 8),
      );

      expect(scroll.pixels, greaterThan(beforePixels + 100));
      expect(
        tester.getTopLeft(cell).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );

      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(cell) + const Offset(10, 8),
      );

      expect(
        tester.getTopLeft(cell).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );
    },
  );

  testWidgets(
    'external ChatWordWrap change keeps visible row steady when scrolled up',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(640, 600);
      addTearDown(tester.view.reset);

      final long = List.filled(50, 'token').join(' ');
      final feed = _Feed([
        const UserMessageItem(text: 'Earlier'),
        AssistantTextItem('| a | b |\n| --- | --- |\n| 1 | $long |\n| 2 | $long |'),
        const UserMessageItem(text: 'Next turn'),
        AssistantTextItem(
          'ANCHOR_TEXT\n\n'
          '${List.generate(25, (i) => 'Body paragraph $i.').join('\n\n')}',
        ),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = historyScroll(tester);
      // Scroll from top until the earlier table is completely above the
      // viewport while ANCHOR_TEXT is visible.
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      while (find.byType(Table).evaluate().isNotEmpty &&
          tester.getBottomLeft(find.byType(Table)).dy > 0) {
        scroll.jumpTo((scroll.pixels + 40).clamp(0, scroll.maxScrollExtent));
        await tester.pumpAndSettle();
      }
      // Make sure we are scrolled up (not bottom-anchored).
      expect(scroll.pixels, lessThan(scroll.maxScrollExtent - 50));

      final anchor = find.text('ANCHOR_TEXT');
      expect(anchor, findsOneWidget);
      final beforeY = tester.getTopLeft(anchor).dy;
      final beforePixels = scroll.pixels;

      ChatWordWrap.set(true);
      await tester.pumpAndSettle();

      expect(scroll.pixels, greaterThan(beforePixels + 50));
      expect(
        tester.getTopLeft(anchor).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );

      ChatWordWrap.set(false);
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(anchor).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );
    },
  );

  testWidgets(
    'toggling while at the bottom keeps clicked block steady instead of '
    'jumping off-screen',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(640, 600);
      addTearDown(tester.view.reset);

      final long = List.filled(55, 'entry').join(' ');
      String wideTable(String label) =>
          '| $label | detail |\n| --- | --- |\n'
          '| $label-1 | $long |\n'
          '| $label-2 | $long |\n'
          '| $label-3 | $long |\n';

      final feed = _Feed([
        const UserMessageItem(text: 'Earlier'),
        AssistantTextItem(wideTable('PREV')),
        const UserMessageItem(text: 'Latest'),
        AssistantTextItem(wideTable('LAST')),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = historyScroll(tester);
      expect(scroll.pixels, moreOrLessEquals(scroll.maxScrollExtent, epsilon: 1));

      final cell = find.text('LAST-1');
      final beforeY = tester.getTopLeft(cell).dy;
      expect(beforeY, greaterThan(0));
      expect(beforeY, lessThan(600));

      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(cell) + const Offset(10, 8),
      );

      // Clicked cell stayed right where the user was looking (not pushed off
      // the top by pinning to the new bottom).
      expect(
        tester.getTopLeft(cell).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );

      await rightClickAndToggleWrap(
        tester,
        tester.getTopLeft(cell) + const Offset(10, 8),
      );

      expect(
        tester.getTopLeft(cell).dy,
        moreOrLessEquals(beforeY, epsilon: 2.0),
      );
    },
  );
}
