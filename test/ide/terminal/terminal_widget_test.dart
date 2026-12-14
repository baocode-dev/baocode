// Tests of the terminal widget: the fit it reports, where the grid sits and
// what it paints, one paint per frame, wheel and trackpad scrolling kept to
// the terminal or passed to the list around it, the scrollbar, focus, the
// grid coordinates for the input controllers and the composition view.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bao_editor/monaco/flutter/wheel_glide.dart';
import 'package:baocode/base/smooth_scroll.dart' show BaoScrollBehavior;
import 'package:baocode/ide/terminal/terminal_render_adapter.dart';
import 'package:baocode/ide/terminal/terminal_render_theme.dart';
import 'package:baocode/ide/terminal/terminal_renderer.dart';
import 'package:baocode/ide/terminal/terminal_widget.dart';
import 'package:bao_xterm/headless/terminal.dart' as headless;

const _fg = Color(0xFFCCCCCC);
const _bg = Color(0xFF191A1B);

// Wheel gestures are app wide: each test's start well after the last's.
var _clock = Duration.zero;
Duration _tick([int ms = 16]) => _clock += Duration(milliseconds: ms);
Duration _newGesture() => _clock += const Duration(seconds: 10);

class _Terminal {
  _Terminal({int cols = 10, int rows = 5}) {
    terminal = headless.Terminal(
      vscodeTerminalOptions(cols: cols, rows: rows)
        ..fontFamily = 'FlutterTest'
        ..fontSize = 10
        ..minimumContrastRatio = 1
        ..showCursorImmediately = true,
    );
    source = TerminalCoreSource(terminal);
  }

  late final headless.Terminal terminal;
  late final TerminalCoreSource source;

  void write(String data) => terminal.writeSync(data);

  void dispose() {
    source.dispose();
    terminal.dispose();
  }
}

Future<ByteData> _capture(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data!;
  }))!;
}

Color _pixel(ByteData data, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return Color.fromARGB(
    data.getUint8(i + 3),
    data.getUint8(i),
    data.getUint8(i + 1),
    data.getUint8(i + 2),
  );
}

void main() {
  testWidgets('reports the fit and draws the grid at the bottom', (
    tester,
  ) async {
    final t = _Terminal(cols: 10, rows: 5);
    addTearDown(t.dispose);
    final fits = <(int, int)>[];
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    t.write('hi');
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: boundary,
          child: SizedBox(
            width: 215,
            height: 104,
            child: TerminalWidget(
              source: t.source,
              controller: controller,
              padding: const EdgeInsets.only(left: 20),
              onResize: (cols, rows) {
                fits.add((cols, rows));
                t.terminal.resize(cols, rows);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 215 - 20 padding - 10 scrollbar: 18 columns; 104: 10 rows.
    expect(fits, [(18, 10)]);
    expect(t.source.cols, 18);
    expect(controller.cellSize, const Size(10, 10));
    // Bottom aligned: the 4 pixels left over are at the top.
    expect(controller.gridOrigin, const Offset(20, 4));
    expect(controller.scrollbarRect, const Rect.fromLTWH(205, 4, 10, 100));

    final data = await _capture(tester, boundary);
    expect(_pixel(data, 215, 25, 9), _fg); // 'h'
    expect(_pixel(data, 215, 35, 9), _fg); // 'i'
    expect(_pixel(data, 215, 10, 9), _bg); // padding: the background
    expect(_pixel(data, 215, 25, 2), _bg);

    // A smaller space: a new fit.
    await tester.pumpWidget(
      Center(
        child: SizedBox(
          width: 100,
          height: 50,
          child: TerminalWidget(
            source: t.source,
            controller: controller,
            onResize: (cols, rows) => fits.add((cols, rows)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(fits.last, (9, 5));
  });

  testWidgets('a size that keeps changing is told once it stops', (
    tester,
  ) async {
    final t = _Terminal(cols: 10, rows: 5);
    addTearDown(t.dispose);
    final fits = <(int, int)>[];
    Future<void> show(double width) => tester.pumpWidget(
      Center(
        child: SizedBox(
          width: width,
          height: 104,
          child: TerminalWidget(
            source: t.source,
            onResize: (cols, rows) => fits.add((cols, rows)),
          ),
        ),
      ),
    );

    // 215 - 10 scrollbar: 20 columns, told at once.
    await show(215);
    await tester.pump();
    expect(fits, [(20, 10)]);

    // A line dragged: each step a width of its own, and none told while
    // it changes, as the shell redraws its prompt at each size it hears.
    for (final width in [205.0, 195.0, 185.0, 175.0]) {
      await show(width);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(fits, [(20, 10)]);

    // Stopped, the last of them.
    await tester.pump(const Duration(milliseconds: 100));
    expect(fits.last, (16, 10));

    // A while after, a single change is the first of another run: told
    // at once.
    await tester.pump(const Duration(seconds: 1));
    await show(215);
    await tester.pump();
    expect(fits.last, (20, 10));
  });

  testWidgets('paints at most once per frame', (tester) async {
    final t = _Terminal();
    addTearDown(t.dispose);
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Center(
        child: SizedBox(
          width: 110,
          height: 50,
          child: TerminalWidget(source: t.source, controller: controller),
        ),
      ),
    );
    final renderer = controller.renderer!;
    final paints = renderer.debugPaints;
    for (var i = 0; i < 20; i++) {
      t.write('x');
    }
    controller.selection = const TerminalSelectionRange(
      start: (x: 0, y: 0),
      end: (x: 3, y: 0),
    );
    await tester.pump();
    expect(renderer.debugPaints, paints + 1);
    await tester.pump();
    expect(renderer.debugPaints, paints + 1);
    expect(renderer.debugRowText(0), 'x' * 10);
  });

  group('wheel', () {
    late _Terminal t;
    late ScrollController list;
    late TerminalRenderController renderController;

    Future<void> pumpInList(WidgetTester tester) async {
      t = _Terminal(cols: 10, rows: 10);
      addTearDown(t.dispose);
      for (var i = 0; i < 30; i++) {
        t.write('line $i\r\n');
      }
      renderController = TerminalRenderController();
      addTearDown(renderController.dispose);
      list = ScrollController(initialScrollOffset: 100);
      addTearDown(list.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ScrollConfiguration(
            behavior: const BaoScrollBehavior(),
            child: ListView(
              controller: list,
              children: [
                const SizedBox(height: 300),
                SizedBox(
                  height: 100,
                  child: TerminalWidget(
                    source: t.source,
                    controller: renderController,
                  ),
                ),
                const SizedBox(height: 1000),
              ],
            ),
          ),
        ),
      );
    }

    // The terminal is at 200..300 in the list's viewport.
    const over = Offset(50, 250);

    testWidgets('scrolls the terminal, not the list around it', (tester) async {
      await pumpInList(tester);
      final buffer = t.terminal.buffer;
      expect(buffer.ydisp, 21);
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(over));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -30), timeStamp: _newGesture()),
      );
      await tester.pump();
      expect(buffer.ydisp, 18);
      expect(renderController.scrollPixelOffset, 0);
      expect(list.offset, 100);
      // Fractions of a line scroll immediately via sub-line pixel offset.
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -4), timeStamp: _tick()),
      );
      expect(buffer.ydisp, 17);
      expect(renderController.scrollPixelOffset, 6);
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -4), timeStamp: _tick()),
      );
      expect(buffer.ydisp, 17);
      expect(renderController.scrollPixelOffset, 2);
      await tester.pumpAndSettle();
    });

    testWidgets('glides discrete mouse wheel notches smoothly', (tester) async {
      await pumpInList(tester);
      final buffer = t.terminal.buffer;
      expect(buffer.ydisp, 21);
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(over));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -40), timeStamp: _newGesture()),
      );
      // A notch (>= 32px) starts a glide rather than jumping all 40px at once.
      expect(buffer.ydisp, 21);
      await tester.pump(const Duration(milliseconds: 17));
      final midTop =
          buffer.ydisp * 10.0 + renderController.scrollPixelOffset;
      expect(midTop, lessThan(210));
      expect(midTop, greaterThan(170));
      await tester.pump(WheelGlide.duration);
      expect(buffer.ydisp, 17);
      expect(renderController.scrollPixelOffset, 0);
      await tester.pumpAndSettle();
    });

    testWidgets('keeps a gesture to the terminal at its end', (tester) async {
      await pumpInList(tester);
      final buffer = t.terminal.buffer;
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(over));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -500), timeStamp: _newGesture()),
      );
      await tester.pump();
      await tester.pump(WheelGlide.duration);
      expect(buffer.ydisp, 0);
      expect(renderController.scrollPixelOffset, 0);
      // The same gesture goes on past the top: the list stays.
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -40), timeStamp: _tick()),
      );
      expect(buffer.ydisp, 0);
      expect(list.offset, 100);
      // A new gesture where the terminal cannot scroll goes to the list,
      // and stays there when the terminal could.
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -40), timeStamp: _newGesture()),
      );
      expect(list.offset, 60);
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, 20), timeStamp: _tick()),
      );
      expect(list.offset, 80);
      expect(buffer.ydisp, 0);
      await tester.pumpAndSettle();
    });

    testWidgets('passes a gesture started elsewhere to the list', (
      tester,
    ) async {
      await pumpInList(tester);
      final buffer = t.terminal.buffer;
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(const Offset(50, 100)));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -20), timeStamp: _newGesture()),
      );
      expect(list.offset, 80);
      await tester.sendEventToBinding(pointer.hover(over));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -20), timeStamp: _tick()),
      );
      expect(list.offset, 60);
      expect(buffer.ydisp, 21);
      await tester.pumpAndSettle();
    });

    testWidgets('takes what the input controller says to scroll', (
      tester,
    ) async {
      final t = _Terminal();
      addTearDown(t.dispose);
      final seen = <Offset>[];
      await tester.pumpWidget(
        Center(
          child: SizedBox(
            width: 110,
            height: 50,
            child: TerminalWidget(
              source: t.source,
              // As mouse reporting: the wheel is the app's.
              capturesWheel: () => true,
              onWheel: (event, position) {
                seen.add(position);
                return 0;
              },
            ),
          ),
        ),
      );
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      final center = tester.getCenter(find.byType(TerminalWidget));
      await tester.sendEventToBinding(pointer.hover(center));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -30), timeStamp: _newGesture()),
      );
      expect(seen, [const Offset(55, 25)]);
      await tester.pumpAndSettle();
    });

    testWidgets('scrolls with a trackpad pan, not the list', (tester) async {
      await pumpInList(tester);
      final buffer = t.terminal.buffer;
      final pointer = TestPointer(2, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(pointer.panZoomStart(over));
      await tester.sendEventToBinding(
        pointer.panZoomUpdate(over, pan: const Offset(0, 30)),
      );
      await tester.sendEventToBinding(
        pointer.panZoomUpdate(over, pan: const Offset(0, 60)),
      );
      await tester.sendEventToBinding(pointer.panZoomEnd());
      await tester.pump();
      expect(buffer.ydisp, 15);
      expect(list.offset, 100);
      await tester.pumpAndSettle();
    });

    testWidgets(
      'flings after a fast trackpad flick and stops on pointer down',
      (tester) async {
        await pumpInList(tester);
        final buffer = t.terminal.buffer;
        final pointer = TestPointer(3, PointerDeviceKind.trackpad);
        var time = _newGesture();
        await tester.sendEventToBinding(
          pointer.panZoomStart(over, timeStamp: time),
        );
        for (var i = 1; i <= 4; i++) {
          time += const Duration(milliseconds: 16);
          await tester.sendEventToBinding(
            pointer.panZoomUpdate(
              over,
              pan: Offset(0, i * 12.0),
              timeStamp: time,
            ),
          );
        }
        time += const Duration(milliseconds: 16);
        await tester.sendEventToBinding(pointer.panZoomEnd(timeStamp: time));
        final atLift =
            buffer.ydisp * 10.0 + renderController.scrollPixelOffset;
        expect(atLift, closeTo(210 - 48, 0.1));

        // Momentum carries scrolling further after fingers lift.
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 32));
        final duringFling =
            buffer.ydisp * 10.0 + renderController.scrollPixelOffset;
        expect(duringFling, lessThan(atLift));

        // Tapping the terminal stops the fling immediately.
        await tester.tapAt(over);
        final afterTap =
            buffer.ydisp * 10.0 + renderController.scrollPixelOffset;
        await tester.pump(const Duration(milliseconds: 100));
        final later =
            buffer.ydisp * 10.0 + renderController.scrollPixelOffset;
        expect(later, afterTap);
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'does not fling when capturesWheel is true (alt screen / mouse mode)',
      (tester) async {
        final t = _Terminal(cols: 10, rows: 10);
        addTearDown(t.dispose);
        for (var i = 0; i < 30; i++) {
          t.write('line $i\r\n');
        }
        final updates = <double>[];
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: ScrollConfiguration(
              behavior: const BaoScrollBehavior(),
              child: Center(
                child: SizedBox(
                  width: 110,
                  height: 100,
                  child: TerminalWidget(
                    source: t.source,
                    capturesWheel: () => true,
                    onPanZoomUpdate: (event, _) {
                      updates.add(event.localPanDelta.dy);
                      return 0;
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        final center = tester.getCenter(find.byType(TerminalWidget));
        final pointer = TestPointer(4, PointerDeviceKind.trackpad);
        var time = _newGesture();
        await tester.sendEventToBinding(
          pointer.panZoomStart(center, timeStamp: time),
        );
        for (var i = 1; i <= 4; i++) {
          time += const Duration(milliseconds: 16);
          await tester.sendEventToBinding(
            pointer.panZoomUpdate(
              center,
              pan: Offset(0, i * 15.0),
              timeStamp: time,
            ),
          );
        }
        time += const Duration(milliseconds: 16);
        await tester.sendEventToBinding(pointer.panZoomEnd(timeStamp: time));
        await tester.pump(const Duration(milliseconds: 100));
        expect(updates.length, 4);
        expect(t.terminal.buffer.ydisp, 21);
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  testWidgets('paints sub-line scroll offset clipped to the grid', (
    tester,
  ) async {
    final t = _Terminal(cols: 10, rows: 4);
    addTearDown(t.dispose);
    // 6 lines: lines 0..5 -> ybase = 2, initially showing lines 2..5.
    t.write('AAAAAAAAAA\r\nBBBBBBBBBB\r\nCCCCCCCCCC\r\nDDDDDDDDDD\r\nEEEEEEEEEE\r\nFFFFFFFFFF');
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: boundary,
          child: SizedBox(
            width: 110,
            height: 56,
            child: TerminalWidget(
              source: t.source,
              controller: controller,
              padding: const EdgeInsets.symmetric(vertical: 8),
              alignBottom: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Scroll up 4px from bottom (scrollTop: 20 -> 16, ydisp: 2 -> 1, subOffset: 6).
    final pointer = TestPointer(5, PointerDeviceKind.trackpad);
    final center = tester.getCenter(find.byType(TerminalWidget));
    await tester.sendEventToBinding(pointer.panZoomStart(center));
    await tester.sendEventToBinding(
      pointer.panZoomUpdate(center, pan: const Offset(0, 4)),
    );
    await tester.sendEventToBinding(pointer.panZoomEnd());
    await tester.pump();

    expect(t.terminal.buffer.ydisp, 1);
    expect(controller.scrollPixelOffset, 6);
    // Hit-testing accounts for the 6px sub-line offset:
    // dy = 2 is inside row 0 (ydisp=1, visible y=0..4),
    // dy = 5 is inside row 1 (ydisp+1=2, visible y=4..14).
    expect(controller.getCoords(const Offset(5, 2)), (col: 1, row: 1));
    expect(controller.getCoords(const Offset(5, 5)), (col: 1, row: 2));
    // dy = 38 is inside the partially revealed 5th row (row index 4 -> ydisp+4=5).
    expect(controller.getMouseReportCoords(const Offset(5, 38))?.row, 4);

    // Top padding (y=0..7) must remain clean background (clipped at gridTop=8).
    final data = await _capture(tester, boundary);
    for (var y = 0; y < 8; y++) {
      expect(_pixel(data, 110, 5, y), _bg, reason: 'top padding y=$y');
    }
    // Bottom padding (y=48..55) must remain clean background (clipped at gridBottom=48).
    for (var y = 48; y < 56; y++) {
      expect(_pixel(data, 110, 5, y), _bg, reason: 'bottom padding y=$y');
    }
    // Row 4 (partially revealed at y=44..47) is drawn inside the grid.
    expect(_pixel(data, 110, 5, 46), _fg);
    await tester.pumpAndSettle();
  });

  testWidgets('scrolls with the scrollbar', (tester) async {
    final t = _Terminal(cols: 10, rows: 10);
    addTearDown(t.dispose);
    for (var i = 0; i < 30; i++) {
      t.write('line $i\r\n');
    }
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 110,
          height: 100,
          child: TerminalWidget(source: t.source, controller: controller),
        ),
      ),
    );
    final buffer = t.terminal.buffer;
    expect(controller.scrollbarRect, const Rect.fromLTWH(100, 0, 10, 100));
    // 31 lines, 10 shown: the slider is 32 high, at the bottom.
    final gesture = await tester.startGesture(const Offset(105, 10));
    // A click on the track centers the slider there.
    expect(buffer.ydisp, 0);
    // Then drags it: 34 pixels of the 68 it moves in are 105 of the 210
    // pixels there are to scroll, 10.5 lines (row 10 + 5px sub-line offset).
    await gesture.moveBy(const Offset(0, 34));
    expect(buffer.ydisp, 10);
    expect(controller.scrollPixelOffset, 5);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('follows the focus and focuses on a pointer down', (
    tester,
  ) async {
    final t = _Terminal();
    addTearDown(t.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    final downs = <Offset>[];
    await tester.pumpWidget(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 130,
          height: 50,
          child: Focus(
            focusNode: focusNode,
            child: TerminalWidget(
              source: t.source,
              controller: controller,
              focusNode: focusNode,
              padding: const EdgeInsets.only(left: 10),
              alignBottom: false,
              onPointerDown: (event, position) => downs.add(position),
            ),
          ),
        ),
      ),
    );
    expect(controller.renderer!.isFocused, isFalse);
    await tester.tapAt(const Offset(35, 12));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(controller.renderer!.isFocused, isTrue);
    expect(downs, [const Offset(25, 12)]);
    expect(controller.getCoords(downs.single), (col: 3, row: 2));
    expect(controller.getCoords(downs.single, isSelection: true), (
      col: 3,
      row: 2,
    ));
    expect(controller.getCoords(const Offset(1000, -5), isSelection: true), (
      col: 11,
      row: 1,
    ));
    expect(controller.getMouseReportCoords(const Offset(25, 12)), (
      col: 2,
      row: 1,
      x: 25,
      y: 12,
    ));
    focusNode.unfocus();
    await tester.pump();
    expect(controller.renderer!.isFocused, isFalse);
  });

  testWidgets('shows the composition at the cursor', (tester) async {
    final t = _Terminal();
    addTearDown(t.dispose);
    final controller = TerminalRenderController();
    addTearDown(controller.dispose);
    t.write('ab');
    await tester.pumpWidget(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 110,
          height: 50,
          child: TerminalWidget(source: t.source, controller: controller),
        ),
      ),
    );
    expect(find.text('にほん'), findsNothing);
    expect(controller.cursorRect, const Rect.fromLTWH(20, 0, 10, 10));
    controller.composition = 'にほん';
    await tester.pump();
    expect(find.text('にほん'), findsOneWidget);
    expect(tester.getTopLeft(find.text('にほん')), const Offset(20, 0));
    controller.composition = null;
    await tester.pump();
    expect(find.text('にほん'), findsNothing);
  });
}
