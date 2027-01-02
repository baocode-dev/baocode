import 'dart:io';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _style = MarkdownEditorStyle(
  text: TextStyle(fontSize: 14, height: 1.5, color: Color(0xFF000000)),
);

/// What the editors copied ([written]), and what a paste finds ([held]).
class _FakeClipboard extends MdClipboard {
  MdClip? written;
  ({String? text, MdClip? clip}) held = (text: null, clip: null);

  @override
  Future<void> write(MdClip clip) async {
    written = clip;
    held = (text: clip.plain, clip: clip);
  }

  @override
  Future<({String? text, MdClip? clip})> read() async => held;
}

Future<MarkdownEditorState> _pump(
  WidgetTester tester,
  MarkdownController controller, {
  double height = 400,
  ScrollController? scroll,
  MarkdownEditorStyle style = _style,
  MarkdownEmbeds embeds = const MarkdownEmbeds(),
  bool revealsLinks = true,
  bool readOnly = false,
}) async {
  await tester.pumpWidget(
    WidgetsApp(
      color: const Color(0xFFFFFFFF),
      builder: (context, _) => Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 400,
          height: height,
          child: MarkdownEditor(
            controller: controller,
            style: style,
            scrollController: scroll,
            embeds: embeds,
            revealsLinks: revealsLinks,
            readOnly: readOnly,
            padding: const EdgeInsets.all(10),
          ),
        ),
      ),
    ),
  );
  return tester.state<MarkdownEditorState>(find.byType(MarkdownEditor));
}

/// What the rows show, line by line.
List<String> _shown(WidgetTester tester) => [
  for (final element in find.byType(RichText).evaluate())
    if (_inLineBox(element))
      (element.widget as RichText).text.toPlainText(
        includeSemanticsLabels: false,
      ),
];

bool _inLineBox(Element element) {
  var parent = false;
  element.visitAncestorElements((ancestor) {
    parent = ancestor.widget is MdLineBox;
    return false;
  });
  return parent;
}

Future<void> _tapAt(
  WidgetTester tester,
  MarkdownEditorState state,
  int offset,
) async {
  final rect = state.caretRect(offset)!;
  await tester.tapAt(rect.center + const Offset(0.5, 0));
  await tester.pump();
}

/// Typed in, as the platform's input sends it: [text] where the caret is.
Future<void> _type(WidgetTester tester, String text) async {
  final value = tester.testTextInput.editingState!;
  final old = value['text'] as String;
  final start = value['selectionBase'] as int;
  final end = value['selectionExtent'] as int;
  final (a, b) = start <= end ? (start, end) : (end, start);
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: old.replaceRange(a, b, text),
      selection: TextSelection.collapsed(offset: a + text.length),
    ),
  );
  await tester.pump();
}

void main() {
  test('text set from elsewhere replaces only what differs', () {
    final controller = MarkdownController(text: 'a\nb\nc\nd');
    final ids = [for (var i = 0; i < 4; i++) controller.lines.idOf(i)];
    controller.text = 'a\nB\nc\nd';
    expect(controller.text, 'a\nB\nc\nd');
    expect(controller.lines.idOf(0), ids[0]);
    expect(controller.lines.idOf(2), ids[2]);
    expect(controller.lines.idOf(3), ids[3]);
    expect(controller.undo(), isTrue);
    expect(controller.text, 'a\nb\nc\nd');
  });

  testWidgets('marks show only where the caret is', (tester) async {
    final controller = MarkdownController(text: 'a **bold** b\n# Head\n- item');
    final state = await _pump(tester, controller);
    expect(_shown(tester), ['a bold b', 'Head', 'item']);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    expect(_shown(tester), ['a **bold** b', 'Head', 'item']);
    controller.selection = TextSelection.collapsed(
      offset: controller.lineStart(1) + 3,
    );
    await tester.pump();
    expect(_shown(tester), ['a bold b', '# Head', 'item']);
  });

  testWidgets('over the scrollbar the cursor is an arrow, over the text an '
      'I-beam', (tester) async {
    final controller = MarkdownController(
      text: [for (var i = 0; i < 100; i++) 'line $i'].join('\n'),
    );
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, _) => ScrollConfiguration(
          behavior: const _ShownScrollbar(),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 400,
              child: MarkdownEditor(controller: controller, style: _style),
            ),
          ),
        ),
      ),
    );
    // The scrollbar shown once it has the list's measures.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(50, 50));
    await tester.pump();
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.text,
    );
    await mouse.moveTo(const Offset(396, 20));
    await tester.pump();
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.basic,
    );
  });

  testWidgets('a click puts the caret where it is in the markdown', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'one **two** three');
    final state = await _pump(tester, controller);
    // "three"'s t: after the marks, as shown.
    await _tapAt(tester, state, 12);
    expect(controller.selection, const TextSelection.collapsed(offset: 12));
    await _type(tester, 'X');
    expect(controller.text, 'one **two** Xthree');
  });

  testWidgets('a click on the next line soon after one is a click of its '
      'own; on the same place, a double click', (tester) async {
    final controller = MarkdownController(text: 'one two three\nfour five');
    final state = await _pump(tester, controller);
    final word = state.caretRect(5)!.center + const Offset(0.5, 0);
    final below = state.caretRect(17)!.center + const Offset(0.5, 0);
    Future<void> click(Offset at) async {
      final mouse = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 50));
    }

    await click(word);
    await click(below);
    // Not "two" (the first click's word) selected.
    expect(controller.selection, const TextSelection.collapsed(offset: 17));
    await tester.pump(const Duration(seconds: 1));

    await click(word);
    await click(word);
    expect(
      controller.selection,
      const TextSelection(baseOffset: 4, extentOffset: 7),
    );
    await tester.pump(const Duration(seconds: 1));

    // Clicked again elsewhere, then twice there: that word.
    await click(word);
    await click(below);
    await click(below);
    expect(
      controller.selection,
      const TextSelection(baseOffset: 14, extentOffset: 18),
    );
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'double-clicking right half of a character or revealed bold text selects '
    'the clicked word',
    (tester) async {
      final controller = MarkdownController(text: 'one **two** three');
      final state = await _pump(tester, controller);
      Future<void> doubleClick(Offset at) async {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.down(at);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 50));
        await mouse.down(at);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 500));
        await mouse.removePointer();
      }

      // Click the right half of 'e' in "one" (before space): selects "one",
      // not the following space.
      final endOfOne = state.caretRect(3)!.center - const Offset(1, 0);
      await doubleClick(endOfOne);
      expect(controller.selection.textInside(controller.text), 'one');

      // Click the 't' of "**two**" while marks are hidden: the first click
      // reveals "**", shifting glyphs right, yet the double click still
      // selects "two" rather than "*".
      final startOfTwo = state.caretRect(6)!.center + const Offset(1, 0);
      await doubleClick(startOfTwo);
      expect(controller.selection.textInside(controller.text), 'two');

      // Double-click and drag extends selection by whole words.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      final onOne = state.caretRect(1)!.center;
      final onThree = state.caretRect(14)!.center;
      await mouse.down(onOne);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.down(onOne);
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.moveTo(onThree);
      await tester.pump();
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        controller.selection.textInside(controller.text),
        'one **two** three',
      );
    },
  );

  testWidgets('double-clicking an empty line stays collapsed without error', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'first\n\nthird');
    final state = await _pump(tester, controller);
    final emptyPos = state.caretRect(6)!.center;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.down(emptyPos);
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.down(emptyPos);
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.selection, const TextSelection.collapsed(offset: 6));
  });

  testWidgets(
    'slow mouse drag across the 3px drift threshold selects without losing delta',
    (tester) async {
      // Narrow characters ensure a 4px drag crosses at least one glyph, and
      // a jump after 3px drift tests first-frame selection accuracy.
      final controller = MarkdownController(text: 'iiiiiiiiiiii');
      final state = await _pump(
        tester,
        controller,
        style: const MarkdownEditorStyle(
          text: TextStyle(fontSize: 6, height: 1.5, color: Color(0xFF000000)),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);

      // Step 1px at a time past the 3px drift threshold (4px total) and release
      // immediately: drag must still accept and select.
      final start = state.caretRect(0)!.center;
      await mouse.down(start);
      for (var dx = 1.0; dx <= 4.0; dx += 1.0) {
        await mouse.moveTo(start + Offset(dx, 0));
        await tester.pump();
      }
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.selection.isCollapsed, isFalse);
      expect(controller.selection.start, 0);

      // Absorb 1->2->3px drift, then jump to target (e.g. offset 5) and
      // release immediately: first drag update must land on the actual pointer
      // position rather than lagging behind by 3px.
      final target = state.caretRect(5)!.center;
      await mouse.down(start);
      for (var dx = 1.0; dx <= 3.0; dx += 1.0) {
        await mouse.moveTo(start + Offset(dx, 0));
        await tester.pump();
      }
      await mouse.moveTo(target);
      await tester.pump();
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 5),
      );

      // Drift right 2px, then reverse left across multiple characters: final
      // selection must follow the true reversed displacement.
      final mid = state.caretRect(6)!.center;
      final back = state.caretRect(2)!.center;
      await mouse.down(mid);
      await mouse.moveTo(mid + const Offset(2, 0));
      await tester.pump();
      await mouse.moveTo(back);
      await tester.pump();
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        controller.selection,
        const TextSelection(baseOffset: 6, extentOffset: 2),
      );
    },
  );

  testWidgets(
    'backward double-click drag extends to the previous word on its right half',
    (tester) async {
      final controller = MarkdownController(text: 'a,beta');
      final state = await _pump(tester, controller);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);

      final onBeta = state.caretRect(4)!.center;
      final commaRightHalf = state.caretRect(2)!.center - const Offset(1, 0);
      await mouse.down(onBeta);
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.down(onBeta);
      await tester.pump();
      expect(controller.selection.textInside(controller.text), 'beta');

      // Moving onto the right half of ',' keeps caret offsetAt == 2 (from.start),
      // yet the hit word is ',' (1..2) so backward drag must include ','.
      await mouse.moveTo(commaRightHalf);
      await tester.pump();
      expect(controller.selection.textInside(controller.text), ',beta');

      // Moving back onto 'beta' collapses selection back to 'beta'.
      await mouse.moveTo(onBeta);
      await tester.pump();
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.selection.textInside(controller.text), 'beta');
    },
  );

  testWidgets(
    'word selection inside hidden markdown links and bold excludes hidden marks',
    (tester) async {
      // Hidden link (revealsLinks: false, as in StashEditor / MarkdownPreview).
      final linkController = MarkdownController(
        text: 'a [one two](https://x.dev) b',
      );
      final linkState = await _pump(
        tester,
        linkController,
        revealsLinks: false,
      );
      Future<void> doubleClick(Offset at) async {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.down(at);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 50));
        await mouse.down(at);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 500));
        await mouse.removePointer();
      }

      final onOne = linkState
          .caretRect(linkController.text.indexOf('one') + 1)!
          .center;
      await doubleClick(onOne);
      expect(linkController.selection.textInside(linkController.text), 'one');

      final onTwo = linkState
          .caretRect(linkController.text.indexOf('two') + 1)!
          .center;
      await doubleClick(onTwo);
      expect(linkController.selection.textInside(linkController.text), 'two');

      // Replacing the selected word keeps the markdown link intact.
      await _type(tester, 'three');
      expect(linkController.text, 'a [one three](https://x.dev) b');

      // Touch long-press on unfocused hidden bold text selects only the word,
      // not the hidden "**" markers.
      final boldController = MarkdownController(text: '**one two**');
      final boldState = await _pump(tester, boldController);
      final boldOne = boldState
          .caretRect(boldController.text.indexOf('one') + 1)!
          .center;
      await tester.longPressAt(boldOne);
      await tester.pump();
      expect(boldController.selection.textInside(boldController.text), 'one');

      // Read-only double-click on hidden bold also excludes "**".
      final roController = MarkdownController(text: '**one two**');
      final roState = await _pump(tester, roController, readOnly: true);
      final roTwo = roState
          .caretRect(roController.text.indexOf('two') + 1)!
          .center;
      await doubleClick(roTwo);
      expect(roController.selection.textInside(roController.text), 'two');
    },
  );

  test('MdOffsets.wordRangeToSource excludes hidden marks and keeps atoms', () {
    // Source: `a [one](url) <atom:1234> ` + trailing extra \u200B.
    const offsets = MdOffsets(
      [
        MdPiece(MdPieceKind.text, 0, 2, 0, 2),
        MdPiece(MdPieceKind.opener, 2, 3, 2, 2),
        MdPiece(MdPieceKind.text, 3, 6, 2, 5),
        MdPiece(MdPieceKind.closer, 6, 12, 5, 5),
        MdPiece(MdPieceKind.text, 12, 13, 5, 6),
        MdPiece(MdPieceKind.atomic, 13, 24, 6, 7),
        MdPiece(MdPieceKind.extra, 24, 24, 7, 8),
      ],
      24,
      8,
    );
    expect(offsets.wordRangeToSource(2, 5), (3, 6));
    expect(offsets.wordRangeToSource(6, 7), (13, 24));
    expect(offsets.wordRangeToSource(6, 8), (13, 24));
    expect(offsets.wordRangeToSource(7, 8), (24, 24));
  });

  // The system's font, where it is: an empty paragraph's height is
  // rounded unlike a line's of text in it.
  const system = '/System/Library/Fonts/SFNS.ttf';
  testWidgets('a line emptied keeps its height: those under it stay', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final bytes = File(system).readAsBytesSync();
      final loader = FontLoader('System')
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    });
    final controller = MarkdownController(text: 'one\ntwo\nthree');
    // A height whose line is not a whole number of pixels.
    final state = await _pump(
      tester,
      controller,
      style: const MarkdownEditorStyle(
        text: TextStyle(
          fontFamily: 'System',
          fontSize: 14,
          height: 1.65,
          leadingDistribution: TextLeadingDistribution.even,
          color: Color(0xFF000000),
        ),
      ),
    );
    final before = state.caretRect(controller.lineStart(2))!;
    controller.replace(4, 7, '');
    await tester.pump();
    expect(controller.text, 'one\n\nthree');
    expect(state.caretRect(controller.lineStart(2)), before);
    // Its caret where a line's is.
    expect(state.caretRect(4)!.height, moreOrLessEquals(before.height));
  }, skip: !File(system).existsSync());

  const chinese = '/System/Library/Fonts/Hiragino Sans GB.ttc';
  testWidgets('a space after Chinese (another font, other metrics) moves '
      'neither the text nor its caret', (tester) async {
    await tester.runAsync(() async {
      for (final (family, path) in [('System', system), ('Chinese', chinese)]) {
        final bytes = File(path).readAsBytesSync();
        await (FontLoader(
          family,
        )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    });
    final controller = MarkdownController(
      text: '你好',
      selection: const TextSelection.collapsed(offset: 2),
    );
    final state = await _pump(
      tester,
      controller,
      style: const MarkdownEditorStyle(
        text: TextStyle(
          fontFamily: 'System',
          fontFamilyFallback: ['Chinese'],
          fontSize: 13.5,
          height: 1.5,
          leadingDistribution: TextLeadingDistribution.even,
          color: Color(0xFF000000),
        ),
      ),
    );
    Rect glyph() {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byType(RichText).first,
      );
      final box = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          )
          .single
          .toRect();
      return box.shift(paragraph.localToGlobal(Offset.zero));
    }

    final text = glyph();
    final caret = state.caretRect(0)!;
    controller.replace(2, 2, ' ');
    await tester.pump();
    expect(controller.text, '你好 ');
    expect(glyph(), text);
    expect(state.caretRect(0), caret);
  }, skip: !File(system).existsSync() || !File(chinese).existsSync());

  testWidgets('code\'s ground is painted under the selection, not with its '
      'text (which would cover the selection)', (tester) async {
    final controller = MarkdownController(text: 'a `code` b');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 10);
    await tester.pump();
    final paragraph = tester.renderObject<RenderParagraph>(
      find.byType(RichText).first,
    );
    paragraph.text.visitChildren((span) {
      expect(span.style?.backgroundColor, isNull);
      return true;
    });
    final line = tester.renderObject<RenderMdLine>(find.byType(MdLineBox));
    expect(
      line,
      paints
        ..rrect(color: _style.codeBackground)
        ..rect(color: _style.selection),
    );
    // Shown only (a table's cell): on its text's.
    final span = buildInlineSpan(
      '`code`',
      style: _style,
      textStyle: _style.text,
    );
    expect(
      span.children!.whereType<TextSpan>().single.style!.backgroundColor,
      _style.codeBackground,
    );
  });

  testWidgets('a selection moving builds no row again', (tester) async {
    final controller = MarkdownController(
      text: List.generate(30, (i) => 'line $i of text').join('\n'),
    );
    final state = await _pump(tester, controller);
    state.requestFocus();
    await tester.pump();
    final before = tester.widgetList<RichText>(find.byType(RichText)).toList();
    controller.selection = const TextSelection(baseOffset: 2, extentOffset: 60);
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 2, extentOffset: 90);
    await tester.pump();
    final after = tester.widgetList<RichText>(find.byType(RichText)).toList();
    expect(after.length, before.length);
    for (var i = 0; i < after.length; i++) {
      expect(identical(after[i], before[i]), isTrue, reason: 'row $i');
    }
  });

  testWidgets('only the lines in view are built', (tester) async {
    final controller = MarkdownController(
      text: List.generate(5000, (i) => 'line $i').join('\n'),
    );
    await _pump(tester, controller);
    expect(find.byType(RichText).evaluate().length, lessThan(60));
  });

  testWidgets('Enter goes on with a list; on an empty item, out of it', (
    tester,
  ) async {
    final controller = MarkdownController(text: '- one\n1. first');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(controller.text, '- one\n- \n1. first');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(controller.text, '- one\n\n1. first');
    controller.selection = TextSelection.collapsed(offset: controller.length);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(controller.text, '- one\n\n1. first\n2. ');
  });

  testWidgets('Backspace at an item\'s text takes its bullet away', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'a\n- [ ] task');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 8);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, 'a\ntask');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, 'atask');
    expect(controller.undo(), isTrue);
    expect(controller.text, 'a\ntask');
  });

  testWidgets('Tab nests an item under the one before it', (tester) async {
    final controller = MarkdownController(text: '- a\n- b');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = TextSelection.collapsed(offset: controller.length);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(controller.text, '- a\n  - b');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    expect(controller.text, '- a\n  - b', reason: 'no item to nest under');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    expect(controller.text, '- a\n- b');
  });

  testWidgets('arrows move over what shows, a line at a time', (tester) async {
    final controller = MarkdownController(text: '- ab\n- cd');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(controller.selection.extentOffset, 7, reason: 'past the bullet');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(controller.selection.extentOffset, 4);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(controller.selection.extentOffset, 9);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(controller.selection.extentOffset, 4);
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.windows]) {
    testWidgets('Home and End reach the line\'s ends on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final controller = MarkdownController(text: 'ab\ncd');
      final state = await _pump(tester, controller);
      state.requestFocus();
      controller.selection = const TextSelection.collapsed(offset: 4);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(controller.selection.extentOffset, 3);
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pump();
      expect(controller.selection.extentOffset, 5);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Shift with Home and End selects to the line\'s ends on '
        '$platform', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      final controller = MarkdownController(text: 'ab\ncd\nef');
      final state = await _pump(tester, controller);
      state.requestFocus();
      controller.selection = const TextSelection.collapsed(offset: 4);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(controller.selection.baseOffset, 4);
      expect(controller.selection.extentOffset, 3);
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(controller.selection.baseOffset, 4);
      expect(controller.selection.extentOffset, 5);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('Ctrl with the numpad\'s 7 and 1 reaches the document\'s ends '
      'on Windows', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final controller = MarkdownController(text: 'ab\ncd\nef');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7);
    await tester.pump();
    expect(controller.selection.extentOffset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(controller.selection.extentOffset, 8);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the numpad\'s 7 and 1 reach the line\'s ends on Windows', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final controller = MarkdownController(text: 'ab\ncd');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7);
    await tester.pump();
    expect(controller.selection.extentOffset, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad1);
    await tester.pump();
    expect(controller.selection.extentOffset, 5);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the numpad\'s 7 and 1 with their digits stay digits on '
      'Windows', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final controller = MarkdownController(text: 'ab\ncd');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    // NumLock on before the app started: the lock modes don't have it.
    expect(
      HardwareKeyboard.instance.lockModesEnabled,
      isNot(contains(KeyboardLockMode.numLock)),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7, character: '7');
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad1, character: '1');
    await tester.pump();
    expect(controller.selection.extentOffset, 4);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the numpad\'s 7 and 1 stay digits elsewhere', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final controller = MarkdownController(text: 'ab\ncd');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 4);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpad7);
    await tester.pump();
    expect(controller.selection.extentOffset, 4);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('composed text is typed in as it is composed', (tester) async {
    final controller = MarkdownController(text: 'ab');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'anib',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      ),
    );
    await tester.pump();
    expect(controller.text, 'anib');
    expect(controller.isComposing, isTrue);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'a你b',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(controller.text, 'a你b');
    expect(controller.isComposing, isFalse);
    expect(controller.undo(), isTrue);
    expect(controller.text, 'ab');
  });

  testWidgets('the input it opens names its view, which Windows asks for', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'ab');
    final state = await _pump(tester, controller);
    tester.testTextInput.log.clear();
    state.requestFocus();
    await tester.pump();
    final setClient = tester.testTextInput.log.firstWhere(
      (call) => call.method == 'TextInput.setClient',
    );
    final configuration =
        (setClient.arguments as List<Object?>)[1]! as Map<String, Object?>;
    expect(configuration['viewId'], tester.view.viewId);
  });

  testWidgets('cut off from the input with the keyboard still its, a click '
      'attaches it again', (tester) async {
    final lost = <String>[];
    MarkdownEditor.onInputLost = lost.add;
    addTearDown(() => MarkdownEditor.onInputLost = null);
    final controller = MarkdownController(text: 'ab');
    final state = await _pump(tester, controller);
    state.requestFocus();
    await tester.pump();
    // Another client takes the input, the editor keeping the keyboard.
    final other = TextInput.attach(_Client(), const TextInputConfiguration());
    other.close();
    await tester.pump();
    expect(state.hasFocus, isTrue);
    await tester.tapAt(
      state.caretRect(2)!.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(lost, ['taken by another client; attached again on a click']);
    await _type(tester, 'c');
    expect(controller.text, 'abc');
  });

  testWidgets('its input closed by the platform, a key attaches it again', (
    tester,
  ) async {
    final lost = <String>[];
    MarkdownEditor.onInputLost = lost.add;
    addTearDown(() => MarkdownEditor.onInputLost = null);
    final controller = MarkdownController(text: 'ab');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    tester.testTextInput.closeConnection();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pump();
    expect(lost, ['closed; attached again on a key']);
    await _type(tester, 'c');
    expect(controller.text, 'abc');
  });

  testWidgets('what Windows composes is not told back to it as it composes', (
    tester,
  ) async {
    final controller = MarkdownController();
    final state = await _pump(tester, controller);
    state.requestFocus();
    await tester.pump();
    tester.testTextInput.log.clear();
    // As Windows' input method sends it: composing starts with a region of
    // no length, grows, is committed, and the next word starts after it.
    void compose(String old, int at, List<String> steps, String done) {
      state.updateEditingValueWithDeltas([
        TextEditingDeltaNonTextUpdate(
          oldText: old,
          selection: TextSelection.collapsed(offset: at),
          composing: TextRange.collapsed(at),
        ),
      ]);
      var text = old;
      var end = at;
      for (final step in [...steps, done]) {
        state.updateEditingValueWithDeltas([
          TextEditingDeltaReplacement(
            oldText: text,
            replacementText: step,
            replacedRange: TextRange(start: at, end: end),
            selection: TextSelection.collapsed(offset: at + step.length),
            composing: TextRange(start: at, end: at + step.length),
          ),
        ]);
        text = text.replaceRange(at, end, step);
        end = at + step.length;
      }
      state.updateEditingValueWithDeltas([
        TextEditingDeltaNonTextUpdate(
          oldText: text,
          selection: TextSelection.collapsed(offset: end),
          composing: TextRange.empty,
        ),
      ]);
    }

    compose('', 0, ['z', 'zh', 'zhi', "zhi'j", "zhi'jie"], '直接');
    compose('直接', 2, ['z', 'zu', 'zuo'], '做');
    await tester.pump();
    expect(controller.text, '直接做');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));
    expect(
      tester.testTextInput.log.where(
        (call) => call.method == 'TextInput.setEditingState',
      ),
      isEmpty,
    );
  });

  testWidgets('what Windows composes over a selection replaces it', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'abcd');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
    await tester.pump();
    tester.testTextInput.log.clear();
    // #325: as Windows' engine sends it, the first of what is composed put
    // in where the selection starts, though it deleted the selection.
    state.updateEditingValueWithDeltas([
      const TextEditingDeltaNonTextUpdate(
        oldText: 'abcd',
        selection: TextSelection(baseOffset: 1, extentOffset: 3),
        composing: TextRange.collapsed(1),
      ),
    ]);
    state.updateEditingValueWithDeltas([
      const TextEditingDeltaInsertion(
        oldText: 'abcd',
        textInserted: 'n',
        insertionOffset: 1,
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2),
      ),
    ]);
    expect(controller.text, 'and');
    for (final (old, step) in [('and', 'ni'), ('anid', '你')]) {
      state.updateEditingValueWithDeltas([
        TextEditingDeltaReplacement(
          oldText: old,
          replacementText: step,
          replacedRange: TextRange(start: 1, end: old.length - 1),
          selection: TextSelection.collapsed(offset: 1 + step.length),
          composing: TextRange(start: 1, end: 1 + step.length),
        ),
      ]);
    }
    state.updateEditingValueWithDeltas([
      const TextEditingDeltaNonTextUpdate(
        oldText: 'a你d',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
    expect(controller.text, 'a你d');
    expect(controller.selection, const TextSelection.collapsed(offset: 2));
    expect(
      tester.testTextInput.log.where(
        (call) => call.method == 'TextInput.setEditingState',
      ),
      isEmpty,
    );
  });

  testWidgets('committing identical composing text clears composing and '
      're-enables Backspace', (tester) async {
    final controller = MarkdownController();
    final state = await _pump(tester, controller);
    state.requestFocus();
    await tester.pump();
    state.updateEditingValueWithDeltas([
      const TextEditingDeltaInsertion(
        oldText: '',
        textInserted: 'abc',
        insertionOffset: 0,
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      ),
    ]);
    expect(controller.text, 'abc');
    expect(controller.isComposing, isTrue);

    // Committing raw ASCII in a Chinese IME sends a replacement whose text
    // and selection are unchanged, differing only in clearing composing.
    state.updateEditingValueWithDeltas([
      const TextEditingDeltaReplacement(
        oldText: 'abc',
        replacementText: 'abc',
        replacedRange: TextRange(start: 0, end: 3),
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
    expect(controller.isComposing, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.text, 'ab');
  });

  testWidgets('what an input method put in a while ago it replaces there', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'one\ntwo\nthree');
    final state = await _pump(tester, controller);
    state.requestFocus();
    await tester.pump();
    // As WeType sends its dictation: what was heard put in, a new line in
    // it, then, once tidied, replaced at the offsets it was put in at.
    // The platform's text: what it was told last, as it changed it since.
    var told = tester.testTextInput.editingState!['text'] as String;
    final at = told.length;
    const heard = '说的话\n第二段';
    tester.testTextInput.log.clear();
    told += heard;
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: told,
        selection: TextSelection.collapsed(offset: at + heard.length),
      ),
    );
    await tester.pump();
    if (tester.testTextInput.log.any(
      (call) => call.method == 'TextInput.setEditingState',
    )) {
      told = tester.testTextInput.editingState!['text'] as String;
    }
    const tidied = '说的话。\n第二段。';
    expect(told.substring(at, at + heard.length), heard);
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: told.replaceRange(at, at + heard.length, tidied),
        selection: TextSelection.collapsed(offset: at + tidied.length),
      ),
    );
    await tester.pump();
    expect(controller.text, 'one\ntwo\nthree说的话。\n第二段。');
  });

  testWidgets('copied as it shows, pasted back as its markdown', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        if (call.method == 'Clipboard.getData') {
          return {'text': clipboard};
        }
        return null;
      },
    );
    final controller = MarkdownController(text: 'x **b** y\n- item');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.length,
    );
    await state.copy();
    expect(clipboard, 'x b y\nitem');
    controller.selection = TextSelection.collapsed(offset: controller.length);
    await state.paste();
    expect(controller.text, 'x **b** y\n- itemx **b** y\n- item');
  });

  testWidgets('copies and pastes through MdClipboard.instance: its copy as '
      'its markdown, of the other kind or none as the text', (tester) async {
    final clipboard = _FakeClipboard();
    MdClipboard.instance = clipboard;
    addTearDown(() => MdClipboard.instance = const MdClipboard());
    final controller = MarkdownController(text: 'x **b** y');
    final state = await _pump(tester, controller);
    state.requestFocus();
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.length,
    );
    await state.copy();
    expect(
      clipboard.written,
      const MdClip(plain: 'x b y', markdown: 'x **b** y', fromPlain: false),
    );

    // Its copy: pasted as it was, though the text is not the copy's.
    controller.selection = TextSelection.collapsed(offset: controller.length);
    clipboard.held = (
      text: 'something else',
      clip: const MdClip(plain: 'x b y', markdown: ' *i*', fromPlain: false),
    );
    await state.paste();
    expect(controller.text, 'x **b** y *i*');

    // Another app's copy: its text.
    clipboard.held = (text: ' t', clip: null);
    await state.paste();
    expect(controller.text, 'x **b** y *i* t');

    // A plain text's copy: its text, not its markdown.
    clipboard.held = (
      text: ' p',
      clip: const MdClip(plain: ' p', markdown: ' **p**', fromPlain: true),
    );
    await state.paste();
    expect(controller.text, 'x **b** y *i* t p');
  });

  testWidgets('MdClipboard pastes its copy back while the clipboard has its '
      'text', (tester) async {
    String? text;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => switch (call.method) {
        'Clipboard.setData' => () {
          text = (call.arguments as Map)['text'] as String;
          return null;
        }(),
        'Clipboard.getData' => {'text': text},
        _ => null,
      },
    );
    addTearDown(MdClipboard.reset);
    const clipboard = MdClipboard();
    const clip = MdClip(plain: 'b', markdown: '**b**', fromPlain: false);
    await clipboard.write(clip);
    expect(text, 'b');
    expect((await clipboard.read()).clip, clip);
    // Copied elsewhere since.
    text = 'c';
    expect(await clipboard.read(), (text: 'c', clip: null));
  });

  testWidgets('a drag selects, past the bottom it scrolls on', (tester) async {
    final controller = MarkdownController(
      text: List.generate(200, (i) => 'line $i').join('\n'),
    );
    final scroll = ScrollController();
    final state = await _pump(tester, controller, height: 300, scroll: scroll);
    final start = state.caretRect(0)!.center;
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(20, 0));
    await tester.pump();
    await gesture.moveTo(const Offset(100, 340));
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(50));
    expect(controller.selection.baseOffset, 0);
    expect(controller.selection.extentOffset, greaterThan(100));
    await gesture.up();
    await tester.pump();
  });

  testWidgets('a code block\'s fences show where the caret is in it', (
    tester,
  ) async {
    final controller = MarkdownController(text: 'a\n```js\ncode\n```\nb');
    final state = await _pump(tester, controller);
    expect(_shown(tester), ['a', 'code', 'b']);
    state.requestFocus();
    controller.selection = TextSelection.collapsed(
      offset: controller.lineStart(2),
    );
    await tester.pump();
    expect(_shown(tester), ['a', '```js', 'code', '```', 'b']);
  });

  testWidgets('a point over a table is before it, or after it past its '
      'middle', (tester) async {
    final controller = MarkdownController(
      text: 'a\n| x | y |\n|---|---|\n| 1 | 2 |\n\nb',
    );
    final state = await _pump(tester, controller);
    final table = tester.getRect(find.byType(MdTable));
    expect(
      state.offsetAt(table.topCenter + const Offset(0, 2)),
      controller.lineStart(1),
    );
    expect(
      state.offsetAt(table.bottomCenter - const Offset(0, 2)),
      controller.lineEnd(3),
    );
  });

  // A Latin font and, for the Chinese, a fallback of other metrics: the
  // system's own, where they are.
  const latin = '/System/Library/Fonts/Supplemental/Arial.ttf';
  const han = '/System/Library/Fonts/Hiragino Sans GB.ttc';
  testWidgets(
    'the caret is as high as its line, beside a space as beside a Chinese '
    'character',
    (tester) async {
      await tester.runAsync(() async {
        for (final (family, path) in [('Latin', latin), ('Han', han)]) {
          final bytes = File(path).readAsBytesSync();
          final loader = FontLoader(family)
            ..addFont(Future.value(ByteData.sublistView(bytes)));
          await loader.load();
        }
      });
      final controller = MarkdownController(text: '空白符号 a', plain: true);
      final state = await _pump(
        tester,
        controller,
        style: const MarkdownEditorStyle(
          text: TextStyle(
            fontFamily: 'Latin',
            fontFamilyFallback: ['Han'],
            fontSize: 14,
            height: 1.55,
            leadingDistribution: TextLeadingDistribution.even,
            color: Color(0xFF000000),
          ),
        ),
      );
      final first = state.caretRect(0)!;
      for (var offset = 1; offset <= controller.length; offset++) {
        final rect = state.caretRect(offset)!;
        expect(rect.top, moreOrLessEquals(first.top), reason: '$offset');
        expect(rect.height, moreOrLessEquals(first.height), reason: '$offset');
      }
    },
    skip: !File(latin).existsSync() || !File(han).existsSync(),
  );

  testWidgets(
    'a line above the view growing (an image read) leaves the view still',
    (tester) async {
      final height = ValueNotifier(10.0);
      final controller = MarkdownController(
        text: [
          'a',
          '',
          '![x](x.png)',
          '',
          for (var i = 0; i < 60; i++) 'line $i',
        ].join('\n'),
      );
      final scroll = ScrollController();
      final state = await _pump(
        tester,
        controller,
        scroll: scroll,
        embeds: _GrowingImage(height),
      );
      scroll.jumpTo(80);
      await tester.pump();
      final line = controller.lineStart(12);
      final before = state.caretRect(line)!.top;
      final image = state.caretRect(controller.lineStart(2));
      // In the cache area above the view, laid out.
      expect(image, isNotNull);
      expect(image!.top, lessThan(0));

      height.value = 300;
      await tester.pump();
      expect(state.caretRect(line)!.top, moreOrLessEquals(before));
      // By as much as the line grew.
      expect(scroll.offset, greaterThan(80 + 250));
      scroll.dispose();
    },
  );

  testWidgets(
    'IME transform tracks editor movement from layout shifts and retained RepaintBoundary without typing',
    (tester) async {
      final controller = MarkdownController();
      final focus = FocusNode();
      final topSpacer = ValueNotifier<double>(120);
      final slideY = ValueNotifier<double>(0);
      addTearDown(() {
        controller.dispose();
        focus.dispose();
        topSpacer.dispose();
        slideY.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder<double>(
            valueListenable: topSpacer,
            builder: (context, spacer, _) => ValueListenableBuilder<double>(
              valueListenable: slideY,
              builder: (context, dy, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: spacer),
                  Transform.translate(
                    offset: Offset(0, dy),
                    // Retained RepaintBoundary mimics ChatComposer's
                    // OpticalRepaintBoundary around MarkdownEditor.
                    child: RepaintBoundary(
                      child: SizedBox(
                        height: 80,
                        child: MarkdownEditor(
                          controller: controller,
                          style: _style,
                          focusNode: focus,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      double? lastTransformY() {
        final calls = tester.testTextInput.log
            .where((c) => c.method == 'TextInput.setEditableSizeAndTransform')
            .toList();
        if (calls.isEmpty) return null;
        final args = calls.last.arguments as Map<Object?, Object?>;
        final matrix = (args['transform'] as List<Object?>).cast<num>();
        return matrix[13].toDouble();
      }

      focus.requestFocus();
      await tester.pump();
      expect(lastTransformY(), closeTo(120, 0.5));

      // Move editor downward via layout change (like empty-chat centered
      // composer gliding to the bottom when entering Orchestrator Mode)
      // WITHOUT changing text or selection.
      tester.testTextInput.log.clear();
      topSpacer.value = 460;
      await tester.pump();
      expect(lastTransformY(), closeTo(460, 0.5));

      // Stationary re-composite sends zero duplicate platform calls.
      tester.testTextInput.log.clear();
      await tester.pump();
      expect(
        tester.testTextInput.log.where(
          (c) => c.method == 'TextInput.setEditableSizeAndTransform',
        ),
        isEmpty,
      );

      // Moving via ancestor Transform over a retained RepaintBoundary also
      // pushes the updated screen position immediately.
      slideY.value = 48;
      await tester.pump();
      expect(lastTransformY(), closeTo(508, 0.5));

      // Unfocusing cancels tracking so later layout moves send nothing.
      focus.unfocus();
      await tester.pump();
      tester.testTextInput.log.clear();
      topSpacer.value = 200;
      await tester.pump();
      expect(
        tester.testTextInput.log.where(
          (c) => c.method == 'TextInput.setEditableSizeAndTransform',
        ),
        isEmpty,
      );
    },
  );

  testWidgets(
    'IME window stays bounded on a single massive line and on Select All over '
    '20,000 lines',
    (tester) async {
      final focus = FocusNode();
      final singleHugeLine = 'a' * 50000;
      final controller = MarkdownController(
        text: singleHugeLine,
        plain: true,
        selection: const TextSelection.collapsed(offset: 25000),
      );
      addTearDown(() {
        focus.dispose();
        controller.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            height: 120,
            child: MarkdownEditor(
              controller: controller,
              style: _style,
              focusNode: focus,
            ),
          ),
        ),
      );
      focus.requestFocus();
      await tester.pump();

      final editor = tester.state<MarkdownEditorState>(
        find.byType(MarkdownEditor),
      );
      expect(
        editor.currentTextEditingValue!.text.length,
        lessThanOrEqualTo(4200),
      );

      // Select all over 20,000 lines also stays bounded.
      final manyLines = List.generate(20000, (i) => 'line $i').join('\n');
      controller.replace(
        0,
        controller.length,
        manyLines,
        selection: TextSelection(baseOffset: 0, extentOffset: manyLines.length),
      );
      await tester.pump();
      expect(
        editor.currentTextEditingValue!.text.length,
        lessThanOrEqualTo(4200),
      );
    },
  );
}

/// Images as tall as [height] says.
class _GrowingImage extends MarkdownEmbeds {
  const _GrowingImage(this.height);

  final ValueListenable<double> height;

  @override
  InlineSpan inline(BuildContext context, MdEmbed embed) => WidgetSpan(
    child: ValueListenableBuilder<double>(
      valueListenable: height,
      builder: (context, height, _) => SizedBox(width: 50, height: height),
    ),
  );
}

/// A text input client that does nothing: another field taking the input.
class _Client with TextInputClient {
  @override
  TextEditingValue? get currentTextEditingValue => TextEditingValue.empty;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {}

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {}
}

/// A scrollbar always shown, as the app's are on a desktop.
class _ShownScrollbar extends ScrollBehavior {
  const _ShownScrollbar();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => RawScrollbar(
    controller: details.controller,
    thumbVisibility: true,
    thickness: 8,
    child: child,
  );
}
