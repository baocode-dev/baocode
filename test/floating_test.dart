import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/composer/suggestion_menu.dart';
import 'package:baocode/chat/floating/floating_layer.dart';
import 'package:baocode/chat/floating/floating_placement.dart';
import 'package:baocode/chat/floating/hover_tooltip.dart';
import 'package:baocode/chat/floating/floating_registry.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/theme/app_theme.dart' show AppMetrics;

import 'composer_test.dart' show pumpScreen, settleAnimations, typeText;

void main() {
  tearDown(FloatingRegistry.reset);

  // #198: the window drags itself by the header Windows draws, so nothing
  // floating over it could be clicked.
  testWidgets('bounds keep below the window\'s own header on Windows', (
    tester,
  ) async {
    final bounds = FloatingLayer.boundsIn(const Size(400, 300));
    expect(bounds, Rect.fromLTRB(8, AppMetrics.headerHeight, 392, 292));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  test('bounds keep an inset from the window\'s edges elsewhere', () {
    expect(
      FloatingLayer.boundsIn(const Size(400, 300)),
      const Rect.fromLTRB(8, 8, 392, 292),
    );
  });

  group('computeFloatingPosition', () {
    const bounds = Rect.fromLTWH(0, 0, 400, 300);
    const size = Size(120, 80);
    const topStart = (side: FloatingSide.top, align: FloatingAlign.start);

    test('goes on the preferred side when it fits', () {
      final position = computeFloatingPosition(
        anchor: const Rect.fromLTWH(50, 150, 60, 20),
        size: size,
        bounds: bounds,
        placement: topStart,
      );
      expect(position.offset, const Offset(50, 150 - 6 - 80));
      expect(position.placement, topStart);
    });

    test('flips to the other side when it does not', () {
      final position = computeFloatingPosition(
        anchor: const Rect.fromLTWH(50, 20, 60, 20),
        size: size,
        bounds: bounds,
        placement: topStart,
      );
      expect(position.placement.side, FloatingSide.bottom);
      expect(position.offset, const Offset(50, 46));
    });

    test('shifts along the side to stay inside', () {
      final position = computeFloatingPosition(
        anchor: const Rect.fromLTWH(350, 150, 40, 20),
        size: size,
        bounds: bounds,
        placement: topStart,
      );
      expect(position.offset.dx, 400 - 120);
    });

    test('stays inside even when neither side fits', () {
      final position = computeFloatingPosition(
        anchor: const Rect.fromLTWH(50, 120, 60, 40),
        size: const Size(120, 200),
        bounds: bounds,
        placement: topStart,
      );
      final rect = position.offset & const Size(120, 200);
      expect(bounds.contains(rect.topLeft), isTrue);
      expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
    });

    test('reports an anchor scrolled out of its clip as hidden', () {
      const clip = Rect.fromLTWH(0, 40, 400, 200);
      expect(isAnchorHidden(const Rect.fromLTWH(0, 10, 50, 20), clip), isTrue);
      expect(isAnchorHidden(const Rect.fromLTWH(0, 30, 50, 20), clip), isFalse);
      expect(isAnchorHidden(const Rect.fromLTWH(0, 10, 50, 20), null), isFalse);
    });

    test('caps the extent to the larger side', () {
      expect(
        availableExtent(
          anchor: const Rect.fromLTWH(0, 100, 10, 20),
          bounds: bounds,
          side: FloatingSide.top,
        ),
        300 - 120 - 6,
      );
    });
  });

  /// The model picker of the message being edited.
  Finder historyPicker() => find
      .descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byType(ComposerPicker),
      )
      .at(2);

  Future<void> openEditorAtTop(WidgetTester tester) async {
    await tester.ensureVisible(
      find.descendant(
        of: find.byType(SuperListView),
        matching: find.textContaining(
          '第 2 轮',
          findRichText: true,
          skipOffstage: false,
        ),
        skipOffstage: false,
      ),
    );
    await tester.pump();
    // Scrolled just past, the message's copy stuck to the top covers it;
    // a click there edits it all the same.
    await tester.tap(
      find.ancestor(
        of: find.descendant(
          of: find.byType(SuperListView),
          matching: find.textContaining('第 2 轮', findRichText: true),
        ),
        matching: find.byType(UserMessageBubble),
      ),
      warnIfMissed: false,
    );
    await tester.pump();
    await tester.pump();
    // The editor opens over a moment.
    await tester.pump(const Duration(milliseconds: 300));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ChatHistoryView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
  }

  testWidgets('a menu with no room above opens below, inside the window', (
    tester,
  ) async {
    await pumpScreen(tester);
    await openEditorAtTop(tester);
    final pill = tester.getRect(historyPicker());
    await tester.tapAt(pill.center);
    await settleAnimations(tester);

    final menu = Rect.fromPoints(
      tester.getTopLeft(find.text('Opus 5.5').last),
      tester.getBottomRight(find.text('Haiku 4.5')),
    );
    final window =
        Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(menu.top, greaterThan(pill.bottom));
    expect(window.deflate(8).contains(menu.topLeft), isTrue);
    expect(menu.bottom, lessThanOrEqualTo(window.bottom - 8));
  });

  testWidgets('one popover at a time', (tester) async {
    await pumpScreen(tester);
    await settleAnimations(tester);
    final mode = find.byType(ComposerPicker).at(0);
    final model = find.byType(ComposerPicker).at(2);

    // A picker closes the suggestion menu.
    await typeText(tester, '/');
    expect(find.byType(SuggestionMenu), findsOneWidget);
    await tester.tapAt(tester.getCenter(mode));
    await settleAnimations(tester);
    expect(find.byType(SuggestionMenu), findsNothing);
    expect(find.text('Plan, edit and run code'), findsOneWidget);

    // The other picker closes the first.
    await tester.tapAt(tester.getCenter(model));
    await settleAnimations(tester);
    expect(find.text('Plan, edit and run code'), findsNothing);
    expect(find.text('Haiku 4.5'), findsOneWidget);
  });

  testWidgets('menu keys stay in the menu', (tester) async {
    final session = await pumpScreen(tester);
    await settleAnimations(tester);
    await typeText(tester, 'draft');
    final count = session.itemCount;

    // Enter picks the option; the draft is not sent.
    await tester.tapAt(tester.getCenter(find.byType(ComposerPicker).at(2)));
    await settleAnimations(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleAnimations(tester);
    expect(find.text('Haiku 4.5'), findsNothing);
    expect(session.itemCount, count);
    expect(
      find.descendant(
        of: find.byType(ComposerPicker).at(2),
        matching: find.text('Opus 5.5 · High'),
      ),
      findsOneWidget,
    );

    // Esc closes a menu in a message being edited, not the editor.
    await openEditorAtTop(tester);
    await tester.tapAt(tester.getCenter(historyPicker()));
    await settleAnimations(tester);
    expect(find.text('Haiku 4.5'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleAnimations(tester);
    expect(find.text('Haiku 4.5'), findsNothing);
    expect(historyPicker(), findsOneWidget);
  });

  testWidgets('a menu hides while its anchor is out of view', (tester) async {
    await pumpScreen(tester);
    await tester.ensureVisible(
      find.descendant(
        of: find.byType(SuperListView),
        matching: find.textContaining(
          '第 2 轮',
          findRichText: true,
          skipOffstage: false,
        ),
        skipOffstage: false,
      ),
    );
    await tester.pump();
    // Scrolled just past, the message's copy stuck to the top covers it;
    // a click there edits it all the same.
    await tester.tap(
      find.ancestor(
        of: find.descendant(
          of: find.byType(SuperListView),
          matching: find.textContaining('第 2 轮', findRichText: true),
        ),
        matching: find.byType(UserMessageBubble),
      ),
      warnIfMissed: false,
    );
    await tester.pump();
    await tester.pump();
    // The editor opens over a moment.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tapAt(tester.getCenter(historyPicker()));
    await settleAnimations(tester);
    expect(find.text('Haiku 4.5'), findsOneWidget);

    // Scroll back so the message (and its editor) is below the list.
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ChatHistoryView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    final start = position.pixels;
    position.jumpTo(start - 1000);
    await tester.pump();
    await tester.pump();
    // Out of sight, then out of the overlay after the frame (its semantics
    // left as they were while the anchor's go).
    await tester.pump();
    expect(find.text('Haiku 4.5'), findsNothing);

    // Still open: back in view, back on screen.
    position.jumpTo(start);
    await tester.pump();
    await tester.pump();
    expect(find.text('Haiku 4.5'), findsOneWidget);
  });

  group('tooltip', () {
    late TestGesture mouse;
    // File reads show their whole path on hover.
    Finder reads({bool skipOffstage = true}) => find.byWidgetPredicate(
      (widget) => widget is ToolCallRow && widget.kind == ToolKind.read,
      skipOffstage: skipOffstage,
    );
    // Its text: the row runs the width of the column.
    Finder read() => find
        .descendant(of: reads().last, matching: find.byType(RichText))
        .first;
    final readTip = find.text('lib/main.dart');

    Future<void> hover(WidgetTester tester, Offset at) async {
      await mouse.moveTo(at);
      await tester.pump();
    }

    Future<void> setUpScreen(WidgetTester tester) async {
      await pumpScreen(tester);
      // The last turn's read is folded with its thought and search: open it,
      // clear of the turn's message stuck at the top.
      final fold = find.byType(StepsFoldLine, skipOffstage: false).last;
      await Scrollable.ensureVisible(tester.element(fold), alignment: 0.5);
      await tester.pump();
      await tester.tap(fold);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Mid-view: the top is under the turn's message, stuck there.
      await Scrollable.ensureVisible(
        tester.element(reads(skipOffstage: false).last),
        alignment: 0.5,
      );
      await tester.pump();
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
    }

    testWidgets('shows after a delay and stays while hovered', (tester) async {
      await setUpScreen(tester);
      await hover(tester, tester.getCenter(read()));
      await tester.pump(const Duration(milliseconds: 300));
      expect(readTip, findsNothing);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(readTip, findsOneWidget);
      expect(find.text('Lines 1–562'), findsOneWidget);

      // Leaving hides it after a moment, unless the pointer reaches it.
      await hover(tester, tester.getCenter(readTip));
      await tester.pump(const Duration(seconds: 1));
      expect(readTip, findsOneWidget);
      await hover(tester, const Offset(5, 5));
      await tester.pump(const Duration(milliseconds: 100));
      expect(readTip, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      await settleAnimations(tester);
      expect(readTip, findsNothing);
    });

    testWidgets('wheel over selectable tooltip scrolls its source list', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: controller,
              children: [
                const SizedBox(height: 100),
                Align(
                  alignment: Alignment.centerLeft,
                  child: HoverTooltip(
                    content: (_) => const Text('Full path in the tooltip'),
                    child: const SizedBox(
                      width: 200,
                      height: 32,
                      child: Text('path'),
                    ),
                  ),
                ),
                for (var i = 0; i < 40; i++)
                  SizedBox(height: 32, child: Text('$i')),
              ],
            ),
          ),
        ),
      );
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await hover(tester, tester.getCenter(find.text('path')));
      await tester.pump(const Duration(milliseconds: 600));
      final tip = find.text('Full path in the tooltip');
      expect(tip, findsOneWidget);
      expect(
        find.ancestor(of: tip, matching: find.byType(SelectionArea)),
        findsOneWidget,
      );
      final at = tester.getCenter(tip);
      await hover(tester, at);
      await tester.pump(const Duration(seconds: 1));
      expect(tip, findsOneWidget);

      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 120)),
      );
      await tester.pump();
      expect(controller.offset, greaterThan(0));
    });

    testWidgets(
      'trackpad pan over selectable tooltip scrolls its source list',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                controller: controller,
                children: [
                  const SizedBox(height: 120),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: HoverTooltip(
                      content: (_) => const Text('Trackpad tooltip'),
                      child: const SizedBox(
                        width: 200,
                        height: 32,
                        child: Text('anchor'),
                      ),
                    ),
                  ),
                  for (var i = 0; i < 40; i++)
                    SizedBox(height: 32, child: Text('$i')),
                ],
              ),
            ),
          ),
        );
        mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await hover(tester, tester.getCenter(find.text('anchor')));
        await tester.pump(const Duration(milliseconds: 600));
        final at = tester.getCenter(find.text('Trackpad tooltip'));
        await hover(tester, at);
        final trackpad = TestPointer(7, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(trackpad.panZoomStart(at));
        for (var i = 1; i <= 3; i++) {
          await tester.sendEventToBinding(
            trackpad.panZoomUpdate(at, pan: Offset(0, -16.0 * i)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.sendEventToBinding(trackpad.panZoomEnd());
        expect(controller.offset, greaterThan(0));
      },
    );

    testWidgets('horizontal wheel over tooltip scrolls its source', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const SizedBox(width: 120),
                  HoverTooltip(
                    content: (_) => const Text('Horizontal tooltip'),
                    child: const SizedBox(
                      width: 100,
                      height: 32,
                      child: Text('anchor'),
                    ),
                  ),
                  const SizedBox(width: 1200),
                ],
              ),
            ),
          ),
        ),
      );
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await hover(tester, tester.getCenter(find.text('anchor')));
      await tester.pump(const Duration(milliseconds: 600));
      final tip = find.text('Horizontal tooltip');
      final at = tester.getCenter(tip);
      await hover(tester, at);
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(80, 0)),
      );
      await tester.pump();
      expect(controller.offset, greaterThan(0));
    });

    testWidgets('tooltip content scrolls before its source list', (
      tester,
    ) async {
      final outer = ScrollController();
      final inner = ScrollController();
      addTearDown(outer.dispose);
      addTearDown(inner.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: outer,
              children: [
                const SizedBox(height: 150),
                Align(
                  alignment: Alignment.centerLeft,
                  child: HoverTooltip(
                    content: (_) => SizedBox(
                      width: 180,
                      height: 80,
                      child: ListView(
                        controller: inner,
                        children: [
                          for (var i = 0; i < 20; i++)
                            SizedBox(height: 25, child: Text('tip line $i')),
                        ],
                      ),
                    ),
                    child: const SizedBox(
                      width: 180,
                      height: 32,
                      child: Text('anchor'),
                    ),
                  ),
                ),
                for (var i = 0; i < 40; i++)
                  SizedBox(height: 32, child: Text('$i')),
              ],
            ),
          ),
        ),
      );
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await hover(tester, tester.getCenter(find.text('anchor')));
      await tester.pump(const Duration(milliseconds: 600));
      final at = tester.getCenter(find.text('tip line 0'));
      await hover(tester, at);
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 50)),
      );
      await tester.pump();
      expect(inner.offset, greaterThan(0));
      expect(outer.offset, 0);
      inner.jumpTo(inner.position.maxScrollExtent);
      await tester.pump();
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 50)),
      );
      await tester.pump();
      expect(outer.offset, greaterThan(0));
    });

    testWidgets('moves along a row of items without delay, one at a time', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final name in ['first', 'second'])
                    HoverTooltip(
                      content: (_) => Text('$name tip'),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(name),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await hover(tester, tester.getCenter(find.text('first')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('first tip'), findsOneWidget);
      await hover(tester, tester.getCenter(find.text('second')));
      await tester.pump();
      expect(find.text('second tip'), findsOneWidget);
      await settleAnimations(tester);
      expect(find.text('first tip'), findsNothing);
    });

    testWidgets('hides at once when its row scrolls out of view', (
      tester,
    ) async {
      await setUpScreen(tester);
      await hover(tester, tester.getCenter(read()));
      await tester.pump(const Duration(milliseconds: 600));
      expect(readTip, findsOneWidget);
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ChatHistoryView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      // Pointer off the rows, then the row just out of view, below.
      final list = tester.getRect(find.byType(ChatHistoryView));
      final row = tester.getRect(read());
      await hover(tester, const Offset(5, 5));
      position.jumpTo(position.pixels - (list.bottom - row.top) - 40);
      await tester.pump();
      await tester.pump();
      expect(reads(skipOffstage: false), findsWidgets);
      expect(readTip, findsNothing);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a press closes it, and none shows over a popover', (
      tester,
    ) async {
      await setUpScreen(tester);
      await hover(tester, tester.getCenter(read()));
      await tester.pump(const Duration(milliseconds: 600));
      expect(readTip, findsOneWidget);
      await mouse.down(tester.getCenter(read()));
      await mouse.up();
      await settleAnimations(tester);
      expect(readTip, findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(readTip, findsNothing);

      // With a menu open, hovering shows nothing.
      await hover(tester, tester.getCenter(find.byType(ComposerPicker).at(0)));
      await mouse.down(tester.getCenter(find.byType(ComposerPicker).at(0)));
      await mouse.up();
      await settleAnimations(tester);
      await hover(tester, tester.getCenter(read()));
      await tester.pump(const Duration(seconds: 1));
      expect(readTip, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleAnimations(tester);
    });
  });

  group('offstage and muted ticker dismissal (#1652)', () {
    testWidgets(
      'closing a FloatingLayer while TickerMode is disabled clears it at once',
      (tester) async {
        Future<void> pumpLayer({
          required bool visible,
          required bool tickerEnabled,
        }) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TickerMode(
                enabled: tickerEnabled,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: FloatingLayer(
                    visible: visible,
                    builder: (_) => const SizedBox(
                      width: 120,
                      height: 60,
                      child: Text('Ghost menu'),
                    ),
                    child: const SizedBox(
                      width: 80,
                      height: 24,
                      child: Text('Anchor'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await pumpLayer(visible: true, tickerEnabled: true);
        await tester.pump();
        expect(find.text('Ghost menu'), findsOneWidget);

        // Switching tabs disables TickerMode while the popover closes.
        await pumpLayer(visible: false, tickerEnabled: false);
        await tester.pump();
        expect(find.text('Ghost menu'), findsNothing);
      },
    );

    testWidgets(
      'FloatingLayer hides its overlay when an ancestor becomes Offstage',
      (tester) async {
        Future<void> pumpTab({required bool offstage}) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Offstage(
                    offstage: offstage,
                    child: TickerMode(
                      enabled: !offstage,
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: FloatingLayer(
                          visible: true,
                          builder: (_) => const SizedBox(
                            width: 120,
                            height: 60,
                            child: Text('Tab A menu'),
                          ),
                          child: const SizedBox(
                            width: 80,
                            height: 24,
                            child: Text('Tab A anchor'),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (offstage) const Center(child: Text('Tab B')),
                ],
              ),
            ),
          ),
        );

        await pumpTab(offstage: false);
        await tester.pump();
        expect(find.text('Tab A menu'), findsOneWidget);

        await pumpTab(offstage: true);
        await tester.pump();
        await tester.pump();
        expect(find.text('Tab B'), findsOneWidget);
        expect(find.text('Tab A menu'), findsNothing);
      },
    );
  });
}
