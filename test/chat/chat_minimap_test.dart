import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_column.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/composer/composer_files.dart';
import 'package:baocode/chat/marked_message_hue.dart';
import 'package:baocode/chat/widgets/assistant_text.dart';
import 'package:baocode/chat/widgets/chat_minimap.dart';
import 'package:baocode/chat/widgets/hover_scrollbar.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/ui_zoom.dart';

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

/// [turns] questions, each answered at length: with a heading, a list, a
/// code block and a table.
List<ChatItem> _conversation(int turns) => [
  for (var n = 0; n < turns; n++) ...[
    UserMessageItem(text: '问题 $n：这个函数为什么会在窄窗口下溢出？'),
    AssistantTextItem(
      '## Answer $n\n\n'
      '${'The column keeps its width while the pane shrinks. ' * 6}\n\n'
      '- first point\n- second point\n\n'
      '```dart\nfinal width = math.min(maxWidth, available);\n'
      '  return width;\n```\n\n'
      '| a | b |\n|---|---|\n| 1 | 2 |\n',
    ),
  ],
];

/// Pumps [feed]'s history [width] wide (on screen; in the window's own
/// units, [zoom]ed, as wide over [zoom]). With an [inset], a rail floats over
/// it where [ChatColumnInset.rail]'s rect says, in the window's units: kept
/// as far from the nearer edge as the window is resized. Returns the rail's
/// rect, to move it.
Future<ValueNotifier<Rect?>?> _pump(
  WidgetTester tester,
  ChatFeed feed, {
  double width = 1200,
  double maxWidth = 720,
  bool minimap = true,
  ChatMinimapSide side = ChatMinimapSide.left,
  ({double left, double right, Rect? rail})? inset,
  double zoom = 1,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  ChatMinimap.side.value = side;
  addTearDown(() => ChatMinimap.side.value = ChatMinimap.defaultSide);
  Widget history = ChatHistoryView(
    feed: feed,
    maxContentWidth: maxWidth,
    minimap: minimap,
  );
  ValueNotifier<Rect?>? rect;
  if (inset != null) {
    final rail = ChatRail();
    addTearDown(rail.dispose);
    final at = rect = ValueNotifier<Rect?>(inset.rail);
    addTearDown(at.dispose);
    final wide = width / zoom;
    history = Stack(
      children: [
        Positioned.fill(
          child: ChatColumnInset(
            left: inset.left,
            right: inset.right,
            rail: rail,
            child: history,
          ),
        ),
        ValueListenableBuilder(
          valueListenable: at,
          builder: (context, rect, _) => rect == null
              ? const SizedBox.shrink()
              : Positioned(
                  left: rect.center.dx < wide / 2 ? rect.left : null,
                  right: rect.center.dx < wide / 2 ? null : wide - rect.right,
                  top: rect.top,
                  width: rect.width,
                  height: rect.height,
                  child: ChatRailReport(rail: rail, child: const SizedBox()),
                ),
        ),
      ],
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: history),
      builder: zoom == 1
          ? null
          : (context, child) => UiZoom(scale: zoom, child: child),
    ),
  );
  await tester.pumpAndSettle();
  return rect;
}

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first).position;

Finder get _strip => find.descendant(
  of: find.byType(ChatMinimap),
  matching: find.byType(CustomPaint),
);

/// The minimap's track: its paint but the room either side for the glass,
/// which is a little wider.
Rect _track(WidgetTester tester) {
  final strip = tester.getRect(_strip);
  final outset = (strip.width - 24) / 2;
  expect(outset, greaterThan(0));
  return Rect.fromLTRB(
    strip.left + outset,
    strip.top,
    strip.right - outset,
    strip.bottom,
  );
}

double _opacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(ChatMinimap),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .opacity;

Scrollbar _scrollbar(WidgetTester tester) =>
    tester.widget<Scrollbar>(find.byType(Scrollbar).first);

void main() {
  testWidgets('shows in the margin left of the column', (tester) async {
    await _pump(tester, _Feed(_conversation(30)));
    expect(_opacity(tester), 1);
    final strip = _track(tester);
    // The column is 720 wide in the middle of 1200 (less its gutters).
    expect(strip.right, lessThanOrEqualTo(240 - 16));
    expect(strip.left, greaterThanOrEqualTo(16));
    // However roomy the margin, as narrow.
    expect(strip.width, 24);
    // It stands in for the scrollbar.
    expect(_scrollbar(tester).interactive, isFalse);
  });

  for (final width in [1300.0, 790.0]) {
    testWidgets(
      'a column as wide as a ${width.round()} window leaves it room',
      (tester) async {
        await _pump(
          tester,
          _Feed(_conversation(30)),
          width: width,
          maxWidth: 1200,
        );
        expect(_opacity(tester), 1);
        final strip = _track(tester);
        final text = tester.getRect(find.byType(AssistantText).first);
        expect(strip.left, greaterThanOrEqualTo(12));
        // Room to breathe beside the text; none kept on the other side,
        // where the column is narrower than it could be.
        expect(strip.right, lessThanOrEqualTo(text.left - 20));
        expect(text.left, greaterThanOrEqualTo(ChatMinimap.room));
        if (width < 1200) {
          expect(width - text.right, lessThan(ChatMinimap.room));
        }
      },
    );
  }

  // At the right: the column's right clear of the minimap, and no room kept
  // at its left, which stays level with the composer's.
  for (final (width, maxWidth) in [
    (1300.0, 1200.0),
    (1200.0, 720.0),
    (790.0, 1200.0),
    (600.0, 720.0),
  ]) {
    testWidgets('at the right of a column ${maxWidth.round()} at most, in a '
        '${width.round()} window', (tester) async {
      await _pump(
        tester,
        _Feed(_conversation(30)),
        width: width,
        maxWidth: maxWidth,
        minimap: false,
      );
      final without = tester.getRect(find.byType(AssistantText).first).left;
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        _Feed(_conversation(30)),
        width: width,
        maxWidth: maxWidth,
        side: ChatMinimapSide.right,
      );
      expect(_opacity(tester), 1);
      final strip = _track(tester);
      expect(strip.width, 24);
      expect(width - strip.right, greaterThanOrEqualTo(12));
      for (final text in find.byType(AssistantText).evaluate()) {
        final rect = tester.getRect(find.byWidget(text.widget));
        expect(strip.left, greaterThanOrEqualTo(rect.right + 20));
      }
      // Its left where it is without a minimap.
      expect(tester.getRect(find.byType(AssistantText).first).left, without);
      expect(_scrollbar(tester).interactive, isFalse);
    });
  }

  testWidgets('the side chosen moves it, and the column, at once', (
    tester,
  ) async {
    await _pump(tester, _Feed(_conversation(30)), width: 790, maxWidth: 1200);
    final text = tester.getRect(find.byType(AssistantText).first);
    expect(_track(tester).right, lessThanOrEqualTo(text.left - 20));
    ChatMinimap.side.value = ChatMinimapSide.right;
    await tester.pumpAndSettle();
    final moved = tester.getRect(find.byType(AssistantText).first);
    expect(_track(tester).left, greaterThanOrEqualTo(moved.right + 20));
    // The room at the left given back.
    expect(moved.left, lessThan(text.left));
  });

  // The side panel's rail floats over the margin's top: a minimap on its
  // side is under it at any width, in line with it, from below it.
  for (final side in ChatMinimapSide.values) {
    for (final width in [900.0, 1400.0]) {
      testWidgets('under the rail at the ${side.name} of a ${width.round()} '
          'window, in line with it', (tester) async {
        final right = side == ChatMinimapSide.right;
        final rail = right
            ? Rect.fromLTWH(width - 48, 12, 36, 130)
            : const Rect.fromLTWH(12, 12, 36, 130);
        await _pump(
          tester,
          _Feed(_conversation(30)),
          width: width,
          maxWidth: 1200,
          side: side,
          inset: (left: right ? 0 : 56, right: right ? 56 : 0, rail: rail),
        );
        expect(_opacity(tester), 1);
        final strip = _track(tester);
        expect(strip.center.dx, moreOrLessEquals(rail.center.dx));
        expect(strip.top, moreOrLessEquals(rail.bottom + 10));
        expect(strip.bottom, 800 - 14);
        // Clear of the text still.
        for (final text in find.byType(AssistantText).evaluate()) {
          final rect = tester.getRect(find.byWidget(text.widget));
          if (right) {
            expect(strip.left, greaterThan(rect.right));
          } else {
            expect(strip.right, lessThan(rect.left));
          }
        }
      });
    }
  }

  // Settings → Appearance's zoom: the window laid out in units of its own.
  testWidgets('under the rail, in line with it, in a zoomed window', (
    tester,
  ) async {
    const zoom = 0.94;
    const wide = 1000 / zoom;
    // In the window's units: 12 in from the right, at 12 down.
    const rail = Rect.fromLTWH(wide - 48, 12, 36, 130);
    await _pump(
      tester,
      _Feed(_conversation(30)),
      width: 1000,
      maxWidth: 1200,
      side: ChatMinimapSide.right,
      inset: (left: 0, right: 56, rail: rail),
      zoom: zoom,
    );
    expect(_opacity(tester), 1);
    final strip = tester.getRect(_strip);
    expect(strip.center.dx, moreOrLessEquals(rail.center.dx * zoom));
    expect(strip.top, moreOrLessEquals((rail.bottom + 10) * zoom));
  });

  // The window resized, or zoomed: the rail moves with its edge, and the
  // minimap with it in the same frame, not one after.
  for (final zoomed in [false, true]) {
    testWidgets('in line with the rail in the very frame the window is '
        '${zoomed ? 'zoomed' : 'resized'}', (tester) async {
      await _pump(
        tester,
        _Feed(_conversation(30)),
        width: 900,
        maxWidth: 1200,
        side: ChatMinimapSide.right,
        inset: (
          left: 0,
          right: 56,
          rail: const Rect.fromLTWH(900 - 48, 12, 36, 130),
        ),
      );
      expect(_track(tester).center.dx, moreOrLessEquals(900 - 30));
      if (zoomed) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: tester.widget<Scaffold>(find.byType(Scaffold)).body,
            ),
            builder: (context, child) => UiZoom(scale: 0.9, child: child),
          ),
        );
      } else {
        tester.view.physicalSize = const Size(1100, 800);
        await tester.pump();
      }
      final strip = tester.getRect(_strip);
      final rail = tester.getRect(find.byType(ChatRailReport));
      expect(strip.center.dx, moreOrLessEquals(rail.center.dx));
      expect(
        strip.top,
        moreOrLessEquals(rail.bottom + 10 * (zoomed ? 0.9 : 1)),
      );
    });
  }

  testWidgets('with the rail at the other side, beside the column from the '
      'top', (tester) async {
    const rail = Rect.fromLTWH(1400 - 48, 12, 36, 130);
    await _pump(
      tester,
      _Feed(_conversation(30)),
      width: 1400,
      inset: (left: 0, right: 56, rail: rail),
    );
    final strip = _track(tester);
    final text = tester.getRect(find.byType(AssistantText).first);
    expect(strip.right, lessThanOrEqualTo(text.left - 20));
    expect(strip.top, 14);
  });

  testWidgets('the rail grown, the minimap follows it down at once, though '
      'nothing else moves', (tester) async {
    const rail = Rect.fromLTWH(900 - 48, 12, 36, 130);
    final told = await _pump(
      tester,
      _Feed(_conversation(30)),
      width: 900,
      side: ChatMinimapSide.right,
      inset: (left: 0, right: 56, rail: rail),
    );
    expect(_track(tester).top, moreOrLessEquals(rail.bottom + 10));
    told!.value = const Rect.fromLTWH(900 - 48, 12, 36, 160);
    await tester.pump();
    // A frame of its own to look again in.
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(_track(tester).top, moreOrLessEquals(12 + 160 + 10));
  });

  testWidgets('gives way in a very narrow pane only', (tester) async {
    await _pump(tester, _Feed(_conversation(30)), width: 600);
    expect(_opacity(tester), 1);
    await _pump(tester, _Feed(_conversation(30)), width: 380);
    expect(_opacity(tester), 0);
    // The scrollbar is back.
    expect(_scrollbar(tester).interactive, isTrue);
  });

  testWidgets('a table in the history keeps its bar while it shows', (
    tester,
  ) async {
    await _pump(tester, _Feed(_conversation(30)));
    expect(_opacity(tester), 1);
    // The list's own bar gives way to it...
    Color? thumb(Finder bar) =>
        ScrollbarTheme.of(tester.element(bar)).thumbColor?.resolve(const {});
    expect(thumb(find.byType(Scrollbar).first), Colors.transparent);
    // ...a table's, under it, not.
    final table = find.byType(HoverScrollbar).last;
    expect(table, findsOneWidget);
    expect(thumb(table), isNot(Colors.transparent));
  });

  testWidgets('not while all of the history shows', (tester) async {
    await _pump(tester, _Feed(_conversation(1)));
    expect(_opacity(tester), 0);
  });

  testWidgets('its room kept only once the history scrolls: until then the '
      'column is where it is without one', (tester) async {
    double textLeft() => tester.getRect(find.byType(AssistantText).first).left;
    await _pump(tester, _Feed(_conversation(1)), width: 790, maxWidth: 1200);
    final short = textLeft();
    await _pump(
      tester,
      _Feed(_conversation(1)),
      width: 790,
      maxWidth: 1200,
      minimap: false,
    );
    expect(short, textLeft());
    expect(short, lessThan(ChatMinimap.room));
    await _pump(tester, _Feed(_conversation(30)), width: 790, maxWidth: 1200);
    expect(_opacity(tester), 1);
    expect(textLeft(), greaterThanOrEqualTo(ChatMinimap.room));
  });

  testWidgets('not while the conversation is short, though it scrolls; once '
      'long, it stays as the history grows shorter (its steps folded)', (
    tester,
  ) async {
    // The fewest turns that scroll at all.
    var turns = 1;
    while (true) {
      await _pump(tester, _Feed(_conversation(turns)));
      if (_position(tester).maxScrollExtent > 0) break;
      turns++;
    }
    final position = _position(tester);
    expect(
      position.maxScrollExtent,
      lessThan(position.viewportDimension * ChatMinimap.longAfter),
    );
    expect(_opacity(tester), 0);

    final items = _conversation(30);
    final feed = _Feed(items);
    await _pump(tester, feed);
    expect(_opacity(tester), 1);
    items.removeRange(2 * turns, items.length);
    feed.notifyListeners();
    await tester.pumpAndSettle();
    expect(_position(tester).maxScrollExtent, greaterThan(0));
    expect(
      _position(tester).maxScrollExtent,
      lessThan(position.viewportDimension * ChatMinimap.longAfter),
    );
    expect(_opacity(tester), 1);
  });

  testWidgets('a long conversation shown again has it, and its room, from '
      'its first frame', (tester) async {
    double textLeft() => tester.getRect(find.byType(AssistantText).first).left;
    final first = _Feed(_conversation(30));
    final second = _Feed(_conversation(30));
    await _pump(tester, first, width: 790, maxWidth: 1200);
    await _pump(tester, second, width: 790, maxWidth: 1200);
    expect(_opacity(tester), 1);
    // Back to the first: one frame, not laid out and found long again.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: ChatHistoryView(
            feed: first,
            maxContentWidth: 1200,
            minimap: true,
          ),
        ),
      ),
    );
    expect(_opacity(tester), 1);
    expect(textLeft(), greaterThanOrEqualTo(ChatMinimap.room));
  });

  testWidgets('not where it is not asked for (the IDE)', (tester) async {
    await _pump(tester, _Feed(_conversation(30)), minimap: false);
    expect(find.byType(ChatMinimap), findsNothing);
  });

  testWidgets('a press scrolls there, a drag to the end back to it', (
    tester,
  ) async {
    await _pump(tester, _Feed(_conversation(30)));
    final position = _position(tester);
    expect(position.pixels, position.maxScrollExtent);
    final strip = tester.getRect(_strip);

    // Near its top: the start of the conversation.
    await tester.tapAt(strip.topCenter + const Offset(0, 4));
    await tester.pumpAndSettle();
    expect(position.pixels, lessThan(position.maxScrollExtent * 0.1));

    // Its glass dragged all the way down: at the end, and held there.
    final gesture = await tester.startGesture(
      strip.topCenter + const Offset(0, 6),
    );
    for (var i = 0; i < 20; i++) {
      await gesture.moveBy(Offset(0, strip.height / 10));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
  });

  test('a message samples as its bubble shows it: a paste as its tag, '
      'a long one as its first lines', () {
    double height(String text) =>
        ChatMinimap.sampledHeight(UserMessageItem(text: text));
    final pasted = PastedText(
      number: 1,
      text: [for (var i = 0; i < 548; i++) 'UPDATE t SET a = $i;'].join('\n'),
    );
    expect(
      height('${pasted.reference} 去掉注释。${codeAppendix([pasted])}'),
      height('${pasted.reference} 去掉注释。'),
    );
    final three = height('one\ntwo\nthree');
    expect(height('one\ntwo\nthree\nfour'), greaterThan(three));
    expect(height([for (var i = 0; i < 40; i++) 'line $i'].join('\n')), three);
  });

  testWidgets('the pointer is drawn to a message of the user\'s, peeks at it '
      'and what answered it, and a press goes there', (tester) async {
    await _pump(tester, _Feed(_conversation(30)));
    final strip = tester.getRect(_strip);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final peek = find.descendant(
      of: find.byType(ChatMinimap),
      matching: find.textContaining('问题'),
    );
    expect(peek, findsNothing);

    // Down the minimap, until near one.
    Offset? at;
    for (var y = strip.top + 2; y < strip.bottom; y += 3) {
      // Beside it, not on it: near enough.
      at = Offset(strip.left - 6, y);
      await tester.sendEventToBinding(pointer.hover(at));
      await tester.pump(const Duration(milliseconds: 100));
      if (peek.evaluate().isNotEmpty) break;
    }
    expect(peek, findsOneWidget);
    final shown = tester.widget<Text>(peek);
    final asked = shown.data ?? shown.textSpan!.toPlainText();
    expect(
      find.descendant(
        of: find.byType(ChatMinimap),
        matching: find.textContaining('The column keeps its width'),
      ),
      findsWidgets,
    );

    await tester.sendEventToBinding(pointer.down(at!));
    await tester.sendEventToBinding(pointer.up());
    await tester.pumpAndSettle();
    // The message at the top of the history.
    final bubble = find.byWidgetPredicate(
      (widget) => widget is UserMessageBubble && widget.text == asked,
    );
    expect(bubble, findsWidgets);
    final history = tester.getRect(find.byType(Scrollable).first);
    expect(
      tester.getRect(bubble.first).top - history.top,
      inInclusiveRange(0, 40),
    );

    // Away from the minimap, gone.
    await tester.sendEventToBinding(pointer.hover(history.center));
    await tester.pumpAndSettle();
    expect(peek, findsNothing);
  });

  testWidgets('at the right, it peeks to its left', (tester) async {
    await _pump(tester, _Feed(_conversation(30)), side: ChatMinimapSide.right);
    final strip = tester.getRect(_strip);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    final peek = find.descendant(
      of: find.byType(ChatMinimap),
      matching: find.textContaining('问题'),
    );
    for (var y = strip.top + 2; y < strip.bottom; y += 3) {
      // Beside it, toward the edge: near enough.
      await tester.sendEventToBinding(
        pointer.hover(Offset(strip.right + 6, y)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (peek.evaluate().isNotEmpty) break;
    }
    expect(peek, findsOneWidget);
    await tester.pumpAndSettle();
    final card = tester.getRect(peek);
    expect(card.right, lessThanOrEqualTo(strip.left));
    expect(card.left, greaterThan(0));
  });

  testWidgets('the wheel over it scrolls the history', (tester) async {
    await _pump(tester, _Feed(_conversation(30)));
    final position = _position(tester);
    final before = position.pixels;
    final strip = tester.getRect(_strip);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(strip.center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -300)));
    await tester.pumpAndSettle();
    expect(position.pixels, lessThan(before));
  });

  testWidgets('opening and closing the inline message layer keeps the minimap '
      'mounted under the rail with zero jump', (tester) async {
    const rail = Rect.fromLTWH(900 - 48, 12, 36, 130);
    await _pump(
      tester,
      _Feed(_conversation(30)),
      width: 900,
      maxWidth: 1200,
      side: ChatMinimapSide.right,
      inset: (left: 0, right: 56, rail: rail),
    );
    final beforeState = tester.state(find.byType(ChatMinimap));
    final beforeTrack = _track(tester);
    expect(beforeTrack.top, moreOrLessEquals(rail.bottom + 10));
    expect(beforeTrack.center.dx, moreOrLessEquals(rail.center.dx));

    // Tap a visible user message bubble to open _buildEditorLayer.
    final bubbleText = find
        .descendant(
          of: find.byType(UserMessageBubble),
          matching: find.textContaining('问题 29'),
        )
        .first;
    await tester.tap(bubbleText);
    await tester.pump();
    expect(find.byType(UserMessageViewer), findsOneWidget);
    expect(tester.state(find.byType(ChatMinimap)), same(beforeState));
    expect(_track(tester).top, moreOrLessEquals(beforeTrack.top));
    expect(_track(tester).center.dx, moreOrLessEquals(beforeTrack.center.dx));

    await tester.pumpAndSettle();
    expect(find.byType(UserMessageViewer), findsOneWidget);
    expect(tester.state(find.byType(ChatMinimap)), same(beforeState));
    expect(_track(tester).top, moreOrLessEquals(beforeTrack.top));

    // Close the inline message layer and check the very first frame too.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.state(find.byType(ChatMinimap)), same(beforeState));
    expect(_track(tester).top, moreOrLessEquals(beforeTrack.top));
    expect(_track(tester).center.dx, moreOrLessEquals(beforeTrack.center.dx));
    await tester.pumpAndSettle();
    expect(find.byType(UserMessageViewer), findsNothing);
    expect(tester.state(find.byType(ChatMinimap)), same(beforeState));
    expect(_track(tester).top, moreOrLessEquals(beforeTrack.top));
  });

  testWidgets('switching between long conversations under a rail places the '
      'minimap under the rail on its very first frame', (tester) async {
    const railRect = Rect.fromLTWH(900 - 48, 12, 36, 130);
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ChatMinimap.side.value = ChatMinimapSide.right;
    addTearDown(() => ChatMinimap.side.value = ChatMinimap.defaultSide);

    final rail = ChatRail();
    addTearDown(rail.dispose);
    final feedA = _Feed(_conversation(30));
    final feedB = _Feed(_conversation(30));
    addTearDown(feedA.dispose);
    addTearDown(feedB.dispose);
    final current = ValueNotifier<ChatFeed>(feedA);
    addTearDown(current.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(
                child: ChatColumnInset(
                  right: 56,
                  rail: rail,
                  child: ValueListenableBuilder<ChatFeed>(
                    valueListenable: current,
                    builder: (context, feed, _) => ChatHistoryView(
                      feed: feed,
                      maxContentWidth: 1200,
                      minimap: true,
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 900 - railRect.right,
                top: railRect.top,
                width: railRect.width,
                height: railRect.height,
                child: ChatRailReport(rail: rail, child: const SizedBox()),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_track(tester).top, moreOrLessEquals(railRect.bottom + 10));

    // Visit feedB so both feeds are known long, then switch back to feedA.
    current.value = feedB;
    await tester.pumpAndSettle();
    expect(_track(tester).top, moreOrLessEquals(railRect.bottom + 10));

    current.value = feedA;
    await tester.pump();
    // Very first frame after switching back: already positioned under the rail.
    expect(_track(tester).top, moreOrLessEquals(railRect.bottom + 10));
    expect(_track(tester).center.dx, moreOrLessEquals(railRect.center.dx));
    expect(_opacity(tester), 1);
  });

  testWidgets('peek bookmark toggles marks, localizes labels, ignores pointer '
      'while fading out, and repaints on hue change', (tester) async {
    final items = _conversation(20);
    final markedRows = <int>{};
    final marks = ValueNotifier<int>(0);
    addTearDown(marks.dispose);
    addTearDown(() => MarkedMessageHue.current.value = MarkedMessageHue.split);
    final moved = ChangeNotifier();
    addTearDown(moved.dispose);

    Widget buildApp(Locale locale) => MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 900,
          height: 600,
          child: ChatMinimap(
            rowCount: items.length,
            rowAt: (i) => (
              item: items[i],
              shown: true,
              foldLines: 0,
              gap: i == 0 ? 0 : 12,
            ),
            span: () => (first: 0, firstAt: 0, last: 5, lastAt: 1),
            moved: moved,
            columnIn: (w) => (left: 120, width: 640),
            long: true,
            scrolling: () => false,
            onSeek: (_, _) {},
            onSeekEnd: () {},
            marks: marks,
            marked: (row, _) => markedRows.contains(row),
            onToggleMark: (row, _) {
              if (!markedRows.remove(row)) markedRows.add(row);
              marks.value++;
            },
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildApp(const Locale('en')));
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(400, 300));
    await tester.pump();
    // Move onto the minimap track (around x = 80, y = 40) to open the peek.
    final minimap = tester.getRect(find.byType(ChatMinimap));
    await mouse.moveTo(Offset(minimap.left + 84, minimap.top + 48));
    await tester.pumpAndSettle();

    final markButton = find.byIcon(Icons.bookmark_border_rounded);
    expect(markButton, findsOneWidget);
    expect(find.bySemanticsLabel('Mark for review'), findsOneWidget);

    await tester.tap(markButton);
    await tester.pumpAndSettle();
    expect(markedRows, hasLength(1));
    expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
    expect(find.bySemanticsLabel('Unmark'), findsOneWidget);

    // Changing hue repaints the marked ribbon without throwing.
    MarkedMessageHue.current.value = MarkedMessageHue.complementary;
    await tester.pump();
    expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);

    // Verify zh and vi localizations.
    await tester.pumpWidget(buildApp(const Locale('zh')));
    await tester.pump();
    expect(find.bySemanticsLabel('取消标记'), findsOneWidget);

    await tester.pumpWidget(buildApp(const Locale('vi')));
    await tester.pump();
    expect(find.bySemanticsLabel('Bỏ đánh dấu'), findsOneWidget);

    // Leave the minimap: after the 120ms grace period the peek begins fading
    // out and must ignore pointer events immediately.
    await mouse.moveTo(const Offset(800, 500));
    await tester.pump(const Duration(milliseconds: 140));
    await tester.pump(const Duration(milliseconds: 20));
    final ignore = tester.widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byIcon(Icons.bookmark_rounded),
            matching: find.byType(IgnorePointer),
          )
          .first,
    );
    expect(ignore.ignoring, isTrue);

    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.bookmark_rounded), findsNothing);
    await mouse.removePointer();
  });
}
