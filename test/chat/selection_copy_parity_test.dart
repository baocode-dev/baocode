// What an item copies as, built or not: a copy is of the text that shows
// and selects (as a web page's is), so what an item not built copies as is
// what it does once built.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/edit_detail.dart';
import 'package:baocode/chat/mock_conversation.dart';
import 'package:baocode/chat/selection/chat_selection.dart';
import 'package:baocode/theme/app_theme.dart';

class _Feed extends ChangeNotifier implements ChatFeed {
  _Feed(this.items);

  final List<ChatItem> items;

  @override
  int get itemCount => items.length;
  @override
  ChatItem itemAt(int index) => items[index];
  @override
  bool get isStreaming => false;
  @override
  bool get isUnprompted => false;
  @override
  bool get canEditMessages => false;
  @override
  ({int index, ComposerDraft draft})? get editing => null;
  @override
  set editing(({int index, ComposerDraft draft})? value) {}
  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}
  @override
  VoidCallback? moveToBackgroundAt(int index) => null;
  @override
  VoidCallback? stopAt(int index) => null;
}

/// Each of [items], built, against what it copies as unbuilt: the ones
/// that differ.
Future<List<String>> _mismatches(
  WidgetTester tester,
  List<ChatItem> items,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(1000, 6000);
  addTearDown(tester.view.reset);
  final feed = _Feed(items);
  addTearDown(feed.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: ChatHistoryView(feed: feed)),
    ),
  );
  await tester.pumpAndSettle();
  final controller = tester
      .renderObject<RenderChatSelectionItem>(
        find.byType(ChatSelectionItem).first,
      )
      .controller;
  final mismatches = <String>[];
  for (var index = 0; index < feed.itemCount; index++) {
    // Folded into the line of the steps before it: no row of its own.
    final item = controller.builtItems[index];
    if (item == null) continue;
    final shown = item.text().copy(null, null);
    final plain = controller.plainTextOf(index);
    if (shown != plain) {
      mismatches.add(
        '#$index ${items[index].runtimeType}\n'
        '  shown: ${shown.replaceAll('\n', r'\n')}\n'
        '  plain: ${plain.replaceAll('\n', r'\n')}',
      );
    }
  }
  return mismatches;
}

void main() {
  testWidgets('each item copies unbuilt as the text it shows', (tester) async {
    final mismatches = await _mismatches(tester, [
      for (var i = 0; i < 8; i++) MockConversation.itemAt(i),
      const NoticeItem(NoticeKind.error, 'Something went wrong.'),
      const KernelSwitchItem(
        fromKernel: 'claude-code',
        toKernel: 'antigravity-acp',
      ),
      const UserMessageItem(text: 'And `this` too?'),
      const AgentItem(
        description: 'Look around',
        agentType: 'Explore',
        status: CommandStatus.succeeded,
        result: 'Found it.',
      ),
      const PlanItem(
        path: '',
        round: 2,
        title: 'The plan',
        text: '# The plan\n\nFirst **this**, then that.\n\n- one\n- two',
        status: PlanStatus.approved,
      ),
      const PlanItem(
        path: 'plan.md',
        round: 1,
        title: 'The first plan',
        status: PlanStatus.sentBack,
        feedback: 'Smaller',
      ),
      const TerminalItem(
        command: 'sleep 9',
        output: '',
        status: CommandStatus.running,
        background: true,
      ),
      const ToolCallItem(
        kind: ToolKind.search,
        target: 'flutter selection',
        detail: '4 results',
      ),
    ]);
    expect(mismatches, isEmpty, reason: mismatches.join('\n'));
  });

  testWidgets('a reply copies unbuilt as its markdown shows', (tester) async {
    final mismatches = await _mismatches(tester, [
      const AssistantTextItem('Done.\n\n- one\n- two'),
      const AssistantTextItem(
        '## A heading\n\nSome **bold** and *slanted* text, a '
        '[link](https://example.com) and `code`.\n\n'
        '1. first\n2. second\n   - nested\n\n'
        '- [x] done\n- [ ] not yet\n\n'
        '```dart\nvoid main() {}\n```\n\n'
        '> quoted\n\n'
        '| Name | Count |\n| --- | --- |\n| a | 1 |\n| b | 2 |\n\n'
        '---\n\nLast.',
      ),
    ]);
    expect(mismatches, isEmpty, reason: mismatches.join('\n'));
  });

  testWidgets('a compact edit copies unbuilt as its line', (tester) async {
    EditDetail.current.value = EditDetail.compact;
    addTearDown(() => EditDetail.current.value = EditDetail.card);
    final mismatches = await _mismatches(tester, [
      const UserMessageItem(text: 'Change it'),
      MockConversation.itemAt(5),
    ]);
    expect(mismatches, isEmpty, reason: mismatches.join('\n'));
  });

  testWidgets('partial selection inside and around inline code omits padding '
      'spaces on-screen and off-screen', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1000, 600);
    addTearDown(tester.view.reset);
    final feed = _Feed([
      const AssistantTextItem('Use `calculateRange` carefully.'),
      const UserMessageItem(text: 'See @lib/main.dart and `foo` here'),
    ]);
    addTearDown(feed.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(body: ChatHistoryView(feed: feed)),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .renderObject<RenderChatSelectionItem>(
          find.byType(ChatSelectionItem).first,
        )
        .controller;

    final replyText = controller.builtItems[0]!.text();
    final raw = replyText.pieces[0].text;
    final codeStart = raw.indexOf('calculateRange');
    final codeEnd = codeStart + 'calculateRange'.length;
    // Partial selection inside the code span (including leading/trailing pads).
    expect(
      replyText.copy(
        ChatTextPos(0, 0, codeStart - 1),
        ChatTextPos(0, 0, codeEnd + 1),
      ),
      'calculateRange',
    );
    // Partial selection spanning prose into and past the code span.
    expect(
      replyText.copy(
        const ChatTextPos(0, 0, 0),
        ChatTextPos(0, 0, codeEnd + 1),
      ),
      'Use calculateRange',
    );
    // Cached copyRich with a placeholder alongside inline code.
    final userItem = controller.builtItems[1]!.text();
    expect(userItem.pieces[0].ignored, isNotEmpty);
    final userRaw = userItem.pieces[0].text;
    final richResult = userItem.copyRich(
      const ChatTextPos(1, 0, 0),
      ChatTextPos(1, 0, userRaw.length),
    );
    expect(richResult.text, isNot(contains('  foo  ')));
    expect(richResult.text, contains('foo'));
    // Off-screen cached partial ChatItemText omits ignored spacer offsets.
    const cached = ChatItemText(
      [
        (
          text: 'a  foo  b ￼ c',
          copied: 'a foo b [Image #1] c',
          join: '\n',
          placeholders: ['[Image #1]'],
          ignored: {2, 6},
        ),
      ],
      rich: [
        (copied: null, placeholders: [null]),
      ],
    );
    expect(
      cached.copy(const ChatTextPos(0, 0, 0), const ChatTextPos(0, 0, 9)),
      'a foo b',
    );
    expect(
      cached.copy(const ChatTextPos(0, 0, 2), const ChatTextPos(0, 0, 12)),
      'foo b [Image #1] ',
    );
  });

  testWidgets('multiline mid-paragraph selection across inline code omits '
      'padding spaces', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1000, 600);
    addTearDown(tester.view.reset);
    final feed = _Feed([
      const AssistantTextItem(
        'First line `alpha` end\n\nSecond line `beta` end',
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
    final controller = tester
        .renderObject<RenderChatSelectionItem>(
          find.byType(ChatSelectionItem).first,
        )
        .controller;

    final built = controller.builtItems[0]!.text();
    expect(built.pieces.length, greaterThanOrEqualTo(1));
    final firstIdx = 0;
    final lastIdx = built.pieces.length - 1;
    final startOffset = built.pieces[firstIdx].text.indexOf('line');
    final endOffset =
        built.pieces[lastIdx].text.indexOf('beta') + 'beta'.length + 1;
    final copied = built.copy(
      ChatTextPos(0, firstIdx, startOffset),
      ChatTextPos(0, lastIdx, endOffset),
    );
    expect(copied, 'line alpha end\nSecond line beta');
  });

  testWidgets('linked inline code copies without padding spaces', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1000, 600);
    addTearDown(tester.view.reset);
    final feed = _Feed([
      const AssistantTextItem(
        'Check [`foo`](https://example.com) and `bar` now.',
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
    final controller = tester
        .renderObject<RenderChatSelectionItem>(
          find.byType(ChatSelectionItem).first,
        )
        .controller;

    final built = controller.builtItems[0]!.text();
    expect(built.copy(null, null), 'Check foo and bar now.');
    expect(controller.plainTextOf(0), 'Check foo and bar now.');
    final raw = built.pieces[0].text;
    final start = raw.indexOf('foo') - 1;
    final end = raw.indexOf('foo') + 'foo'.length + 1;
    expect(built.copy(ChatTextPos(0, 0, start), ChatTextPos(0, 0, end)), 'foo');
  });
}
