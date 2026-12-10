import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_find.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/live_selectable_text.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

/// A conversation held in a list, changed by hand.
class _Feed extends ChangeNotifier implements ChatFeed {
  _Feed(this.items, {this.streaming = false});

  List<ChatItem> items;
  bool streaming;

  void update(List<ChatItem> next, {required bool streaming}) {
    items = next;
    this.streaming = streaming;
    notifyListeners();
  }

  @override
  int get itemCount => items.length;

  @override
  ChatItem itemAt(int index) => items[index];

  @override
  bool get isStreaming => streaming;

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

const _edit = CodeDiffItem(
  fileName: 'main.dart',
  directory: 'lib',
  lines: [
    DiffLine(DiffLineType.removed, 3, 'old'),
    DiffLine(DiffLineType.added, 3, 'new'),
  ],
);

/// A turn: a thought, a read and a search (a run), words, an edit, one more
/// read, and its answer.
List<ChatItem> _turn({Duration? worked, String words = 'Found it.'}) => [
  UserMessageItem(text: 'Fix the bug', worked: worked),
  const ThinkingItem(text: 'Where is it?', tokens: 4, seconds: 3),
  const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
  const TerminalItem(command: 'grep -rn foo lib', output: 'lib/a.dart:1'),
  AssistantTextItem(words),
  _edit,
  const ToolCallItem(kind: ToolKind.read, target: 'b.dart'),
  const AssistantTextItem('Done, fixed.'),
];

Future<void> _pump(WidgetTester tester, ChatFeed feed) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: ChatHistoryView(feed: feed)),
    ),
  );
  await tester.pump();
}

/// Taps [line] and lets what it opens or closes grow or shrink.
Future<void> _toggle(WidgetTester tester, Finder line) async {
  await tester.tap(line);
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Finder _text(String text) => find.textContaining(text, findRichText: true);

void main() {
  testWidgets('a finished turn folds its work before its answer', (
    tester,
  ) async {
    await _pump(tester, _Feed(_turn(worked: const Duration(seconds: 65))));

    expect(
      _text(
        'Worked for 1m 5s · 1 file +1 -1 · read 2 files, searched 1 pattern · thought 3s',
      ),
      findsOneWidget,
    );
    expect(_text('Done, fixed.'), findsOneWidget);
    expect(_text('Found it.'), findsNothing);
    expect(_text('main.dart'), findsNothing);

    // Open: its words and edit, its run folded on its own; work line drops
    // the step tally so it does not repeat the child fold below.
    await _toggle(tester, find.byType(WorkFoldLine));
    expect(_text('read 2 files'), findsNothing);
    expect(_text('Found it.'), findsOneWidget);
    expect(_text('main.dart'), findsOneWidget);
    expect(_text('b.dart'), findsOneWidget);
    expect(
      _text('Read 1 file, searched 1 pattern · thought 3s'),
      findsOneWidget,
    );
    expect(_text('a.dart'), findsNothing);

    await _toggle(tester, find.byType(StepsFoldLine));
    expect(_text('a.dart'), findsOneWidget);
    expect(_text('grep -rn foo lib'), findsOneWidget);

    await _toggle(tester, find.byType(WorkFoldLine));
    expect(_text('Found it.'), findsNothing);
    expect(_text('a.dart'), findsNothing);
    expect(_text('Done, fixed.'), findsOneWidget);
  });

  testWidgets('what a fold opening shows grows from nothing; closed, it '
      'shrinks away and the list lets its rows go', (tester) async {
    await _pump(tester, _Feed(_turn(worked: const Duration(seconds: 65))));
    final rows = find.byType(ChatFindRow, skipOffstage: false);
    final closed = rows.evaluate().length;

    await tester.tap(find.byType(WorkFoldLine));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    double height() => tester
        .getSize(
          find.ancestor(
            of: _text('Found it.'),
            matching: find.byType(ChatFindRow),
          ),
        )
        .height;
    final growing = height();
    await tester.pump(const Duration(milliseconds: 300));
    expect(growing, greaterThan(0));
    expect(growing, lessThan(height()));
    expect(rows.evaluate().length, greaterThan(closed));

    await _toggle(tester, find.byType(WorkFoldLine));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(rows.evaluate().length, closed);
  });

  testWidgets('a run under way shows the step it is on once it has run a '
      'moment, then folds', (tester) async {
    final feed = _Feed([
      const UserMessageItem(text: 'Fix the bug'),
      const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
      const ThinkingItem(text: 'Hm.', tokens: 2, seconds: 2),
      const ToolCallItem(
        kind: ToolKind.grep,
        target: 'needle',
        status: ToolStatus.running,
      ),
      const LiveStatusItem('Planning next move', visible: false),
    ], streaming: true);
    await _pump(tester, feed);
    expect(_text('Read 1 file, searched 1 pattern'), findsOneWidget);
    expect(_text('a.dart'), findsNothing);
    // Not in a blink: it might be done before it is seen.
    expect(_text('needle'), findsNothing);
    await tester.pump(const Duration(milliseconds: 301));
    await tester.pump();
    expect(_text('needle'), findsOneWidget);

    // Done: the turn's work folds before its answer.
    feed.update([
      const UserMessageItem(text: 'Fix the bug', worked: Duration(seconds: 9)),
      const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
      const ThinkingItem(text: 'Hm.', tokens: 2, seconds: 2),
      const ToolCallItem(kind: ToolKind.grep, target: 'needle'),
      const AssistantTextItem('It was the needle.'),
    ], streaming: false);
    await tester.pump();
    expect(
      _text('Worked for 9s · read 1 file, searched 1 pattern · thought 2s'),
      findsOneWidget,
    );
    expect(_text('needle'), findsOneWidget, reason: 'in the answer only');
    expect(_text('It was the needle.'), findsOneWidget);
    expect(_text('Read 1 file'), findsNothing);
  });

  testWidgets('a step under way done in a blink never shows; one that '
      'showed stays a moment once done', (tester) async {
    List<ChatItem> turn(ToolStatus last) => [
      const UserMessageItem(text: 'Fix the bug'),
      const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
      ToolCallItem(kind: ToolKind.grep, target: 'needle', status: last),
      const LiveStatusItem('Planning next move', visible: false),
    ];
    final feed = _Feed(turn(ToolStatus.running), streaming: true);
    await _pump(tester, feed);
    await tester.pump(const Duration(milliseconds: 100));
    feed.update(turn(ToolStatus.succeeded), streaming: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_text('needle'), findsNothing);

    // Run again, long enough to show; done, kept, then folded.
    feed.update(turn(ToolStatus.running), streaming: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 301));
    await tester.pump();
    expect(_text('needle'), findsOneWidget);
    feed.update(turn(ToolStatus.succeeded), streaming: true);
    await tester.pump();
    expect(_text('needle'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pump();
    expect(_text('needle'), findsNothing);
  });

  testWidgets('a thought of a blink stays closed; a longer one opens as it '
      'streams', (tester) async {
    List<ChatItem> turn({int? seconds}) => [
      const UserMessageItem(text: 'Fix the bug'),
      ThinkingItem(text: 'Where is the needle', tokens: 4, seconds: seconds),
      const LiveStatusItem('Planning next move', visible: false),
    ];
    final feed = _Feed(turn(), streaming: true);
    // Its words as they stream.
    final words = find.byType(LiveSelectableText);
    await _pump(tester, feed);
    expect(words, findsNothing);
    feed.update(turn(seconds: 0), streaming: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(words, findsNothing);
    expect(_text('Where is the needle'), findsNothing);

    feed.update([
      ...turn(seconds: 0).take(2),
      ...turn().skip(1),
    ], streaming: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 301));
    await tester.pump(const Duration(milliseconds: 400));
    expect(words, findsOneWidget);
  });

  testWidgets('a step shown on its own stays a moment as a run takes it', (
    tester,
  ) async {
    final feed = _Feed([
      const UserMessageItem(text: 'Fix the bug'),
      const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
      const LiveStatusItem('Planning next move', visible: false),
    ], streaming: true);
    await _pump(tester, feed);
    expect(_text('a.dart'), findsOneWidget);
    feed.update([
      const UserMessageItem(text: 'Fix the bug'),
      const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
      const ToolCallItem(kind: ToolKind.read, target: 'b.dart'),
      const LiveStatusItem('Planning next move', visible: false),
    ], streaming: true);
    await tester.pump();
    expect(_text('Read 2 files'), findsOneWidget);
    expect(_text('a.dart'), findsOneWidget, reason: 'not gone in a blink');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pump();
    expect(_text('a.dart'), findsNothing);
  });

  testWidgets('a turn ending while the user reads above folds once they '
      'are back at the bottom', (tester) async {
    final long = List.filled(60, 'A line of what was found.').join('\n\n');
    final feed = _Feed([
      ..._turn(words: long).take(7),
      const LiveStatusItem('Planning next move', visible: false),
    ], streaming: true);
    await _pump(tester, feed);
    final list = find.byType(SuperListView);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(tester.getCenter(list));
    for (var i = 0; i < 40; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -200)));
      // The wheel's notch eased out (120 ms).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(_text('Fix the bug'), findsWidgets);

    feed.update(
      _turn(worked: const Duration(seconds: 30), words: long),
      streaming: false,
    );
    await tester.pump();
    expect(_text('Worked for 30s'), findsOneWidget);
    expect(find.byType(StepsFoldLine), findsOneWidget, reason: 'kept open');

    for (var i = 0; i < 80; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 400)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump();
    expect(_text('Worked for 30s'), findsOneWidget);
    expect(find.byType(StepsFoldLine), findsNothing);
    expect(_text('Done, fixed.'), findsOneWidget);
  });

  testWidgets('copying a fold copies its line', (tester) async {
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _pump(tester, _Feed(_turn(worked: const Duration(seconds: 65))));
    await tester.tap(_text('Done, fixed.'));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(
      copied,
      'Fix the bug\nWorked for 1m 5s · 1 file +1 -1 · read 2 files, searched 1 pattern · thought 3s\nDone, fixed.',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'folding an earlier unfolded turn above the cache leaves no blank tail',
    (tester) async {
      final longPara = List.filled(
        6,
        'A long message body used to push the earlier turn above the cache.',
      ).join('\n\n');
      final turn1Work = <ChatItem>[
        for (var i = 0; i < 10; i++)
          ToolCallItem(
            kind: ToolKind.message,
            target: '@worker-$i',
            detail: 'step $i',
          ),
      ];
      final turn1Answer = AssistantTextItem(
        'Turn 1 answer\n\n$longPara\n\n$longPara',
      );
      final turn2 = <ChatItem>[
        UserMessageItem(text: 'Turn 2', worked: const Duration(seconds: 30)),
        for (var i = 0; i < 12; i++)
          UserMessageItem(
            text: 'Worker $i:\n\n$longPara',
            fromAgent: '@worker-$i',
          ),
        for (var i = 0; i < 15; i++)
          ToolCallItem(
            kind: ToolKind.message,
            target: '@mobile-app',
            detail: 'step $i',
          ),
      ];
      final turn3 = <ChatItem>[
        UserMessageItem(text: 'Install on phone'),
        const AssistantTextItem('Started iOS release build'),
        const ToolCallItem(
          kind: ToolKind.message,
          target: '@mobile-app',
          detail: 'install',
        ),
        LiveStatusItem(
          'Planning next move',
          whimsical: true,
          startedAt: DateTime.now(),
        ),
      ];

      final feed = _Feed([
        UserMessageItem(text: 'Turn 1'),
        ...turn1Work,
        turn1Answer,
        const LiveStatusItem('Planning next move', visible: false),
      ], streaming: true);

      await _pump(tester, feed);
      final scroll = tester
          .widget<SuperListView>(find.byType(SuperListView))
          .controller!;

      // Scroll away from the bottom so Turn 1 stays unfolded when it finishes.
      scroll.jumpTo(0);
      await tester.pump();

      final turn1Done = <ChatItem>[
        UserMessageItem(text: 'Turn 1', worked: const Duration(seconds: 60)),
        ...turn1Work,
        turn1Answer,
      ];
      feed.update(turn1Done, streaming: false);
      await tester.pump();

      // Add tall Turn 2 content and scroll near the bottom without reaching it,
      // measuring everything while Turn 1 remains unfolded above the cache.
      feed.update([...turn1Done, ...turn2], streaming: false);
      await tester.pump();
      for (
        double y = 400;
        y < scroll.position.maxScrollExtent - 100;
        y += 400
      ) {
        scroll.jumpTo(y);
        await tester.pump();
      }
      scroll.jumpTo(scroll.position.maxScrollExtent - 100);
      await tester.pump();

      // Starting Turn 3 clears _unfoldedTurns, removing Turn 1's short work
      // rows above firstChild while shifting taller rows upward.
      feed.update([...turn1Done, ...turn2, ...turn3], streaming: true);
      await tester.pump();
      await tester.pump();

      final render = tester.renderObject<RenderSliverMultiBoxAdaptor>(
        find.byType(SuperSliverList),
      );
      final last = render.lastChild!;
      final lastData = last.parentData! as SliverMultiBoxAdaptorParentData;
      final lastEnd = lastData.layoutOffset! + last.size.height;
      final scrollExtent = render.geometry!.scrollExtent;

      expect(
        (scrollExtent - lastEnd).abs(),
        lessThan(1.0),
        reason: 'no trailing blank gap between last child and scrollExtent',
      );
      expect(_text('Started iOS release build'), findsOneWidget);
      final listBox = tester.renderObject<RenderBox>(
        find.byType(SuperListView),
      );
      final bottom = tester
          .getBottomLeft(_text('Started iOS release build'))
          .dy;
      expect(
        bottom,
        greaterThan(listBox.size.height / 2),
        reason: 'tail items sit near the bottom, not stranded at the top',
      );
    },
  );

  testWidgets(
    'a finished summary reply stays visible when a queued teammate follow-up runs (#709)',
    (tester) async {
      final feed = _Feed([
        const UserMessageItem(
          text: 'Coordinate with teammate',
          worked: Duration(seconds: 40),
        ),
        const ToolCallItem(kind: ToolKind.read, target: 'a.dart'),
        const ToolCallItem(kind: ToolKind.grep, target: 'foo'),
        const AssistantTextItem('Initial summary for user.', finalReply: true),
      ]);
      await _pump(tester, feed);
      expect(_text('Worked for 40s'), findsOneWidget);
      expect(_text('Initial summary for user.'), findsOneWidget);

      // Queued teammate message triggers unprompted follow-up work.
      feed.update([
        ...feed.items,
        const ToolCallItem(kind: ToolKind.message, target: 'researcher'),
        const LiveStatusItem('Planning next move', visible: false),
      ], streaming: true);
      await tester.pump();
      expect(_text('Worked for 40s'), findsOneWidget);
      expect(_text('Initial summary for user.'), findsOneWidget);

      // Follow-up reply completes: prior summary must still remain unfolded.
      feed.update([
        ...feed.items.take(5),
        const AssistantTextItem('Replied to teammate.', finalReply: true),
      ], streaming: false);
      await tester.pump();
      expect(_text('Worked for 40s'), findsOneWidget);
      expect(_text('Initial summary for user.'), findsOneWidget);
      expect(_text('Replied to teammate.'), findsOneWidget);
    },
  );

  testWidgets('a finished turn with a single tool call or only thoughts folds '
      'before its answer', (tester) async {
    final feed = _Feed([
      const UserMessageItem(
        text: 'What caused the delay?',
        worked: Duration(seconds: 12),
      ),
      const ThinkingItem(text: 'Checking errors.py.', tokens: 3, seconds: 1),
      const ToolCallItem(kind: ToolKind.read, target: 'errors.py'),
      const ThinkingItem(text: 'Confirmed timeout.', tokens: 3, seconds: 1),
      const AssistantTextItem('Confirmed: request timed out.'),
    ]);
    await _pump(tester, feed);

    expect(_text('Worked for 12s · read 1 file · thought 2s'), findsOneWidget);
    expect(_text('errors.py'), findsNothing);
    expect(_text('Thought 1s'), findsNothing);
    expect(_text('Confirmed: request timed out.'), findsOneWidget);

    await _toggle(tester, _text('Worked for 12s'));
    expect(_text('errors.py'), findsOneWidget);
    expect(_text('Thought 1s'), findsNWidgets(2));

    await _toggle(tester, _text('Worked for 12s'));
    expect(_text('errors.py'), findsNothing);
    expect(_text('Thought 1s'), findsNothing);

    // Single command with preceding thought.
    await tester.pumpWidget(const SizedBox());
    await _pump(
      tester,
      _Feed([
        const UserMessageItem(
          text: 'Configure CLI',
          worked: Duration(seconds: 38),
        ),
        const ThinkingItem(text: 'Prepare command.', tokens: 2, seconds: 1),
        const ToolCallItem(kind: ToolKind.command, target: 'Verify STS'),
        const AssistantTextItem('Configured and verified.'),
      ]),
    );

    expect(
      _text('Worked for 38s · ran 1 command · thought 1s'),
      findsOneWidget,
    );
    expect(_text('Verify STS'), findsNothing);
    expect(_text('Configured and verified.'), findsOneWidget);

    // Thinking-only turn.
    await tester.pumpWidget(const SizedBox());
    await _pump(
      tester,
      _Feed([
        const UserMessageItem(
          text: 'Explain briefly',
          worked: Duration(seconds: 5),
        ),
        const ThinkingItem(text: 'Organizing answer.', tokens: 4, seconds: 2),
        const AssistantTextItem('Here is the short answer.'),
      ]),
    );

    expect(_text('Worked for 5s · thought 2s'), findsOneWidget);
    expect(_text('Thought 2s'), findsNothing);
    expect(_text('Here is the short answer.'), findsOneWidget);
  });
}
