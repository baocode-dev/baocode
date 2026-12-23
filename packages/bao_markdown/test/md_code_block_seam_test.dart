import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _whiteBg = Color(0xFFFFFFFF);
const _codeBg = Color(0xFFE8E8E5);
const _codeBorder = Color(0xFF90908C);
const _quoteBar = Color(0x55808080);

MarkdownEditorStyle _style({
  Color background = _codeBg,
  Color border = _codeBorder,
  Color quoteBar = _quoteBar,
}) => MarkdownEditorStyle(
  text: const TextStyle(fontSize: 14, height: 1.65, color: Color(0xFF222222)),
  codeBlock: const TextStyle(
    fontSize: 12.5,
    height: 1.5,
    color: Color(0xFF222222),
  ),
  codeBlockBackground: background,
  codeBlockBorder: border,
  quoteBar: quoteBar,
);

Future<({Uint8List bytes, int width, int height})> _capture(
  WidgetTester tester,
  GlobalKey boundaryKey, {
  double pixelRatio = 1.0,
}) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(
    () => boundary.toImage(pixelRatio: pixelRatio),
  );
  final data = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  final result = (
    bytes: data!.buffer.asUint8List(),
    width: image!.width,
    height: image.height,
  );
  image.dispose();
  return result;
}

bool _closeColor(
  Uint8List bytes,
  int w,
  int x,
  int y,
  Color expected, [
  int tol = 2,
]) {
  final i = (y * w + x) * 4;
  return (bytes[i] - (expected.r * 255).round()).abs() <= tol &&
      (bytes[i + 1] - (expected.g * 255).round()).abs() <= tol &&
      (bytes[i + 2] - (expected.b * 255).round()).abs() <= tol;
}

List<(int y, int r, int g, int b)> _scanColumnUniformity(
  Uint8List bytes,
  int w,
  int h, {
  required int x,
  required Color expected,
  int margin = 3,
  int tolerance = 2,
}) {
  var first = -1;
  var last = -1;
  for (var y = 0; y < h; y++) {
    if (_closeColor(bytes, w, x, y, expected, tolerance)) {
      if (first < 0) first = y;
      last = y;
    }
  }
  expect(
    first,
    greaterThanOrEqualTo(0),
    reason: 'expected region not found at x=$x',
  );
  expect(
    last - first,
    greaterThan(40),
    reason: 'expected region too short at x=$x',
  );

  final defects = <(int, int, int, int)>[];
  for (var y = first + margin; y <= last - margin; y++) {
    if (!_closeColor(bytes, w, x, y, expected, tolerance)) {
      final i = (y * w + x) * 4;
      defects.add((y, bytes[i], bytes[i + 1], bytes[i + 2]));
    }
  }
  return defects;
}

void main() {
  testWidgets(
    'opaque code block fill and side borders have no horizontal seams across scales and fractional scroll offsets',
    (tester) async {
      final buffer = StringBuffer('\n```\n');
      for (var i = 0; i < 40; i++) {
        buffer.writeln(i % 7 == 0 ? 'line $i' : '');
      }
      buffer.writeln('```');
      final controller = MarkdownController(text: buffer.toString());
      final scroll = ScrollController();
      addTearDown(() {
        controller.dispose();
        scroll.dispose();
      });

      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: _whiteBg,
                child: SizedBox(
                  width: 400,
                  height: 400,
                  child: MarkdownEditor(
                    controller: controller,
                    scrollController: scroll,
                    style: _style(),
                    padding: const EdgeInsets.all(16),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      for (final offset in [0.0, 10.3, 25.5, 41.73, 180.4]) {
        scroll.jumpTo(offset);
        await tester.pump();
        for (final dpr in [1.0, 1.5, 2.0, 2.14]) {
          final frame = await _capture(tester, boundaryKey, pixelRatio: dpr);
          // Interior column away from left-aligned text.
          final interiorX = (frame.width * 0.75).round();
          final seams = _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: interiorX,
            expected: _codeBg,
          );
          expect(
            seams,
            isEmpty,
            reason:
                'White seams at scroll=$offset, dpr=$dpr: ${seams.take(10).toList()}',
          );

          // Left 1px vertical border (padding.left = 16, inset = 0.5 -> x = 16.5).
          final borderX = (16.5 * dpr).floor();
          final borderDefects = _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: borderX,
            expected: _codeBorder,
            margin: (10 * dpr).ceil(),
            tolerance: 12,
          );
          expect(
            borderDefects,
            isEmpty,
            reason:
                'Border gaps at scroll=$offset, dpr=$dpr: ${borderDefects.take(10).toList()}',
          );
        }
      }
    },
  );

  testWidgets(
    'semi-transparent code block has neither white seams nor dark double-blended overlap lines',
    (tester) async {
      const darkCanvas = Color(0xFF1E1F29);
      const translucentCodeBg = Color(0xC7090B10);
      const translucentBorder = Color(0x12FFFFFF);
      final expectedComposite = Color.alphaBlend(translucentCodeBg, darkCanvas);

      final buffer = StringBuffer('```\n');
      for (var i = 0; i < 25; i++) {
        buffer.writeln('');
      }
      buffer.writeln('```');
      final controller = MarkdownController(text: buffer.toString());
      final scroll = ScrollController();
      addTearDown(() {
        controller.dispose();
        scroll.dispose();
      });

      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: darkCanvas,
                child: SizedBox(
                  width: 400,
                  height: 360,
                  child: MarkdownEditor(
                    controller: controller,
                    scrollController: scroll,
                    style: _style(
                      background: translucentCodeBg,
                      border: translucentBorder,
                    ),
                    padding: const EdgeInsets.all(16),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      for (final offset in [0.0, 13.7, 55.25]) {
        scroll.jumpTo(offset);
        await tester.pump();
        for (final dpr in [1.0, 1.5, 2.0, 2.14]) {
          final frame = await _capture(tester, boundaryKey, pixelRatio: dpr);
          final seams = _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: (frame.width * 0.75).round(),
            expected: expectedComposite,
          );
          expect(
            seams,
            isEmpty,
            reason:
                'Translucent seam/overlap at scroll=$offset, dpr=$dpr: ${seams.take(10).toList()}',
          );
        }
      }
    },
  );

  testWidgets('adjacent fenced code blocks stay visually separated', (
    tester,
  ) async {
    const source = '```\nfirst\n\n```\n```\nsecond\n\n```';
    final controller = MarkdownController(text: source);
    addTearDown(controller.dispose);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundaryKey,
            child: ColoredBox(
              color: _whiteBg,
              child: SizedBox(
                width: 400,
                height: 300,
                child: MarkdownEditor(
                  controller: controller,
                  style: _style(),
                  padding: const EdgeInsets.all(16),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final frame = await _capture(tester, boundaryKey, pixelRatio: 1.0);
    final x = (frame.width * 0.75).round();
    var segments = 0;
    var inCode = false;
    for (var y = 0; y < frame.height; y++) {
      final matches = _closeColor(frame.bytes, frame.width, x, y, _codeBg);
      if (matches && !inCode) segments++;
      inCode = matches;
    }
    expect(segments, 2);
  });

  testWidgets(
    'nested blockquote bars and list-indented code blocks paint continuously without seams',
    (tester) async {
      final buffer = StringBuffer();
      for (var i = 0; i < 4; i++) {
        buffer.writeln('> outer $i');
      }
      for (var i = 0; i < 4; i++) {
        buffer.writeln('> > inner $i');
      }
      for (var i = 0; i < 3; i++) {
        buffer.writeln('> outer tail $i');
      }
      buffer.writeln('');
      buffer.writeln('- list item');
      buffer.writeln('  ```');
      for (var i = 0; i < 6; i++) {
        buffer.writeln('  ');
      }
      buffer.writeln('  ```');
      final controller = MarkdownController(text: buffer.toString());
      addTearDown(controller.dispose);

      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: _whiteBg,
                child: SizedBox(
                  width: 400,
                  height: 460,
                  child: MarkdownEditor(
                    controller: controller,
                    style: _style(),
                    padding: const EdgeInsets.all(16),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final expectedQuote = Color.alphaBlend(_quoteBar, _whiteBg);
      for (final dpr in [1.5, 2.0]) {
        final frame = await _capture(tester, boundaryKey, pixelRatio: dpr);
        // Outer quote bar: padding 16, width 3 -> center at 17.5.
        final outerBarX = (17.5 * dpr).round();
        expect(
          _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: outerBarX,
            expected: expectedQuote,
            margin: 2,
          ),
          isEmpty,
          reason: 'Outer quote bar seams at dpr=$dpr',
        );

        // Inner quote bar: step = 3 + 12 = 15 -> center at 32.5.
        final innerBarX = (32.5 * dpr).round();
        expect(
          _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: innerBarX,
            expected: expectedQuote,
            margin: 2,
          ),
          isEmpty,
          reason: 'Inner quote bar seams at dpr=$dpr',
        );

        // List-indented code block should not paint at padding left (x = 20),
        // and should be seamless in its interior.
        final unindentedX = (20 * dpr).round();
        for (var y = 0; y < frame.height; y++) {
          expect(
            _closeColor(frame.bytes, frame.width, unindentedX, y, _codeBg),
            isFalse,
            reason: 'List-indented code block leaked into list margin at y=$y',
          );
        }
        expect(
          _scanColumnUniformity(
            frame.bytes,
            frame.width,
            frame.height,
            x: (frame.width * 0.75).round(),
            expected: _codeBg,
          ),
          isEmpty,
          reason: 'List-indented code block seams at dpr=$dpr',
        );
      }
    },
  );

  testWidgets('editing plain text into a code block repaints the box', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'plain\nline 2\nline 3');
    addTearDown(controller.dispose);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundaryKey,
            child: ColoredBox(
              color: _whiteBg,
              child: SizedBox(
                width: 400,
                height: 240,
                child: MarkdownEditor(
                  controller: controller,
                  style: _style(),
                  padding: const EdgeInsets.all(16),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    var frame = await _capture(tester, boundaryKey, pixelRatio: 1.0);
    final x = (frame.width * 0.75).round();
    bool hasCodeBg(Uint8List bytes, int w, int h) {
      for (var y = 0; y < h; y++) {
        if (_closeColor(bytes, w, x, y, _codeBg)) return true;
      }
      return false;
    }

    expect(hasCodeBg(frame.bytes, frame.width, frame.height), isFalse);

    controller.replace(0, controller.length, '```\nline 1\nline 2\n```');
    await tester.pump();

    frame = await _capture(tester, boundaryKey, pixelRatio: 1.0);
    expect(hasCodeBg(frame.bytes, frame.width, frame.height), isTrue);
  });

  testWidgets('multi-line reveal pulse paints seamlessly without seams', (
    tester,
  ) async {
    const pulseColor = Color(0x403B82F6);
    final buffer = StringBuffer();
    for (var i = 0; i < 12; i++) {
      buffer.writeln('');
    }
    final controller = MarkdownController(text: buffer.toString());
    final editorKey = GlobalKey<MarkdownEditorState>();
    addTearDown(controller.dispose);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundaryKey,
            child: ColoredBox(
              color: _whiteBg,
              child: SizedBox(
                width: 400,
                height: 360,
                child: MarkdownEditor(
                  key: editorKey,
                  controller: controller,
                  style: _style().copyWith(codeBackground: pulseColor),
                  padding: const EdgeInsets.all(16),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    editorKey.currentState!.revealRange(2, 8, pulse: true);
    // Advance into the peak of the breathing pulse (t = 1/3 -> cos(pi) = -1 -> intensity = 1).
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final expectedPulse = Color.alphaBlend(pulseColor, _whiteBg);
    final frame = await _capture(tester, boundaryKey, pixelRatio: 1.5);
    expect(
      _scanColumnUniformity(
        frame.bytes,
        frame.width,
        frame.height,
        x: (frame.width * 0.75).round(),
        expected: expectedPulse,
      ),
      isEmpty,
      reason: 'Reveal pulse had horizontal seams',
    );
  });
}
